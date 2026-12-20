import XCTest

/// Run against a clean simulator. No paste, save, or connection actions.
final class FirstRunTests: XCTestCase {
  @MainActor
  func testWorkbenchOpensBothSetupFormsAndIdentity() throws {
    #if targetEnvironment(simulator)
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["workbench.identity"].waitForExistence(timeout: 8))
    let ai = app.buttons["workbench.add.redlander"]
    try XCTSkipUnless(ai.exists, "First run requires an unpaired simulator.")
    XCTAssertTrue(app.buttons["workbench.primary"].isHittable)
    ai.tap()
    let cancel = app.buttons["取消"]
    XCTAssertTrue(cancel.waitForExistence(timeout: 5))
    XCTAssertTrue(app.navigationBars["添加 AI 主机"].exists)
    cancel.tap()
    let hub = app.tabBars.buttons["工作台"]
    XCTAssertTrue(hub.waitForExistence(timeout: 5))
    hub.tap()
    app.buttons["workbench.add.bluelander"].tap()
    XCTAssertTrue(app.navigationBars["客户端配置"].waitForExistence(timeout: 5))
    cancel.tap()
    hub.tap()
    app.buttons["workbench.identity"].tap()
    XCTAssertTrue(app.navigationBars["设备与身份"].waitForExistence(timeout: 5))
    app.buttons["完成"].tap()
    XCTAssertTrue(app.buttons["workbench.primary"].waitForExistence(timeout: 5))
    #else
    throw XCTSkip("Run on a simulator only.")
    #endif
  }
}
