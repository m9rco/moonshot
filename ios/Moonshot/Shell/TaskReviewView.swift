import SwiftUI

/// A read-only fetch does not change the conversation or its event subscription.
struct TaskReviewView: View {
  let row: HostTask
  @ObservedObject var store: AppStore
  var insideConversation = false
  let open: (AgentSession) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var detail: SessionDetail?
  @State private var loading = false
  @State private var sending = false
  @State private var draft = ""
  @State private var answers = QuestionDraft()
  @State private var confirming = false
  @State private var deleting: HostTask?
  @State private var feedback: String?
  @State private var sent = false

  private var connected: Bool {
    store.connectionState.isConnected && store.isNetworkAvailable && store.activeHost?.id == row.host.id && (insideConversation || store.isMonitored)
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          VStack(alignment: .leading, spacing: 5) {
            Label(row.host.name, systemImage: "desktopcomputer").font(.caption).foregroundStyle(.secondary)
            Text(row.session.title).font(.subheadline.weight(.semibold))
            HStack(spacing: 5) {
              AgentIcon(row.session, size: 13)
              Text("\(row.session.brand.displayName) · \(row.session.cwd)")
                .foregroundStyle(.secondary).font(.caption).textSelection(.enabled)
            }
            Text("\(row.host.user) · \(row.host.shortFingerprint)").font(.caption.monospaced())
              .foregroundStyle(.secondary)
          }.padding(.vertical, 2)
        }
        if !connected {
          Section {
            Label("主机离线，暂时无法操作", systemImage: "wifi.slash").foregroundStyle(.orange)
            if let last = store.lastListSync { Text("上次同步 \(last.formatted())").font(.caption) }
            if !row.session.preview.isEmpty { Text(row.session.preview) }
            Button("重新连接") { Task { await store.connect(to: row.host, preserveSessionState: true) } }
          }
        } else if loading {
          ProgressView("正在核对任务…")
        } else if let detail {
          if let request = detail.pendingInteraction, request.pending {
            requestSection(request, detail: detail)
          } else if let output = detail.latestOutput {
            Section(output.kind == .error || detail.session.status == .error ? "异常详情" : "最近一轮输出") {
              RichMessageView(text: output.text).textSelection(.enabled)
            }
          } else {
            Section("当前状态") {
              Text(detail.session.liveFocus ?? (detail.session.status == .error ? "任务异常，请打开原会话核对。" : "还没有新的助手输出。"))
            }
          }
          if !detail.taskSteps.isEmpty {
            Section("任务步骤") {
              ForEach(detail.taskSteps) { step in
                Label(step.title, systemImage: step.isFailed ? "exclamationmark.triangle" : step.isDone ? "checkmark.circle" : "circle")
              }
            }
          }
        }
        if let feedback {
          Section {
            Label(feedback, systemImage: sent ? "checkmark.circle" : "exclamationmark.triangle")
              .foregroundStyle(sent ? Color.green : .orange)
          }
        }
        if !insideConversation {
          Section {
            if connected {
              Button { open(detail?.session ?? row.session) } label: {
                Label("打开原会话", systemImage: "bubble.left.and.bubble.right")
              }
              .disabled(sending)
              .accessibilityIdentifier("tasks.open")
            }
            if row.scope == .failures && (detail?.session.status ?? .error) == .error {
              Button(role: .destructive) { deleting = row } label: {
                Label("删除异常任务", systemImage: "trash")
              }
              .disabled(loading || sending)
              .accessibilityIdentifier("tasks.failure.detailDelete")
            }
          }
        }
      }
      .font(.subheadline)
      .listSectionSpacing(12)
      .privacySensitive()
      .navigationTitle("任务详情")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") { dismiss() }.disabled(sending)
        }
        ToolbarItem(placement: .primaryAction) {
          Button { Task { await load() } } label: { Label("刷新任务", systemImage: "arrow.clockwise") }
            .disabled(!connected || loading || sending)
        }
      }
      .scrollDismissesKeyboard(.interactively)
      .interactiveDismissDisabled(sending)
      .modifier(FailureDeletion(target: $deleting, onDeleted: { dismiss() }))
      .task(id: connected) {
        if connected { await load() } else { detail = nil; confirming = false; draft = ""; answers = QuestionDraft() }
      }
      .alert("向「\(row.host.name)」提交回复？", isPresented: $confirming) {
        Button("取消", role: .cancel) {}
        Button("确认提交") { if let detail { Task { await submit(detail, text: draft) } } }
          .accessibilityIdentifier("tasks.confirm")
      } message: {
        Text("\(row.session.title)\n\(row.session.brand.displayName) · \(row.session.shortCwd)\n\n\(draft)")
      }
    }
  }

  private func requestText(_ request: AgentInteraction, detail: SessionDetail) -> String? {
    guard let entry = detail.entries.last(where: { $0.interaction == request || $0.kind == .assistant }),
          !entry.text.isEmpty, entry.text != request.summary else { return nil }
    if request.kind == "question", !request.questions.isEmpty, entry.toolName == "Question" { return nil }
    return entry.text
  }

  @ViewBuilder
  private func requestSection(_ request: AgentInteraction, detail: SessionDetail) -> some View {
    let choosing = request.kind == "question" && !request.questions.isEmpty
    Section(request.kind == "plan_review" ? "计划审批" : "等待处理") {
      if choosing {
        let count = request.questions.indices.filter { answers.answered($0) }.count
        Text("已答 \(count) / \(request.questions.count)").font(.subheadline.weight(.semibold))
      } else {
        Text(request.title == "Implementation Plan" ? "实施计划" : request.title).font(.subheadline.weight(.semibold))
      }
      if let summary = request.summary { Text(summary).textSelection(.enabled) }
      if let command = request.commandDetail { Text(command).font(.body.monospaced()).textSelection(.enabled) }
      if let path = request.artifactPath { Text(path).font(.footnote.monospaced()).textSelection(.enabled) }
      if let text = requestText(request, detail: detail) { Text(text).textSelection(.enabled) }
      if request.requiresDesktop || request.kind == "desktop_approval" {
        Label("需要在来源电脑上确认，处理后请刷新。", systemImage: "desktopcomputer").foregroundStyle(.orange)
          .accessibilityIdentifier("tasks.desktopOnly")
      } else if !detail.session.controllable {
        Text(detail.session.controlHint ?? "此助手当前只读。")
      } else if !detail.allowsTaskReply {
        Text("当前请求不支持手机核验。请检查原会话或升级主机端。")
      }
    }
    if choosing && !sent {
      ForEach(request.questions.indices, id: \.self) { index in
        let question = request.questions[index]
        Section("第 \(index + 1) 题 · \(question.selectionHint)") {
          QuestionField(question: question, index: index, draft: $answers)
        }
        .disabled(sending)
      }
      Section {
        QuestionAction(row: row, store: store, detail: detail, draft: answers, request: request, sending: $sending) { success, message in
          sent = success
          feedback = message
          self.detail = nil
        }
      } footer: {
        Text(detail.allowsTaskReply ? "答完全部问题后，核对再提交。" : "复制仅保存到剪贴板，请在电脑上完成回答。")
      }
    } else if detail.allowsTaskReply && !sent {
      Section {
        ForEach(request.actions) { option in
          if !option.submitValue.isEmpty {
            Button(option.label == "Proceed with Plan" ? "按计划继续" : option.label) {
              draft = option.submitValue
              confirming = true
            }
          }
        }
        TextField("输入回复或修改意见", text: $draft, axis: .vertical)
          .accessibilityIdentifier("tasks.reply")
        Button(sending ? "正在提交…" : "核对并回复") { confirming = true }
          .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .accessibilityIdentifier("tasks.review")
      } header: {
        Text("回复到 \(row.host.name)")
      } footer: {
        Text("请先核对计划和目标。确认后只向这个会话发送一次回复。")
      }
      .disabled(sending)
    }
  }

  private func load() async {
    guard !sending else { return }
    loading = true
    detail = nil
    feedback = nil
    sent = false
    draft = ""
    answers = QuestionDraft()
    do {
      let current = try await store.inspectTask(row.id)
      if !Task.isCancelled { detail = current }
    } catch {
      if !Task.isCancelled { feedback = "无法读取最新任务，请刷新或打开原会话检查。" }
    }
    if !Task.isCancelled { loading = false }
  }

  private func submit(_ shown: SessionDetail, text: String) async {
    guard connected, !sending, !sent, detail == shown else { return }
    sending = true
    defer { sending = false }
    do {
      let result = try await store.answerTask(row.id, detail: shown, reply: text)
      sent = true
      feedback = result.queued ? "主机已将回复加入队列。" : "主机已收到回复。"
      detail = nil
    } catch {
      detail = nil
      let errorText = error.localizedDescription
      if errorText.contains("reply_stale") || errorText.contains("reply_duplicate") || errorText.contains("reply_unavailable") {
        feedback = "请求已变化、已处理或不可用。请刷新后核对。"
      } else {
        feedback = "未能确认是否送达。请先查看原会话，系统不会自动重发。"
      }
    }
  }
}
