import Foundation

/// Derive one consistent set of sections and counts for each list update.
struct SessionListSnapshot {
    enum Scope: Hashable {
        case recent(AgentBrand?)
        case archived

        var brand: AgentBrand? {
            if case let .recent(brand) = self { return brand }
            return nil
        }
    }

    struct WorkspaceGroup: Identifiable {
        let id: String
        let label: String
        let sessions: [AgentSession]
    }

    let attention: [AgentSession]
    let remaining: [AgentSession]
    let groups: [WorkspaceGroup]
    let counts: [AgentBrand: Int]
    let waitingCount: Int
    let activeCount: Int
    let hasSearch: Bool

    var isEmpty: Bool { attention.isEmpty && remaining.isEmpty }

    init(
        sessions: [AgentSession],
        archived: [AgentSession] = [],
        scope: Scope = .recent(nil),
        search: String = "",
        groupByWorkspace: Bool = false
    ) {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        hasSearch = !query.isEmpty
        var counts: [AgentBrand: Int] = [:]
        var attention: [AgentSession] = []
        var remaining: [AgentSession] = []
        var activeCount = 0
        var waitingCount = 0

        for session in sessions {
            // Keep the polling cadence and agent totals independent of the current filter.
            let brand = session.brand
            counts[brand, default: 0] += 1
            if session.status == .waitingInput || session.status == .running {
                activeCount += 1
            }
            guard case let .recent(filter) = scope,
                  filter == nil || brand == filter,
                  session.matchesSessionQuery(query) else { continue }
            if session.status == .waitingInput { waitingCount += 1 }
            if session.status == .waitingInput || session.status == .running || session.queuedCount > 0 {
                attention.append(session)
            } else {
                remaining.append(session)
            }
        }
        if scope == .archived {
            remaining = archived.filter { $0.matchesSessionQuery(query) }
        }
        self.counts = counts
        self.activeCount = activeCount
        self.waitingCount = waitingCount
        self.attention = attention.sorted {
            if $0.attentionPriority != $1.attentionPriority {
                return $0.attentionPriority < $1.attentionPriority
            }
            return $0.updatedAtMs > $1.updatedAtMs
        }
        self.remaining = remaining

        if groupByWorkspace && scope != .archived {
            let byPath = Dictionary(grouping: remaining) { session in
                session.cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : session.cwd
            }
            let labels = byPath.mapValues { $0[0].shortCwd }
            let labelCounts = labels.values.reduce(into: [String: Int]()) { counts, label in
                counts[label, default: 0] += 1
            }
            groups = byPath.map { path, sessions in
                let shortLabel = labels[path] ?? path
                let label = labelCounts[shortLabel] == 1 ? shortLabel : path
                return WorkspaceGroup(
                    id: path,
                    label: path.isEmpty ? "未指定目录" : label,
                    sessions: sessions.sorted { $0.updatedAtMs > $1.updatedAtMs }
                )
            }.sorted {
                let left = $0.sessions[0].updatedAtMs
                let right = $1.sessions[0].updatedAtMs
                return left == right ? $0.id < $1.id : left > right
            }
        } else {
            groups = []
        }
    }
}

extension AgentSession {
    /// Different providers can issue the same session ID.
    var sessionListID: String { "\(agent.rawValue):\(id)" }

    fileprivate var attentionPriority: Int {
        switch status {
        case .waitingInput: return 0
        case .running: return 1
        default: return 2
        }
    }

    fileprivate func matchesSessionQuery(_ query: String) -> Bool {
        query.isEmpty
            || title.localizedCaseInsensitiveContains(query)
            || preview.localizedCaseInsensitiveContains(query)
            || cwd.localizedCaseInsensitiveContains(query)
            || model?.localizedCaseInsensitiveContains(query) == true
            || liveFocus?.localizedCaseInsensitiveContains(query) == true
            || agent.displayName.localizedCaseInsensitiveContains(query)
            || agent.shortBadge.localizedCaseInsensitiveContains(query)
            || source?.localizedCaseInsensitiveContains(query) == true
            || id.localizedCaseInsensitiveContains(query)
    }
}
