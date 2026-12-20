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

  func matches(_ session: AgentSession) -> Bool {
    agent == session.agent && sessionID == session.id
  }
}

struct HostConversation: Hashable {
  let hostID: UUID
  let session: AgentSession
}

enum TaskScope: String, CaseIterable, Identifiable {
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
    query.isEmpty || [host.name, session.title, session.cwd, session.agent.displayName,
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
  private var last: [UUID: [HostTaskID: TaskScope]] = [:]
  private var offline = Set<UUID>()
  private(set) var notices: [TaskNotice] = []
  private(set) var unread = 0

  mutating func markRead() { unread = 0 }

  mutating func remove(_ id: UUID) {
    last[id] = nil
    offline.remove(id)
    let removedUnread = notices.prefix(unread).filter { $0.hostID == id }.count
    notices.removeAll { $0.hostID == id }
    unread -= removedUnread
  }

  mutating func disconnected(_ id: UUID) -> [TaskNotice] {
    guard offline.insert(id).inserted else { return [] }
    return record([TaskNotice(hostID: id, key: nil, kind: .offline, title: "主机连接不可用")])
  }

  mutating func observe(_ host: HostProfile, sessions: [AgentSession]) -> [TaskNotice] {
    offline.remove(host.id)
    let previous = last[host.id]
    var next: [HostTaskID: TaskScope] = [:]
    var changes: [TaskNotice] = []
    for session in sessions where !session.archived {
      let row = HostTask(host: host, session: session, online: true)
      guard next.updateValue(row.scope, forKey: row.id) == nil, let previous,
            previous[row.id] != row.scope else { continue }
      let kind: TaskAlertKind
      switch row.scope {
      case .attention: kind = .attention
      case .failures: kind = .failure
      case .results where previous[row.id] == .active || previous[row.id] == .attention:
        kind = .result
      default: continue
      }
      changes.append(TaskNotice(hostID: host.id, key: row.id, kind: kind, title: session.title))
    }
    last[host.id] = next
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
