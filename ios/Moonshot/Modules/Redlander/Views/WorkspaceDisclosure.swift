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
    enum Location { case list, drawer }

    private let group: SessionListSnapshot.WorkspaceGroup
    private let searching: Bool
    private let location: Location
    private let rows: () -> Rows
    private var disclosure: WorkspaceDisclosure
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ group: SessionListSnapshot.WorkspaceGroup, hostID: UUID, searching: Bool,
         location: Location, @ViewBuilder rows: @escaping () -> Rows) {
        self.group = group
        self.searching = searching
        self.location = location
        self.rows = rows
        disclosure = WorkspaceDisclosure(hostID: hostID, cwd: group.id)
    }

    var body: some View {
        let expanded = disclosure.isExpanded(searching: searching)
        Section {
            if expanded { rows() }
        } header: {
            Button {
                Haptics.selection()
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { disclosure.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: expanded ? "folder" : "folder.fill")
                    Text(group.label).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(group.sessions.count.formatted()).monospacedDigit().foregroundStyle(Color(uiColor: .secondaryLabel))
                    if !searching {
                        Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                            .font(.caption2.weight(.semibold)).frame(width: 12)
                    }
                }
                .font(location == .drawer ? .caption.weight(.medium) : .footnote.weight(.medium))
                .foregroundStyle(Color(uiColor: .label).opacity(0.78))
                .padding(.horizontal, location == .drawer ? 10 : 0)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(searching)
            .textCase(nil)
            .privacySensitive()
            .accessibilityLabel(group.id.isEmpty ? group.label : group.id)
            .accessibilityValue("\(expanded ? "已展开" : "已折叠")，\(group.sessions.count) 个会话")
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(location == .drawer ? "sessions.drawer.workspace" : "ai.sessions.workspace")
        }
    }
}
