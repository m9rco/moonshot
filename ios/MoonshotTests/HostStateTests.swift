import XCTest
@testable import Moonshot

@MainActor
final class HostStateTests: XCTestCase {
    private func host() -> HostProfile {
        HostProfile(name: "Work", user: "tester", pin: "SHA256:test", mode: .lan(wsBaseURL: "ws://example.invalid"))
    }

    private func session(_ title: String, archived: Bool = false) -> AgentSession {
        AgentSession(
            id: "shared", agent: .codex, title: title, preview: "", cwd: "/work",
            status: .idle, model: nil, updatedAtMs: 10, messageCount: 0,
            controllable: true, controlHint: nil, archived: archived
        )
    }

    func testMoveKeepsDraftAndBindingAndRejectsOlderSnapshot() async throws {
        let profile = host(), first = session("Before")
        let store = AppStore(boundTo: profile, catalog: AppStore(prepareDevice: false))
        store.activeHost = profile
        store.connectionState = .connected(latencyMs: 1, route: .lan("loopback"))
        store.sessions = [first]
        store.activeSession = first
        let draft = store.draft(for: first)
        draft.text = "Unsent"
        var moved = first
        moved.cwd = "/other/Photo Library"
        await store.updateSessionList(archived: false) { _ in
            try await store.performMove(first, to: moved.cwd, on: profile.id) { moved }
            return [first]
        }
        XCTAssertEqual(store.sessions, [moved])
        XCTAssertEqual(store.activeSession, moved)
        XCTAssertEqual(store.draft(for: moved).text, "Unsent")
        XCTAssertTrue(store.workspaces.contains(moved.cwd))
        do {
            try await store.performMove(first, to: "/unexpected", on: profile.id) {
                XCTFail("A stale move must not leave the phone")
                return moved
            }
            XCTFail("Missing stale-path rejection")
        } catch {}
    }

    func testMoveDoesNotApplyUnconfirmedOrDisconnectedReplies() async {
        let profile = host(), original = session("Original")
        let store = AppStore(boundTo: profile, catalog: AppStore(prepareDevice: false))
        store.activeHost = profile
        store.connectionState = .connected(latencyMs: 1, route: .lan("loopback"))
        store.sessions = [original]
        for pass in 0...3 {
            do {
                try await store.performMove(original, to: "/new", on: pass == 0 ? UUID() : profile.id) {
                    if pass == 0 { XCTFail("Host mismatch") }
                    if pass == 1 { throw URLError(.cannotConnectToHost) }
                    if pass == 2 { return original }
                    store.disconnect()
                    var changed = original
                    changed.cwd = "/new"
                    return changed
                }
                XCTFail("Unverified response accepted")
            } catch {}
            XCTAssertEqual(store.sessions, pass == 3 ? [] : [original])
            XCTAssertTrue(store.workspaces.isEmpty)
        }
    }

    func testMoveRequiresIdleNativeSession() {
        var value = session("Ready")
        XCTAssertNil(value.moveRestriction)
        value.queuedCount = 1
        XCTAssertNotNil(value.moveRestriction)
        value.queuedCount = 0
        for state in [SessionStatus.running, .waitingInput] {
            value.status = state
            XCTAssertNotNil(value.moveRestriction)
        }
        XCTAssertNotNil(session("Archived", archived: true).moveRestriction)
    }

    func testSessionSettingsAreScopedToHostEvenForMatchingSessionIDs() {
        let store = AppStore(prepareDevice: false)
        let first = host()
        let item = session("Same ID")
        store.activeHost = first
        store.setModelOverride("example-model", for: item)
        store.setEffortOverride("medium", for: item)
        store.setPermissionModeOverride("read-only", for: item)
        let key = store.modelKey(for: item)

        store.activeHost = host()
        XCTAssertNotEqual(store.modelKey(for: item), key)
        XCTAssertNil(store.effectiveModel(for: item))
        XCTAssertNil(store.effectiveEffort(for: item))
        XCTAssertNil(store.effectivePermissionMode(for: item))

        store.activeHost = first
        XCTAssertEqual(store.effectiveModel(for: item), "example-model")
        XCTAssertEqual(store.effectiveEffort(for: item), "medium")
        XCTAssertEqual(store.effectivePermissionMode(for: item), "read-only")
    }

    func testLateListCannotOverwriteAReconnectedHost() async {
        let store = AppStore(prepareDevice: false)
        let sameHost = host()
        store.activeHost = sameHost
        store.connectionState = .connected(latencyMs: 2, route: .lan("old"))
        await store.updateSessionList(archived: false) { _ in
            store.disconnect()
            store.activeHost = sameHost
            store.connectionState = .connected(latencyMs: 1, route: .lan("new"))
            store.sessions = [session("New data")]
            return [session("Stale data")]
        }
        XCTAssertEqual(store.sessions.map(\.title), ["New data"])
    }

    func testLateArchiveErrorLeavesOtherHostsLoadInProgress() async {
        let store = AppStore(prepareDevice: false)
        store.activeHost = host()
        store.connectionState = .connected(latencyMs: 1, route: .lan("first"))
        await store.updateSessionList(archived: true) { _ in
            XCTAssertTrue(store.isLoadingArchived)
            store.disconnect()
            store.activeHost = host()
            store.connectionState = .connected(latencyMs: 1, route: .lan("second"))
            store.isLoadingArchived = true
            throw URLError(.networkConnectionLost)
        }
        XCTAssertTrue(store.isLoadingArchived)
        XCTAssertNil(store.alertMessage)
    }

    func testDisconnectClearsVisibleHostAndConversation() async {
        let store = AppStore(prepareDevice: false)
        store.activeHost = host()
        store.connectionState = .connected(latencyMs: 1, route: .lan("first"))
        store.sessions = [session("Active")]
        store.workspaces = ["/work"]
        store.activeSession = store.sessions.first
        store.streamingBuffer = "In progress"
        store.isLoadingConversation = true
        await store.updateSessionList(archived: true) { _ in
            [session("Active"), session("Archived", archived: true)]
        }
        XCTAssertEqual(store.archivedSessions.map(\.title), ["Archived"])
        XCTAssertFalse(store.isLoadingArchived)

        store.disconnect()
        XCTAssertEqual(store.connectionState, .disconnected)
        XCTAssertNil(store.activeHost)
        XCTAssertNil(store.activeSession)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.archivedSessions.isEmpty)
        XCTAssertTrue(store.workspaces.isEmpty)
        XCTAssertTrue(store.streamingBuffer.isEmpty)
        XCTAssertFalse(store.isLoadingConversation)
    }
}
