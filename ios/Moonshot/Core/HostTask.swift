import CryptoKit
import Foundation

struct HostTaskID: Hashable {
  let hostID: UUID
  let agent: AgentKind
  let sessionID: String

  init(hostID: UUID, session: AgentSession) {
    self.hostID = hostID
    agent = session.agent
    sessionID = session.id
  }

  // A background refresh needs only equality, never the original session ID.
  var fingerprint: String {
    let bytes = Data("\(hostID.uuidString)|\(agent.rawValue)|\(sessionID)".utf8)
    return Data(SHA256.hash(data: bytes)).base64EncodedString()
  }

  func matches(_ session: AgentSession) -> Bool {
    agent == session.agent && sessionID == session.id
  }
}

struct HostConversation: Hashable {
  let hostID: UUID
  let session: AgentSession
  var presentation: UUID? = nil
}

enum TaskScope: String, Codable, CaseIterable, Identifiable {
  case all = "全部"
  case attention = "待处理"
  case active = "进行中"
  case failures = "异常"
  case results = "结果"
  var id: Self { self }
}

struct HostTask: Identifiable {
  let host: HostProfile
  let session: AgentSession
  let online: Bool
  var id: HostTaskID { HostTaskID(hostID: host.id, session: session) }

  // A dismissal belongs to one failed run, not to the whole conversation.
  struct FailureRevision: Codable, Equatable {
    let updatedAtMs: Int64
    let messageCount: Int
  }

  var failureRevision: FailureRevision? {
    guard session.status == .error, !session.archived else { return nil }
    return FailureRevision(updatedAtMs: session.updatedAtMs, messageCount: session.messageCount)
  }

  var scope: TaskScope {
    switch session.status {
    case .waitingInput: return .attention
    case .error: return .failures
    case .running: return .active
    case .idle: return session.queuedCount > 0 ? .active : .results
    }
  }

  var status: String {
    switch scope {
    case .attention: return "待审批或回复"
    case .failures: return "异常"
    case .active: return session.status == .running ? "运行中" : "排队中"
    case .results, .all: return "已空闲"
    }
  }

  func matches(_ query: String) -> Bool {
    query.isEmpty || [host.name, session.title, session.cwd, session.brand.displayName, session.brand.shortBadge,
                      session.preview, session.liveFocus ?? ""].contains { $0.localizedCaseInsensitiveContains(query) }
  }

  static func ordered(_ lhs: HostTask, _ rhs: HostTask) -> Bool {
    if lhs.session.updatedAtMs != rhs.session.updatedAtMs {
      return lhs.session.updatedAtMs > rhs.session.updatedAtMs
    }
    if lhs.host.id != rhs.host.id { return lhs.host.id.uuidString < rhs.host.id.uuidString }
    return lhs.session.sessionListID < rhs.session.sessionListID
  }
}

struct TaskNotice: Identifiable {
  let id = UUID()
  let time = Date()
  let hostID: UUID
  let key: HostTaskID?
  let kind: TaskAlertKind
  let title: String
}

/// Compare confirmed snapshots. Stream deltas, retries and local optimistic writes never raise alerts.
struct TaskHistory {
  struct Checkpoint: Codable {
    var last: [UUID: [String: TaskScope]] = [:]
    var offline = Set<UUID>()
    var savedAt = Date()
  }

  private(set) var checkpoint = Checkpoint()
  private var observed: [UUID: Date] = [:]

  mutating func restore(_ saved: Checkpoint, selected: Set<UUID>, now: Date = Date()) {
    guard now.timeIntervalSince(saved.savedAt) < 86400 else { return }
    checkpoint.last = saved.last.filter { selected.contains($0.key) }
    checkpoint.offline = saved.offline.intersection(selected)
    // Never restore freshness or display old counts as a new sample.
    observed.removeAll()
  }

  func activity(for selected: Set<UUID>, now: Date = Date()) -> TaskActivityState? {
    let fresh = selected.filter { id in
      guard let sample = observed[id] else { return false }
      return now.timeIntervalSince(sample) < 45
    }
    guard let timestamp = fresh.compactMap({ observed[$0] }).min() else { return nil }
    let online = fresh.subtracting(checkpoint.offline)
    let states = online.compactMap { checkpoint.last[$0] }.flatMap { $0.values }
    let snapshot = TaskActivityState(
      running: states.filter { $0 == .active }.count,
      waiting: states.filter { $0 == .attention }.count,
      failures: states.filter { $0 == .failures }.count,
      offline: fresh.count - online.count, online: online.count, total: selected.count,
      observedAt: timestamp)
    // On re-entry the fastest host must not end a slower host's ongoing activity.
    if snapshot.isFinished && fresh.count != selected.count { return nil }
    return snapshot
  }
  private(set) var notices: [TaskNotice] = []
  private(set) var unread = 0

  mutating func markRead() { unread = 0 }

  mutating func removeFailure(_ id: HostTaskID) {
    let key = id.fingerprint
    if checkpoint.last[id.hostID]?[key] == .failures {
      checkpoint.last[id.hostID]?[key] = nil
    }
    removeNotices { $0.kind == .failure && $0.key == id }
  }

  mutating func remove(_ id: UUID) {
    checkpoint.last[id] = nil
    checkpoint.offline.remove(id)
    observed[id] = nil
    removeNotices { $0.hostID == id }
  }

  private mutating func removeNotices(where matches: (TaskNotice) -> Bool) {
    unread -= notices.prefix(unread).filter(matches).count
    notices.removeAll(where: matches)
  }

  mutating func disconnected(_ id: UUID) -> [TaskNotice] {
    observed[id] = Date()
    guard checkpoint.offline.insert(id).inserted else { return [] }
    return record([TaskNotice(hostID: id, key: nil, kind: .offline, title: "主机连接不可用")])
  }

  mutating func observe(_ host: HostProfile, sessions: [AgentSession]) -> [TaskNotice] {
    observed[host.id] = Date()
    checkpoint.offline.remove(host.id)
    let previous = checkpoint.last[host.id]
    var next: [String: TaskScope] = [:]
    var changes: [TaskNotice] = []
    for session in sessions where !session.archived {
      let row = HostTask(host: host, session: session, online: true)
      let key = row.id.fingerprint
      guard next.updateValue(row.scope, forKey: key) == nil, let previous,
            previous[key] != row.scope else { continue }
      let kind: TaskAlertKind
      switch row.scope {
      case .attention: kind = .attention
      case .failures: kind = .failure
      case .results where previous[key] == .active || previous[key] == .attention:
        kind = .result
      default: continue
      }
      changes.append(TaskNotice(hostID: host.id, key: row.id, kind: kind, title: session.title))
    }
    checkpoint.last[host.id] = next
    return record(changes)
  }

  private mutating func record(_ changes: [TaskNotice]) -> [TaskNotice] {
    guard !changes.isEmpty else { return [] }
    notices = Array((changes + notices).prefix(100))
    unread = min(notices.count, unread + changes.count)
    return changes
  }
}

enum TaskReviewError: LocalizedError {
  case offline, stale, uncertain
  var errorDescription: String? {
    switch self {
    case .offline: return "主机未连接。请先重新连接再处理。"
    case .stale: return "请求已变更，请刷新后重新核对。"
    case .uncertain: return "未能确认是否送达，请先检查原会话。"
    }
  }
}

extension SessionDetail {
  var allowsTaskReply: Bool {
    guard let request = pendingInteraction else { return false }
    return session.status == .waitingInput && session.controllable && !session.archived &&
      request.pending && !request.requiresDesktop && ["plan_review", "question"].contains(request.kind) &&
      replyToken?.isEmpty == false
  }

  var latestOutput: TranscriptEntry? {
    for entry in entries.reversed() {
      if entry.kind == .user { break }
      if (entry.kind == .assistant || entry.kind == .error) &&
          !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return entry }
    }
    return nil
  }
}
