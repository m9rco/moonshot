import SwiftUI

struct TaskFilter: Equatable {
  var hostID: UUID?
  var brand: AgentBrand?

  func matches(_ row: HostTask) -> Bool {
    (hostID == nil || hostID == row.host.id) && (brand == nil || brand == row.session.brand)
  }
}

enum DrawerRoute: Equatable {
  case tasks(TaskScope, String)
  case sessions(host: UUID, owner: UUID)
}

/// Value-based entries of the 终端 tab's stack, so the Workbench, links and other modules can
/// reopen a specific tmux session instead of only the host's list.
enum TerminalRoute: Hashable {
  /// The tmux session list of a terminal host.
  case client(ClientProfile)
  /// A full-screen terminal. A nil session opens the compatibility shell.
  case session(ClientProfile, RemoteSession?)

  var client: ClientProfile {
    switch self {
    case .client(let client), .session(let client, _): return client
    }
  }

  static func stack(_ client: ClientProfile, session: RemoteSession? = nil) -> [TerminalRoute] {
    guard let session else { return [.client(client)] }
    var row = session
    row.activity = nil
    row.activitySample = nil
    return [.client(client), .session(client, row)]
  }
}

/// A single owner for each tab's stack. Switching tabs alone preserves the other stacks.
@MainActor
final class MoonshotRouter: ObservableObject {
  @Published var selectedTab: MoonshotTab = .hub
  @Published var aiPath = NavigationPath()
  @Published var terminalRoutes: [TerminalRoute] = []
  /// A directory an AI session asked to open in a terminal; the shell lets the user pick a host.
  @Published var terminalDirectoryRequest: String?
  @Published var terminalLaunching = false
  @Published var showPairSheet = false
  @Published var showRadar = false
  @Published var bannerMessage: String?
  @Published var taskDestination: TaskDestination?
  @Published var taskConversation: HostConversation?
  @Published var taskFilter = TaskFilter()
  @Published var drawer: DrawerRoute?

  func showTasks(_ destination: TaskDestination = TaskDestination()) {
    drawer = nil
    taskDestination = destination
    selectedTab = .tasks
  }

  func openRadar() {
    drawer = nil
    selectedTab = .hub
    showRadar = true
  }

  func open(_ host: HostProfile, session: AgentSession? = nil, restoring: Bool = false) {
    var path = NavigationPath()
    path.append(host)
    if let session {
      path.append(HostConversation(hostID: host.id, session: session, presentation: restoring ? UUID() : nil))
    }
    aiPath = path
    selectedTab = .redlander
  }

  func open(_ client: ClientProfile, session: RemoteSession? = nil) {
    // Reuse an already-live terminal screen for the exact same host & session
    // instead of replacing `terminalRoutes` (which tears down the WKWebView and
    // forces a fresh `tmux attach` replay from scratch).
    if let session,
       case let .session(activeClient, activeSession)? = terminalRoutes.last,
       activeClient.id == client.id,
       activeSession?.id == session.id {
      selectedTab = .bluelander
      return
    }
    if session == nil,
       case let .client(activeClient)? = terminalRoutes.last,
       terminalRoutes.count == 1,
       activeClient.id == client.id {
      selectedTab = .bluelander
      return
    }
    terminalRoutes = TerminalRoute.stack(client, session: session)
    selectedTab = .bluelander
  }

  /// The terminal hosts whose session lists are on the 终端 stack.
  var terminalPath: [ClientProfile] {
    terminalRoutes.compactMap { if case .client(let client) = $0 { return client } else { return nil } }
  }

  /// A full-screen terminal is the visible page.
  var terminalInForeground: Bool {
    guard selectedTab == .bluelander, case .session? = terminalRoutes.last else { return false }
    return true
  }

  func addHost() {
    selectedTab = .redlander
    showPairSheet = true
  }

  @discardableResult
  func openShortcut(_ type: String) -> Bool {
    switch type {
    case "moonshot.hub": selectedTab = .hub
    case "moonshot.tasks": showTasks()
    case "moonshot.ai": selectedTab = .redlander
    case "moonshot.terminal": selectedTab = .bluelander
    case "moonshot.magpie": selectedTab = .magpie
    case "moonshot.radar": openRadar()
    default: return false
    }
    return true
  }

  enum RouteDecision: Equatable {
    case redlander(URL)
    case bluelander(URL)
    case magpie(URL)
    case openRadar
    case selectTab(MoonshotTab)
    case unsupported(String)
  }

  static func classify(_ url: URL) -> RouteDecision {
    // Pairing credentials must never be included in alerts.
    let invalid = RouteDecision.unsupported("无法识别此链接，请检查是否复制了完整的配对或配置链接。")
    guard url.absoluteString.utf8.count <= 8192,
          var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil
    else { return invalid }
    let keys = (parts.queryItems ?? []).map(\.name)
    guard Set(keys).count == keys.count else { return invalid }

    let scheme = parts.scheme?.lowercased()
    let host = parts.host?.lowercased() ?? ""
    let path = parts.percentEncodedPath
    var action = host
    let tab: MoonshotTab
    switch scheme {
    case "tmuxlink", "redlander":
      guard path.isEmpty || path == "/" else { return invalid }
      tab = scheme == "redlander" ? .redlander : .bluelander
    case "magpie":
      guard MagpieConnectInvite.parse(url.absoluteString) != nil else { return invalid }
      return .magpie(url)
    case "moonshot":
      switch host {
      case "pair":
        guard path.isEmpty || path == "/" else { return invalid }
        // Both protocols carry code and pin. Only terminal invites carry center/id.
        let terminal = keys.contains("id") || keys.contains("center")
        guard keys.contains("host") != terminal else { return invalid }
        tab = terminal ? .bluelander : .redlander
      case "tasks":
        guard (path.isEmpty || path == "/"), parts.query == nil else { return invalid }
        return .selectTab(.tasks)
      case "radar":
        guard (path.isEmpty || path == "/"), parts.query == nil else { return invalid }
        return .openRadar
      case "hub", "landers", "":
        guard (path.isEmpty || path == "/"), parts.query == nil else { return invalid }
        return .selectTab(.hub)
      case "magpie":
        if (path.isEmpty || path == "/"), parts.query == nil {
          return .selectTab(.magpie)
        }
        guard MagpieConnectInvite.parse(url.absoluteString) != nil else { return invalid }
        return .magpie(url)
      case "redlander", "red", "bluelander", "blue", "tmux", "tmuxlink":
        tab = ["redlander", "red"].contains(host) ? .redlander : .bluelander
        if path.isEmpty || path == "/" {
          return parts.query == nil ? .selectTab(tab) : invalid
        }
        action = String(path.dropFirst()).lowercased()
      default: return invalid
      }
    default: return invalid
    }

    let isAI = tab == .redlander
    guard action == "pair" || action == (isAI ? "lan" : "client") else { return invalid }
    parts.scheme = isAI ? "redlander" : "tmuxlink"
    parts.host = action
    parts.path = ""
    guard let target = parts.url else { return invalid }
    return isAI ? .redlander(target) : .bluelander(target)
  }

  func route(_ url: URL, redlander: AppStore, bluelanderLinks: ClientImportLinks, magpie: MagpieStore? = nil) {
    drawer = nil
    switch Self.classify(url) {
    case .redlander(let target):
      guard let invite = PairingInvite.parse(target.absoluteString) else {
        bannerMessage = "AI 主机配对链接无效，请重新生成并复制完整链接。"
        return
      }
      selectedTab = .redlander
      redlander.incomingInvite = invite
    case .bluelander(let target):
      selectedTab = .bluelander
      bluelanderLinks.open(target)
    case .magpie(let target):
      guard let invite = MagpieConnectInvite.parse(target.absoluteString) else {
        bannerMessage = "Magpie 配置链接无效，请检查后重试。"
        return
      }
      selectedTab = .magpie
      magpie?.incomingInvite = invite
    case .selectTab(.tasks): showTasks()
    case .openRadar: openRadar()
    case .selectTab(let tab):
      selectedTab = tab
    case .unsupported(let reason):
      bannerMessage = reason
    }
  }

  func routePastedText(_ raw: String, redlander: AppStore, bluelanderLinks: ClientImportLinks, magpie: MagpieStore? = nil) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      bannerMessage = "剪贴板为空，请先复制配对或导入链接。"
      return
    }
    if let url = URL(string: trimmed), url.scheme != nil {
      route(url, redlander: redlander, bluelanderLinks: bluelanderLinks, magpie: magpie)
      return
    }
    bannerMessage = "请粘贴 redlander://、tmuxlink://、magpie:// 或 moonshot:// 格式的配对或配置链接。"
  }
}
