import XCTest

/// Requires the disposable, single-host gesture fixture on an unpaired simulator.
final class WorkspaceGestureTests: XCTestCase {
  @MainActor
  func testDragSessionAndSwipeArchiveWorkspace() throws {
    #if targetEnvironment(simulator)
    guard let path = ProcessInfo.processInfo.environment["MOONSHOT_QA_GESTURES_DIR"] else {
      throw XCTSkip("Set TEST_RUNNER_MOONSHOT_QA_GESTURES_DIR to the dedicated gesture fixture.")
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
      XCTAssertEqual(XCTWaiter.wait(for: [check], timeout: 8), .completed, "Missing database receipt \(file)")
    }
    XCTAssertTrue(exists("ready") && exists("gesture.ready"))
    for file in ["gesture.moved", "gesture.archived", "gesture.restored", "home.replied"] {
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
    let inDrawer = ProcessInfo.processInfo.environment["MOONSHOT_QA_GESTURES_DRAWER"] == "1"
    let folderID = inDrawer ? "sessions.drawer.workspace" : "ai.sessions.workspace"
    let rowID = inDrawer ? "sessions.drawer.item." : "ai.session."
    func workspace(_ name: String) -> XCUIElement {
      elements.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", folderID, name)).firstMatch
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

    if inDrawer {
      tap(elements["ai.session.codex:result"].firstMatch)
      tap(app.buttons["conversation.drawer"])
    }
    let backup = workspace("Backup")
    let library = workspace("Photo Library")
    let album = elements[rowID + "codex:result"].firstMatch
    let inventory = elements[rowID + "codex:library"].firstMatch
    let running = elements[rowID + "codex:shared"].firstMatch
    let waiting = elements[rowID + "agv:desktop"].firstMatch
    XCTAssertTrue(backup.waitForExistence(timeout: 8))
    if !album.exists { tap(backup) }
    XCTAssertTrue(album.waitForExistence(timeout: 5))
    XCTAssertTrue(album.label.contains("整理相册"))
    XCTAssertTrue(inventory.waitForExistence(timeout: 5))
    XCTAssertTrue(running.exists && waiting.exists)
    if !library.isHittable { app.swipeUp() }
    tap(library)
    XCTAssertTrue(inventory.waitForNonExistence(timeout: 5))
    XCTAssertTrue(album.isHittable && library.isHittable)
    album.press(forDuration: 0.55, thenDragTo: library, withVelocity: .slow, thenHoldForDuration: 0.4)
    verify("gesture.moved")
    XCTAssertTrue(inventory.waitForExistence(timeout: 8))
    XCTAssertTrue(album.waitForExistence(timeout: 5))
    if !inDrawer { XCTAssertTrue(album.label.contains("Photo Library")) }
    XCTAssertFalse(backup.exists)
    capture("dragmoved")

    library.swipeLeft()
    let archive = app.buttons["workspace.archive"].firstMatch
    XCTAssertTrue(archive.waitForExistence(timeout: 5))
    capture("archiveswipe")
    tap(archive)
    let confirm = app.buttons["workspace.archive.confirm"].firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 6))
    XCTAssertTrue(confirm.label.contains("3"), "Archive preview must include the older idle session.")
    capture("archiveconfirm")
    XCTAssertFalse(exists("gesture.archived"))
    tap(confirm)
    verify("gesture.archived")
    let undo = app.buttons["workspace.archive.undo"].firstMatch
    XCTAssertTrue(undo.waitForExistence(timeout: 10))
    XCTAssertTrue(library.waitForNonExistence(timeout: 5))
    XCTAssertFalse(album.exists || inventory.exists)
    XCTAssertTrue(running.exists && waiting.exists)
    capture("archived")
    tap(undo)
    verify("gesture.restored")
    XCTAssertTrue(library.waitForExistence(timeout: 8))
    XCTAssertTrue(album.waitForExistence(timeout: 5))
    XCTAssertTrue(inventory.waitForExistence(timeout: 5))
    if !inDrawer { XCTAssertTrue(album.label.contains("Photo Library")) }
    XCTAssertTrue(running.exists && waiting.exists)
    XCTAssertFalse(exists("home.replied"))
    capture("restored")
    if inDrawer {
      tap(app.buttons["drawer.close"])
      XCTAssertTrue(app.buttons["conversation.drawer"].label.contains("Photo Library"))
    }
    #else
    throw XCTSkip("Simulator only.")
    #endif
  }
}
