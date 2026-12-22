import Foundation
import UserNotifications

/// Active or waiting tmux AI session surfaced in TaskCenter from an opt-in terminal host.
struct TerminalTaskItem: Identifiable, Hashable {
  let client: ClientProfile
  let session: RemoteSession
  let signal: RemoteSession.ActivitySignal
  let observedAt: Date

  var id: String { "\(client.id.uuidString)/\(session.id)" }

  var scope: TaskScope {
    signal == .waiting ? .attention : .active
  }

  func matches(_ query: String) -> Bool {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty else { return true }
    return [
      client.name,
      session.name,
      session.directory ?? "",
      session.activitySample ?? "",
    ].contains { $0.localizedCaseInsensitiveContains(term) }
  }

  static func ordered(_ lhs: TerminalTaskItem, _ rhs: TerminalTaskItem) -> Bool {
    if lhs.signal != rhs.signal {
      return lhs.signal == .waiting
    }
    let clientOrder = lhs.client.name.localizedStandardCompare(rhs.client.name)
    if clientOrder != .orderedSame { return clientOrder == .orderedAscending }
    return lhs.session.name.localizedStandardCompare(rhs.session.name) == .orderedAscending
  }
}

/// Opt-in, low-overhead foreground monitor that polls selected Bluelander terminal hosts
/// for active (`running`) or input-waiting (`waiting`) tmux AI sessions without competing
/// with an open full-screen terminal tunnel.
@MainActor
final class TerminalTaskMonitor: ObservableObject {
  static let shared = TerminalTaskMonitor()
  static let storageKey = "moonshot.taskCenter.terminalHosts.v1"
  static let notificationCategory = "moonshot.terminalTask"

  private struct SessionKey: Hashable {
    let clientID: UUID
    let sessionID: Int64
  }

  @Published private(set) var selected: Set<UUID>
  @Published private(set) var items: [TerminalTaskItem] = []
  @Published private(set) var lastSynced: [UUID: Date] = [:]
  @Published private(set) var unreachable: Set<UUID> = []

  private let defaults: UserDefaults
  private let fetch: @Sendable (ClientProfile) async throws -> [RemoteSession]
  private let alertsEnabled: @MainActor () -> Bool
  private let deliverNotification: @Sendable (UNNotificationRequest) async throws -> Void
  private let isOnline: @Sendable () -> Bool
  private let pollInterval: Duration
  private let timeoutSeconds: Double
  private let alertCooldown: TimeInterval

  private var clients: [ClientProfile] = []
  private var itemsByClient: [UUID: [TerminalTaskItem]] = [:]
  private var lastSignals: [UUID: [Int64: RemoteSession.ActivitySignal]] = [:]
  private var lastNotifiedAt: [SessionKey: Date] = [:]
  private var inFlight: Set<UUID> = []
  private var foreground = false
  private var terminalInForeground = false
  private var pollTask: Task<Void, Never>?

  init(
    defaults: UserDefaults = .standard,
    fetch: @escaping @Sendable (ClientProfile) async throws -> [RemoteSession] = SessionDirectory.fetch,
    alertsEnabled: @escaping @MainActor () -> Bool = { TaskAlerts.shared.enabled },
    deliverNotification: @escaping @Sendable (UNNotificationRequest) async throws -> Void = {
      try await UNUserNotificationCenter.current().add($0)
    },
    isOnline: @escaping @Sendable () -> Bool = { NetworkMonitor.shared.isAvailable },
    pollInterval: Duration = .seconds(25),
    timeoutSeconds: Double = 8,
    alertCooldown: TimeInterval = 120
  ) {
    self.defaults = defaults
    self.fetch = fetch
    self.alertsEnabled = alertsEnabled
    self.deliverNotification = deliverNotification
    self.isOnline = isOnline
    self.pollInterval = pollInterval
    self.timeoutSeconds = timeoutSeconds
    self.alertCooldown = alertCooldown
    selected = Set((defaults.stringArray(forKey: Self.storageKey) ?? []).compactMap(UUID.init(uuidString:)))
  }

  deinit {
    pollTask?.cancel()
  }

  func synchronize(clients: [ClientProfile]) {
    self.clients = clients
    let valid = Set(clients.map(\.id))
    let pruned = selected.intersection(valid)
    if pruned != selected {
      applySelection(pruned, persistSelection: true)
    } else {
      for id in Array(itemsByClient.keys) where !valid.contains(id) {
        clearState(for: id)
      }
      rebuildItems()
      updatePollingLoop()
    }
  }

  func setForeground(_ active: Bool) {
    guard foreground != active else { return }
    foreground = active
    updatePollingLoop()
  }

  func setTerminalInForeground(_ active: Bool) {
    guard terminalInForeground != active else { return }
    terminalInForeground = active
  }

  func setSelection(_ ids: Set<UUID>, clients: [ClientProfile]) {
    self.clients = clients
    let valid = Set(clients.map(\.id))
    let next = ids.intersection(valid)
    let added = next.subtracting(selected)
    applySelection(next, persistSelection: true)
    if foreground && !terminalInForeground && !added.isEmpty {
      let newlyAddedClients = clients.filter { added.contains($0.id) }
      Task { [weak self] in
        guard let self else { return }
        for client in newlyAddedClients {
          await self.pollClient(client)
        }
      }
    }
  }

  func refreshAll(clients: [ClientProfile], observedAt: Date? = nil) async {
    self.clients = clients
    guard !terminalInForeground, isOnline() else { return }
    let targets = clients.filter { selected.contains($0.id) }
    for client in targets {
      guard !Task.isCancelled, !terminalInForeground, isOnline() else { return }
      await pollClient(client, observedAt: observedAt ?? Date())
    }
  }

  func pollClient(_ client: ClientProfile, observedAt: Date = Date()) async {
    guard selected.contains(client.id), !terminalInForeground, isOnline() else { return }
    guard inFlight.insert(client.id).inserted else { return }
    defer { inFlight.remove(client.id) }

    let fetcher = self.fetch
    let timeout = self.timeoutSeconds
    do {
      let sessions = try await Workbench.withTimeout(seconds: timeout) {
        try await fetcher(client)
      }
      guard !Task.isCancelled, selected.contains(client.id) else { return }
      let notifications = recordSnapshot(sessions, for: client, observedAt: observedAt)
      for request in notifications {
        try? await deliverNotification(request)
      }
    } catch is CancellationError {
      return
    } catch {
      guard !Task.isCancelled, selected.contains(client.id) else { return }
      unreachable.insert(client.id)
    }
  }

  /// Pure state update for one polled terminal host; returns any transition notifications to deliver.
  @discardableResult
  func recordSnapshot(
    _ sessions: [RemoteSession],
    for client: ClientProfile,
    observedAt: Date = Date()
  ) -> [UNNotificationRequest] {
    let previousSignals = lastSignals[client.id]
    var nextSignals: [Int64: RemoteSession.ActivitySignal] = [:]
    for session in sessions {
      if let signal = session.activitySignal {
        nextSignals[session.id] = signal
      }
    }
    lastSignals[client.id] = nextSignals

    let activeTasks = Self.extractTasks(from: sessions, client: client, observedAt: observedAt)
    itemsByClient[client.id] = activeTasks
    rebuildItems()
    lastSynced[client.id] = observedAt
    unreachable.remove(client.id)

    guard alertsEnabled(), let previousSignals else { return [] }
    var requests: [UNNotificationRequest] = []
    for task in activeTasks where task.signal == .waiting {
      guard previousSignals[task.session.id] != .waiting else { continue }
      let key = SessionKey(clientID: client.id, sessionID: task.session.id)
      if let last = lastNotifiedAt[key], observedAt.timeIntervalSince(last) < alertCooldown {
        continue
      }
      lastNotifiedAt[key] = observedAt
      requests.append(Self.waitingNotificationRequest(client: client, session: task.session))
    }
    return requests
  }

  static func extractTasks(
    from sessions: [RemoteSession],
    client: ClientProfile,
    observedAt: Date = Date()
  ) -> [TerminalTaskItem] {
    sessions.compactMap { session in
      guard let signal = session.activitySignal,
            signal == .waiting || signal == .running else { return nil }
      return TerminalTaskItem(client: client, session: session, signal: signal, observedAt: observedAt)
    }
    .sorted(by: TerminalTaskItem.ordered)
  }

  func filteredItems(scope: TaskScope, query: String = "") -> [TerminalTaskItem] {
    items.filter { item in
      let matchesScope: Bool
      switch scope {
      case .all: matchesScope = true
      case .attention: matchesScope = item.signal == .waiting
      case .active: matchesScope = item.signal == .running
      case .failures, .results: matchesScope = false
      }
      return matchesScope && item.matches(query)
    }
  }

  static func waitingNotificationRequest(client: ClientProfile, session: RemoteSession) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = "终端等待输入 · \(client.name)"
    content.body = session.name
    content.categoryIdentifier = Self.notificationCategory
    content.threadIdentifier = "moonshot.terminalTask.\(client.id.uuidString)"
    content.sound = .default
    return UNNotificationRequest(
      identifier: "moonshot.terminalTask.\(client.id.uuidString).\(session.id)",
      content: content,
      trigger: nil
    )
  }

  private func applySelection(_ next: Set<UUID>, persistSelection: Bool) {
    let removed = selected.subtracting(next)
    for id in removed {
      clearState(for: id)
    }
    if selected != next {
      selected = next
      if persistSelection {
        if next.isEmpty {
          defaults.removeObject(forKey: Self.storageKey)
        } else {
          defaults.set(next.map(\.uuidString).sorted(), forKey: Self.storageKey)
        }
      }
    }
    rebuildItems()
    updatePollingLoop()
  }

  private func clearState(for clientID: UUID) {
    itemsByClient.removeValue(forKey: clientID)
    lastSignals.removeValue(forKey: clientID)
    lastSynced.removeValue(forKey: clientID)
    unreachable.remove(clientID)
    lastNotifiedAt = lastNotifiedAt.filter { $0.key.clientID != clientID }
  }

  private func rebuildItems() {
    let all = itemsByClient.values.flatMap { $0 }.sorted(by: TerminalTaskItem.ordered)
    if items != all { items = all }
  }

  private func updatePollingLoop() {
    guard foreground && !selected.isEmpty else {
      pollTask?.cancel()
      pollTask = nil
      return
    }
    guard pollTask == nil else { return }
    let interval = pollInterval
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self, self.foreground, !self.selected.isEmpty else { break }
        if !self.terminalInForeground && self.isOnline() {
          let snapshotClients = self.clients
          await self.refreshAll(clients: snapshotClients)
        }
        guard !Task.isCancelled else { break }
        do { try await Task.sleep(for: interval) } catch { break }
      }
      self?.pollTask = nil
    }
  }
}
