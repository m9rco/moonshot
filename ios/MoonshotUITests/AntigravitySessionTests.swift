import XCTest

/// Requires the isolated Antigravity fixture on an unpaired simulator.
final class AntigravitySessionTests: XCTestCase {
  @MainActor
  func testCreateAndAnswerOnSelectedHost() throws {
    #if targetEnvironment(simulator)
    guard let path = ProcessInfo.processInfo.environment["MOONSHOT_QA_AGV_DIR"] else {
      throw XCTSkip("Set TEST_RUNNER_MOONSHOT_QA_AGV_DIR to the disposable AGV fixture.")
    }
    continueAfterFailure = false
    let dir = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    XCTAssertTrue(["/private/tmp", "/tmp"].contains(dir.deletingLastPathComponent().path))
    XCTAssertTrue(dir.lastPathComponent.hasPrefix("moonshot-lab-"))
    func exists(_ file: String) -> Bool {
      FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path)
    }
    func verify(_ file: String) {
      let url = dir.appendingPathComponent(file)
      let check = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        FileManager.default.fileExists(atPath: url.path)
      }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [check], timeout: 14), .completed, "Missing agent receipt \(file)")
    }
    XCTAssertTrue(exists("ready") && exists("move.ready"))
    for file in ["agv.created", "agv.answered", "agv.invalid", "home.replied"] {
      XCTAssertFalse(exists(file))
    }
    let raw = try String(contentsOf: dir.appendingPathComponent("home.invite"), encoding: .utf8)
    let link = try XCTUnwrap(URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)))
    let parts = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
    XCTAssertEqual(parts.scheme, "redlander")
    XCTAssertEqual(parts.host, "lan")
    let endpoint = try XCTUnwrap(parts.queryItems?.first { $0.name == "url" }?.value)
    XCTAssertEqual(URL(string: endpoint)?.host, "127.0.0.1")
    XCTAssertEqual(parts.queryItems?.first { $0.name == "name" }?.value, "家里")

    let app = XCUIApplication()
    let elements = app.descendants(matching: .any)
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func tap(_ element: XCUIElement) {
      if !element.exists { XCTAssertTrue(element.waitForExistence(timeout: 10)) }
      element.tap()
    }
    app.launch()
    XCTAssertTrue(app.buttons["workbench.add.redlander"].waitForExistence(timeout: 8))
    app.open(link)
    let pair = app.buttons["确认配对并保存"]
    tap(pair)
    XCTAssertTrue(pair.waitForNonExistence(timeout: 8))
    tap(app.tabBars.buttons["AI 会话"])
    tap(app.buttons.matching(NSPredicate(format: "label CONTAINS '家里' AND label CONTAINS '127.0.0.1'")).firstMatch)
    XCTAssertTrue(app.buttons["ai.sessions.new"].waitForExistence(timeout: 12))

    tap(app.buttons["ai.sessions.new"])
    tap(app.buttons["newSession.agent"])
    tap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Antigravity'")).firstMatch)
    tap(app.buttons["newSession.chooseFolder"])
    tap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Photo Library'")).firstMatch)
    let prompt = elements["newSession.prompt"].firstMatch
    tap(prompt)
    prompt.typeText("Check13")
    tap(app.buttons["newSession.send"])
    verify("agv.project")
    verify("agv.created")
    let heading = app.buttons["conversation.drawer"]
    XCTAssertTrue(heading.waitForExistence(timeout: 10))
    XCTAssertTrue(heading.label.contains("家里") && heading.label.contains("Photo Library"))
    XCTAssertTrue(elements.matching(NSPredicate(format: "label CONTAINS 'Check13'")).firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["重新连接"].exists)
    capture("created")
    verify("agv.indexed")
    func option(_ q: Int, _ n: Int) -> XCUIElement { app.buttons["tasks.question.\(q).option.\(n)"] }
    XCTAssertTrue(option(0, 0).waitForExistence(timeout: 15))
    XCTAssertTrue(option(0, 1).exists)
    capture("first")
    tap(option(0, 0))
    tap(app.buttons["tasks.question.next"])
    tap(option(1, 0))
    tap(option(1, 1))
    capture("multiple")
    tap(app.buttons["tasks.question.next"])
    tap(option(2, 2))
    tap(app.buttons["tasks.question.previous"])
    XCTAssertTrue(option(1, 0).isSelected && option(1, 1).isSelected)
    tap(app.buttons["tasks.question.next"])
    XCTAssertTrue(option(2, 2).isSelected)
    capture("last")
    XCTAssertFalse(exists("agv.answered"))
    tap(app.buttons["tasks.review"])
    XCTAssertFalse(exists("agv.answered"))
    let confirm = app.buttons.matching(NSPredicate(format: "identifier == 'tasks.confirm' OR label == '确认提交'")).firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    capture("confirmation")
    tap(confirm)
    verify("agv.answered")
    XCTAssertTrue(app.buttons["conversation.questions"].waitForNonExistence(timeout: 10))
    XCTAssertTrue(heading.label.contains("Photo Library"))
    XCTAssertFalse(exists("agv.invalid") || exists("home.replied"))
    capture("answered")
    #else
    throw XCTSkip("Simulator only.")
    #endif
  }
}
