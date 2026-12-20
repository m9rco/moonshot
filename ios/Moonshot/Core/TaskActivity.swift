import ActivityKit
import Foundation

/// Deliberately limited to counters and time. This value leaves the app sandbox.
struct TaskActivityState: Codable, Hashable {
  let running: Int
  let waiting: Int
  let failures: Int
  let offline: Int
  let online: Int
  let total: Int
  let observedAt: Date

  var isFinished: Bool { running == 0 && waiting == 0 }
  var staleDate: Date { observedAt.addingTimeInterval(45) }

  func hasSameCounts(as other: Self) -> Bool {
    running == other.running && waiting == other.waiting && failures == other.failures &&
      offline == other.offline && online == other.online && total == other.total
  }
}

struct TaskActivity: ActivityAttributes {
  typealias ContentState = TaskActivityState
}
