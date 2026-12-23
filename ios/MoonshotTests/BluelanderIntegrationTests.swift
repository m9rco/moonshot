import XCTest
@testable import Moonshot

@MainActor
final class BluelanderIntegrationTests: XCTestCase {
  func testErrorMessagesAreLocalizedAndChineseTextPassesThrough() {
    XCTAssertEqual(BluelanderError.userMessage("WebSocket closed (1006)"), "中继已关闭连接（代码 1006）")
    XCTAssertEqual(BluelanderError.userMessage("WebSocket closed"), "中继已关闭连接")
    XCTAssertEqual(BluelanderError.userMessage("WebSocket session reset"), "加密会话已重置，请重试")
    XCTAssertEqual(BluelanderError.userMessage("request cancelled"), "请求已取消")
    XCTAssertEqual(BluelanderError.userMessage(CancellationError()), "请求已取消")
    XCTAssertEqual(BluelanderError.userMessage("pairing code expired or not found"), "配对链接已过期或已使用，请在终端主机上重新生成")
    XCTAssertEqual(BluelanderError.userMessage("host fingerprint differs from the pairing link"), "SSH 主机指纹不匹配，请核对终端主机后重新配对")
    XCTAssertEqual(BluelanderError.userMessage("host offline; reconnect after the host is online"), "终端主机离线，请确认主机端 (bluelander agent) 正在运行")
    XCTAssertEqual(BluelanderError.userMessage(URLError(.networkConnectionLost)), "网络连接中断")
    XCTAssertEqual(BluelanderError.userMessage(NSError(domain: NSOSStatusErrorDomain, code: -25308)), "设备已锁定，解锁后重试")
    XCTAssertEqual(BluelanderError.userMessage("已存在同名会话，请更换会话名称。"), "已存在同名会话，请更换会话名称。")
    // The terminal screen keeps using the same mapping.
    XCTAssertEqual(Screen.localizedFailure("connection refused"), "连接被拒绝")
  }

  func testTerminalsShareRecencyOrderWithAIHostsAndPinsStayFirst() {
    var older = HostProfile(name: "Mac", user: "me", pin: "SHA256:a", mode: .lan(wsBaseURL: "ws://example.invalid"))
    older.lastConnectedAt = Date(timeIntervalSince1970: 100)
    var newer = HostProfile(name: "Office", user: "me", pin: "SHA256:b", mode: .lan(wsBaseURL: "ws://example.invalid"))
    newer.lastConnectedAt = Date(timeIntervalSince1970: 300)
    let terminal = ClientProfile(name: "Linux")
    let idle = ClientProfile(name: "Idle")
    let recents = [terminal.id: Date(timeIntervalSince1970: 200)]

    let board = Workbench(hosts: [older, newer], clients: [idle, terminal], pins: "", recents: recents)
    XCTAssertEqual(board.targets, [.ai(newer), .terminal(terminal), .ai(older), .terminal(idle)])

    let pinned = Workbench(hosts: [older, newer], clients: [idle, terminal], pins: WorkbenchTarget.terminal(idle).id,
                           recents: recents)
    XCTAssertEqual(pinned.targets.first, .terminal(idle))
    XCTAssertEqual(Array(pinned.targets.dropFirst()), [.ai(newer), .terminal(terminal), .ai(older)])
  }

  func testTerminalStatusAndDetail() {
    let client = ClientProfile(name: "Linux", user: "dev")
    let now = Date(timeIntervalSince1970: 10_000)
    let recent = TerminalRecent(connectedAt: now.addingTimeInterval(-300), session: RemoteSession(id: 1, name: "main"))
    XCTAssertEqual(Workbench.terminalStatus(live: true, recent: recent, now: now), "已连接")
    XCTAssertEqual(Workbench.terminalStatus(live: false, recent: nil, now: now), "未连接")
    XCTAssertTrue(Workbench.terminalStatus(live: false, recent: recent, now: now).hasPrefix("上次 "))
    XCTAssertTrue(Workbench.terminalStatus(live: false, recent: recent, now: now).contains("分钟"))
    XCTAssertEqual(Workbench.terminalDetail(client, recent: nil, live: false, now: now), "终端 · dev")
    XCTAssertEqual(Workbench.terminalDetail(client, recent: recent, live: true, now: now), "终端 · 已连接 · main")
    XCTAssertEqual(Workbench.shortPin("SHA256:abcdefghijklmnop"), "SHA256:abcdefgh…")
  }

  func testProfileStoreRemembersLastSessionSeparatelyFromProfiles() throws {
    let suite = "moonshot.tests.recents.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ProfileStore(defaults, importBootstrap: false)
    let client = ClientProfile(name: "Linux", user: "dev", pin: "SHA256:x")
    store.save(client)
    var session = RemoteSession(id: 7, name: "work", directory: "/srv")
    session.activitySample = "transient"
    store.recordConnection(client.id, session: session, at: Date(timeIntervalSince1970: 50))
    store.recordConnection(UUID(), session: session)  // unknown host is ignored

    let reloaded = ProfileStore(defaults, importBootstrap: false)
    XCTAssertEqual(reloaded.recents.count, 1)
    XCTAssertEqual(reloaded.recents[client.id]?.session?.name, "work")
    XCTAssertNil(reloaded.recents[client.id]?.session?.activitySample)
    XCTAssertEqual(reloaded.recentSessions().map(\.client.id), [client.id])
    XCTAssertEqual(reloaded.clients, [client])

    reloaded.remove(client.id)
    XCTAssertTrue(ProfileStore(defaults, importBootstrap: false).recents.isEmpty)
  }

  func testTerminalRoutesReopenASpecificSession() {
    let router = MoonshotRouter()
    let client = ClientProfile(name: "Linux")
    var session = RemoteSession(id: 3, name: "build")
    session.activitySample = "noise"
    router.open(client, session: session)
    XCTAssertEqual(router.selectedTab, .bluelander)
    XCTAssertEqual(router.terminalRoutes, [.client(client), .session(client, RemoteSession(id: 3, name: "build"))])
    XCTAssertEqual(router.terminalPath, [client])
    XCTAssertTrue(router.terminalInForeground)
    router.selectedTab = .redlander
    XCTAssertFalse(router.terminalInForeground)
    router.open(client)
    XCTAssertEqual(router.terminalRoutes, [.client(client)])
    XCTAssertFalse(router.terminalInForeground)
  }

  func testTerminalLinksAndPastesUseTheRouterForAppSchemes() {
    XCTAssertNotNil(Screen.externalLink("https://example.com/a"))
    let pair = Screen.externalLink("moonshot://pair?host=relay.example.com&code=abc")
    XCTAssertNotNil(pair)
    XCTAssertTrue(pair.map(Screen.isAppLink) ?? false)
    XCTAssertNotNil(Screen.externalLink("tmuxlink://client?name=a"))
    XCTAssertNil(Screen.externalLink("javascript:alert(1)"))
    XCTAssertNil(Screen.externalLink("file:///etc/passwd"))
    XCTAssertNil(Screen.externalLink("magpie://connect"))
    XCTAssertFalse(Screen.isAppLink(URL(string: "https://example.com")!))

    XCTAssertTrue(Workspace.routesThroughRouter("redlander://pair?host=a"))
    XCTAssertTrue(Workspace.routesThroughRouter("moonshot://pair?center=a"))
    XCTAssertTrue(Workspace.routesThroughRouter("tmuxlink://client?name=a"))
    XCTAssertFalse(Workspace.routesThroughRouter("wss://relay.example.com/tmux-link/home"))
    XCTAssertFalse(Workspace.routesThroughRouter("{\"host\":\"a\"}"))
  }

  func testDirectoryRequestNeedsAHostAndSkipsThePickerWithOne() {
    let router = MoonshotRouter()
    TerminalLauncher.request(directory: "/src/app", clients: [], router: router)
    XCTAssertNotNil(router.bannerMessage)
    XCTAssertNil(router.terminalDirectoryRequest)
    router.bannerMessage = nil
    TerminalLauncher.request(directory: "/src/app", clients: [ClientProfile(name: "A"), ClientProfile(name: "B")], router: router)
    XCTAssertEqual(router.terminalDirectoryRequest, "/src/app")
    TerminalLauncher.request(directory: "  ", clients: [ClientProfile(name: "A")], router: router)
    XCTAssertFalse(router.terminalLaunching)
  }

  func testDirectoryLaunchOpensTheCreatedSession() async throws {
    let router = MoonshotRouter()
    let client = ClientProfile(name: "Linux")
    let created = RemoteSession(id: 9, name: "app", directory: "/src/app")
    TerminalLauncher.launch(directory: "/src/app", on: client, router: router) { _, name, directory in
      XCTAssertNil(name)
      XCTAssertEqual(directory, "/src/app")
      return created
    }
    XCTAssertTrue(router.terminalLaunching)
    for _ in 0..<50 where router.terminalLaunching { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertFalse(router.terminalLaunching)
    XCTAssertEqual(router.terminalRoutes.last, .session(client, created))
    XCTAssertNil(router.bannerMessage)
  }

  func testReopeningActiveTerminalSessionPreservesRouteWithoutRecreatingScreen() {
    let router = MoonshotRouter()
    let client = ClientProfile(name: "DevHost")
    let initial = RemoteSession(id: 42, name: "codex", activity: "running", activitySample: "step 1")
    router.open(client, session: initial)
    let firstStack = router.terminalRoutes
    router.selectedTab = .hub

    // Reopening the exact same session with updated live metadata must keep the exact
    // existing route stack so SwiftUI does not tear down the live WKWebView & replay tmux.
    let updated = RemoteSession(id: 42, name: "codex", activity: "waiting", activitySample: "confirm?")
    router.open(client, session: updated)
    XCTAssertEqual(router.selectedTab, .bluelander)
    XCTAssertEqual(router.terminalRoutes, firstStack)
    if case let .session(_, stored)? = router.terminalRoutes.last {
      XCTAssertNil(stored?.activity)
      XCTAssertNil(stored?.activitySample)
    } else {
      XCTFail("Expected active terminal session route")
    }
  }

  func testShowingReconnectStatusBarNeverShrinksTerminalViewport() {
    let status = TerminalNavigationStatus()
    let screen = Screen(client: ClientProfile(name: "DevHost"), session: RemoteSession(id: 1, name: "main"), navigationStatus: status)
    defer { screen.stop() }
    screen.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
    screen.view.layoutIfNeeded()

    func find(_ root: UIView, id: String) -> UIView? {
      if root.accessibilityIdentifier == id { return root }
      for child in root.subviews {
        if let found = find(child, id: id) { return found }
      }
      return nil
    }

    guard let viewport = find(screen.view, id: "terminal.viewport"),
          let statusLabel = find(screen.view, id: "terminal.connection"),
          let statusBar = statusLabel.superview
    else {
      XCTFail("Expected terminal viewport and status bar")
      return
    }

    XCTAssertTrue(statusBar.isHidden)
    let hiddenHeight = viewport.frame.height
    XCTAssertEqual(hiddenHeight, 852, accuracy: 1.0)

    statusBar.isHidden = false
    screen.view.setNeedsLayout()
    screen.view.layoutIfNeeded()
    XCTAssertEqual(viewport.frame.height, hiddenHeight, accuracy: 0.5)
  }
}
