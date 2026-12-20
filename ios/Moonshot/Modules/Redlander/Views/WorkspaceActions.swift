import SwiftUI

enum WorkspaceLocation { case list, drawer }

/// Owned by the bound host store so the list and drawer share progress and undo.
@MainActor
final class WorkspaceActions: ObservableObject {
    struct Plan: Identifiable {
        let id = UUID()
        let location: WorkspaceLocation
        let host: HostProfile
        let preview: WorkspaceArchivePreview
    }

    enum Undo {
        case move(AgentSession, String)
        case archive(String, [WorkspaceArchiveTarget])

        var identifier: String {
            switch self {
            case .move: "workspace.move.undo"
            case .archive: "workspace.archive.undo"
            }
        }
    }

    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let undo: Undo?
    }

    @Published private(set) var progress: String?
    @Published var plan: Plan?
    @Published var notice: Notice?
    private(set) var dragScope = UUID()
    private var previewRequest: (id: UUID, location: WorkspaceLocation)?

    var busy: Bool { progress != nil || plan != nil }

    private func finish(_ message: String, undo: Undo? = nil, warning: Bool = false) {
        progress = nil
        let notice = Notice(title: message, undo: undo)
        self.notice = notice
        Haptics.notify(warning ? .warning : .success)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(undo == nil ? 6 : 16))
            if self?.notice?.id == notice.id { self?.notice = nil }
        }
    }

    func move(_ session: AgentSession, to destination: String, store: AppStore, undoing: Bool = false) {
        guard !busy, let hostID = store.hostBinding, store.activeHost?.id == hostID,
              !destination.isEmpty, destination != session.cwd else { return }
        dragScope = UUID()
        progress = "正在迁移目录…"
        notice = nil
        Task {
            do {
                try await store.moveSession(session, to: destination, on: hostID)
                WorkspaceDisclosure.expand(hostID: hostID, cwd: destination)
                var moved = session
                moved.cwd = destination
                let undo: Undo? = undoing || session.cwd.isEmpty ? nil : .move(moved, session.cwd)
                finish(undoing ? "已移回原目录" : "已移到 \(moved.shortCwd)", undo: undo)
            } catch {
                finish(error.localizedDescription, warning: true)
            }
        }
    }

    func prepare(_ cwd: String, store: AppStore, from location: WorkspaceLocation) {
        guard !busy, !cwd.isEmpty, let host = store.activeHost, host.id == store.hostBinding else { return }
        let requestID = UUID()
        previewRequest = (requestID, location)
        progress = "正在核对目录中的会话…"
        notice = nil
        Task {
            do {
                let preview = try await store.previewWorkspaceArchive(cwd: cwd, on: host.id)
                guard previewRequest?.id == requestID else { return }
                previewRequest = nil
                if preview.targets.isEmpty {
                    finish(preview.skipped > 0 ? "有 \(preview.skipped) 个会话暂时不能归档。" : "此目录没有可归档的会话。", warning: true)
                } else {
                    progress = nil
                    plan = Plan(location: location, host: host, preview: preview)
                }
            } catch {
                guard previewRequest?.id == requestID else { return }
                previewRequest = nil
                finish(error.localizedDescription, warning: true)
            }
        }
    }

    // Leaving while the host is counting must not present a stale sheet on
    // return. A batch the user already confirmed runs independently.
    func discardPreview(from location: WorkspaceLocation) {
        guard previewRequest?.location == location else { return }
        previewRequest = nil
        progress = nil
    }

    func confirm(_ pending: Plan, store: AppStore, center: TaskCenter) {
        guard plan?.id == pending.id, pending.host.id == store.hostBinding else { return }
        plan = nil
        apply(pending.preview.targets, cwd: pending.preview.cwd, archived: true,
              skipped: pending.preview.skipped, store: store, center: center)
    }

    func undo(_ undo: Undo, store: AppStore, center: TaskCenter) {
        switch undo {
        case let .move(session, source):
            move(session, to: source, store: store, undoing: true)
        case let .archive(cwd, changed):
            apply(changed, cwd: cwd, archived: false, skipped: 0, store: store, center: center)
        }
    }

    private func apply(_ targets: [WorkspaceArchiveTarget], cwd: String, archived: Bool, skipped: Int,
                       store: AppStore, center: TaskCenter) {
        guard !busy, let hostID = store.hostBinding else { return }
        notice = nil
        let verb = archived ? "归档" : "恢复"
        progress = "正在\(verb) \(targets.count) 个会话…"
        Task {
            let result = await store.applyWorkspaceArchive(cwd: cwd, targets: targets, archived: archived, on: hostID)
            guard center.worker(hostID) === store else { progress = nil; return }
            if archived {
                let keys = Set(result.changed)
                for row in center.floatingRows where row.host.id == hostID {
                    if keys.contains(WorkspaceArchiveTarget(agent: row.session.agent, sessionID: row.session.id)) {
                        center.removeFloat(row.id)
                    }
                }
            } else if !result.changed.isEmpty {
                WorkspaceDisclosure.expand(hostID: hostID, cwd: cwd)
            }
            var parts = ["已\(verb) \(result.changed.count) 个会话"]
            if skipped + result.skipped > 0 { parts.append("跳过 \(skipped + result.skipped)") }
            if result.failed > 0 { parts.append("失败 \(result.failed)") }
            if result.uncertain > 0 { parts.append("\(result.uncertain) 个未确认，请刷新") }
            let undo: Undo? = archived && !result.changed.isEmpty ? .archive(cwd, result.changed) : nil
            finish(parts.joined(separator: " · "), undo: undo, warning: result.failed + result.uncertain > 0)
            await store.refreshSessionsSilently()
        }
    }
}

struct WorkspaceControls: ViewModifier {
    @ObservedObject var actions: WorkspaceActions
    @EnvironmentObject private var center: TaskCenter
    let store: AppStore

    let location: WorkspaceLocation

    // The navigation stack keeps the list alive under the conversation drawer.
    // Only the initiating surface may present or dismiss its confirmation.
    private var pending: Binding<WorkspaceActions.Plan?> {
        Binding {
            actions.plan?.location == location ? actions.plan : nil
        } set: { value in
            if actions.plan?.location == location { actions.plan = value }
        }
    }

    init(_ store: AppStore, location: WorkspaceLocation = .list) {
        self.location = location
        self.store = store
        actions = store.workspaceActions
    }

    func body(content: Content) -> some View {
        content
            .environmentObject(store)
            .environmentObject(actions)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let message = actions.progress {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(message)
                    }
                    .font(.footnote).padding(12)
                    .frame(maxWidth: .infinity).background(.regularMaterial)
                } else if let notice = actions.notice {
                    HStack(spacing: 8) {
                        Text(notice.title).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                        if let undo = notice.undo {
                            Button("撤销") { actions.undo(undo, store: store, center: center) }
                                .font(.subheadline.weight(.semibold)).fixedSize()
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityIdentifier(undo.identifier)
                        }
                        Button { actions.notice = nil } label: {
                            Image(systemName: "xmark").font(.footnote).frame(width: 36, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("关闭提示")
                    }
                    .padding(.leading, 15).padding(.trailing, 6)
                    .background(.regularMaterial)
                }
            }
            .onDisappear { actions.discardPreview(from: location) }
            .sheet(item: pending) { plan in
                WorkspaceArchiveConfirmation(plan: plan) {
                    actions.confirm(plan, store: store, center: center)
                }
            }
    }
}

private struct WorkspaceArchiveConfirmation: View {
    let plan: WorkspaceActions.Plan
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Label(plan.host.name, systemImage: "desktopcomputer")
                        .font(.subheadline.weight(.medium))
                    Text(plan.preview.cwd)
                        .font(.footnote.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("包含此目录下所有助手的历史会话，不受搜索或时间筛选影响。子目录和项目文件保持原样。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if plan.preview.skipped > 0 {
                        Label("将跳过 \(plan.preview.skipped) 个暂不可归档的会话。", systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .privacySensitive().padding(20)
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: confirm) {
                    Text("归档 \(plan.preview.targets.count) 个会话")
                        .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(.indigo)
                .accessibilityIdentifier("workspace.archive.confirm")
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
            .navigationTitle("归档整个目录？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
