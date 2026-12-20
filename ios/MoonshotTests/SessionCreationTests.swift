import XCTest
@testable import Moonshot

@MainActor
final class SessionCreationTests: XCTestCase {
    private let host = HostProfile(name: "Office", user: "tester", pin: "SHA256:fixture",
                                   mode: .lan(wsBaseURL: "ws://office.invalid"))

    private func connected() -> AppStore {
        let store = AppStore(boundTo: host, catalog: AppStore(prepareDevice: false))
        store.activeHost = host
        store.connectionState = .connected(latencyMs: 1, route: .lan("local"))
        return store
    }

    private func result() throws -> SessionRunResult {
        try JSONDecoder().decode(SessionRunResult.self, from: Data(#"{"session_id":"new","run_id":"run"}"#.utf8))
    }

    func testCreatedConversationKeepsHostAndPromptUntilDirectoryIsIndexed() async throws {
        let store = connected()
        store.conversationOwner = UUID()
        store.liveFocus = "previous"
        store.streamingBuffer = "old run"
        store.conversationError = "old error"
        store.loadedEntryLimit = 2000
        let reply = try result()
        let new = try await store.performCreate(agent: .agv, cwd: "/work/Photo Library", model: "model",
                                                prompt: "Hello", displayText: "Hello") { reply }
        XCTAssertTrue(store.connectionState.isConnected)
        XCTAssertEqual(store.hostBinding, host.id)
        XCTAssertNil(store.conversationOwner)
        XCTAssertNil(store.liveFocus)
        XCTAssertNil(store.conversationError)
        XCTAssertEqual(store.loadedEntryLimit, 150)
        XCTAssertTrue(store.streamingBuffer.isEmpty)
        XCTAssertEqual(store.entries.map(\.text), ["Hello"])
        XCTAssertEqual(store.takeCreatedSession(for: new), new)
        XCTAssertNil(store.takeCreatedSession(for: new))
        await store.updateSessionList(archived: false) { _ in [] }
        XCTAssertEqual(store.sessions, [new])
        var indexed = new
        indexed.title = "From the host"
        let native = indexed
        await store.updateSessionList(archived: false) { _ in [native] }
        XCTAssertEqual(store.sessions, [native])
        await store.updateSessionList(archived: false) { _ in [] }
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func testRejectedOrLostCreateNeverResendsOrTakesOverOtherConnection() async throws {
        let store = connected()
        let reply = try result()
        var requests = 0
        do {
            _ = try await store.performCreate(agent: .agv, cwd: "/work", model: nil, prompt: "a", displayText: "a") {
                requests += 1
                store.disconnect()
                return reply
            }
            XCTFail("A late result was applied")
        } catch {}
        do {
            _ = try await store.performCreate(agent: .agv, cwd: "/work", model: nil, prompt: "a", displayText: "a") {
                requests += 1
                return reply
            }
            XCTFail("A disconnected host accepted a task")
        } catch {}
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.activeSession)
    }
}
