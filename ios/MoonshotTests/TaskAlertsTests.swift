import UserNotifications
import XCTest
@testable import Moonshot

@MainActor
final class TaskAlertsTests: XCTestCase {
  func testExplicitOptInAndDenial() async throws {
    let suite = "TaskAlertsTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let alerts = TaskAlerts(defaults: defaults)
    XCTAssertFalse(alerts.enabled)
    XCTAssertNil(alerts.request(hostID: UUID(), kind: .offline))
    await alerts.setEnabled(true) { false }
    XCTAssertTrue(alerts.denied)
    XCTAssertFalse(alerts.enabled)
    await alerts.setEnabled(true) { true }
    XCTAssertTrue(TaskAlerts(defaults: defaults).enabled)
    XCTAssertFalse(alerts.denied)
    await alerts.setEnabled(false) {
      XCTFail("Disabling notifications must never prompt.")
      return false
    }
    XCTAssertFalse(TaskAlerts(defaults: defaults).enabled)
    XCTAssertNil(alerts.request(hostID: UUID(), kind: .attention))
  }

  func testPrivateNotificationsAndTapRouting() async throws {
    let suite = "TaskAlertsTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let alerts = TaskAlerts(defaults: defaults)
    await alerts.setEnabled(true) { true }
    let id = UUID()
    let request = try XCTUnwrap(alerts.request(hostID: id, kind: .failure))
    let content = request.content
    XCTAssertEqual(request.identifier, alerts.request(hostID: id, kind: .failure)?.identifier)
    XCTAssertNotEqual(request.identifier, alerts.request(hostID: UUID(), kind: .failure)?.identifier)
    XCTAssertNotEqual(request.identifier, alerts.request(hostID: id, kind: .result)?.identifier)
    XCTAssertTrue(content.userInfo.isEmpty)
    for text in [request.identifier, content.threadIdentifier, content.title, content.body] {
      XCTAssertFalse(text.contains(id.uuidString))
    }
    let category = content.categoryIdentifier
    XCTAssertTrue(alerts.presentation(for: category).contains(.banner))
    XCTAssertTrue(alerts.presentation(for: "other").isEmpty)
    alerts.receive(category: "other", action: UNNotificationDefaultActionIdentifier)
    alerts.receive(category: category, action: UNNotificationDismissActionIdentifier)
    XCTAssertFalse(alerts.wantsTaskCenter)
    alerts.receive(category: category, action: UNNotificationDefaultActionIdentifier)
    XCTAssertTrue(alerts.wantsTaskCenter)
  }

  func testRemovingOneFailurePreservesTheOtherNotificationTarget() async throws {
    let suite = "TaskAlertsTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var deliveries: [UNNotificationRequest] = []
    var removed: [String] = []
    let alerts = TaskAlerts(defaults: defaults, removeRequests: { removed += $0 }) { deliveries.append($0) }
    await alerts.setEnabled(true) { true }
    let hostID = UUID()
    func failure(_ id: String) -> TaskNotice {
      let session = AgentSession(id: id, agent: .codex, title: id, preview: "", cwd: "/work",
                                 status: .error, model: nil, updatedAtMs: 1, messageCount: 1,
                                 controllable: true, controlHint: nil)
      return TaskNotice(hostID: hostID, key: HostTaskID(hostID: hostID, session: session),
                        kind: .failure, title: id)
    }
    let first = failure("first"), second = failure("second")
    alerts.send([first, second])
    alerts.removeFailure(try XCTUnwrap(first.key))
    await alerts.flush()
    let request = try XCTUnwrap(deliveries.first)
    XCTAssertEqual(deliveries.count, 1)
    XCTAssertEqual(request.content.title, "AI 任务中心")
    alerts.receive(category: request.content.categoryIdentifier,
                   action: UNNotificationDefaultActionIdentifier, identifier: request.identifier)
    XCTAssertEqual(alerts.destination?.fingerprint, second.key?.fingerprint)
    XCTAssertTrue(removed.isEmpty)
    alerts.removeFailure(try XCTUnwrap(second.key))
    XCTAssertEqual(removed, [request.identifier])
    alerts.receive(category: request.content.categoryIdentifier,
                   action: UNNotificationDefaultActionIdentifier, identifier: request.identifier)
    XCTAssertNil(alerts.destination?.fingerprint)
  }
}
