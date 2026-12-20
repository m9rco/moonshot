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
