import SwiftUI

extension InteractionQuestion {
  var selectionHint: String {
    options.isEmpty ? "自由回答" : multiSelect ? "可多选" : "单选"
  }
}

struct ConversationQuestionCardID: Hashable {
  let task: HostTaskID
  let request: AgentInteraction
  let entry: String?
}

/// Keep a single question near the keyboard. Folding the panel reveals the
/// ordinary composer without adding choices to the conversation's draft.
struct ConversationQuestionCard<Composer: View>: View {
  let row: HostTask
  @ObservedObject var store: AppStore
  let request: AgentInteraction
  @ViewBuilder let composer: () -> Composer

  @State private var page = 0
  @State private var expanded = true
  @State private var draft = QuestionDraft()
  @State private var contentHeight: CGFloat = 250
  @State private var detail: SessionDetail?
  @State private var checking = true
  @State private var sending = false
  @State private var feedback: String?
  @State private var sent = false

  private var online: Bool {
    store.connectionState.isConnected && store.isNetworkAvailable && store.activeHost?.id == row.host.id
  }

  var body: some View {
    let question = request.questions[page]
    VStack(spacing: 0) {
      Button { expanded.toggle() } label: {
        HStack(spacing: 8) {
          Image(systemName: "questionmark.bubble").foregroundStyle(.indigo)
          Text("问题 \(page + 1) / \(request.questions.count)").fontWeight(.semibold)
          Text(question.selectionHint).foregroundStyle(.secondary)
          Spacer(minLength: 0)
          Image(systemName: expanded ? "chevron.down" : "chevron.up").font(.caption)
        }
        .font(.footnote)
        .frame(minHeight: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("conversation.questions")
      .accessibilityHint(expanded ? "收起问题，显示普通消息输入框" : "展开问题，继续选择")
      if expanded {
        if let feedback {
          Label(feedback, systemImage: sent ? "checkmark.circle" : "exclamationmark.triangle")
            .foregroundStyle(sent ? Color.green : .orange)
            .font(.footnote).padding(.bottom, 8)
        }
        if !sent {
          ScrollView {
            VStack(alignment: .leading, spacing: 8) {
              if !checking && feedback == nil && detail?.allowsTaskReply != true {
                Label(online ? "只能在电脑端回答。可在这里选好后复制。" : "主机离线，暂时只能复制答案。",
                      systemImage: "desktopcomputer")
                  .font(.footnote).foregroundStyle(.orange)
                  .accessibilityIdentifier("tasks.desktopOnly")
              }
              QuestionField(question: question, index: page, draft: $draft)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
          }
          .id(page)
          .scrollDismissesKeyboard(.interactively)
          .frame(maxHeight: min(260, contentHeight))
          .disabled(sending)
          footer
        }
      }
    }
    .padding(.horizontal, 14)
    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    .padding(.horizontal, 12).padding(.vertical, 5)
    .layoutPriority(1)
    .privacySensitive()
    .task(id: online) { await inspect() }
    if !expanded { composer() }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      if page > 0 {
        Button("上一题") { page -= 1 }
          .frame(minHeight: 44)
          .accessibilityIdentifier("tasks.question.previous")
      }
      Spacer(minLength: 0)
      if page + 1 < request.questions.count {
        Button("下一题") { page += 1 }
          .disabled(!draft.answered(page))
          .accessibilityIdentifier("tasks.question.next")
          .buttonStyle(.borderedProminent).tint(.indigo)
      } else if checking {
        ProgressView().controlSize(.small)
      } else {
        QuestionAction(row: row, store: store, detail: detail, draft: draft,
                       request: detail?.pendingInteraction ?? request, sending: $sending) {
          sent = $0
          feedback = $1
          detail = nil
        }
        .id(detail?.replyToken)
        .buttonStyle(.borderedProminent).tint(.indigo)
      }
    }
    .font(.subheadline.weight(.medium))
    .buttonBorderShape(.capsule)
    .frame(minHeight: 50)
    .disabled(sending)
  }

  private func inspect() async {
    detail = nil
    guard online, !sent, !sending else { checking = false; return }
    checking = true
    do {
      let current = try await store.inspectTask(row.id)
      guard !Task.isCancelled else { return }
      if matches(current) {
        feedback = nil
        detail = current
      } else {
        feedback = "问题已更新，请刷新会话。"
      }
    } catch {
      guard !Task.isCancelled else { return }
      feedback = "无法核对问题，请刷新会话。"
    }
    checking = false
  }

  // A streamed AGV question can precede the native request becoming ready.
  // Only a fresh snapshot for that same step may enable phone replies.
  private func matches(_ current: SessionDetail) -> Bool {
    guard let live = current.pendingInteraction else { return false }
    guard row.session.agent == .agv else { return live == request }
    let source = store.entries.last { $0.interaction == request }?.id
    let target = current.entries.last { $0.interaction == live }?.id
    if let source, source != target { return false }
    if live == request { return true }
    return source != nil && live.pending && live.kind == "question" &&
      live.questions == request.questions && live.title == request.title &&
      live.actions == request.actions && live.commandDetail == request.commandDetail &&
      live.artifactPath == request.artifactPath && live.summary == request.summary
  }
}
