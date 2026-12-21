import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

/// Only a short-lived, opaque ticket can leave a row. A drop never accepts a
/// path or session ID from the pasteboard, or from a different host.
struct WorkspaceTicket: Codable, Transferable, Equatable {
    private let digest: Data
    static let type = UTType(exportedAs: "dev.moonshot.workspace-session")

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: type)
            .visibility(.ownProcess)
    }

    init(_ session: AgentSession, hostID: UUID, scope: UUID) {
        let key = HostTaskID(hostID: hostID, session: session)
        digest = Data(SHA256.hash(data: Data("\(scope)|\(key.fingerprint)|\(session.cwd)".utf8)))
    }

    func resolve(in sessions: [AgentSession], hostID: UUID, scope: UUID, destination: String) -> AgentSession? {
        guard !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return sessions.first {
            $0.cwd != destination && $0.moveRestriction == nil
                && self == WorkspaceTicket($0, hostID: hostID, scope: scope)
        }
    }
}

struct WorkspaceDrag: ViewModifier {
    @EnvironmentObject private var actions: WorkspaceActions
    let session: AgentSession
    let hostID: UUID?
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled, let hostID, session.moveRestriction == nil, !actions.busy {
            content
                .draggable(WorkspaceTicket(session, hostID: hostID, scope: actions.dragScope)) {
                    HStack(spacing: 8) {
                        AgentIcon(session, size: 16)
                        Text(session.title.isEmpty ? session.brand.displayName : session.title)
                            .font(.subheadline.weight(.medium)).lineLimit(1)
                    }
                        .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: 260)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .privacySensitive()
                }
                .accessibilityHint("可拖到其他文件夹迁移会话")
        } else { content }
    }
}

/// Keep the drop receiver on the heading itself. List otherwise handles the
/// gesture as a proposed row insertion before the heading can receive it.
struct WorkspaceDrop: UIViewRepresentable {
    let enabled: Bool
    @Binding var targeted: Bool
    let accept: @MainActor (WorkspaceTicket) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.addInteraction(UIDropInteraction(delegate: context.coordinator))
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.owner = self
    }

    @MainActor
    final class Coordinator: NSObject, UIDropInteractionDelegate {
        var owner: WorkspaceDrop

        init(_ owner: WorkspaceDrop) { self.owner = owner }

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
            owner.enabled && session.localDragSession != nil && session.items.count == 1
                && session.hasItemsConforming(toTypeIdentifiers: [WorkspaceTicket.type.identifier])
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
            let valid = dropInteraction(interaction, canHandle: session)
            if valid && !owner.targeted { Haptics.selection() }
            owner.targeted = valid
            return UIDropProposal(operation: valid ? .move : .cancel)
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
            owner.targeted = false
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
            owner.targeted = false
        }

        func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
            owner.targeted = false
            guard dropInteraction(interaction, canHandle: session), let item = session.items.first else { return }
            let accept = owner.accept
            _ = item.itemProvider.loadTransferable(type: WorkspaceTicket.self) { result in
                guard case let .success(ticket) = result else { return }
                Task { @MainActor in accept(ticket) }
            }
        }
    }
}
