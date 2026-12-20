import XCTest
@testable import Moonshot

@MainActor
final class WorkbenchTests: XCTestCase {
  private let host = HostProfile(name: "Mac", user: "test", pin: "SHA256:sample",
                                 mode: .lan(wsBaseURL: "ws://example.invalid"))
  private let session = AgentSession(id: "one", agent: .codex, title: "Review",
                                     preview: "", cwd: "/src/app", status: .waitingInput,
                                     model: nil, updatedAtMs: 1, messageCount: 1,
                                     controllable: true, controlHint: nil)

  func testPinnedIDsDoNotCollideOrRetainDeletedConfigs() {
    let terminal = ClientProfile(id: host.id, name: "PrivateName")
    let first = Workbench(hosts: [host], clients: [terminal], pins: "terminal/removed")
    let pins = first.toggling(.terminal(terminal))
    XCTAssertEqual(pins, "terminal/\(host.id)")
    let next = Workbench(hosts: [host], clients: [terminal], pins: pins)
    XCTAssertEqual(next.targets, [.terminal(terminal), .ai(host)])
    XCTAssertEqual(next.toggling(.terminal(terminal)), "")
    XCTAssertTrue(Workbench(hosts: [host], clients: [], pins: pins).pinned.isEmpty)
  }

  func testProjectPathsPreserveOrderAndCase() {
    let paths = Workbench.projects(workspaces: ["/src/App", " ", "/other", "/other"], sessions: [session, session])
    XCTAssertEqual(paths, ["/src/App", "/other", "/src/app"])
  }

  func testRepeatedPairingKeepsThePinAndConnectionHistory() {
    var original = host
    original.lastConnectedAt = Date(timeIntervalSince1970: 42)
    original.cachedLanURLs = ["ws://example.invalid"]
    let update = HostProfile(name: "Office", user: host.user, pin: host.pin, mode: host.mode)
    let merged = original.updatingDetails(from: update)
    XCTAssertEqual(merged.id, original.id)
    XCTAssertEqual(merged.name, "Office")
    XCTAssertEqual(merged.lastConnectedAt, original.lastConnectedAt)
    XCTAssertEqual(merged.cachedLanURLs, original.cachedLanURLs)
    let pinned = Workbench(hosts: [merged], clients: [], pins: WorkbenchTarget.ai(original).id)
    XCTAssertTrue(pinned.pinned.contains(WorkbenchTarget.ai(merged).id))
  }

  func testShortcutsPreserveStackAndDoNotQueueImports() {
    let router = MoonshotRouter()
    XCTAssertEqual(router.selectedTab, .hub)
    router.open(host, session: session)
    XCTAssertEqual(router.selectedTab, .redlander)
    XCTAssertEqual(router.aiPath.count, 2)
    let terminal = ClientProfile()
    router.open(terminal)
    XCTAssertEqual(router.terminalPath, [terminal])
    XCTAssertTrue(router.openShortcut("moonshot.hub"))
    XCTAssertFalse(router.openShortcut("moonshot.run"))
    XCTAssertEqual(router.selectedTab, .hub)
    XCTAssertTrue(router.openShortcut("moonshot.ai"))
    XCTAssertEqual(router.aiPath.count, 2)
    XCTAssertTrue(router.openShortcut("moonshot.terminal"))
    XCTAssertEqual(router.terminalPath, [terminal])
    XCTAssertFalse(router.showPairSheet)
  }

  func testPairingChoosesTerminalDespiteSharedCodeAndPin() throws {
    let code = String(repeating: "b", count: 64)
    let id = String(repeating: "a", count: 32)
    let pin = String(repeating: "A", count: 43)
    let terminal = try XCTUnwrap(URL(string: "moonshot://pair?center=relay.example.com&port=443&id=\(id)&code=\(code)&name=Home&user=test&pin=SHA256%3A\(pin)"))
    let router = MoonshotRouter()
    let store = AppStore(prepareDevice: false)
    let links = ClientImportLinks()
    router.route(terminal, redlander: store, bluelanderLinks: links)
    XCTAssertEqual(router.selectedTab, .bluelander)
    guard case .pair(let offer)? = links.takeNext() else { return XCTFail("Missing terminal pairing review") }
    XCTAssertEqual(offer.id, id)
    XCTAssertNil(store.incomingInvite)
    router.routePastedText("moonshot://pair?host=relay.example.com&code=abc&pin=SHA256%3A\(pin)&name=Work%20Mac",
                          redlander: store, bluelanderLinks: links)
    XCTAssertEqual(router.selectedTab, .redlander)
    XCTAssertEqual(store.incomingInvite?.name, "Work Mac")
    XCTAssertTrue(store.hosts.isEmpty)
  }

  func testMalformedLinksFailWithoutRevealingSecrets() throws {
    let router = MoonshotRouter()
    let store = AppStore(prepareDevice: false)
    let links = ClientImportLinks()
    for link in [
      "moonshot://pair?code=secret",
      "moonshot://pair?host=a&center=b&code=secret",
      "moonshot://blue/pair/extra?code=secret",
      "moonshot://red/pair?host=a&host=b&code=secret",
      "moonshot://unknown?code=secret",
      "redlander://pair?code=secret",
      "moonshot://red/execute?code=secret"
    ] {
      router.bannerMessage = nil
      router.route(try XCTUnwrap(URL(string: link)), redlander: store, bluelanderLinks: links)
      XCTAssertFalse(try XCTUnwrap(router.bannerMessage).contains("secret"))
      XCTAssertEqual(router.selectedTab, .hub)
    }
    XCTAssertNil(store.incomingInvite)
    XCTAssertNil(links.takeNext())
  }

  func testAIInvitesApplyTheSameChecksToTypedAndForwardedLinks() throws {
    let pin = "SHA256:" + String(repeating: "A", count: 43)
    let fields = "code=one&name=Work&pin=\(pin)"
    let good = "redlander://pair?host=office.example.com&\(fields)"
    XCTAssertNotNil(PairingInvite.parse(good))
    XCTAssertNil(PairingInvite.parse(good + "&port=65536"))
    XCTAssertNil(PairingInvite.parse(good + "&port=wrong"))
    XCTAssertNil(PairingInvite.parse(good + "&code=two"))
    XCTAssertNil(PairingInvite.parse("redlander://pair?host=abc%40office.example.com&\(fields)"))
    XCTAssertNil(PairingInvite.parse("redlander://lan?url=https://example.com&\(fields)"))
    XCTAssertNil(PairingInvite.parse("redlander://lan?url=ws://user@example.com&\(fields)"))
    let url = try XCTUnwrap(URL(string: "moonshot://red/lan?url=ws%3A%2F%2F192.168.1.2%3A7890&\(fields)"))
    guard case .redlander(let target) = MoonshotRouter.classify(url) else { return XCTFail("Missing LAN route") }
    XCTAssertEqual(PairingInvite.parse(target.absoluteString)?.endpointSummary, "ws://192.168.1.2:7890")
  }
}
