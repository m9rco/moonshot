import SwiftUI

/// Positions refer to the ordered question and option arrays signed by the host.
/// Neither display strings nor "recommended" hints decide which answer to send.
struct QuestionAnswer: Codable, Equatable {
  var selected: [Int] = []
  var text = ""
}

struct QuestionDraft: Equatable {
  private var values: [Int: QuestionAnswer] = [:]

  func answer(_ index: Int) -> QuestionAnswer { values[index] ?? QuestionAnswer() }

  mutating func toggle(_ option: Int, at index: Int, in question: InteractionQuestion) {
    guard question.options.indices.contains(option) else { return }
    var current = answer(index)
    if current.selected.contains(option) {
      current.selected.removeAll { $0 == option }
    } else if question.multiSelect {
      current.selected.append(option)
      current.selected.sort()
    } else {
      current = QuestionAnswer(selected: [option])
    }
    values[index] = current
  }

  mutating func write(_ text: String, at index: Int, in question: InteractionQuestion) {
    var current = answer(index)
    current.text = text
    if !question.multiSelect && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      current.selected = []
    }
    values[index] = current
  }

  func answered(_ index: Int) -> Bool {
    let current = answer(index)
    return !current.selected.isEmpty || !current.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  struct Response: Equatable {
    let answers: [QuestionAnswer]
    let message: String
  }

  func response(to questions: [InteractionQuestion]) -> Response? {
    guard !questions.isEmpty else { return nil }
    var ordered: [QuestionAnswer] = []
    var lines: [String] = []
    for (index, question) in questions.enumerated() {
      guard answered(index) else { return nil }
      var current = answer(index)
      current.text = current.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard current.selected.allSatisfy(question.options.indices.contains) else { return nil }
      var labels = current.selected.map { question.options[$0].submitValue }
      if !current.text.isEmpty { labels.append(current.text) }
      guard question.multiSelect || labels.count == 1 else { return nil }
      let value = labels.joined(separator: "、")
      lines.append(questions.count == 1 ? value : "\(index + 1). \(question.question)\n\(value)")
      ordered.append(current)
    }
    return Response(answers: ordered, message: lines.joined(separator: "\n\n"))
  }
}

struct QuestionField: View {
  let question: InteractionQuestion
  let index: Int
  @Binding var draft: QuestionDraft

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(question.question)
        .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
      ForEach(question.options.indices, id: \.self) { item in
        let option = question.options[item]
        let checked = draft.answer(index).selected.contains(item)
        Button {
          draft.toggle(item, at: index, in: question)
          Haptics.selection()
        } label: {
          HStack(spacing: 9) {
            Image(systemName: symbol(checked))
              .foregroundStyle(checked ? Color.indigo : .secondary)
              .accessibilityHidden(true)
            Text(option.label).font(.subheadline).multilineTextAlignment(.leading)
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if option.recommended {
              Text("推荐").font(.caption.weight(.medium)).foregroundStyle(.indigo)
                .fixedSize(horizontal: true, vertical: false)
            }
          }
          .frame(minHeight: 44)
          .padding(.horizontal, 9)
          .background(Color.indigo.opacity(checked ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 10))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? [.isSelected] : [])
        .accessibilityIdentifier("tasks.question.\(index).option.\(item)")
      }
      TextField(question.options.isEmpty ? "输入回答" : (question.multiSelect ? "其他选项或补充" : "或输入自己的回答"),
                text: Binding(
                  get: { draft.answer(index).text },
                  set: { draft.write($0, at: index, in: question) }
                ), axis: .vertical)
        .font(.subheadline).lineLimit(1...4).frame(minHeight: 44)
        .padding(.horizontal, 10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityIdentifier("tasks.question.\(index).custom")
    }
  }

  private func symbol(_ selected: Bool) -> String {
    if question.multiSelect { return selected ? "checkmark.square.fill" : "square" }
    return selected ? "checkmark.circle.fill" : "circle"
  }
}

/// Reuse the same confirmation and delivery path in the transcript and task sheet.
struct QuestionAction: View {
  let row: HostTask
  let store: AppStore
  let detail: SessionDetail?
  let draft: QuestionDraft
  let request: AgentInteraction
  @Binding var sending: Bool
  let completion: (Bool, String) -> Void

  @State private var confirmation: QuestionDraft.Response?
  @State private var copied: QuestionDraft.Response?

  var body: some View {
    let response = draft.response(to: request.questions)
    if let detail, detail.allowsTaskReply, detail.pendingInteraction == request {
      Button(sending ? "正在提交…" : "核对并回复") { confirmation = response }
        .accessibilityIdentifier("tasks.review")
        .disabled(response == nil || sending)
        .alert("向「\(row.host.name)」提交回复？", isPresented: Binding(
          get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { answer in
          Button("取消", role: .cancel) {}
          Button("确认提交") { Task { await submit(detail, answer: answer) } }
            .accessibilityIdentifier("tasks.confirm")
        } message: { answer in
          Text("\(detail.session.title)\n\(detail.session.brand.displayName) · \(detail.session.shortCwd)\n\n\(answer.message)")
        }
    } else {
      Button(copied != nil && copied == response ? "已复制" : "复制答案") {
        guard let response else { return }
        UIPasteboard.general.string = response.message
        copied = response
        Haptics.notify(.success)
      }
      .disabled(response == nil)
      .accessibilityIdentifier("tasks.copyAnswers")
    }
  }

  private func submit(_ shown: SessionDetail, answer: QuestionDraft.Response) async {
    guard !sending, shown.allowsTaskReply, shown.pendingInteraction == request,
          draft.response(to: request.questions) == answer else { return }
    sending = true
    defer { sending = false }
    do {
      let result = try await store.answerTask(row.id, detail: shown, reply: answer.message,
                                              answers: shown.session.agent == .agv ? answer.answers : nil)
      completion(true, result.queued ? "主机已将回复加入队列。" : "主机已收到回复。")
    } catch {
      let stale = ["reply_stale", "reply_duplicate", "reply_unavailable"].contains { error.localizedDescription.contains($0) }
      completion(false, stale ? "请求已变化、已处理或不可用。请刷新后核对。" : "未能确认是否送达。请检查原会话，系统不会自动重发。")
    }
  }
}
