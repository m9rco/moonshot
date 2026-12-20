import XCTest
@testable import Moonshot

final class WorkspaceDragTests: XCTestCase {
    private func row(_ path: String, agent: AgentKind = .codex) -> AgentSession {
        AgentSession(id: "private-id", agent: agent, title: "private-title", preview: "private-message",
                     cwd: path, status: .idle, model: nil, updatedAtMs: 1, messageCount: 1,
                     controllable: true, controlHint: nil,
                     source: agent == .codebuddy ? "workbuddy" : "codex")
    }

    func testTicketIsOpaqueAndScopedToExactHostSourceAndProvider() throws {
        let host = UUID(), scope = UUID()
        let source = row("/source/workspace")
        let ticket = WorkspaceTicket(source, hostID: host, scope: scope)
        let encoded = try JSONEncoder().encode(ticket)
        for content in [source.cwd, source.title, source.preview, source.id, host.uuidString] {
            XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(content))
        }
        let restored = try JSONDecoder().decode(WorkspaceTicket.self, from: encoded)
        func match(hostID: UUID = host, identity: UUID = scope, target: String = "/target/workspace",
                   rows: [AgentSession] = [source]) -> AgentSession? {
            restored.resolve(in: rows, hostID: hostID, scope: identity, destination: target)
        }
        XCTAssertEqual(match(), source)
        XCTAssertNil(match(hostID: UUID()))
        XCTAssertNil(match(identity: UUID()))
        XCTAssertNil(match(target: ""))
        XCTAssertNil(match(target: source.cwd))
        XCTAssertNil(match(rows: [row("/another/workspace")]))
        XCTAssertNil(match(rows: [row(source.cwd, agent: .codebuddy)]))
        XCTAssertNil(match(rows: []))
        var changed = source
        changed.queuedCount = 1
        XCTAssertNil(match(rows: [changed]))
        changed.queuedCount = 0
        changed.status = .running
        XCTAssertNil(match(rows: [changed]))
        changed.status = .waitingInput
        XCTAssertNil(match(rows: [changed]))
        changed.status = .idle
        changed.archived = true
        XCTAssertNil(match(rows: [changed]))
    }
}
