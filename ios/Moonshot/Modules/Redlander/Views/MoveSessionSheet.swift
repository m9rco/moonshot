import SwiftUI

extension AgentSession {
    var moveRestriction: String? {
        if archived { return "请先恢复已归档的会话。" }
        if id.isEmpty || id.hasPrefix("pending-") { return "请等待会话创建完成。" }
        if agent == .agv { return "Antigravity 暂不支持更改已有会话的工作目录。" }
        if agent == .codebuddy && source != "workbuddy" {
            return "仅有本地记录文件的 CodeBuddy 会话无法迁移。支持有数据库记录的 WorkBuddy 会话。"
        }
        if status == .waitingInput { return "请先处理待审批或待回复事项。" }
        if status == .running || queuedCount > 0 { return "请等任务运行结束、排队消息处理完再迁移。" }
        return nil
    }
}

struct MoveSessionSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let host: HostProfile
    let session: AgentSession
    var moved: () -> Void = {}
    @State private var path = ""
    @State private var submitting = false
    @State private var failure: String?
    @FocusState private var typing: Bool

    private var destination: String { path.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var restriction: String? {
        guard store.hostBinding == host.id, store.activeHost?.id == host.id, store.connectionState.isConnected,
              store.isNetworkAvailable else { return "请重新连接原主机后再试。" }
        let key = session.sessionListID
        let current = store.activeSession?.sessionListID == key
            ? store.activeSession : store.sessions.first { $0.sessionListID == key }
        guard let current, current.cwd == session.cwd else { return "会话已变化，请返回列表刷新。" }
        return current.moveRestriction
    }

    private var recent: [String] {
        var seen: Set<String> = [session.cwd, ""]
        return (store.workspaces + store.sessions.map(\.cwd)).filter { seen.insert($0).inserted }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            AgentIcon(session, size: 18)
                            Text(session.title.isEmpty ? session.brand.displayName : session.title)
                                .font(.subheadline.weight(.medium)).lineLimit(2)
                        }
                        Text("\(host.name) · \(session.brand.shortBadge)").font(.caption).foregroundStyle(.secondary)
                        Text(session.cwd.isEmpty ? "未指定目录" : session.cwd)
                            .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .privacySensitive()
                } header: { Text("当前会话") }

                if let restriction {
                    Section { Label(restriction, systemImage: "info.circle").foregroundStyle(.secondary) }
                } else {
                    Section {
                        TextField("输入主机上的绝对路径", text: $path, axis: .vertical)
                            .lineLimit(1...5).font(.footnote.monospaced()).focused($typing)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("move.path")
                            .privacySensitive()
                        if let failure {
                            Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                                .font(.footnote).accessibilityIdentifier("move.failure")
                        }
                    } header: { Text("目标目录") } footer: {
                        Text("后续任务将在新目录执行。会话历史和草稿保留，项目文件留在原处。")
                    }
                    if !recent.isEmpty {
                        Section("常用工作目录") {
                            ForEach(recent, id: \.self) { item in directory(item) }
                        }
                    }
                }
            }
            .font(.subheadline)
            .listSectionSpacing(12)
            .scrollDismissesKeyboard(.interactively)
            .disabled(submitting)
            .interactiveDismissDisabled(submitting)
            .navigationTitle("迁移目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(submitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await submit() } } label: {
                        if submitting { ProgressView().controlSize(.small) }
                        else { Text("迁移") }
                    }
                    .disabled(submitting || restriction != nil || destination.isEmpty || destination == session.cwd)
                    .accessibilityIdentifier("move.confirm")
                }
            }
            .onChange(of: path) { _, _ in failure = nil }
        }
    }

    private func directory(_ item: String) -> some View {
        let selected = destination == item
        let name = item.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? item
        return Button {
            typing = false
            path = item
            Haptics.selection()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "folder.fill" : "folder").foregroundStyle(Color.indigo)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).lineLimit(1)
                    Text(item).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 2)
                if selected { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(Color.indigo) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("move.destination." + item)
        .privacySensitive()
    }

    private func submit() async {
        guard !submitting, restriction == nil, !destination.isEmpty, destination != session.cwd else { return }
        let target = destination
        submitting = true
        typing = false
        defer { submitting = false }
        do {
            try await store.moveSession(session, to: target, on: host.id)
            WorkspaceDisclosure.expand(hostID: host.id, cwd: target)
            Haptics.notify(.success)
            moved()
            dismiss()
        } catch {
            failure = error.localizedDescription
            Haptics.notify(.error)
        }
    }
}
