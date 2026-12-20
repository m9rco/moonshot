import Foundation

/// A provider and its native session ID form one target within the bound host.
struct WorkspaceArchiveTarget: Codable, Hashable {
    let agent: AgentKind
    let sessionID: String

    enum CodingKeys: String, CodingKey {
        case agent
        case sessionID = "session_id"
    }

    static func valid(_ targets: [Self]) -> Bool {
        Set(targets).count == targets.count && targets.allSatisfy {
            !$0.sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.sessionID.hasPrefix("pending-")
        }
    }
}

struct WorkspaceArchivePreview: Decodable {
    let cwd: String
    let targets: [WorkspaceArchiveTarget]
    let skipped: Int

    func matches(_ directory: String) -> Bool {
        cwd.utf8.elementsEqual(directory.utf8) && skipped >= 0 && skipped <= Int.max - targets.count
            && WorkspaceArchiveTarget.valid(targets)
    }
}

/// A reply must account for the whole batch exactly once. Never infer success
/// from a disappearing row, since the host can have more sessions than the list.
struct WorkspaceArchiveReceipt: Decodable {
    let cwd: String
    let archived: Bool
    let changed: [WorkspaceArchiveTarget]
    let skipped: Int
    let failed: Int

    func matches(cwd directory: String, archived expected: Bool, batch: [WorkspaceArchiveTarget]) -> Bool {
        guard cwd.utf8.elementsEqual(directory.utf8), archived == expected,
              skipped >= 0, failed >= 0, changed.count <= batch.count,
              skipped <= batch.count - changed.count,
              failed == batch.count - changed.count - skipped else { return false }
        let keys = Set(changed)
        return keys.count == changed.count && keys.isSubset(of: Set(batch))
    }
}

struct WorkspaceArchiveResult {
    let changed: [WorkspaceArchiveTarget]
    let skipped: Int
    let failed: Int
    let uncertain: Int
}
