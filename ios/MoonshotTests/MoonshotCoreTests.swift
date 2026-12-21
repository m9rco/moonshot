import XCTest
@testable import Moonshot

@MainActor
final class MoonshotCoreTests: XCTestCase {
  func testLanderRegistryExposesActiveAndExtensibleLanders() {
    XCTAssertEqual(LanderRegistry.active.map(\.id), ["redlander", "bluelander", "magpie"])
    XCTAssertGreaterThanOrEqual(LanderRegistry.planned.count, 3)
    XCTAssertEqual(LanderRegistry.descriptor(for: "redlander")?.palette.primaryHex, "#E14B32")
    XCTAssertEqual(LanderRegistry.descriptor(for: "bluelander")?.palette.primaryHex, "#0EA5E9")
    XCTAssertEqual(LanderRegistry.descriptor(for: "magpie")?.palette.primaryHex, "#F59E0B")
    XCTAssertNotEqual(LanderPalette.redlander.primaryHex, LanderPalette.bluelander.primaryHex)
  }

  func testRouterClassifiesRedlanderBluelanderAndMoonshotLinks() throws {
    let redURL = try XCTUnwrap(URL(string: "redlander://pair?host=center.example.com&port=443&code=abc"))
    XCTAssertEqual(MoonshotRouter.classify(redURL), .redlander(redURL))

    let blueURL = try XCTUnwrap(URL(string: "tmuxlink://pair?host=center.example.com&id=123"))
    XCTAssertEqual(MoonshotRouter.classify(blueURL), .bluelander(blueURL))

    let moonshotBlueTab = try XCTUnwrap(URL(string: "moonshot://bluelander"))
    XCTAssertEqual(MoonshotRouter.classify(moonshotBlueTab), .selectTab(.bluelander))

    let moonshotMagpieTab = try XCTUnwrap(URL(string: "moonshot://magpie"))
    XCTAssertEqual(MoonshotRouter.classify(moonshotMagpieTab), .selectTab(.magpie))

    let moonshotMagpieConnect = try XCTUnwrap(URL(string: "moonshot://magpie/connect?url=https%3A%2F%2Fcenter.example.com%2Fmagpie-api&key=sk-magpie-sample-12345678&name=Main%20Magpie&mtls=1"))
    XCTAssertEqual(MoonshotRouter.classify(moonshotMagpieConnect), .magpie(moonshotMagpieConnect))

    let moonshotRedPair = try XCTUnwrap(URL(string: "moonshot://redlander/pair?host=center.example.com&code=xyz"))
    if case .redlander(let rewritten) = MoonshotRouter.classify(moonshotRedPair) {
      XCTAssertEqual(rewritten.scheme, "redlander")
      XCTAssertEqual(rewritten.host, "pair")
    } else {
      XCTFail("Expected rewritten redlander route")
    }
  }

  func testBluelanderRecoveryAndShortcutsRemainIntact() {
    XCTAssertTrue(NativeWebSocketBridge.shouldRetryWithFreshSession(URLError(.secureConnectionFailed)))
    XCTAssertFalse(NativeWebSocketBridge.shouldRetryWithFreshSession(URLError(.clientCertificateRejected)))
    XCTAssertEqual(Screen.localizedFailure("A TLS error caused the secure connection to fail."), "安全连接中断")
    XCTAssertTrue(ShortcutDrawer.quickInputs.contains { $0.phrase == "Commit and push the changes" })
  }

  func testSessionListInsertMaintainsSortOrderAndClearsError() async {
    let client = ClientProfile()
    let model = SessionListModel { _ in throw URLError(.networkConnectionLost) }
    _ = await model.refresh(client)
    XCTAssertEqual(model.phase, .failed)

    model.insert(RemoteSession(id: 5, name: "zeta", directory: "/work/z"))
    model.insert(RemoteSession(id: 2, name: "alpha", directory: "/work/a"))
    XCTAssertEqual(model.phase, .ready)
    XCTAssertEqual(model.sessions.map(\.name), ["alpha", "zeta"])
  }
}
