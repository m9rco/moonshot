import Foundation

/// Opens a directory from another module (for example an AI session's working directory) in a new
/// tmux session on a terminal host the user picked.
@MainActor
enum TerminalLauncher {
  static func launch(directory: String, on client: ClientProfile, router: MoonshotRouter,
                     create: @escaping (ClientProfile, String?, String?) async throws -> RemoteSession = SessionDirectory.create) {
    let path = directory.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !path.isEmpty, !router.terminalLaunching else { return }
    router.terminalLaunching = true
    Haptics.impact(.light)
    Task { @MainActor in
      defer { router.terminalLaunching = false }
      do {
        let created = try await create(client, nil, path)
        Haptics.notify(.success)
        router.open(client, session: created)
      } catch is CancellationError {
        return
      } catch {
        Haptics.notify(.error)
        router.bannerMessage = "无法在「\(client.name)」打开此目录：" + BluelanderError.userMessage(error)
      }
    }
  }

  /// Asks the shell to choose a terminal host, or explains how to add one.
  static func request(directory: String, clients: [ClientProfile], router: MoonshotRouter) {
    request(directory: directory, forAIHostID: nil, clients: clients, links: .shared, router: router)
  }

  /// Launches directly on the terminal host linked to `forAIHostID` when available,
  /// otherwise falls back to single-client direct launch or the shell's host picker.
  static func request(
    directory: String,
    forAIHostID: UUID?,
    clients: [ClientProfile],
    links: MachineLinkStore,
    router: MoonshotRouter,
    create: @escaping (ClientProfile, String?, String?) async throws -> RemoteSession = SessionDirectory.create
  ) {
    let path = directory.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !path.isEmpty else { return }
    if let aiHostID = forAIHostID,
       let linkedTerminalID = links.linkedTerminalID(for: aiHostID),
       let linkedClient = clients.first(where: { $0.id == linkedTerminalID }) {
      launch(directory: path, on: linkedClient, router: router, create: create)
      return
    }
    if clients.isEmpty {
      router.bannerMessage = "还没有终端主机。请先在「终端」中配对或添加主机。"
    } else if clients.count == 1, let only = clients.first {
      launch(directory: path, on: only, router: router, create: create)
    } else {
      router.terminalDirectoryRequest = path
    }
  }
}
