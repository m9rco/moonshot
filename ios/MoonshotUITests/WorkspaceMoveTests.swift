import XCTest

/// Only runs with an isolated loopback home, a fake Codex and a freshly installed simulator app.
final class WorkspaceMoveTests: XCTestCase {
  @MainActor
  func testFoldAndMoveSession() throws {
    #if targetEnvironment(simulator)
    guard let path = ProcessInfo.processInfo.environment["MOONSHOT_QA_MOVE_DIR"] else {
      throw XCTSkip("Set TEST_RUNNER_MOONSHOT_QA_MOVE_DIR to the dedicated workspace move fixture.")
    }
    continueAfterFailure = false
    let dir = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    XCTAssertTrue(dir.path.hasPrefix("/private/tmp/moonshot-lab-") || dir.path.hasPrefix("/tmp/moonshot-lab-"))
    func exists(_ file: String) -> Bool {
      FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path)
    }
    XCTAssertTrue(exists("ready") && exists("move.ready"))
    XCTAssertFalse(exists("move.verified") || exists("home.replied"))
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
    func workspace(_ name: String) -> XCUIElement {
      elements.matching(NSPredicate(format: "identifier == 'ai.sessions.workspace' AND label CONTAINS %@", name)).firstMatch
    }
    func openHome() {
      tap(app.tabBars.buttons["AI 会话"])
      tap(app.buttons.matching(NSPredicate(format: "label CONTAINS '家里' AND label CONTAINS '127.0.0.1'")).firstMatch)
      XCTAssertTrue(app.buttons["ai.sessions.new"].waitForExistence(timeout: 12))
    }
    app.launch()
    XCTAssertTrue(app.buttons["workbench.add.redlander"].waitForExistence(timeout: 8))
    app.open(link)
    let pair = app.buttons["确认配对并保存"]
    tap(pair)
    XCTAssertTrue(pair.waitForNonExistence(timeout: 8))
    openHome()

    let backup = workspace("Backup")
    let library = workspace("Photo Library")
    let album = elements["ai.session.codex:result"].firstMatch
    let inventory = elements["ai.session.codex:library"].firstMatch
    XCTAssertTrue(album.waitForExistence(timeout: 8))
    XCTAssertTrue(album.label.contains("整理相册"))
    tap(backup)
    XCTAssertTrue(album.waitForNonExistence(timeout: 5))
    XCTAssertTrue(inventory.waitForExistence(timeout: 5))
    capture("folded")
    app.terminate()
    app.launch()
    openHome()
    XCTAssertTrue(backup.waitForExistence(timeout: 8))
    XCTAssertFalse(album.exists)
    tap(backup)
    XCTAssertTrue(album.waitForExistence(timeout: 5))

    // Even a folded destination must reveal the moved row.
    tap(library)
    XCTAssertTrue(inventory.waitForNonExistence(timeout: 5))
    album.press(forDuration: 0.8)
    tap(app.buttons.matching(NSPredicate(format: "identifier == 'session.move' OR label == '迁移目录'")).firstMatch)
    let destination = app.buttons.matching(NSPredicate(
      format: "identifier BEGINSWITH 'move.destination.' AND label CONTAINS 'Photo Library'"
    )).firstMatch
    tap(destination)
    let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: destination)
    XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 4), .completed)
    capture("moveform")
    let confirm = app.buttons["move.confirm"]
    tap(confirm)
    XCTAssertTrue(confirm.waitForNonExistence(timeout: 12))
    XCTAssertTrue(inventory.waitForExistence(timeout: 8))
    XCTAssertTrue(album.waitForExistence(timeout: 8))
    XCTAssertTrue(album.label.contains("Photo Library"))
    XCTAssertFalse(backup.exists)
    capture("moved")

    app.terminate()
    app.launch()
    openHome()
    XCTAssertTrue(library.waitForExistence(timeout: 8))
    XCTAssertTrue(album.waitForExistence(timeout: 8))
    XCTAssertTrue(album.label.contains("Photo Library"))
    tap(album)
    XCTAssertTrue(elements.matching(NSPredicate(format: "label CONTAINS '相册已整理'")).firstMatch.waitForExistence(timeout: 8))
    let drawer = app.buttons["conversation.drawer"]
    XCTAssertTrue(drawer.label.contains("Photo Library"))
    tap(drawer)
    let drawerFolder = elements.matching(NSPredicate(format: "identifier == 'sessions.drawer.workspace' AND label CONTAINS 'Photo Library'")).firstMatch
    let drawerRow = app.buttons["sessions.drawer.item.codex:library"]
    XCTAssertTrue(drawerRow.waitForExistence(timeout: 6))
    tap(drawerFolder)
    XCTAssertTrue(drawerRow.waitForNonExistence(timeout: 5))
    let search = app.textFields["sessions.drawer.search"]
    tap(search)
    search.typeText("Photo")
    XCTAssertTrue(drawerRow.waitForExistence(timeout: 6))
    tap(app.buttons["清除搜索"])
    XCTAssertTrue(drawerRow.waitForNonExistence(timeout: 6))
    tap(app.buttons["drawer.close"])
    tap(app.navigationBars.buttons["BackButton"])
    XCTAssertTrue(library.waitForExistence(timeout: 6))
    XCTAssertFalse(album.exists)
    tap(library)
    tap(album)
    XCTAssertTrue(elements.matching(NSPredicate(format: "label CONTAINS '相册已整理'")).firstMatch.waitForExistence(timeout: 8))
    let input = elements["conversation.input"].firstMatch
    tap(input)
    input.typeText("Check42")
    tap(app.buttons["conversation.send"])
    let receipt = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      FileManager.default.fileExists(atPath: dir.appendingPathComponent("move.verified").path)
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [receipt], timeout: 12), .completed)
    XCTAssertTrue(exists("home.replied"))
    #else
    throw XCTSkip("Simulator only.")
    #endif
  }
}
