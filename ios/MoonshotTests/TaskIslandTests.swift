import UserNotifications
import XCTest
@testable import Moonshot

@MainActor
final class TaskIslandTests: XCTestCase {
  private func host(_ name: String) -> HostProfile {
    HostProfile(name: name, user: "private-user", pin: "SHA256:\(name)", mode: .lan(wsBaseURL: "ws://test.invalid"))
  }

  private func row(_ status: SessionStatus, queued: Int = 0, id: String = "private-session") -> AgentSession {
    AgentSession(id: id, agent: .codex, title: "private-task", preview: "private-output", cwd: "/private-path",
                 status: status, model: nil, updatedAtMs: 1, messageCount: 1,
                 controllable: true, controlHint: nil, queuedCount: queued)
  }

  func testSnapshotCountsFreshSelectedHostsOnlyAndContainsNoIdentifiers() throws {
    var history = TaskHistory()
    let a = host("private-office"), b = host("private-home")
    let both = Set([a.id, b.id])
    _ = history.observe(a, sessions: [row(.waitingInput), row(.waitingInput), row(.idle, queued: 1, id: "q")])
    _ = history.observe(b, sessions: [row(.running), row(.error, id: "e")])
    let state = try XCTUnwrap(history.activity(for: both))
    XCTAssertEqual([state.running, state.waiting, state.failures, state.online, state.total], [2, 1, 1, 2, 2])
    let payload = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
    XCTAssertFalse(payload.contains("private"))
    XCTAssertFalse(payload.contains(a.id.uuidString))
    XCTAssertEqual(history.activity(for: [a.id])?.running, 1)
    XCTAssertNil(history.activity(for: both, now: state.staleDate.addingTimeInterval(1)))
    _ = history.disconnected(b.id)
    let disconnected = try XCTUnwrap(history.activity(for: both))
    XCTAssertEqual([disconnected.running, disconnected.waiting, disconnected.offline, disconnected.failures], [1, 1, 1, 0])
    _ = history.observe(a, sessions: [row(.idle)])
    XCTAssertTrue(try XCTUnwrap(history.activity(for: both)).isFinished)
    XCTAssertNil(history.activity(for: []))
  }

  func testBackgroundBaselineCannotRestorePrivateTextOrClaimFreshness() throws {
    let a = host("private-office"), b = host("private-home")
    var history = TaskHistory()
    _ = history.observe(a, sessions: [row(.running)])
    _ = history.observe(b, sessions: [row(.waitingInput)])
    let data = try JSONEncoder().encode(history.checkpoint)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private"))
    var restored = TaskHistory()
    restored.restore(try JSONDecoder().decode(TaskHistory.Checkpoint.self, from: data), selected: [a.id])
    XCTAssertNil(restored.activity(for: [a.id]))
    XCTAssertNil(restored.checkpoint.last[b.id])
    XCTAssertEqual(restored.observe(a, sessions: [row(.idle)]).map(\.kind), [.result])
    XCTAssertNil(restored.activity(for: [a.id, b.id]))
    XCTAssertTrue(restored.observe(a, sessions: [row(.idle)]).isEmpty)
    var expired = TaskHistory()
    expired.restore(history.checkpoint, selected: [a.id], now: Date().addingTimeInterval(86401))
    XCTAssertTrue(expired.observe(a, sessions: [row(.idle)]).isEmpty)
  }

  func testCoalescingNeverDelaysACountChange() {
    func sample(_ time: Double, running: Int = 1) -> TaskActivityState {
      TaskActivityState(running: running, waiting: 0, failures: 0, offline: 0, online: 1, total: 1,
                        observedAt: Date(timeIntervalSince1970: time))
    }
    XCTAssertFalse(TaskIsland.shouldRefresh(sample(4), replacing: sample(0)))
    XCTAssertTrue(TaskIsland.shouldRefresh(sample(4, running: 2), replacing: sample(0)))
    XCTAssertTrue(TaskIsland.shouldRefresh(sample(16), replacing: sample(0)))
  }

  func testGroupedNotificationsOpenCorrectHostAndScopeAfterRelaunch() async throws {
    let suite = "TaskDestination.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = host("private-office")
    let initial = TaskAlerts(defaults: defaults)
    await initial.setEnabled(true) { true }
    let request = try XCTUnwrap(initial.request(hostID: a.id, kind: .failure, count: 3))
    let next = try XCTUnwrap(initial.request(hostID: a.id, kind: .attention))
    XCTAssertEqual(request.content.threadIdentifier, next.content.threadIdentifier)
    XCTAssertTrue(request.content.title.contains("3"))
    let alerts = TaskAlerts(defaults: defaults)
    alerts.receive(category: request.content.categoryIdentifier, action: UNNotificationDefaultActionIdentifier,
                   identifier: request.identifier)
    XCTAssertEqual(alerts.destination?.hostID, a.id)
    XCTAssertEqual(alerts.destination?.scope, .failures)
    let router = MoonshotRouter()
    router.showTasks(try XCTUnwrap(alerts.destination))
    XCTAssertEqual(router.selectedTab, .tasks)
    XCTAssertEqual(router.taskDestination?.hostID, a.id)
    router.showTasks()
    XCTAssertNil(router.taskDestination?.hostID)
    XCTAssertEqual(router.taskDestination?.scope, .all)
  }

  func testBackgroundReconciliationSurvivesRelaunchAndLeavesForegroundSocketAlone() async throws {
    let suite = "TaskBackground.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var requests = [UNNotificationRequest]()
    let alerts = TaskAlerts(defaults: defaults, removeRequests: { _ in }) { requests.append($0) }
    await alerts.setEnabled(true) { true }
    let a = host("office"), b = host("home")
    let catalog = AppStore(prepareDevice: false)
    catalog.hosts = [a, b]
    let first = TaskCenter(defaults: defaults, alerts: alerts)
    first.synchronize(with: catalog)
    first.setSelection([a.id])
    let selected = [a, b]
    await first.receiveBackground([a.id: [row(.running)], b.id: [row(.running)]], attempted: selected)
    XCTAssertTrue(requests.isEmpty)
    let next = TaskCenter(defaults: defaults, alerts: alerts)
    next.synchronize(with: catalog)
    let pending = row(.waitingInput)
    let results = [a.id: [pending], b.id: [row(.error)]]
    await next.receiveBackground(results, attempted: selected)
    await next.receiveBackground(results, attempted: selected)
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(next.history.notices.map(\.kind), [.attention])
    XCTAssertNil(next.worker(a.id)?.activeHost)
    let request = try XCTUnwrap(requests.first)
    let coldAlerts = TaskAlerts(defaults: defaults)
    coldAlerts.receive(category: request.content.categoryIdentifier, action: UNNotificationDefaultActionIdentifier,
                       identifier: request.identifier)
    XCTAssertEqual(coldAlerts.destination?.hostID, a.id)
    XCTAssertEqual(coldAlerts.destination?.fingerprint, HostTaskID(hostID: a.id, session: pending).fingerprint)
    next.setSelection([])
    await next.receiveBackground([a.id: [row(.error)]], attempted: selected)
    XCTAssertEqual(requests.count, 1)
    XCTAssertTrue(next.history.notices.isEmpty)
  }

  func testBackgroundFetchDoesNotReviveDeletedFailure() async throws {
    let suite = "TaskBackground.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var delivered = 0
    let alerts = TaskAlerts(defaults: defaults, removeRequests: { _ in }) { _ in delivered += 1 }
    await alerts.setEnabled(true) { true }
    let office = host("office")
    let catalog = AppStore(prepareDevice: false)
    catalog.hosts = [office]
    let center = TaskCenter(defaults: defaults, alerts: alerts)
    center.synchronize(with: catalog)
    center.setSelection([office.id])
    let worker = try XCTUnwrap(center.worker(office.id))
    worker.activeHost = office
    worker.connectionState = .connected(latencyMs: 1, route: .lan("test"))
    let failure = row(.error)
    await worker.updateSessionList(archived: false) { _ in [failure] }
    await center.receiveBackground([office.id: [failure]], attempted: [office])
    let target = try XCTUnwrap(center.rows.first)
    XCTAssertTrue(center.deleteFailure(target))
    let next = TaskCenter(defaults: defaults, alerts: alerts)
    next.synchronize(with: catalog)
    for snapshot in [[], [failure]] {
      await next.receiveBackground([office.id: snapshot], attempted: [office])
    }
    XCTAssertEqual(delivered, 0)
    XCTAssertEqual(next.history.activity(for: next.selected)?.failures, 0)
    await next.receiveBackground([office.id: [row(.running)]], attempted: [office])
    await next.receiveBackground([office.id: [failure]], attempted: [office])
    XCTAssertEqual(delivered, 1)
    XCTAssertEqual(next.history.activity(for: next.selected)?.failures, 1)
  }
}
