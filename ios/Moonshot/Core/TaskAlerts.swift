import SwiftUI
import UIKit
import UserNotifications

enum TaskAlertKind: String {
  case attention, failure, offline, result

  var message: String {
    switch self {
    case .attention: return "有任务等你审批或回复。"
    case .failure: return "任务出现异常，请查看详情。"
    case .offline: return "有主机断开连接，请检查连接状态。"
    case .result: return "有新的任务结果可查看。"
    }
  }
}

@MainActor
final class TaskAlerts: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
  static let shared = TaskAlerts()
  private static let preference = "moonshot.taskAlerts.enabled"
  private static let category = "moonshot.taskCenter"
  private let defaults: UserDefaults
  // Only an opaque, per-launch token leaves the app process, never a host or task ID.
  private var tokens: [UUID: UUID] = [:]

  @Published private(set) var enabled: Bool {
    didSet { defaults.set(enabled, forKey: Self.preference) }
  }
  @Published private(set) var requesting = false
  @Published private(set) var denied = false
  @Published private(set) var errorMessage: String?
  @Published var wantsTaskCenter = false

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    enabled = defaults.bool(forKey: Self.preference)
    super.init()
  }

  func setEnabled(_ value: Bool, authorize: () async throws -> Bool = {
    try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
  }) async {
    guard !requesting else { return }
    errorMessage = nil
    guard value else { enabled = false; return }
    requesting = true
    defer { requesting = false }
    do {
      let granted = try await authorize()
      denied = !granted
      enabled = granted
    } catch {
      enabled = false
      errorMessage = "未能开启通知，请重试。"
    }
  }

  func refreshPermission() async {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    guard !Task.isCancelled, !requesting else { return }
    denied = settings.authorizationStatus == .denied
    if denied || settings.authorizationStatus == .notDetermined { enabled = false }
  }

  func request(hostID: UUID, kind: TaskAlertKind) -> UNNotificationRequest? {
    guard enabled else { return nil }
    let token = tokens[hostID] ?? UUID()
    tokens[hostID] = token
    let content = UNMutableNotificationContent()
    content.title = "AI 任务中心"
    content.body = kind.message
    content.categoryIdentifier = Self.category
    content.threadIdentifier = Self.category
    if kind != .result { content.sound = .default }
    return UNNotificationRequest(
      identifier: "\(token.uuidString).\(kind.rawValue)", content: content, trigger: nil
    )
  }

  func send(hostID: UUID, kind: TaskAlertKind) {
    guard UIApplication.shared.applicationState == .active,
          let request = request(hostID: hostID, kind: kind) else { return }
    Task {
      guard enabled else { return }
      do {
        try await UNUserNotificationCenter.current().add(request)
      } catch {
        errorMessage = "系统通知发送失败，请在任务中心查看更新。"
      }
    }
  }

  func receive(category: String, action: String) {
    guard category == Self.category, action == UNNotificationDefaultActionIdentifier else { return }
    wantsTaskCenter = true
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    await receive(category: response.notification.request.content.categoryIdentifier,
                  action: response.actionIdentifier)
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    let category = notification.request.content.categoryIdentifier
    return await presentation(for: category)
  }

  func presentation(for category: String) -> UNNotificationPresentationOptions {
    enabled && category == Self.category ? [.banner, .list, .sound] : []
  }
}

struct TaskAlertSettings: View {
  @ObservedObject private var alerts = TaskAlerts.shared

  var body: some View {
    Section {
      Toggle("任务通知", isOn: Binding(
        get: { alerts.enabled },
        set: { value in Task { await alerts.setEnabled(value) } }
      ))
      .accessibilityIdentifier("taskCenter.notifications")
      .disabled(alerts.requesting || alerts.denied)
      if alerts.denied, let url = URL(string: UIApplication.openNotificationSettingsURLString) {
        Link("前往系统设置允许通知", destination: url)
      }
    } footer: {
      VStack(alignment: .leading, spacing: 6) {
        if alerts.denied {
          Text("系统通知权限已关闭。允许后，请回来开启任务通知。")
        } else if let message = alerts.errorMessage {
          Text(message)
        }
        Text("仅在 Moonshot 位于前台时检测待处理任务、异常、主机断线和新结果。通知隐藏主机名与任务内容。")
      }
    }
    .task { await alerts.refreshPermission() }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
      Task { await alerts.refreshPermission() }
    }
  }
}
