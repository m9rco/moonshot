import SwiftUI

/// Prefer the current run's actual progress. Never infer completion from an idle socket.
struct RunStage: Equatable {
    let title: String
    let moving: Bool

    init(session: AgentSession, connected: Bool, focus: String? = nil, steps: [TaskStep] = [],
         last: TranscriptEntry? = nil, streaming: Bool = false) {
        moving = connected && session.status == .running
        guard connected else { title = "连接中断"; return }
        switch session.status {
        case .waitingInput: title = "等待确认或回复"
        case .error: title = "运行出错"
        case .idle: title = session.queuedCount > 0 ? "等待执行" : "已空闲"
        case .running:
            if streaming { title = "正在生成回复"; return }
            for candidate in [focus, steps.first(where: \.isInProgress)?.title, session.liveFocus] {
                if let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    title = candidate
                    return
                }
            }
            switch last?.kind {
            case .toolCall: title = last?.toolName.map { "正在使用 \($0)" } ?? "正在调用工具"
            case .toolResult: title = "正在分析工具结果"
            case .fileChange: title = "正在整理文件变更"
            case .user where last?.status == "sending": title = "正在发送"
            case .user, .thinking: title = "正在思考"
            default: title = "正在处理"
            }
        }
    }
}

/// Only the glyphs shimmer. Timeline updates stay inside this label, outside the transcript.
struct RunLabel: View {
    let title: String
    var moving = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @EnvironmentObject private var center: TaskCenter

    var body: some View {
        if moving && !reduceMotion && !reduceTransparency && center.active {
            TimelineView(.animation(minimumInterval: 1.0 / 24)) { tick in
                let fraction = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.25) / 2.25
                let position = fraction * 1.95 - 0.44
                Text(title)
                    .foregroundStyle(LinearGradient(
                        colors: [.primary.opacity(0.55), .primary.opacity(0.65), .primary,
                                 .primary.opacity(0.65), .primary.opacity(0.55)],
                        startPoint: UnitPoint(x: position - 0.38, y: 0.5),
                        endPoint: UnitPoint(x: position + 0.38, y: 0.5)
                    ))
            }
        } else {
            Text(title).foregroundStyle(.secondary)
        }
    }
}

struct RunStatusLine: View {
    let stage: RunStage
    let since: Date?

    var body: some View {
        HStack(spacing: 9) {
            RunLabel(title: stage.title, moving: stage.moving)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
            if stage.moving, let since, since < Date() {
                Text(since, style: .timer)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityLabel("自本轮请求起")
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
