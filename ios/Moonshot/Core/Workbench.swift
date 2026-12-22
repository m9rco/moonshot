import Foundation

/// Keep only a typed local identifier in preferences. Endpoints, keys and session
/// text remain in the owning module and get resolved again after a profile edit.
enum WorkbenchTarget: Identifiable, Hashable {
  case ai(HostProfile)
  case terminal(ClientProfile)

  var id: String {
    switch self {
    case .ai(let host): return "ai/\(host.id)"
    case .terminal(let client): return "terminal/\(client.id)"
    }
  }

  var name: String {
    switch self {
    case .ai(let host): return host.name
    case .terminal(let client): return client.name
    }
  }

  var detail: String {
    switch self {
    case .ai(let host): return "AI 会话 · \(host.user)"
    case .terminal(let client): return "终端 · \(client.user)"
    }
  }
}

/// Unified entry shown in Workbench "我的主机": either a linked AI + terminal machine card
/// or an unlinked standalone AI / terminal host.
enum WorkbenchEntry: Identifiable, Hashable {
  case machine(ai: HostProfile, terminal: ClientProfile)
  case ai(HostProfile)
  case terminal(ClientProfile)

  var id: String {
    switch self {
    case .machine(let ai, _): return "machine/\(ai.id)"
    case .ai(let host): return "ai/\(host.id)"
    case .terminal(let client): return "terminal/\(client.id)"
    }
  }

  var name: String {
    switch self {
    case .machine(let ai, _): return ai.name
    case .ai(let host): return host.name
    case .terminal(let client): return client.name
    }
  }

  var detail: String {
    switch self {
    case .machine(let ai, let terminal): return "AI 会话 · 终端 · \(ai.user.isEmpty ? terminal.user : ai.user)"
    case .ai(let host): return "AI 会话 · \(host.user)"
    case .terminal(let client): return "终端 · \(client.user)"
    }
  }
}

struct Workbench {
  let targets: [WorkbenchTarget]
  let pinned: Set<String>
  let entries: [WorkbenchEntry]
  let pinnedEntries: Set<String>

  /// AI hosts and terminal hosts share one recency order (most recently connected first),
  /// then pinned targets move to the top. Ties keep AI hosts before terminals.
  init(
    hosts: [HostProfile],
    clients: [ClientProfile],
    pins: String,
    recents: [UUID: Date] = [:],
    links: [UUID: UUID] = [:]
  ) {
    let saved = Set(pins.split(separator: ",").map(String.init))
    let dated = hosts.map { (WorkbenchTarget.ai($0), $0.lastConnectedAt) }
      + clients.map { (WorkbenchTarget.terminal($0), recents[$0.id]) }
    let all = dated.enumerated().sorted { a, b in
      let left = a.element.1 ?? .distantPast
      let right = b.element.1 ?? .distantPast
      return left != right ? left > right : a.offset < b.offset
    }.map(\.element.0)
    pinned = saved.intersection(all.map(\.id))
    targets = all.enumerated().sorted { a, b in
      let left = saved.contains(a.element.id)
      let right = saved.contains(b.element.id)
      return left != right ? left : a.offset < b.offset
    }.map(\.element)

    let clientsByID = Dictionary(uniqueKeysWithValues: clients.map { ($0.id, $0) })
    var linkedTerminalIDs = Set<UUID>()
    var rawEntries: [(WorkbenchEntry, Date?)] = []
    for host in hosts {
      if let termID = links[host.id], let client = clientsByID[termID], linkedTerminalIDs.insert(termID).inserted {
        let combinedDate: Date?
        switch (host.lastConnectedAt, recents[client.id]) {
        case let (a?, b?): combinedDate = max(a, b)
        case let (a?, nil): combinedDate = a
        case let (nil, b?): combinedDate = b
        case (nil, nil): combinedDate = nil
        }
        rawEntries.append((.machine(ai: host, terminal: client), combinedDate))
      } else {
        rawEntries.append((.ai(host), host.lastConnectedAt))
      }
    }
    for client in clients where !linkedTerminalIDs.contains(client.id) {
      rawEntries.append((.terminal(client), recents[client.id]))
    }

    let orderedEntries = rawEntries.enumerated().sorted { a, b in
      let left = a.element.1 ?? .distantPast
      let right = b.element.1 ?? .distantPast
      return left != right ? left > right : a.offset < b.offset
    }.map(\.element.0)
    pinnedEntries = saved.intersection(orderedEntries.map(\.id))
    entries = orderedEntries.enumerated().sorted { a, b in
      let left = saved.contains(a.element.id)
      let right = saved.contains(b.element.id)
      return left != right ? left : a.offset < b.offset
    }.map(\.element)
  }

  static func terminalStatus(live: Bool, recent: TerminalRecent?, now: Date = Date()) -> String {
    if live { return "已连接" }
    guard let recent else { return "未连接" }
    return "上次 " + relative(recent.connectedAt, now: now)
  }

  static func terminalDetail(_ client: ClientProfile, recent: TerminalRecent?, live: Bool, now: Date = Date()) -> String {
    guard live || recent != nil else { return "终端 · \(client.user)" }
    var parts = ["终端", terminalStatus(live: live, recent: recent, now: now)]
    if let name = recent?.session?.name, !name.isEmpty { parts.append(name) }
    return parts.joined(separator: " · ")
  }

  static func relative(_ date: Date, now: Date = Date()) -> String {
    if abs(now.timeIntervalSince(date)) < 60 { return "刚刚" }
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = Locale(identifier: "zh_Hans")
    formatter.unitsStyle = .short
    return formatter.localizedString(for: date, relativeTo: now)
  }

  static func shortPin(_ pin: String) -> String {
    let body = pin.hasPrefix("SHA256:") ? String(pin.dropFirst(7)) : pin
    return body.count > 8 ? "SHA256:\(body.prefix(8))…" : pin
  }

  /// Runs `operation`, cancelling it (and throwing) after `seconds`.
  static func withTimeout<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
      group.addTask { try await operation() }
      group.addTask {
        try await Task.sleep(for: .seconds(seconds))
        throw CancellationError()
      }
      defer { group.cancelAll() }
      guard let first = try await group.next() else { throw CancellationError() }
      return first
    }
  }

  func toggling(_ target: WorkbenchTarget) -> String {
    pinned.symmetricDifference([target.id]).sorted().joined(separator: ",")
  }

  func togglingEntry(_ entry: WorkbenchEntry) -> String {
    pinnedEntries.symmetricDifference([entry.id]).sorted().joined(separator: ",")
  }

  static func projects(workspaces: [String], sessions: [AgentSession]) -> [String] {
    var seen = Set<String>()
    return (workspaces + sessions.map(\.cwd)).filter {
      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0).inserted
    }
  }
}
