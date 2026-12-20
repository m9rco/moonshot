import ActivityKit
import SwiftUI
import UIKit

/// One activity for the selected hosts. Only a confirmed list or disconnect changes it.
@MainActor
final class TaskIsland: ObservableObject {
  static let shared = TaskIsland()
  private let key = "moonshot.taskIsland.enabled"
  @Published private(set) var enabled: Bool
  @Published private(set) var issue: String?
  @Published private(set) var showing = false
  private var current: Activity<TaskActivity>?
  private var latest: TaskActivityState?
  private var pending: Task<Void, Never>?
  private var dismissed = false
  private var watcher: Task<Void, Never>?
  private var generation = 0

  private init() {
    enabled = UserDefaults.standard.object(forKey: key) as? Bool ?? true
    let existing = Activity<TaskActivity>.activities
    if enabled, let first = existing.first { track(first) }
    for extra in existing.dropFirst(enabled ? 1 : 0) {
      Task { await extra.end(nil, dismissalPolicy: .immediate) }
    }
  }

  static let installed: Bool = {
    guard let base = Bundle.main.builtInPlugInsURL,
          let plugins = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
    else { return false }
    return plugins.contains { plugin in
      let info = Bundle(url: plugin)?.infoDictionary?["NSExtension"] as? [String: Any]
      return info?["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension"
    }
  }()

  func checkAvailability() {
    if !Self.installed {
      issue = "未找到状态扩展。请在 SideStore 安装时保留扩展。"
    } else if !ActivityAuthorizationInfo().areActivitiesEnabled {
      issue = "系统已关闭实时活动，请在设置中允许。"
    } else {
      issue = nil
    }
  }

  func setEnabled(_ value: Bool) {
    enabled = value
    UserDefaults.standard.set(value, forKey: key)
    dismissed = false
    checkAvailability()
    update(latest)
  }

  private func track(_ activity: Activity<TaskActivity>) {
    current = activity
    showing = true
    watcher?.cancel()
    watcher = Task { [weak self] in
      for await state in activity.activityStateUpdates {
        guard !Task.isCancelled, let self, current?.id == activity.id else { return }
        if state == .dismissed || state == .ended {
          // Respect a swipe to dismiss until this batch finishes or the toggle changes.
          dismissed = true
          current = nil
          showing = false
          return
        }
      }
    }
  }

  static func shouldRefresh(_ state: TaskActivityState, replacing old: TaskActivityState) -> Bool {
    !state.hasSameCounts(as: old) || state.observedAt.timeIntervalSince(old.observedAt) >= 15
  }

  func update(_ snapshot: TaskActivityState?) {
    latest = snapshot
    if snapshot?.isFinished != false { dismissed = false }
    generation += 1
    let revision = generation
    let previous = pending
    pending = Task { [weak self] in
      await previous?.value
      guard let self, generation == revision else { return }
      await apply()
      if generation == revision { pending = nil }
    }
  }

  func flush() async { await pending?.value }

  private func apply() async {
    guard enabled, let state = latest, ActivityAuthorizationInfo().areActivitiesEnabled else {
      await end(nil)
      return
    }
    guard state.staleDate > Date() else { return }
    if state.isFinished {
      await end(state)
      return
    }
    guard !dismissed else { return }
    let content = ActivityContent(state: state, staleDate: state.staleDate,
                                  relevanceScore: state.waiting > 0 ? 100 : 65)
    if let current {
      if Self.shouldRefresh(state, replacing: current.content.state) {
        await current.update(content)
      }
    } else if UIApplication.shared.applicationState == .active {
      checkAvailability()
      guard issue == nil else { return }
      do {
        track(try Activity.request(attributes: TaskActivity(), content: content, pushType: nil))
      } catch {
        issue = "暂时无法启动实时活动。可在任务中心查看进度。"
      }
    }
  }

  private func end(_ state: TaskActivityState?) async {
    guard let activity = current else { return }
    watcher?.cancel()
    current = nil
    showing = false
    if let state {
      await activity.end(ActivityContent(state: state, staleDate: nil),
                         dismissalPolicy: .after(Date().addingTimeInterval(20)))
    } else {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
  }
}

struct TaskIslandSettings: View {
  @ObservedObject private var island = TaskIsland.shared
  var body: some View {
    Section {
      Toggle(isOn: Binding(get: { island.enabled }, set: island.setEnabled)) {
        Label("灵动岛与锁屏", systemImage: "waveform.path.ecg")
      }
      .accessibilityIdentifier("tasks.island")
      if island.enabled, let problem = island.issue {
        Text(problem).font(.footnote).foregroundStyle(.secondary)
        if let url = URL(string: UIApplication.openSettingsURLString) {
          Link("打开系统设置", destination: url)
        }
      } else if island.enabled && island.showing {
        Label("正在显示实时活动", systemImage: "checkmark.circle.fill")
          .font(.footnote).foregroundStyle(.secondary)
          .accessibilityIdentifier("tasks.island.visible")
      }
    } footer: {
      Text("有进行中或待处理的任务时，显示已选主机的汇总。展开可查看同步时间，数据过期后由系统提示刷新。")
    }
    .onAppear { island.checkAvailability() }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
      island.checkAvailability()
    }
  }
}
