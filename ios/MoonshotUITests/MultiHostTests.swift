import XCTest

/// Opt in with the loopback fixture in scripts/moonshot-multihost.md.
final class MultiHostTests: XCTestCase {
  @MainActor
  func testThreeMachines() throws {
    #if targetEnvironment(simulator)
    guard let path = ProcessInfo.processInfo.environment["MOONSHOT_QA_DIR"] else {
      throw XCTSkip("Run with TEST_RUNNER_MOONSHOT_QA_DIR and a disposable, unpaired simulator.")
    }
    continueAfterFailure = false
    let dir = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    XCTAssertTrue(dir.path.hasPrefix("/private/tmp/moonshot-lab-") || dir.path.hasPrefix("/tmp/moonshot-lab-"))
    func exists(_ file: String) -> Bool {
      FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path)
    }
    func signal(_ file: String) throws {
      try Data().write(to: dir.appendingPathComponent(file), options: .withoutOverwriting)
    }
    XCTAssertTrue(exists("ready"))
    let app = XCUIApplication()
    app.launch()
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func contains(_ value: String) -> XCUIElement {
      app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", value)).firstMatch
    }
    func item(_ name: String) -> XCUIElement {
      app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.item.' AND label CONTAINS %@", name)).firstMatch
    }
    func tap(_ element: XCUIElement, timeout: TimeInterval = 8) {
      if !element.exists { XCTAssertTrue(element.waitForExistence(timeout: timeout)) }
      element.tap()
    }
    XCTAssertTrue(app.buttons["workbench.add.redlander"].waitForExistence(timeout: 8))
    for (key, name) in [("home","家里"),("office","办公室"),("server","服务器")] {
      let raw = try String(contentsOf: dir.appendingPathComponent(key + ".invite"), encoding: .utf8)
      let link = try XCTUnwrap(URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)))
      let parts = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
      XCTAssertEqual(parts.scheme, "redlander")
      XCTAssertEqual(parts.host, "lan")
      let endpoint = try XCTUnwrap(parts.queryItems?.first { $0.name == "url" }?.value)
      XCTAssertEqual(URL(string: endpoint)?.host, "127.0.0.1")
      XCTAssertEqual(parts.queryItems?.first { $0.name == "name" }?.value, name)
      app.open(link)
      let pair = app.buttons["确认配对并保存"]
      tap(pair)
      XCTAssertTrue(pair.waitForNonExistence(timeout: 8))
    }
    let tasks = app.tabBars.buttons["任务中心"]
    tap(tasks)
    tap(app.buttons["tasks.settings"])
    tap(app.buttons["tasks.enableAll"])
    XCTAssertTrue(contains("上次同步").waitForExistence(timeout: 18))
    let systemUI = ProcessInfo.processInfo.environment["MOONSHOT_QA_SYSTEM_UI"] == "1"
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    if systemUI {
      XCTAssertTrue(contains("正在显示实时活动").waitForExistence(timeout: 8))
      let notifications = app.switches["taskCenter.notifications"].firstMatch
      XCTAssertTrue(notifications.exists)
      if !notifications.isHittable { app.swipeUp() }
      if notifications.value as? String != "1" {
        notifications.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let allow = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "允许"])).firstMatch
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        let on = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: notifications)
        XCTAssertEqual(XCTWaiter.wait(for: [on], timeout: 5), .completed)
      }
    }
    capture("settings")
    tap(app.buttons["完成"])
    XCTAssertTrue(item("确认上线计划").waitForExistence(timeout: 18))
    XCTAssertTrue(item("检查部署健康").waitForExistence(timeout: 10))
    XCTAssertTrue(item("查看备份报告").waitForExistence(timeout: 10))
    capture("center")
    let filters = app.buttons["tasks.drawer"]
    let applyFilters = app.buttons["tasks.filters.apply"]
    tap(filters)
    for brand in ["codex", "agv", "codebuddy", "workbuddy"] {
      XCTAssertTrue(app.buttons["tasks.agent.\(brand)"].waitForExistence(timeout: 5))
    }
    let office = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tasks.host.' AND label CONTAINS %@", "办公室")).firstMatch
    tap(office)
    tap(app.buttons["tasks.agent.codex"])
    capture("filters")
    tap(app.buttons["drawer.close"])
    XCTAssertTrue(item("检查部署健康").waitForExistence(timeout: 5))
    tap(filters)
    tap(office)
    tap(app.buttons["tasks.agent.codex"])
    tap(applyFilters)
    XCTAssertTrue(item("审阅合并请求").waitForExistence(timeout: 5))
    XCTAssertFalse(item("检查部署健康").exists)
    tap(filters)
    tap(app.buttons["tasks.filters.reset"])
    tap(applyFilters)
    XCTAssertTrue(item("检查部署健康").waitForExistence(timeout: 5))
    tap(app.buttons["tasks.scope.进行中"])
    capture("running")
    if systemUI {
      XCUIDevice.shared.press(.home)
      XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4))
      sleep(2)
      capture("island")
      let island = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.315, dy: 0.037))
      island.press(forDuration: 0.65)
      capture("expanded")
      XCUIDevice.shared.press(.home)
      sleep(1)
      let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.001))
      let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.84))
      top.press(forDuration: 0.1, thenDragTo: bottom)
      sleep(2)
      capture("lock")
      // SpringBoard can coalesce stale-date checks well past the requested threshold.
      if ProcessInfo.processInfo.environment["MOONSHOT_QA_STALENESS"] == "1" {
        sleep(125)
        capture("stale")
      }
      XCUIDevice.shared.press(.home)
      sleep(1)
      island.tap()
      XCTAssertTrue(app.wait(for: .runningForeground, timeout: 6))
      XCTAssertTrue(item("确认上线计划").waitForExistence(timeout: 10))
      tap(app.buttons["tasks.scope.进行中"])
    }
    for (name, body) in [("检查家庭备份","家里已检查"),("审阅合并请求","办公室已检查"),("排查服务延迟","服务器已检查")] {
      tap(item(name))
      XCTAssertTrue(contains(body).waitForExistence(timeout: 9))
      let input = app.descendants(matching: .any)["conversation.input"].firstMatch
      XCTAssertTrue(input.waitForExistence(timeout: 6))
      if name == "审阅合并请求" {
        capture("handoff")
        tap(input)
        input.typeText("Office draft")
      } else {
        XCTAssertFalse((input.value as? String ?? "").contains("Office draft"))
      }
      if name == "检查家庭备份" {
        tap(app.navigationBars.buttons["BackButton"])
      } else {
        tap(app.buttons["conversation.minimize"])
        XCTAssertTrue(app.buttons["float.dock"].waitForExistence(timeout: 5))
        if name == "审阅合并请求" { capture("floating") }
      }
    }
    // Same provider and session ID on two hosts. The title, body and draft must agree.
    func floating(_ action: String, _ title: String) -> XCUIElement {
      app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                       "float." + action + ".", title)).firstMatch
    }
    let dock = app.buttons["float.dock"]
    tap(app.tabBars.buttons["工作台"])
    tap(dock)
    XCTAssertTrue(floating("open", "审阅合并请求").waitForExistence(timeout: 5))
    capture("switcher")
    tap(floating("open", "审阅合并请求"))
    XCTAssertTrue(contains("办公室已检查").waitForExistence(timeout: 9))
    let editor = app.descendants(matching: .any)["conversation.input"].firstMatch
    XCTAssertTrue((editor.value as? String ?? "").contains("Office draft"))
    capture("returned")
    let drawer = app.buttons["conversation.drawer"]
    let closeDrawer = app.buttons["drawer.close"]
    let week = app.buttons["sessions.drawer.item.codex:result"]
    tap(drawer)
    XCTAssertTrue(week.waitForExistence(timeout: 5))
    capture("conversations")
    let swipeStart = week.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.5))
    let swipeEnd = week.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.5))
    swipeStart.press(forDuration: 0.07, thenDragTo: swipeEnd)
    XCTAssertTrue(closeDrawer.waitForNonExistence(timeout: 4))
    XCTAssertTrue(contains("办公室已检查").waitForExistence(timeout: 5))
    tap(editor)
    tap(drawer)
    let search = app.textFields["sessions.drawer.search"]
    tap(search)
    search.typeText("Codex")
    XCTAssertTrue(week.waitForExistence(timeout: 5))
    capture("drawersearch")
    tap(week)
    XCTAssertTrue(contains("周报已完成").waitForExistence(timeout: 6))
    tap(drawer)
    tap(app.buttons["sessions.drawer.item.codex:shared"])
    XCTAssertTrue(contains("办公室已检查").waitForExistence(timeout: 6))
    XCTAssertTrue((editor.value as? String ?? "").contains("Office draft"))
    tap(dock)
    XCTAssertTrue(contains("服务器已检查").waitForExistence(timeout: 9))
    XCTAssertFalse((editor.value as? String ?? "").contains("Office draft"))
    tap(app.buttons["conversation.minimize"])
    tap(dock)
    tap(floating("remove", "排查服务延迟"))
    tap(app.buttons["完成"])
    tap(dock)
    XCTAssertTrue(contains("办公室已检查").waitForExistence(timeout: 9))
    XCTAssertTrue((editor.value as? String ?? "").contains("Office draft"))
    XCTAssertFalse(dock.exists)
    tap(app.navigationBars.buttons["BackButton"])
    tap(app.navigationBars.buttons["BackButton"])
    tap(tasks)
    tap(app.buttons["tasks.scope.待处理"])
    tap(item("查看备份报告"))
    XCTAssertTrue(app.descendants(matching: .any)["tasks.desktopOnly"].waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["tasks.review"].exists)
    capture("desktop")
    tap(app.buttons["关闭"])
    tap(item("确认上线计划"))
    let reply = app.descendants(matching: .any)["tasks.reply"]
    XCTAssertTrue(reply.waitForExistence(timeout: 8))
    capture("approval")
    tap(reply)
    reply.typeText("Please check staging first.")
    tap(app.buttons["tasks.review"])
    XCTAssertFalse(exists("office.replied"))
    tap(app.alerts.buttons["确认提交"].firstMatch)
    XCTAssertTrue(contains("主机已收到回复").waitForExistence(timeout: 8))
    tap(app.buttons["关闭"])
    if systemUI {
      let banner = springboard.descendants(matching: .any)["NotificationShortLookView"].firstMatch
      // The office notification may have appeared before its review sheet closed.
      _ = banner.waitForNonExistence(timeout: 12)
      try signal("home.finish")
      XCTAssertTrue(banner.waitForExistence(timeout: 14))
      capture("banner")
      banner.tap()
      XCTAssertTrue(app.navigationBars["任务详情"].waitForExistence(timeout: 8))
      XCTAssertTrue(contains("家里已完成检查").waitForExistence(timeout: 8))
      capture("target")
      tap(app.buttons["关闭"])
      tap(app.buttons["tasks.host.all"])
    } else {
      try signal("home.finish")
    }
    try signal("server.fail")
    tap(app.buttons["tasks.scope.结果"])
    XCTAssertTrue(contains("家里已完成检查").waitForExistence(timeout: 15))
    XCTAssertTrue(exists("office.replied"))
    XCTAssertFalse(exists("home.replied") || exists("server.replied"))
    tap(item("确认上线计划"))
    XCTAssertTrue(contains("办公室已收到手机回复").waitForExistence(timeout: 8))
    capture("result")
    tap(app.buttons["关闭"])
    tap(app.buttons["tasks.scope.异常"])
    XCTAssertTrue(item("排查服务延迟").waitForExistence(timeout: 14))
    capture("failure")
    let failed = item("排查服务延迟")
    tap(failed)
    tap(app.buttons["tasks.failure.detailDelete"])
    tap(app.alerts.buttons["取消"])
    tap(app.buttons["关闭"])
    failed.swipeLeft()
    let remove = app.buttons["tasks.failure.delete"]
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    capture("failureSwipe")
    tap(remove)
    XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
    capture("failureConfirm")
    tap(app.alerts.buttons["tasks.failure.confirm"].firstMatch)
    XCTAssertTrue(failed.waitForNonExistence(timeout: 5))
    XCTAssertTrue(item("检查部署健康").exists)
    capture("failureRemoved")
    tap(app.buttons["tasks.scope.全部"])
    XCTAssertFalse(failed.exists)
    tap(app.buttons["tasks.scope.异常"])
    try signal("server.stop")
    XCTAssertTrue(contains("服务器 · 离线").waitForExistence(timeout: 18))
    XCTAssertFalse(failed.exists)
    capture("offline")
    tap(app.buttons["tasks.activity"])
    XCTAssertTrue(contains("主机连接不可用").waitForExistence(timeout: 5))
    XCTAssertFalse(contains("任务出现异常").exists)
    capture("activity")
    tap(app.buttons["完成"])
    tap(item("检查部署健康"))
    tap(app.buttons["tasks.failure.detailDelete"])
    tap(app.alerts.buttons["tasks.failure.confirm"].firstMatch)
    XCTAssertTrue(app.navigationBars["任务详情"].waitForNonExistence(timeout: 5))
    XCTAssertFalse(item("检查部署健康").exists)
    XCTAssertTrue(contains("服务器 · 离线").waitForExistence(timeout: 12))
    capture("offlineCleared")
    tap(app.buttons["tasks.scope.进行中"])
    tap(item("审阅合并请求"))
    XCTAssertTrue(contains("办公室已检查").waitForExistence(timeout: 8))
    let restored = app.descendants(matching: .any)["conversation.input"].firstMatch
    XCTAssertTrue(restored.waitForExistence(timeout: 5))
    XCTAssertTrue((restored.value as? String ?? "").contains("Office draft"))
    tap(app.navigationBars.buttons["BackButton"])
    tap(app.tabBars.buttons["AI 会话"])
    capture("hosts")
    tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "办公室")).firstMatch)
    XCTAssertTrue(app.buttons["ai.sessions.new"].waitForExistence(timeout: 8))
    capture("sessions")
    tap(app.buttons["ai.sessions.new"])
    XCTAssertTrue(app.navigationBars["新建 AI 任务"].waitForExistence(timeout: 5))
    capture("compose")
    tap(app.buttons["newSession.agent"])
    let agv = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Antigravity'")).firstMatch
    XCTAssertTrue(agv.waitForExistence(timeout: 5))
    capture("brandMenu")
    tap(agv)
    XCTAssertTrue(app.buttons["newSession.agent"].label.contains("AGV"))
    tap(app.buttons["取消"])

    // A new list is created for every host. The display preference belongs to the phone.
    let workspace = app.descendants(matching: .any)["ai.sessions.workspace"].firstMatch
    let menu = app.buttons["会话显示与连接"]
    XCTAssertTrue(workspace.waitForExistence(timeout: 6))
    tap(menu)
    tap(app.buttons["按最近更新排序"])
    XCTAssertTrue(contains("最近会话").waitForExistence(timeout: 5))
    tap(app.navigationBars.buttons["BackButton"])
    tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "家里")).firstMatch)
    XCTAssertTrue(contains("最近会话").waitForExistence(timeout: 10))
    tap(menu)
    tap(app.buttons["按工作区分组"])
    XCTAssertTrue(workspace.waitForExistence(timeout: 6))
    tap(tasks)
    tap(app.tabBars.buttons["AI 会话"])
    XCTAssertTrue(workspace.waitForExistence(timeout: 6))
    tap(tasks)
    tap(item("审阅合并请求"))
    XCTAssertTrue(contains("办公室已检查").waitForExistence(timeout: 8))
    tap(app.buttons["conversation.minimize"])
    XCTAssertTrue(dock.waitForExistence(timeout: 5))
    let start = dock.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.42))
    start.press(forDuration: 0.08, thenDragTo: end)
    XCTAssertLessThan(dock.frame.midX, app.frame.midX)
    app.terminate()
    app.launch()
    XCTAssertTrue(dock.waitForExistence(timeout: 15))
    XCTAssertLessThan(dock.frame.midX, app.frame.midX)
    tap(dock)
    XCTAssertTrue(contains("办公室已检查").waitForExistence(timeout: 8))
    XCTAssertFalse((editor.value as? String ?? "").contains("Office draft"))
    XCTAssertFalse(dock.exists)
    tap(app.navigationBars.buttons["BackButton"])
    tap(app.navigationBars.buttons["BackButton"])
    tap(app.tabBars.buttons["AI 会话"])
    tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "办公室")).firstMatch)
    XCTAssertTrue(workspace.waitForExistence(timeout: 15))
    capture("grouping")
    #else
    throw XCTSkip("Simulator only.")
    #endif
  }
}
