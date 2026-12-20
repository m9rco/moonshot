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

struct Workbench {
  let targets: [WorkbenchTarget]
  let pinned: Set<String>

  init(hosts: [HostProfile], clients: [ClientProfile], pins: String) {
    let saved = Set(pins.split(separator: ",").map(String.init))
    let orderedHosts = hosts.sorted { ($0.lastConnectedAt ?? .distantPast) > ($1.lastConnectedAt ?? .distantPast) }
    let all = orderedHosts.map(WorkbenchTarget.ai) + clients.map(WorkbenchTarget.terminal)
    pinned = saved.intersection(all.map(\.id))
    targets = all.sorted { saved.contains($0.id) && !saved.contains($1.id) }
  }

  func toggling(_ target: WorkbenchTarget) -> String {
    pinned.symmetricDifference([target.id]).sorted().joined(separator: ",")
  }

  static func projects(workspaces: [String], sessions: [AgentSession]) -> [String] {
    var seen = Set<String>()
    return (workspaces + sessions.map(\.cwd)).filter {
      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0).inserted
    }
  }
}
