import SwiftUI
import UIKit
import UserNotifications

enum TaskAlertKind: String, CaseIterable {
  case attention, failure, offline, result

  var scope: TaskScope {
    switch self {
    case .attention: return .attention
    case .failure, .offline: return .failures
    case .result: return .results
    }
  }

  var message: String {
    switch self {
    case .attention: return "有任务等你审批或回复。"
    case .failure: return "任务出现异常，请查看详情。"
    case .offline: return "有主机断开连接，请检查连接状态。"
    case .result: return "有新的任务结果可查看。"
    }
  }
}

struct TaskDestination: Identifiable, Equatable {
  let id = UUID()
  var hostID: UUID?
  var scope: TaskScope = .all
  var fingerprint: String?
}

@MainActor
final class TaskAlerts: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
  static let shared = TaskAlerts()
  private static let preference = "moonshot.taskAlerts.enabled"
  private static let category = "moonshot.taskCenter"
  private let defaults: UserDefaults
  // Only random identifiers and a status cross into Notification Center.
  private static let tokenKey = "moonshot.taskAlerts.tokens"
  private var tokens: [UUID: UUID] {
    didSet { defaults.set(try? JSONEncoder().encode(tokens), forKey: Self.tokenKey) }
  }
  private static let targetKey = "moonshot.taskAlerts.targets"
  private var targets: [String: Set<String>] {
    didSet { defaults.set(try? JSONEncoder().encode(targets), forKey: Self.targetKey) }
  }
  private let deliver: (UNNotificationRequest) async throws -> Void
  private let removeRequests: ([String]) -> Void
  private var delivery: Task<Void, Never>?

  @Published private(set) var enabled: Bool {
    didSet { defaults.set(enabled, forKey: Self.preference) }
  }
  @Published private(set) var requesting = false
  @Published private(set) var denied = false
  @Published private(set) var errorMessage: String?
  @Published var destination: TaskDestination?
  @Published var openRadarRequested = false
  @Published var openMagpieRequested = false
  var wantsTaskCenter: Bool { destination != nil }

  init(defaults: UserDefaults = .standard, removeRequests: @escaping ([String]) -> Void = { ids in
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: ids)
    center.removeDeliveredNotifications(withIdentifiers: ids)
  }, deliver: @escaping (UNNotificationRequest) async throws -> Void = {
    try await UNUserNotificationCenter.current().add($0)
  }) {
    self.defaults = defaults
    self.deliver = deliver
    self.removeRequests = removeRequests
    targets = defaults.data(forKey: Self.targetKey).flatMap {
      try? JSONDecoder().decode([String: Set<String>].self, from: $0)
    } ?? [:]
    tokens = defaults.data(forKey: Self.tokenKey).flatMap {
      try? JSONDecoder().decode([UUID: UUID].self, from: $0)
    } ?? [:]
    enabled = defaults.bool(forKey: Self.preference)
    super.init()
  }

  func setEnabled(_ value: Bool, authorize: () async throws -> Bool = {
    try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
  }) async {
    guard !requesting else { return }
    errorMessage = nil
    guard value else {
      enabled = false
      for id in Array(tokens.keys) { remove(id) }
      return
    }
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
    if denied || settings.authorizationStatus == .notDetermined { await setEnabled(false) }
  }

  func request(hostID: UUID, kind: TaskAlertKind, count: Int = 1) -> UNNotificationRequest? {
    guard enabled else { return nil }
    let token = tokens[hostID] ?? UUID()
    if tokens[hostID] == nil { tokens[hostID] = token }
    let content = UNMutableNotificationContent()
    content.title = count > 1 ? "AI 任务中心 · \(count) 项更新" : "AI 任务中心"
    content.body = kind.message
    content.categoryIdentifier = Self.category
    content.threadIdentifier = token.uuidString
    if kind != .result { content.sound = .default }
    return UNNotificationRequest(
      identifier: "\(token.uuidString).\(kind.rawValue)", content: content, trigger: nil
    )
  }

  func send(_ events: [TaskNotice]) {
    guard enabled, let event = events.first,
          let request = request(hostID: event.hostID, kind: event.kind, count: events.count) else { return }
    let keys = Set(events.compactMap { $0.key?.fingerprint })
    targets[request.identifier] = keys
    let previous = delivery
    delivery = Task {
      await previous?.value
      guard enabled, let remaining = targets[request.identifier], remaining.isSubset(of: keys) else { return }
      do {
        // One failure may have been cleared while this batch waited for delivery.
        let current = remaining == keys ? request :
          self.request(hostID: event.hostID, kind: event.kind, count: remaining.count)
        guard let current else { return }
        try await deliver(current)
        if targets[request.identifier] == nil { clear([request.identifier]) }
      } catch {
        errorMessage = "系统通知发送失败，请在任务中心查看更新。"
      }
    }
  }

  func flush() async { await delivery?.value }

  func prune(to selected: Set<UUID>) {
    for id in Set(tokens.keys).subtracting(selected) { remove(id) }
  }

  func remove(_ hostID: UUID) {
    guard let token = tokens.removeValue(forKey: hostID) else { return }
    clear(TaskAlertKind.allCases.map { "\(token.uuidString).\($0.rawValue)" })
  }

  func removeFailure(_ key: HostTaskID) {
    guard let token = tokens[key.hostID] else { return }
    let id = "\(token.uuidString).\(TaskAlertKind.failure.rawValue)"
    guard var remaining = targets[id], remaining.remove(key.fingerprint) != nil else { return }
    if remaining.isEmpty { clear([id]) }
    else { targets[id] = remaining }
  }

  func reconcile(_ hostID: UUID, scopes: [String: TaskScope]) {
    guard let token = tokens[hostID] else { return }
    let resolved = TaskAlertKind.allCases.compactMap { kind -> String? in
      let id = "\(token.uuidString).\(kind.rawValue)"
      guard let keys = targets[id] else { return nil }
      if kind == .offline { return id }
      return keys.contains { scopes[$0] == kind.scope } ? nil : id
    }
    clear(resolved)
  }

  private func clear(_ ids: [String]) {
    guard !ids.isEmpty else { return }
    targets = targets.filter { !ids.contains($0.key) }
    removeRequests(ids)
  }

  func receive(category: String, action: String, identifier: String = "") {
    if category == RadarStore.notificationCategory, action == UNNotificationDefaultActionIdentifier {
      openRadarRequested = true
      return
    }
    if category == MagpieStore.resetNotificationCategory, action == UNNotificationDefaultActionIdentifier {
      openMagpieRequested = true
      return
    }
    if category == TerminalTaskMonitor.notificationCategory, action == UNNotificationDefaultActionIdentifier {
      destination = TaskDestination(scope: .attention)
      return
    }
    guard category == Self.category, action == UNNotificationDefaultActionIdentifier else { return }
    let parts = identifier.split(separator: ".")
    guard parts.count == 2, let token = UUID(uuidString: String(parts[0])),
          let kind = TaskAlertKind(rawValue: String(parts[1])) else {
      destination = TaskDestination()
      return
    }
    destination = TaskDestination(hostID: tokens.first { $0.value == token }?.key,
                                  scope: kind.scope, fingerprint: targets[identifier]?.count == 1 ? targets[identifier]?.first : nil)
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    await receive(category: response.notification.request.content.categoryIdentifier,
                  action: response.actionIdentifier, identifier: response.notification.request.identifier)
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    let category = notification.request.content.categoryIdentifier
    return await presentation(for: category)
  }

  func presentation(for category: String) -> UNNotificationPresentationOptions {
    if category == RadarStore.notificationCategory || category == MagpieStore.resetNotificationCategory {
      return [.banner, .list, .sound]
    }
    if enabled && (category == Self.category || category == TerminalTaskMonitor.notificationCategory) {
      return [.banner, .list, .sound]
    }
    return []
  }
}

struct TaskAlertSettings: View {
  @ObservedObject private var alerts = TaskAlerts.shared

  var body: some View {
    Section {
      Toggle(isOn: Binding(
        get: { alerts.enabled },
        set: { value in Task { await alerts.setEnabled(value) } }
      )) { Label("任务通知", systemImage: "bell") }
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
        Text("提醒待处理、异常、断线和新结果。开启后也会在系统允许时后台刷新已选主机，时间由 iOS 决定。通知隐藏主机名与任务内容。")
      }
    }
    .task { await alerts.refreshPermission() }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
      Task { await alerts.refreshPermission() }
    }
  }
}
