import BackgroundTasks
import UIKit

/// iOS decides when a refresh runs. Never borrow a live conversation's connection.
@MainActor
final class TaskBackgroundRefresh {
  static let shared = TaskBackgroundRefresh()
  private static let identifier = "dev.moonshot.mobile.tasks.refresh"
  private var registered = false
  private var current: (id: UUID, task: Task<Void, Never>, complete: (Bool) -> Void)?

  func register() {
    guard !registered else { return }
    registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
      MainActor.assumeIsolated { self.launch(task) }
    }
  }

  private var eligibleHosts: [HostProfile] {
    guard TaskAlerts.shared.enabled, !TaskCenter.shared.active,
          UIApplication.shared.applicationState == .background,
          UIApplication.shared.backgroundRefreshStatus == .available else { return [] }
    return TaskCenter.shared.monitored
  }

  private var radarEligible: Bool {
    MoonshotAppDelegate.radar.remindersEnabled && MoonshotAppDelegate.magpie.isConfigured
      && UIApplication.shared.applicationState == .background
      && UIApplication.shared.backgroundRefreshStatus == .available
  }

  func schedule() {
    guard registered, (!eligibleHosts.isEmpty || radarEligible) else { cancel(); return }
    let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    // Submission is best effort. A rejection must not trigger a retry loop.
    try? BGTaskScheduler.shared.submit(request)
  }

  func cancel() {
    if registered { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier) }
    if let id = current?.id { expire(id) }
  }

  private func launch(_ task: BGTask) {
    let id = UUID()
    task.expirationHandler = { @Sendable [weak self] in
      Task { @MainActor in self?.expire(id) }
    }
    run(id: id) {
      let hosts = self.eligibleHosts
      let checkRadar = self.radarEligible
      guard !hosts.isEmpty || checkRadar else { return false }
      self.schedule()
      var didWork = false
      if !hosts.isEmpty {
        await TaskAlerts.shared.refreshPermission()
        let activeHosts = self.eligibleHosts
        if !Task.isCancelled, !activeHosts.isEmpty {
          let results = await Self.snapshots(for: activeHosts) { await Self.read($0) }
          if !Task.isCancelled, self.eligibleHosts == activeHosts {
            await TaskCenter.shared.receiveBackground(results, attempted: activeHosts)
            didWork = didWork || !results.isEmpty
          }
        }
      }
      if checkRadar, !Task.isCancelled {
        let radarOK = await MoonshotAppDelegate.radar.checkForNewEditionInBackground(using: MoonshotAppDelegate.magpie)
        didWork = didWork || radarOK
      }
      return didWork
    } complete: { success in
      task.setTaskCompleted(success: success)
    }
  }

  // A delayed expiration callback must never cancel a subsequent refresh.
  @discardableResult
  func run(id: UUID, operation: @escaping @MainActor () async -> Bool,
           complete: @escaping (Bool) -> Void) -> Task<Void, Never> {
    if let previous = current?.id { expire(previous) }
    let task = Task {
      guard !Task.isCancelled else { return }
      let success = await operation()
      guard self.current?.id == id else { return }
      self.current = nil
      complete(success)
    }
    current = (id, task, complete)
    return task
  }

  func expire(_ id: UUID) {
    guard let run = current, run.id == id else { return }
    current = nil
    run.task.cancel()
    run.complete(false)
  }

  /// Keep fast results even when a host stalls. Leave time for notifications and ActivityKit.
  nonisolated static func snapshots(
    for hosts: [HostProfile], budget: Duration = .seconds(17),
    read: @escaping @Sendable (HostProfile) async -> [AgentSession]?
  ) async -> [UUID: [AgentSession]] {
    await withTaskGroup(of: (UUID, [AgentSession]?)?.self) { group in
      group.addTask {
        try? await Task.sleep(for: budget)
        return nil
      }
      for host in hosts {
        _ = group.addTaskUnlessCancelled { (host.id, await read(host)) }
      }
      var results: [UUID: [AgentSession]] = [:]
      for _ in hosts {
        guard let event = await group.next(), let (id, rows) = event else { break }
        results[id] = rows
      }
      group.cancelAll()
      return Task.isCancelled ? [:] : results
    }
  }

  nonisolated private static func read(_ host: HostProfile) async -> [AgentSession]? {
    let client = AgentClient()
    return await withTaskCancellationHandler {
      let rows: [AgentSession]?
      do {
        try Task.checkCancellation()
        _ = try await client.connect(to: host)
        try Task.checkCancellation()
        rows = try await client.listSessions(limit: 80, maxAgeDays: 30)
      } catch {
        rows = nil
      }
      await client.disconnect()
      return rows
    } onCancel: {
      // Unblock pending RPC continuations even when iOS expires the task early.
      Task { await client.disconnect() }
    }
  }
}
