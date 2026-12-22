import SwiftUI

/// The catalog owns saved profiles. Each connection, transcript, queue and RPC client belongs
/// to exactly one profile, including when the same session identifier exists on two machines.
@MainActor
final class TaskCenter: ObservableObject {
  static let shared = TaskCenter(alerts: .shared, island: .shared)
  private static let baselineKey = "moonshot.taskCenter.baseline.v1"
  private static let deletedKey = "moonshot.taskCenter.deletedFailures.v1"
  private typealias DeletedFailures = [UUID: [String: HostTask.FailureRevision]]
  private var deletedFailures: DeletedFailures
  @Published private(set) var selected: Set<UUID>
  @Published private(set) var history = TaskHistory()
  @Published private(set) var focusedID: UUID?
  @Published private(set) var profiles: [HostProfile] = []
  @Published private(set) var floating: FloatingConversations
  weak var reader: ConversationReading?
  @Published private(set) var restoring: HostTaskID?
  private var workers: [UUID: AppStore] = [:]
  private var loops: [UUID: Task<Void, Never>] = [:]
  @Published private(set) var active = false
  private let defaults: UserDefaults
  private static let selectionKey = "moonshot.taskCenter.hosts.v1"
  private let alerts: TaskAlerts?
  private let island: TaskIsland?

  init(defaults: UserDefaults = .standard, alerts: TaskAlerts? = nil, island: TaskIsland? = nil) {
    self.defaults = defaults
    deletedFailures = defaults.data(forKey: Self.deletedKey).flatMap {
      try? JSONDecoder().decode(DeletedFailures.self, from: $0)
    } ?? [:]
    floating = FloatingConversations(defaults: defaults)
    self.alerts = alerts
    self.island = island
    selected = Set((defaults.stringArray(forKey: Self.selectionKey) ?? []).compactMap(UUID.init(uuidString:)))
    if alerts?.enabled == true, let data = defaults.data(forKey: Self.baselineKey),
       let baseline = try? JSONDecoder().decode(TaskHistory.Checkpoint.self, from: data) {
      history.restore(baseline, selected: selected)
    }
  }

  deinit { for loop in loops.values { loop.cancel() } }

  var monitored: [HostProfile] { profiles.filter { selected.contains($0.id) } }
  var focusedStore: AppStore? { focusedID.flatMap { workers[$0] } }
  func worker(_ id: UUID) -> AppStore? { workers[id] }

  func synchronize(with catalog: AppStore) {
    let saved = catalog.hosts
    let valid = Set(saved.map(\.id))
    for id in Array(deletedFailures.keys) where !valid.contains(id) {
      setDeletedFailures([:], on: id)
    }
    if !floating.isEmpty { floating.retainHosts(valid) }
    for (id, worker) in workers {
      guard let host = saved.first(where: { $0.id == id }), let bound = worker.hosts.first,
            host.pin == bound.pin, host.mode == bound.mode else {
        stop(id)
        setDeletedFailures([:], on: id)
        floating.forgetHost(id)
        worker.retire()
        workers[id] = nil
        if focusedID == id { focusedID = nil }
        continue
      }
      if host != bound { worker.hosts = [host] }
      if worker.activeHost != nil && worker.activeHost != host { worker.activeHost = host }
    }
    for host in saved where workers[host.id] == nil {
      let worker = AppStore(boundTo: host, catalog: catalog)
      let id = host.id
      worker.onStateChange = { [weak self] in self?.changed(id) }
      worker.onListSync = { [weak self] in self?.synced(id) }
      workers[id] = worker
    }
    if profiles != saved { profiles = saved }
    setSelection(selected.intersection(valid))
  }

  var floatingRows: [HostTask] {
    floating.rows(hosts: profiles, online: online)
  }

  func removeFloat(_ id: HostTaskID) {
    if restoring == id { restoring = nil }
    if !floating.isEmpty { _ = floating.take(id) }
  }

  func resumePosition(for session: AgentSession, on worker: AppStore) -> ConversationPosition {
    guard let id = worker.hostBinding, workers[id] === worker, !floating.isEmpty else { return .init() }
    return floating.take(HostTaskID(hostID: id, session: session)) ?? .init()
  }

  @discardableResult
  func minimize(_ reading: ConversationReading) -> Bool {
    guard reader === reading, let id = reading.hostID, let worker = workers[id],
          worker.conversationOwner == reading.owner, worker.activeHost?.id == id,
          let session = worker.activeSession else { return false }
    return floating.park(session, on: id, position: reading.position(limit: worker.loadedEntryLimit))
  }

  func restoreFloat(_ item: HostTask, router: MoonshotRouter) async {
    let id = item.id
    guard restoring == nil, floating.contains(id), let worker = workers[id.hostID],
          let host = profiles.first(where: { $0.id == id.hostID }),
          host.pin == item.host.pin, host.mode == item.host.mode else { return }
    restoring = id
    defer { if restoring == id { restoring = nil } }
    let owner = reader?.owner
    let tab = router.selectedTab
    if !online(host.id) { await worker.connect(to: host, preserveSessionState: true) }
    guard restoring == id, workers[host.id] === worker, floating.contains(id),
          reader?.owner == owner, tab == router.selectedTab, !Task.isCancelled else { return }
    guard online(host.id) else {
      router.bannerMessage = "主机暂时无法连接，已保留浮窗。"
      return
    }
    let target = worker.sessions.first(where: id.matches) ?? item.session
    guard !target.archived else { removeFloat(id); return }
    if let reader, !minimize(reader) {
      router.bannerMessage = "请先返回会话列表，再打开浮窗中的对话。"
      return
    }
    focus(host.id)
    router.taskConversation = nil
    router.open(host, session: target, restoring: true)
  }

  func focus(_ id: UUID) {
    guard workers[id] != nil, focusedID != id else { return }
    if let previous = focusedID, !selected.contains(previous) { workers[previous]?.disconnect() }
    focusedID = id
  }

  func setSelection(_ ids: Set<UUID>) {
    let next = ids.intersection(workers.keys)
    for id in selected.subtracting(next) {
      stop(id)
      workers[id]?.disconnect()
      if focusedID == id { focusedID = nil }
    }
    let changed = selected != next
    if changed {
      selected = next
      defaults.set(next.map(\.uuidString).sorted(), forKey: Self.selectionKey)
    }
    alerts?.prune(to: next)
    if changed { saveCheckpoint() }
    if next.isEmpty { island?.update(nil) }
    else if changed { island?.update(history.activity(for: selected)) }
    else { updateIsland() }
    for id in next {
      workers[id]?.isMonitored = true
      if active { start(id) }
    }
  }

  private func stop(_ id: UUID) {
    loops.removeValue(forKey: id)?.cancel()
    workers[id]?.isMonitored = false
    history.remove(id)
    alerts?.remove(id)
  }

  func foreground(_ value: Bool) {
    guard active != value else { return }
    active = value
    if value {
      for id in selected { start(id) }
      if let id = focusedID, !selected.contains(id), let worker = workers[id] {
        Task { await worker.reconnectIfNeeded() }
      }
    } else {
      for loop in loops.values { loop.cancel() }
      loops.removeAll()
    }
  }

  func network(available: Bool, wifi: Bool) {
    for worker in workers.values {
      worker.handleNetworkPathChange(available: available, onWiFi: wifi)
    }
  }

  private func start(_ id: UUID) {
    guard loops[id] == nil, let worker = workers[id] else { return }
    // Independent loops prevent a slow relay from delaying the other machines.
    loops[id] = Task { [weak self, weak worker] in
      var retry = 4
      var first = true
      while !Task.isCancelled, let worker, self?.active == true, self?.selected.contains(id) == true {
        if first && worker.connectionState.isConnected {
          await worker.reconnectIfNeeded()
        } else {
          await self?.refresh(id)
        }
        first = false
        guard !Task.isCancelled else { return }
        let online = worker.connectionState.isConnected
        let busy = worker.sessions.contains { $0.status == .running || $0.queuedCount > 0 }
        let seconds = online ? (busy ? 4 : 10) : retry
        retry = online ? 4 : min(60, retry * 2)
        do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
      }
    }
  }

  func refresh(_ id: UUID) async {
    guard selected.contains(id), let worker = workers[id], let host = worker.hosts.first else { return }
    if worker.connectionState.isConnected {
      await worker.refreshSessionsSilently()
    } else if worker.isNetworkAvailable {
      await worker.connect(to: host, preserveSessionState: true)
    }
  }

  func refreshAll() async {
    let tasks = selected.map { id in Task { await self.refresh(id) } }
    for task in tasks { await task.value }
  }

  func online(_ id: UUID) -> Bool {
    guard let worker = workers[id], worker.activeHost?.id == id else { return false }
    return worker.connectionState.isConnected && worker.isNetworkAvailable && worker.lastListSync != nil
  }

  private struct RowsKey: Equatable {
    struct Part: Equatable {
      let host: HostProfile
      let worker: ObjectIdentifier?
      let synced: Date?
      let online: Bool
      let revision: Int
    }
    let parts: [Part]
    let deletedRevision: Int
  }
  private var rowsMemo: (key: RowsKey, rows: [HostTask])?
  private var deletedRevision = 0

  /// Read several times per render, so the sorted result is reused until a
  /// monitored host, its worker, its session list or the deleted set changes.
  var rows: [HostTask] {
    let hosts = monitored
    let key = RowsKey(parts: hosts.map { host in
      let worker = workers[host.id]
      return RowsKey.Part(host: host, worker: worker.map(ObjectIdentifier.init), synced: worker?.lastListSync,
                          online: online(host.id), revision: worker?.sessionsRevision ?? 0)
    }, deletedRevision: deletedRevision)
    if let rowsMemo, rowsMemo.key == key { return rowsMemo.rows }
    let rows = buildRows(hosts)
    rowsMemo = (key, rows)
    return rows
  }

  private func buildRows(_ monitored: [HostProfile]) -> [HostTask] {
    var seen = Set<HostTaskID>()
    var rows: [HostTask] = []
    for host in monitored {
      guard let worker = workers[host.id], worker.lastListSync != nil else { continue }
      let live = online(host.id)
      for session in worker.sessions where !session.archived {
        let row = HostTask(host: host, session: session, online: live)
        if let revision = row.failureRevision,
           deletedFailures[host.id]?[row.id.fingerprint] == revision { continue }
        if seen.insert(row.id).inserted { rows.append(row) }
      }
    }
    return rows.sorted(by: HostTask.ordered)
  }

  func markRead() { history.markRead() }

  /// Remove a local failure even while offline. Never send a delete or archive RPC.
  @discardableResult
  func deleteFailure(_ row: HostTask) -> Bool {
    let id = row.id
    guard let revision = row.failureRevision, selected.contains(id.hostID),
          let current = rows.first(where: { $0.id == id }),
          current.host.pin == row.host.pin, current.host.mode == row.host.mode,
          current.failureRevision == revision else { return false }
    var removed = deletedFailures[id.hostID] ?? [:]
    removed[id.fingerprint] = revision
    setDeletedFailures(removed, on: id.hostID)
    history.removeFailure(id)
    alerts?.removeFailure(id)
    saveCheckpoint()
    updateIsland()
    return true
  }

  private func setDeletedFailures(_ removed: [String: HostTask.FailureRevision], on hostID: UUID) {
    guard (deletedFailures[hostID] ?? [:]) != removed else { return }
    deletedFailures[hostID] = removed.isEmpty ? nil : removed
    deletedRevision &+= 1
    if deletedFailures.isEmpty {
      defaults.removeObject(forKey: Self.deletedKey)
    } else {
      defaults.set(try? JSONEncoder().encode(deletedFailures), forKey: Self.deletedKey)
    }
  }

  private func visibleSessions(_ sessions: [AgentSession], on host: HostProfile) -> [AgentSession] {
    guard var removed = deletedFailures[host.id] else { return sessions }
    // Session lists can be truncated. Only retire a marker on positive evidence of change.
    let visible = sessions.filter { session in
      let row = HostTask(host: host, session: session, online: true)
      let key = row.id.fingerprint
      guard let revision = removed[key] else { return true }
      if row.failureRevision == revision { return false }
      removed[key] = nil
      return true
    }
    setDeletedFailures(removed, on: host.id)
    return visible
  }

  private func changed(_ id: UUID) {
    objectWillChange.send()
    guard selected.contains(id), let worker = workers[id] else { return }
    if case .failed = worker.connectionState, active || alerts == nil {
      publish(history.disconnected(id))
      updateIsland()
    }
  }

  private func synced(_ id: UUID) {
    objectWillChange.send()
    guard let worker = workers[id], let host = worker.activeHost, host.id == id else { return }
    if !floating.isEmpty { floating.reconcile(worker.sessions, on: id) }
    guard selected.contains(id) else { return }
    guard active || alerts == nil else { return }
    observe(host, sessions: worker.sessions)
    updateIsland()
  }

  private func observe(_ host: HostProfile, sessions: [AgentSession]) {
    let events = history.observe(host, sessions: visibleSessions(sessions, on: host))
    alerts?.reconcile(host.id, scopes: history.checkpoint.last[host.id] ?? [:])
    publish(events)
  }

  private func publish(_ events: [TaskNotice]) {
    // Each call is one confirmed host snapshot. Collapse simultaneous events by kind.
    for group in Dictionary(grouping: events, by: \.kind).values { alerts?.send(group) }
  }

  private func updateIsland() {
    if let island, let state = history.activity(for: selected) { island.update(state) }
  }

  func saveCheckpoint() {
    guard alerts?.enabled == true, !selected.isEmpty else {
      defaults.removeObject(forKey: Self.baselineKey)
      return
    }
    var checkpoint = history.checkpoint
    checkpoint.savedAt = Date()
    defaults.set(try? JSONEncoder().encode(checkpoint), forKey: Self.baselineKey)
  }

  /// Background fetches never switch the foreground client or open a conversation.
  func receiveBackground(_ results: [UUID: [AgentSession]], attempted: [HostProfile]) async {
    guard !active, !Task.isCancelled, alerts?.enabled == true else { return }
    for host in attempted {
      guard selected.contains(host.id), let current = profiles.first(where: { $0.id == host.id }),
            current.pin == host.pin, current.mode == host.mode else { continue }
      if let sessions = results[host.id] {
        observe(current, sessions: sessions)
      } else if history.checkpoint.last[host.id] != nil {
        publish(history.disconnected(host.id))
      }
    }
    saveCheckpoint()
    updateIsland()
    await alerts?.flush()
    guard !active, !Task.isCancelled else { return }
    await island?.flush()
  }
}
