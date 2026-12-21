import XCTest
@testable import Moonshot

@MainActor
final class TaskCenterTests: XCTestCase {
  private func host(_ name: String) -> HostProfile {
    HostProfile(name: name, user: "test", pin: "SHA256:\(name)", mode: .lan(wsBaseURL: "ws://\(name).invalid"))
  }

  private func session(_ status: SessionStatus, agent: AgentKind = .codex, queued: Int = 0, id: String = "same") -> AgentSession {
    AgentSession(id: id, agent: agent, title: "task", preview: "preview", cwd: "/work",
                 status: status, model: nil, updatedAtMs: 1, messageCount: 1,
                 controllable: true, controlHint: nil, queuedCount: queued)
  }

  func testDrawerFiltersCombineHostAndAgentAndCloseOnTaskLink() {
    let a = host("home"), b = host("office")
    let first = HostTask(host: a, session: session(.running), online: true)
    let second = HostTask(host: a, session: session(.idle, agent: .agv), online: false)
    let third = HostTask(host: b, session: session(.running), online: true)
    let rows = [first, second, third]
    let router = MoonshotRouter()
    XCTAssertEqual(rows.filter(router.taskFilter.matches).count, 3)
    router.taskFilter.hostID = a.id
    XCTAssertEqual(rows.filter(router.taskFilter.matches).map(\.id), [first.id, second.id])
    router.taskFilter.brand = .antigravity
    XCTAssertEqual(rows.filter(router.taskFilter.matches).map(\.id), [second.id])
    router.taskFilter.hostID = b.id
    XCTAssertTrue(rows.filter(router.taskFilter.matches).isEmpty)
    router.drawer = .sessions(host: a.id, owner: UUID())
    router.showTasks(TaskDestination(hostID: b.id, scope: .active))
    XCTAssertNil(router.drawer)
    XCTAssertEqual(router.taskDestination?.hostID, b.id)
    XCTAssertEqual(router.taskDestination?.scope, .active)
  }

  func testFilterAndSearchDistinguishWorkBuddyFromCodeBuddy() {
    let a = host("home")
    var work = session(.idle, agent: .codebuddy, id: "history")
    work.source = "WorkBuddy"
    let row = HostTask(host: a, session: work, online: false)
    XCTAssertTrue(row.matches("workbuddy"))
    XCTAssertTrue(TaskFilter(brand: .workbuddy).matches(row))
    XCTAssertFalse(TaskFilter(brand: .codebuddy).matches(row))
    XCTAssertEqual(row.session.agent, .codebuddy)
  }

  func testFloatingConversationsSeparateHostsAndAgents() throws {
    let suite = "FloatingTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = host("home"), b = host("office")
    let main = session(.running), other = session(.idle, agent: .agv)
    let key = HostTaskID(hostID: a.id, session: main)
    let position = ConversationPosition(anchor: "entry-1", entryLimit: 400, expandedTools: true)
    var dock = FloatingConversations(defaults: defaults)
    var archived = main
    archived.archived = true
    XCTAssertFalse(dock.park(archived, on: a.id))
    XCTAssertFalse(dock.park(session(.idle, id: "pending-123"), on: a.id))
    XCTAssertFalse(dock.park(session(.idle, id: ""), on: a.id))
    XCTAssertTrue(dock.isEmpty)
    dock.park(main, on: a.id)
    dock.park(main, on: b.id)
    dock.park(other, on: a.id)
    dock.park(main, on: a.id, position: position)
    dock.reconcile([session(.waitingInput)], on: a.id)
    dock.reconcile([], on: b.id)
    let rows = dock.rows(hosts: [a, b]) { $0 == a.id }
    XCTAssertEqual(rows.map(\.id), [key, HostTaskID(hostID: a.id, session: other), HostTaskID(hostID: b.id, session: main)])
    XCTAssertEqual(rows.map(\.online), [true, true, false])
    XCTAssertEqual(rows.map(\.scope), [.attention, .results, .active])
    XCTAssertEqual(dock.take(key), position)
    XCTAssertNil(dock.take(key))
    dock.reconcile([archived], on: b.id)
    XCTAssertEqual(dock.rows(hosts: [a, b]) { _ in true }.map(\.session), [other])
    dock.retainHosts([b.id])
    XCTAssertTrue(dock.isEmpty)
  }

  func testFloatingConversationRelaunchRequiresMatchingHostList() throws {
    let suite = "FloatingTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = host("home"), b = host("office")
    let main = session(.running, id: "private-session-id")
    var dock = FloatingConversations(defaults: defaults)
    dock.park(main, on: a.id, position: ConversationPosition(anchor: "entry-1"))
    let data = try XCTUnwrap(defaults.persistentDomain(forName: suite)?.values.first as? Data)
    let json = String(decoding: data, as: UTF8.self)
    for field in [main.id, main.title, main.preview, main.cwd, "entry-1"] {
      XCTAssertFalse(json.contains(field))
    }
    var restored = FloatingConversations(defaults: defaults)
    restored.reconcile([main], on: b.id)
    restored.reconcile([session(.running, agent: .agv, id: main.id)], on: a.id)
    XCTAssertTrue(restored.rows(hosts: [a, b]) { _ in true }.isEmpty)
    restored.reconcile([main], on: a.id)
    XCTAssertEqual(restored.rows(hosts: [a, b]) { _ in true }.first?.host.id, a.id)
    XCTAssertEqual(restored.take(HostTaskID(hostID: a.id, session: main)), ConversationPosition())
    XCTAssertTrue(FloatingConversations(defaults: defaults).isEmpty)
  }

  func testMinimizeChecksOwnerAndRestoresReadingPositionOnce() async throws {
    let suite = "FloatingTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let catalog = AppStore(prepareDevice: false)
    let a = host("home")
    catalog.hosts = [a]
    let center = TaskCenter(defaults: defaults)
    center.synchronize(with: catalog)
    let worker = try XCTUnwrap(center.worker(a.id))
    let main = session(.running)
    worker.activeHost = a
    worker.connectionState = .connected(latencyMs: 1, route: .lan("test"))
    await worker.updateSessionList(archived: false) { _ in [main] }
    worker.activeSession = main
    worker.loadedEntryLimit = 400
    let reading = ConversationReading()
    reading.hostID = a.id
    reading.visibleID = "entry-1"
    reading.expandedTools = true
    XCTAssertNil(reading.position(limit: 400).anchor)
    reading.awayFromBottom = true
    center.reader = reading
    XCTAssertFalse(center.minimize(reading))
    worker.conversationOwner = reading.owner
    XCTAssertTrue(center.minimize(reading))
    XCTAssertEqual(worker.activeSession?.status, .running)
    let row = try XCTUnwrap(center.floatingRows.first)
    center.reader = nil
    let router = MoonshotRouter()
    await center.restoreFloat(row, router: router)
    XCTAssertEqual(router.selectedTab, .redlander)
    XCTAssertEqual(router.aiPath.count, 2)
    XCTAssertEqual(center.focusedID, a.id)
    XCTAssertEqual(center.resumePosition(for: main, on: worker), reading.position(limit: 400))
    XCTAssertEqual(center.resumePosition(for: main, on: worker), ConversationPosition())
    XCTAssertTrue(center.floatingRows.isEmpty)
    center.reader = reading
    XCTAssertTrue(center.minimize(reading))
    catalog.hosts = []
    center.synchronize(with: catalog)
    XCTAssertTrue(center.floating.isEmpty)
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

  func testDeletingFailureClearsOnlyMatchingTaskAndSurvivesRelaunch() async throws {
    let suite = "TaskCenterTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let catalog = AppStore(prepareDevice: false)
    let home = host("home"), office = host("office")
    catalog.hosts = [home, office]
    let failure = session(.error), otherAgent = session(.error, agent: .agv)
    let target = HostTaskID(hostID: home.id, session: failure)
    let remaining = Set([HostTaskID(hostID: home.id, session: otherAgent),
                         HostTaskID(hostID: office.id, session: failure)])

    func sync(_ center: TaskCenter, baseline: Bool = false) async throws {
      for host in catalog.hosts {
        let worker = try XCTUnwrap(center.worker(host.id))
        worker.activeHost = host
        worker.connectionState = .connected(latencyMs: 1, route: .lan("test"))
        if baseline { await worker.updateSessionList(archived: false) { _ in [session(.running)] } }
        await worker.updateSessionList(archived: false) { _ in
          host.id == home.id ? [failure, otherAgent] : [failure]
        }
      }
    }

    let center = TaskCenter(defaults: defaults)
    center.synchronize(with: catalog)
    center.setSelection([home.id, office.id])
    try await sync(center, baseline: true)
    XCTAssertEqual(center.history.unread, 3)
    let row = try XCTUnwrap(center.rows.first { $0.id == target })
    XCTAssertTrue(center.deleteFailure(row))
    XCTAssertEqual(center.worker(home.id)?.sessions, [failure, otherAgent])
    XCTAssertEqual(Set(center.rows.map(\.id)), remaining)
    XCTAssertEqual(Set(center.history.notices.compactMap(\.key)), remaining)
    XCTAssertEqual(center.history.unread, 2)
    XCTAssertEqual(center.history.activity(for: center.selected)?.failures, 2)
    try await sync(center)
    XCTAssertEqual(Set(center.rows.map(\.id)), remaining)
    XCTAssertEqual(center.history.unread, 2)

    let restored = TaskCenter(defaults: defaults)
    restored.synchronize(with: catalog)
    try await sync(restored)
    XCTAssertEqual(Set(restored.rows.map(\.id)), remaining)
    XCTAssertEqual(restored.history.activity(for: restored.selected)?.failures, 2)
    XCTAssertTrue(restored.history.notices.isEmpty)
  }

  func testDeletingFailureRejectsStaleRowsAndAllowsNewFailures() async throws {
    let suite = "TaskCenterTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let catalog = AppStore(prepareDevice: false)
    let home = host("home")
    catalog.hosts = [home]
    let center = TaskCenter(defaults: defaults)
    center.synchronize(with: catalog)
    center.setSelection([home.id])
    let worker = try XCTUnwrap(center.worker(home.id))
    worker.activeHost = home
    worker.connectionState = .connected(latencyMs: 1, route: .lan("test"))

    let failure = session(.error)
    await worker.updateSessionList(archived: false) { _ in [failure] }
    let original = try XCTUnwrap(center.rows.first)
    XCTAssertTrue(center.deleteFailure(original))
    await worker.updateSessionList(archived: false) { _ in [session(.running)] }
    let running = try XCTUnwrap(center.rows.first)
    XCTAssertFalse(center.deleteFailure(running))
    XCTAssertFalse(center.deleteFailure(original))
    await worker.updateSessionList(archived: false) { _ in [failure] }
    XCTAssertEqual(center.history.notices.map(\.kind), [.failure])

    var current = try XCTUnwrap(center.rows.first)
    var later = failure
    later.updatedAtMs += 1
    var moreMessages = later
    moreMessages.messageCount += 1
    for next in [later, moreMessages] {
      XCTAssertTrue(center.deleteFailure(current))
      XCTAssertTrue(center.rows.isEmpty)
      await worker.updateSessionList(archived: false) { _ in [next] }
      XCTAssertFalse(center.deleteFailure(current))
      current = try XCTUnwrap(center.rows.first)
      XCTAssertEqual(current.session, next)
      XCTAssertEqual(center.history.unread, 1)
    }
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
