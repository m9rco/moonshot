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
}
