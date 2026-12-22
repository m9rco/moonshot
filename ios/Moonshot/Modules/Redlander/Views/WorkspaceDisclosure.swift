import CryptoKit
import SwiftUI

/// Persist only folded groups. Both screens observe the same key, even when
/// the workspace's abbreviated label changes after filtering or a refresh.
struct WorkspaceDisclosure: DynamicProperty {
    @AppStorage private var collapsed: Bool?

    init(hostID: UUID, cwd: String, defaults: UserDefaults = .standard) {
        _collapsed = AppStorage(Self.key(hostID: hostID, cwd: cwd), store: defaults)
    }

    private static func key(hostID: UUID, cwd: String) -> String {
        let path = cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : cwd
        let digest = SHA256.hash(data: Data("\(hostID.uuidString)|\(path)".utf8))
        return "moonshot.workspace.collapsed.v1." + Data(digest).base64EncodedString()
    }

    func isExpanded(searching: Bool) -> Bool { searching || collapsed != true }

    func toggle() { collapsed = collapsed == true ? nil : true }

    static func expand(hostID: UUID, cwd: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(hostID: hostID, cwd: cwd))
    }
}

struct WorkspaceSessionSection<Rows: View>: View {
    private let group: SessionListSnapshot.WorkspaceGroup
    private let searching: Bool
    private let location: WorkspaceLocation
    private let rows: () -> Rows
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var actions: WorkspaceActions
    @EnvironmentObject private var router: MoonshotRouter
    private let hostID: UUID
    @Environment(\.drawerWorkspaceFrames) private var workspaceFrames
    @State private var targeted = false
    private var disclosure: WorkspaceDisclosure
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ group: SessionListSnapshot.WorkspaceGroup, hostID: UUID, searching: Bool,
         location: WorkspaceLocation, @ViewBuilder rows: @escaping () -> Rows) {
        self.hostID = hostID
        self.group = group
        self.searching = searching
        self.location = location
        self.rows = rows
        disclosure = WorkspaceDisclosure(hostID: hostID, cwd: group.id)
    }

    var body: some View {
        let expanded = disclosure.isExpanded(searching: searching)
        // A real list row supports native swipe actions even when the group is collapsed.
        Section {
            header(expanded: expanded)
                .listRowInsets(EdgeInsets(top: 0, leading: location == .drawer ? 10 : 16,
                                         bottom: 0, trailing: location == .drawer ? 10 : 16))
                .listRowSeparator(.hidden)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if enabled {
                        Button { actions.prepare(group.id, store: store, from: location) } label: {
                            Label("归档目录", systemImage: "archivebox")
                        }
                        .tint(.orange)
                        .accessibilityIdentifier("workspace.archive")
                    }
                }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    if !group.id.isEmpty {
                        openInTerminalButton.tint(MoonshotTab.bluelander.accentColor)
                    }
                }
                .contextMenu {
                    if !group.id.isEmpty && location == .list { openInTerminalButton }
                }
            if expanded { rows() }
        }
    }

    private var openInTerminalButton: some View {
        Button {
            TerminalLauncher.request(
                directory: group.id,
                forAIHostID: store.activeHost?.id ?? hostID,
                clients: MoonshotAppDelegate.profiles.clients,
                links: MachineLinkStore.shared,
                router: router
            )
        } label: {
            Label("在终端中打开此目录", systemImage: "terminal")
        }
        .accessibilityIdentifier("workspace.openInTerminal")
    }

    private var enabled: Bool {
        !group.id.isEmpty && store.activeHost?.id == hostID && store.connectionState.isConnected
            && store.isNetworkAvailable && !actions.busy
    }

    private func header(expanded: Bool) -> some View {
        Button {
            guard !searching else { return }
            Haptics.selection()
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { disclosure.toggle() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: targeted ? "folder.badge.plus" : expanded ? "folder" : "folder.fill")
                Text(group.label).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if targeted {
                    Text("移到这里").font(.caption.weight(.semibold))
                } else {
                    Text(group.sessions.count.formatted()).monospacedDigit().foregroundStyle(Color(uiColor: .secondaryLabel))
                }
                if !searching {
                    Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                        .font(.caption2.weight(.semibold)).frame(width: 12)
                }
            }
            .font(location == .drawer ? .caption.weight(.medium) : .footnote.weight(.medium))
            .foregroundStyle(targeted ? Color.indigo : Color(uiColor: .label).opacity(0.78))
            .padding(.horizontal, location == .drawer ? 10 : 0)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.indigo.opacity(targeted ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .overlay {
                WorkspaceDrop(enabled: enabled, targeted: $targeted) { ticket in
                    guard enabled, let session = ticket.resolve(
                        in: store.sessions, hostID: hostID, scope: actions.dragScope, destination: group.id
                    ) else { return }
                    actions.move(session, to: group.id, store: store)
                }
            }
        }
        .buttonStyle(.plain)
        .background {
            if location == .drawer {
                Color.clear
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        workspaceFrames?.headings[group.id] = frame
                    }
                    .onDisappear { workspaceFrames?.headings[group.id] = nil }
            }
        }
        .textCase(nil)
        .privacySensitive()
        .accessibilityLabel(group.id.isEmpty ? group.label : group.id)
        .accessibilityValue("\(expanded ? "已展开" : "已折叠")，\(group.sessions.count) 个会话")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(location == .drawer ? "sessions.drawer.workspace" : "ai.sessions.workspace")
        .accessibilityHint(enabled ? "将会话拖到这里迁移，左滑可归档目录" : "")
    }
}
