import XCTest
@testable import Moonshot

@MainActor
final class TaskCenterTests: XCTestCase {
  private func host(_ name: String) -> HostProfile {
    HostProfile(name: name, user: "test", pin: "SHA256:\(name)", mode: .lan(wsBaseURL: "ws://\(name).invalid"))
  }

  private func session(_ status: SessionStatus, agent: AgentKind = .codex, queued: Int = 0) -> AgentSession {
    AgentSession(id: "same", agent: agent, title: "task", preview: "preview", cwd: "/work",
                 status: status, model: nil, updatedAtMs: 1, messageCount: 1,
                 controllable: true, controlHint: nil, queuedCount: queued)
  }

  func testIndependentConnectionsAndLateSnapshots() async throws {
    let suite = "TaskCenterTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let catalog = AppStore(prepareDevice: false)
    let a = host("home"), b = host("office")
    catalog.hosts = [a, b]
    let center = TaskCenter(defaults: defaults)
    center.synchronize(with: catalog)
    XCTAssertTrue(center.selected.isEmpty)
    center.setSelection([a.id, b.id])
    let first = try XCTUnwrap(center.worker(a.id))
    let second = try XCTUnwrap(center.worker(b.id))
    XCTAssertFalse(first === second)
    for (worker, target) in [(first, a), (second, b)] {
      worker.activeHost = target
      worker.connectionState = .connected(latencyMs: 1, route: .lan("fake"))
      await worker.updateSessionList(archived: false) { _ in
        [session(.running), session(.idle, agent: .agv), session(.running)]
      }
    }
    center.focus(a.id)
    center.focus(b.id)
    XCTAssertTrue(center.online(a.id))
    XCTAssertEqual(Set(center.rows.map(\.id)).count, 4)
    XCTAssertEqual(center.rows.count, 4)
    XCTAssertEqual(center.rows.filter { $0.matches("office") }.count, 2)
    await first.updateSessionList(archived: false) { _ in
      await first.updateSessionList(archived: false) { _ in [session(.waitingInput)] }
      return [session(.error)]
    }
    XCTAssertEqual(first.sessions.first?.status, .waitingInput)
    XCTAssertEqual(center.history.notices.map(\.kind), [.attention])
    first.connectionState = .failed("offline")
    XCTAssertTrue(center.online(b.id))
    XCTAssertFalse(center.online(a.id))
    XCTAssertEqual(center.rows.filter { !$0.online }.count, 1)
    XCTAssertEqual(center.history.unread, 2)
    catalog.hosts = [b]
    center.synchronize(with: catalog)
    XCTAssertNil(center.worker(a.id))
    XCTAssertTrue(first.sessions.isEmpty)
    XCTAssertTrue(center.history.notices.isEmpty)
    XCTAssertEqual(center.history.unread, 0)
    XCTAssertEqual(TaskCenter(defaults: defaults).selected, [b.id])
    await first.connect(to: a)
    XCTAssertNil(first.activeHost)
    await second.connect(to: a)
    XCTAssertEqual(second.activeHost?.id, b.id)
    center.setSelection([])
    XCTAssertFalse(center.online(b.id))
    XCTAssertTrue(center.rows.isEmpty)
  }

  func testStatusChangesAvoidAlertFloodsAndFalseCompletions() {
    var history = TaskHistory()
    let a = host("home"), b = host("office")
    XCTAssertTrue(history.observe(a, sessions: [session(.running)]).isEmpty)
    XCTAssertTrue(history.observe(b, sessions: [session(.waitingInput)]).isEmpty)
    XCTAssertTrue(history.observe(a, sessions: [session(.idle, queued: 1)]).isEmpty)
    XCTAssertEqual(history.observe(a, sessions: [session(.idle)]).map(\.kind), [.result])
    XCTAssertTrue(history.observe(a, sessions: [session(.idle)]).isEmpty)
    XCTAssertEqual(history.observe(b, sessions: [session(.error)]).map(\.kind), [.failure])
    XCTAssertEqual(history.disconnected(b.id).count, 1)
    XCTAssertTrue(history.disconnected(b.id).isEmpty)
    XCTAssertTrue(history.observe(b, sessions: []).isEmpty)
    XCTAssertEqual(history.disconnected(b.id).count, 1)
    history.markRead()
    XCTAssertTrue(history.observe(b, sessions: [session(.idle)]).isEmpty)
    XCTAssertEqual(history.unread, 0)
    for _ in 0..<110 {
      _ = history.observe(a, sessions: [session(.running)])
      _ = history.observe(a, sessions: [session(.error)])
    }
    XCTAssertEqual(history.notices.count, 100)
    XCTAssertEqual(history.unread, 100)
  }

  func testOldHostAndDesktopInteractionsCannotUsePhoneReply() throws {
    func load(_ kind: String, desktop: Bool, token: Bool = true) throws -> SessionDetail {
      let object: [String: Any] = [
        "session": try JSONSerialization.jsonObject(with: JSONEncoder().encode(session(.waitingInput))),
        "entries": [], "reply_token": token ? "revision" : NSNull() as Any,
        "pending_interaction": ["kind":kind, "title":"Review", "pending":true, "requires_desktop":desktop]
      ]
      return try JSONDecoder().decode(SessionDetail.self, from: JSONSerialization.data(withJSONObject: object))
    }
    XCTAssertFalse(try load("desktop_approval", desktop: false).allowsTaskReply)
    XCTAssertFalse(try load("question", desktop: true).allowsTaskReply)
    XCTAssertFalse(try load("plan_review", desktop: false, token: false).allowsTaskReply)
    var detail = try load("plan_review", desktop: false)
    XCTAssertTrue(detail.allowsTaskReply)
    detail.session.controllable = false
    XCTAssertFalse(detail.allowsTaskReply)
    detail.session.controllable = true
    detail.session.status = .idle
    XCTAssertFalse(detail.allowsTaskReply)
  }

  func testDraftIsolationByHostProviderAndSession() {
    let store = AppStore(prepareDevice: false)
    let a = host("a")
    store.activeHost = a
    let task = session(.running)
    let draft = store.draft(for: task)
    draft.text = "A"
    XCTAssertTrue(store.draft(for: session(.idle, agent: .agv)).empty)
    store.activeHost = host("b")
    XCTAssertTrue(store.draft(for: task).empty)
    store.activeHost = a
    XCTAssertEqual(store.draft(for: session(.idle)).text, "A")
  }

  func testStagePrioritizesConnectionThenApprovalThenStreamAndActiveSteps() {
    let running = session(.running)
    let tool = TranscriptEntry(id: "4", kind: .toolCall, text: "", toolName: "git", toolArgs: nil,
                               toolOutput: nil, status: nil, timestampMs: 1, model: nil)
    let steps = [TaskStep(title: "运行测试", status: "in_progress")]
    XCTAssertEqual(RunStage(session: running, connected: true, last: tool).title, "正在使用 git")
    XCTAssertEqual(RunStage(session: running, connected: true, steps: steps, last: tool).title, "运行测试")
    XCTAssertEqual(RunStage(session: running, connected: true, steps: steps, streaming: true).title, "正在生成回复")
    XCTAssertFalse(RunStage(session: running, connected: false, streaming: true).moving)
    XCTAssertFalse(RunStage(session: session(.idle), connected: true).moving)
    XCTAssertFalse(RunStage(session: session(.error), connected: true).moving)
    let review = RunStage(session: session(.waitingInput), connected: true, streaming: true)
    XCTAssertEqual(review.title, "等待确认或回复")
    XCTAssertFalse(review.moving)
  }

  func testResultNeverReusesPreviousTurnOrToolOutput() throws {
    let object: [String: Any] = [
      "session": try JSONSerialization.jsonObject(with: JSONEncoder().encode(session(.idle))),
      "entries": [["kind":"assistant", "id":"1", "text":"old"],
                  ["kind":"user", "id":"2", "text":"next"],
                  ["kind":"tool_result", "id":"3", "text":"internal"]]
    ]
    var detail = try JSONDecoder().decode(SessionDetail.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(detail.latestOutput)
    detail.entries.append(TranscriptEntry(id: "4", kind: .assistant, text: "new", toolName: nil, toolArgs: nil,
                                        toolOutput: nil, status: nil, timestampMs: nil, model: nil))
    XCTAssertEqual(detail.latestOutput?.text, "new")
  }
}
