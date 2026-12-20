import ActivityKit
import SwiftUI
import WidgetKit

struct TaskStatusWidget: Widget {
  private let destination = URL(string: "moonshot://tasks")

  var body: some WidgetConfiguration {
    ActivityConfiguration(for: TaskActivity.self) { context in
      let display = TaskDisplay(context)
      VStack(spacing: 12) {
        HStack {
          display.heading
          Spacer(minLength: 6)
          display.hosts
        }
        display.summary
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 14)
      .activityBackgroundTint(Color(red: 0.04, green: 0.06, blue: 0.13))
      .activitySystemActionForegroundColor(.white)
      .accessibilityElement(children: .combine)
      .widgetURL(destination)
    } dynamicIsland: { context in
      let display = TaskDisplay(context)
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) { display.heading }
        DynamicIslandExpandedRegion(.trailing) { display.hosts }
        DynamicIslandExpandedRegion(.bottom) { display.summary.padding(.top, 6) }
      } compactLeading: {
        FoldedMark()
      } compactTrailing: {
        display.compact
      } minimal: {
        display.symbol.accessibilityLabel(display.primary.title)
      }
      .keylineTint(display.primary.tint)
      .widgetURL(destination)
    }
  }
}

/// A single priority order for every presentation. Never show old counts as live.
private struct TaskDisplay {
  struct Metric {
    let title: String
    let icon: String
    let tint: Color
    var count: Int?
  }

  let state: TaskActivityState
  let stale: Bool
  let primary: Metric
  let secondary: String

  init(_ context: ActivityViewContext<TaskActivity>) {
    let snapshot = context.state
    state = snapshot
    stale = context.isStale || Date() >= snapshot.staleDate
    var metrics: [Metric] = []
    if stale {
      metrics.append(Metric(title: "待刷新", icon: "arrow.clockwise", tint: .white))
    } else {
      if !snapshot.isFinished && snapshot.waiting > 0 {
        metrics.append(Metric(title: "\(snapshot.waiting) 项待处理", icon: "hand.raised.fill",
                              tint: .orange, count: snapshot.waiting))
      }
      if !snapshot.isFinished && snapshot.running > 0 {
        metrics.append(Metric(title: "\(snapshot.running) 项进行中", icon: "waveform.path.ecg",
                              tint: .cyan, count: snapshot.running))
      }
      if snapshot.failures > 0 {
        metrics.append(Metric(title: "\(snapshot.failures) 项异常", icon: "exclamationmark.triangle.fill",
                              tint: Color(red: 1, green: 0.49, blue: 0.44), count: snapshot.failures))
      }
      if metrics.isEmpty && snapshot.offline > 0 {
        metrics.append(Metric(title: "\(snapshot.offline) 台离线", icon: "wifi.slash",
                              tint: .orange, count: snapshot.offline))
      }
    }
    primary = metrics.first ?? Metric(title: "本轮已结束", icon: "checkmark.circle.fill", tint: .mint)
    secondary = metrics.dropFirst().map(\.title).joined(separator: " · ")
  }

  var heading: some View {
    HStack(spacing: 7) {
      FoldedMark()
      Text("AI 任务").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
      if !stale && !secondary.isEmpty {
        Text(state.observedAt, style: .time)
          .font(.caption.monospacedDigit().weight(.medium))
          .foregroundStyle(.white.opacity(0.76))
          .accessibilityLabel(Text("上次同步 \(state.observedAt, style: .time)"))
      }
    }
    .lineLimit(1)
  }

  @ViewBuilder var hosts: some View {
    if !stale && !state.isFinished {
      Label("\(state.online)/\(state.total) 在线", systemImage: state.offline > 0 ? "wifi.slash" : "desktopcomputer")
        .font(.caption.weight(.medium).monospacedDigit())
        .lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(state.offline > 0 ? Color.orange : Color.white.opacity(0.76))
        .accessibilityLabel("\(state.total) 台主机，\(state.online) 台在线")
    }
  }

  var symbol: some View {
    Image(systemName: primary.icon).foregroundStyle(primary.tint)
  }

  var summary: some View {
    HStack(spacing: 6) {
      symbol.accessibilityHidden(true)
      Text(primary.title).foregroundStyle(.white).layoutPriority(1)
      Spacer(minLength: 0)
      Group {
        if stale {
          Text("上次同步 \(state.observedAt, style: .time)")
        } else if secondary.isEmpty {
          Text(state.observedAt, style: .time)
        } else {
          Text(secondary)
        }
      }
      .font(.footnote.weight(.medium))
      .foregroundStyle(.white.opacity(0.76))
      .multilineTextAlignment(.trailing)
    }
    .font(.headline)
    .monospacedDigit()
    .lineLimit(2).minimumScaleFactor(0.8)
    .contentTransition(.numericText())
    .accessibilityElement(children: .combine)
  }

  var compact: some View {
    HStack(spacing: 2) {
      symbol
      if let count = primary.count {
        Text(count > 99 ? "99+" : String(count))
          .foregroundStyle(.white).monospacedDigit()
          .contentTransition(.numericText())
      }
    }
    .font(.caption.weight(.semibold))
    .lineLimit(1).minimumScaleFactor(0.7)
    .frame(maxWidth: 28)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(primary.title)
  }
}

/// The app icon's folded ribbon, without its opaque tile. Drawn in a 24 × 17 pt box.
private struct FoldedMark: View {
  var body: some View {
    ZStack {
      facet([(16, 9), (21.2, 5.3), (24, 17), (19.4, 17)], .init(red: 0.82, green: 0.11, blue: 0.26))
      facet([(6, 10), (9.9, 6.1), (13, 13.2), (10.1, 17)], .init(red: 0.82, green: 0.11, blue: 0.26))
      facet([(7.7, 12.2), (11.3, 14.8), (10.1, 17)], .white)
      facet([(0, 17), (5.3, 6.1), (9.9, 6.1), (5, 17)], .init(red: 1, green: 0.32, blue: 0.27))
      facet([(10.1, 17), (16.4, 5), (23.4, 0), (15.4, 17)], .init(red: 1, green: 0.32, blue: 0.07))
    }
    .frame(width: 24, height: 17)
    .accessibilityHidden(true)
  }

  private func facet(_ points: [(CGFloat, CGFloat)], _ color: Color) -> some View {
    Path { path in
      path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
      path.closeSubpath()
    }.fill(color)
  }
}
