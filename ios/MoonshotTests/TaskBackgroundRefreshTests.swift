import XCTest
@testable import Moonshot

@MainActor
final class TaskBackgroundRefreshTests: XCTestCase {
  private func host(_ name: String) -> HostProfile {
    HostProfile(name: name, user: "test", pin: "SHA256:test", mode: .lan(wsBaseURL: "ws://test.invalid"))
  }

  func testSuccessfulEmptyListIsDistinctFromFailedOrTimedOutHost() async {
    let a = host("online"), b = host("offline"), c = host("stalled")
    let results = await TaskBackgroundRefresh.snapshots(for: [c, b, a], budget: .milliseconds(200)) { host in
      if host.id == c.id {
        try? await Task.sleep(for: .seconds(5))
        XCTAssertTrue(Task.isCancelled)
      }
      return host.id == a.id ? [] : nil
    }
    XCTAssertEqual(Set(results.keys), [a.id])
    XCTAssertEqual(results[a.id]?.count, 0)
  }

  func testForegroundCancellationCompletesOnceBeforeWorkCanStart() async {
    let refresh = TaskBackgroundRefresh()
    var completions: [Bool] = []
    let id = UUID()
    let attempted = refresh.run(id: id) {
      XCTFail("Cancelled refresh should not read any host")
      return true
    } complete: { completions.append($0) }
    refresh.cancel()
    refresh.expire(id)
    await attempted.value
    XCTAssertEqual(completions, [false])
  }

  func testExpirationDuringReadRejectsLateResult() async {
    let refresh = TaskBackgroundRefresh()
    let id = UUID()
    var completions: [Bool] = []
    let attempt = refresh.run(id: id) {
      refresh.expire(id)
      XCTAssertTrue(Task.isCancelled)
      return true
    } complete: { completions.append($0) }
    await attempt.value
    XCTAssertEqual(completions, [false])
  }

  func testPriorExpirationCannotFinishNewRun() async {
    let refresh = TaskBackgroundRefresh()
    let old = UUID()
    var completions: [Bool] = []
    let first = refresh.run(id: old) { true } complete: { completions.append($0) }
    let second = refresh.run(id: UUID()) { true } complete: { completions.append($0) }
    refresh.expire(old)
    await first.value
    await second.value
    refresh.cancel()
    XCTAssertEqual(completions, [false, true])
  }
}
