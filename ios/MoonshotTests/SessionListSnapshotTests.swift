import XCTest
@testable import Moonshot

final class SessionListSnapshotTests: XCTestCase {
    func testAttentionPrioritizesRepliesThenRunningThenQueueWithoutRepeatingRows() {
        let sessions = [
            make("queued", at: 50, queued: 1),
            make("waiting", .waitingInput, at: 1, queued: 3),
            make("idle", at: 60),
            make("working", .running, at: 30, queued: 2),
            make("newest-wait", .waitingInput, at: 20),
        ]
        let list = SessionListSnapshot(sessions: sessions)
        XCTAssertEqual(list.attention.map(\.id), ["newest-wait", "waiting", "working", "queued"])
        XCTAssertEqual(list.remaining.map(\.id), ["idle"])
        XCTAssertEqual(list.waitingCount, 2)
        XCTAssertEqual(list.activeCount, 3)
        XCTAssertTrue(list.groups.isEmpty)
    }

    func testSearchTrimsWhitespaceAndCoversDisplayedMetadata() {
        var session = make("ABC", .waitingInput, agent: .codebuddy, cwd: "/repo/项目")
        session.title = "Design"
        session.preview = "复查文案"
        session.model = "test-model"
        session.source = "workbuddy"
        session.liveFocus = "Preparing release"
        for query in ["  DESign\n", "文案", "项目", "Model", "WorkBuddy", "release", "CodeBuddy", "abc"] {
            let list = SessionListSnapshot(sessions: [session], search: query)
            XCTAssertEqual(list.attention, [session], "Query \(query)")
        }
        XCTAssertFalse(SessionListSnapshot(sessions: [session], search: "  \n").hasSearch)
        XCTAssertTrue(SessionListSnapshot(sessions: [session], search: "missing").isEmpty)
    }

    func testFilterMaintainsHostCountsAndSeparatesSameIDFromDifferentProviders() {
        let sessions = [make("shared", .running), make("shared", .waitingInput, agent: .agv)]
        let list = SessionListSnapshot(sessions: sessions, scope: .recent(.codex))
        XCTAssertEqual(list.attention, [sessions[0]])
        XCTAssertEqual(list.waitingCount, 0)
        XCTAssertEqual(list.activeCount, 2)
        XCTAssertEqual(list.counts, [.codex: 1, .antigravity: 1])
        XCTAssertNotEqual(sessions[0].sessionListID, sessions[1].sessionListID)
    }

    func testBrandFiltersSeparateWorkBuddyHistoryFromCodeBuddy() {
        var work = make("history", agent: .codebuddy)
        work.source = "workbuddy"
        let code = make("live", .running, agent: .codebuddy)
        let list = SessionListSnapshot(sessions: [work, code], scope: .recent(.workbuddy))
        XCTAssertEqual(list.remaining, [work])
        XCTAssertTrue(list.attention.isEmpty)
        XCTAssertEqual(list.counts, [.workbuddy: 1, .codebuddy: 1])
        XCTAssertEqual(list.activeCount, 1)
        let codeOnly = SessionListSnapshot(sessions: [work, code], scope: .recent(.codebuddy))
        XCTAssertEqual(codeOnly.attention, [code])
        XCTAssertTrue(codeOnly.remaining.isEmpty)
    }

    func testWorkspaceGroupsUseFullPathKeepEmptyPathAndSortByLatestUpdate() {
        let sessions = [
            make("old", at: 1, cwd: "/a/team/repo"),
            make("other", at: 30, cwd: "/b/team/repo"),
            make("new", at: 20, cwd: "/a/team/repo"),
            make("none", at: 5, cwd: "  "),
            make("windows", at: 10, cwd: #"C:\lab\app"#),
            make("working", .running, at: 99, cwd: "/b/team/repo"),
        ]
        let list = SessionListSnapshot(sessions: sessions, groupByWorkspace: true)
        XCTAssertEqual(list.groups.map(\.id), ["/b/team/repo", "/a/team/repo", #"C:\lab\app"#, ""])
        XCTAssertEqual(list.groups.map(\.label), ["/b/team/repo", "/a/team/repo", "lab/app", "未指定目录"])
        XCTAssertEqual(list.groups.flatMap(\.sessions).map(\.id), ["other", "new", "old", "windows", "none"])
    }

    func testArchiveSearchKeepsArchivedStateOutOfLiveSections() {
        var archived = make("archived", .waitingInput, agent: .agv)
        archived.archived = true
        let list = SessionListSnapshot(
            sessions: [make("live", .running)], archived: [archived, make("other")],
            scope: .archived, search: "AGV", groupByWorkspace: true
        )
        XCTAssertEqual(list.remaining, [archived])
        XCTAssertTrue(list.attention.isEmpty)
        XCTAssertTrue(list.groups.isEmpty)
        XCTAssertEqual(list.waitingCount, 0)
        XCTAssertEqual(list.activeCount, 1)
    }

    private func make(
        _ id: String,
        _ status: SessionStatus = .idle,
        agent: AgentKind = .codex,
        at timestamp: Int64 = 0,
        queued: Int = 0,
        cwd: String = ""
    ) -> AgentSession {
        AgentSession(
            id: id, agent: agent, title: "", preview: "", cwd: cwd, status: status,
            model: nil, updatedAtMs: timestamp, messageCount: 0, controllable: true,
            controlHint: nil, queuedCount: queued
        )
    }
}
