import XCTest
@testable import Moonshot

@MainActor
final class WorkspaceArchiveTests: XCTestCase {
    private let path = "/fixture/Project A"

    private func connected() -> (AppStore, UUID) {
        let host = HostProfile(name: "Host", user: "test", pin: "SHA256:fixture", mode: .lan(wsBaseURL: "ws://test.invalid"))
        let store = AppStore(boundTo: host, catalog: AppStore(prepareDevice: false))
        store.activeHost = host
        store.connectionState = .connected(latencyMs: 1, route: .lan("test"))
        return (store, host.id)
    }

    private func target(_ id: String, agent: AgentKind = .codex) -> WorkspaceArchiveTarget {
        WorkspaceArchiveTarget(agent: agent, sessionID: id)
    }

    private func row(_ key: WorkspaceArchiveTarget, archived: Bool = false) -> AgentSession {
        AgentSession(id: key.sessionID, agent: key.agent, title: key.sessionID, preview: "", cwd: path,
                     status: .idle, model: nil, updatedAtMs: 1, messageCount: 2, controllable: true,
                     controlHint: nil, archived: archived)
    }

    private func receipt(_ changed: [WorkspaceArchiveTarget], archived: Bool = true,
                         skipped: Int = 0, failed: Int = 0) -> WorkspaceArchiveReceipt {
        WorkspaceArchiveReceipt(cwd: path, archived: archived, changed: changed, skipped: skipped, failed: failed)
    }

    func testPreviewRejectsWrongWorkspaceAndRepeatedTargets() throws {
        let data = Data(#"{"cwd":"/fixture/Project A","targets":[{"agent":"codex","session_id":"id"}],"skipped":2}"#.utf8)
        let preview = try JSONDecoder().decode(WorkspaceArchivePreview.self, from: data)
        XCTAssertTrue(preview.matches(path))
        XCTAssertEqual(preview.targets, [target("id")])
        XCTAssertFalse(preview.matches(path + "/sub"))
        XCTAssertFalse(WorkspaceArchivePreview(cwd: path, targets: preview.targets + preview.targets, skipped: 0).matches(path))
        XCTAssertFalse(WorkspaceArchivePreview(cwd: path, targets: [target("pending-123")], skipped: 0).matches(path))
        XCTAssertFalse(WorkspaceArchivePreview(cwd: path, targets: [], skipped: -1).matches(path))
    }

    func testConfirmedArchiveAndUndoIsolateProvidersHiddenRowsAndOlderReads() async {
        let (store, hostID) = connected()
        let key = target("same")
        let idle = row(key)
        var busy = row(target("same", agent: .agv))
        busy.status = .running
        busy.queuedCount = 2
        let previous = row(target("previous"), archived: true)
        store.sessions = [idle, busy]
        store.archivedSessions = [previous]
        store.activeSession = idle
        store.draft(for: idle).text = "keep me"
        var syncCount = 0
        store.onListSync = { syncCount += 1 }
        let targets = [key, target("hidden"), target("same", agent: .agv), target("failed")]
        await store.updateSessionList(archived: false) { _ in
            await store.updateSessionList(archived: true) { _ in
                let result = await store.performWorkspaceArchive(cwd: self.path, targets: targets, archived: true, on: hostID) { _ in
                    self.receipt([key, self.target("hidden")], skipped: 1, failed: 1)
                }
                XCTAssertEqual(result.changed, Array(targets.prefix(2)))
                XCTAssertEqual(result.skipped, 1)
                XCTAssertEqual(result.failed, 1)
                XCTAssertEqual(result.uncertain, 0)
                return [previous]
            }
            return [idle, busy]
        }
        XCTAssertFalse(store.isLoadingArchived)
        XCTAssertEqual(store.sessions, [busy])
        XCTAssertEqual(Set(store.archivedSessions), [previous, row(key, archived: true)])
        XCTAssertEqual(store.activeSession?.archived, true)
        XCTAssertNil(store.recentlyArchivedSession)
        XCTAssertEqual(syncCount, 0)
        let undo = await store.performWorkspaceArchive(cwd: path, targets: [key, target("hidden")], archived: false, on: hostID) {
            self.receipt($0, archived: false)
        }
        XCTAssertEqual(undo.changed.count, 2)
        XCTAssertEqual(store.archivedSessions, [previous])
        XCTAssertEqual(Set(store.sessions), [idle, busy])
        XCTAssertEqual(store.activeSession, idle)
        XCTAssertEqual(store.draft(for: idle).text, "keep me")
        XCTAssertEqual(syncCount, 0)
    }

    func testUncertainBatchStopsWithoutRetryAndKeepsEarlierReceipts() async {
        let (store, hostID) = connected()
        let keys = (1...35).map { target(String($0)) }
        store.sessions = keys.map { row($0) }
        var sizes = [Int]()
        let result = await store.performWorkspaceArchive(cwd: path, targets: keys, archived: true, on: hostID) { batch in
            sizes.append(batch.count)
            if sizes.count == 2 { throw URLError(.timedOut) }
            return self.receipt(batch)
        }
        XCTAssertEqual(sizes, [16, 16])
        XCTAssertEqual(result.changed, Array(keys.prefix(16)))
        XCTAssertEqual(result.uncertain, 19)
        XCTAssertEqual(store.sessions.count, 19)
        XCTAssertTrue(store.archivedSessions.allSatisfy(\.archived))
        XCTAssertEqual(store.archivedSessions.count, 16)
    }

    func testInvalidBatchOrReplyNeverUpdatesRows() async {
        let (store, hostID) = connected()
        let a = target("A"), b = target("B")
        let original = [row(a), row(b)]
        store.sessions = original
        let malformed = [
            receipt([a, a]), receipt([a, target("B", agent: .codebuddy)]), receipt([a]),
            receipt([], skipped: Int.max, failed: 1), receipt([a, b], archived: false),
            WorkspaceArchiveReceipt(cwd: path + "/sub", archived: true, changed: [a, b], skipped: 0, failed: 0)
        ]
        for bad in malformed {
            let result = await store.performWorkspaceArchive(cwd: path, targets: [a, b], archived: true, on: hostID) { _ in bad }
            XCTAssertEqual(result.uncertain, 2)
            XCTAssertTrue(result.changed.isEmpty)
        }
        for (host, targets) in [(hostID, [a, a]), (UUID(), [a, b])] {
            let result = await store.performWorkspaceArchive(cwd: path, targets: targets, archived: true, on: host) {
                XCTFail("Invalid request sent")
                return self.receipt($0)
            }
            XCTAssertTrue(result.changed.isEmpty)
        }
        XCTAssertEqual(store.sessions, original)
        XCTAssertTrue(store.archivedSessions.isEmpty)
    }

    func testReplyFromEarlierConnectionCannotAlterNewState() async {
        let (store, hostID) = connected()
        let keys = (1...17).map { target(String($0)) }
        let latest = row(keys[16])
        let originalHost = store.activeHost
        let result = await store.performWorkspaceArchive(cwd: path, targets: keys, archived: true, on: hostID) { batch in
            if batch.count == 1 {
                store.disconnect()
                store.activeHost = originalHost
                store.connectionState = .connected(latencyMs: 1, route: .lan("replacement"))
                store.sessions = [latest]
            }
            return self.receipt(batch)
        }
        XCTAssertEqual(result.changed, Array(keys.prefix(16)))
        XCTAssertEqual(result.uncertain, 1)
        XCTAssertEqual(store.sessions, [latest])
        XCTAssertTrue(store.archivedSessions.isEmpty)
    }
}
