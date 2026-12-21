import Charts
import SwiftUI

enum RadarViewMode: String, CaseIterable, Identifiable {
    case situation
    case articles

    var id: String { rawValue }
}

// MARK: - Top Two-Mode Pill Bar (Matches TaskCenter & Magpie Style)

struct RadarModeBar: View {
    @Binding var mode: RadarViewMode
    let articleCount: Int

    var body: some View {
        HStack(spacing: 2) {
            tabButton(.situation, title: "局势研判", icon: "chart.bar.doc.horizontal")
            tabButton(.articles, title: articleCount > 0 ? "精选文章 · \(articleCount)" : "精选文章", icon: "newspaper")
        }
        .padding(3)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func tabButton(_ target: RadarViewMode, title: String, icon: String) -> some View {
        let active = mode == target
        return Button {
            guard mode != target else { return }
            Haptics.selection()
            withAnimation(.snappy(duration: 0.2)) {
                mode = target
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption.weight(active ? .semibold : .regular))
                Text(title)
                    .font(.footnote.weight(active ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 33)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemGroupedBackground))
                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - AI Situation Room Sections

struct RadarSituationRoomSections: View {
    let edition: RadarEdition
    let situation: RadarSituation
    let accent: Color
    let onSelectKeyword: (String) -> Void
    let onOpenAllArticles: () -> Void

    var body: some View {
        // 1. Strategic Verdict (Macro AI Pulse)
        if !situation.strategicVerdict.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: moodIcon(situation.moodTone))
                            .foregroundStyle(moodColor(situation.moodTone))
                        Text("今日局势定调：\(situation.mood)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(moodColor(situation.moodTone))
                        Spacer()
                        Text("综合 \(edition.itemCount) 篇跨源信号")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    Text(situation.strategicVerdict)
                        .font(.subheadline)
                        .lineSpacing(4)
                        .foregroundStyle(.primary.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 3)
            } header: {
                Text("宏观态势研判")
            }
        }

        // 2. Interactive Proportional Word Cloud (Tap any keyword -> filter articles!)
        if !situation.wordCloud.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    MagpieFlowLayout(spacing: 7, rowSpacing: 7) {
                        ForEach(situation.wordCloud) { term in
                            wordCloudChip(term)
                        }
                    }

                    HStack(spacing: 10) {
                        legendDot("技术突破", color: .indigo)
                        legendDot("生态升温", color: .green)
                        legendDot("争议/风险", color: .orange)
                        Spacer()
                        Text("点词直筛文章")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.top, 2)
                }
                .padding(.vertical, 4)
            } header: {
                HStack {
                    Label("热点词云", systemImage: "cloud.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(situation.wordCloud.count) 个高频信号词")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .textCase(nil)
            }
        }

        // 3. Cross-Source Convergence Signals (Highest-Alpha Macro Inflection Points)
        if !situation.crossSourceSignals.isEmpty {
            Section {
                ForEach(situation.crossSourceSignals) { sig in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(sig.strength)
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.red.opacity(0.13), in: Capsule())
                                .foregroundStyle(.red)
                            Text(sig.topic)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                        }

                        if !sig.summary.isEmpty {
                            Text(sig.summary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 5) {
                            ForEach(sig.sources, id: \.self) { src in
                                Text(sourceLabel(src))
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(sourceColor(src).opacity(0.12), in: Capsule())
                                    .foregroundStyle(sourceColor(src))
                            }
                            Spacer()
                        }
                    }
                    .padding(.vertical, 3)
                }
            } header: {
                HStack {
                    Label("跨源共振事件", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("多平台同时引爆")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .textCase(nil)
            }
        }

        // 4. Sector Heat Distribution Chart (SwiftUI Charts)
        if !situation.sectorHeat.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Chart(situation.sectorHeat) { sec in
                        BarMark(
                            x: .value("热度", sec.heat),
                            y: .value("赛道", sec.name)
                        )
                        .foregroundStyle(sectorBarColor(sec).gradient)
                        .cornerRadius(4)
                        .annotation(position: .trailing, spacing: 4) {
                            Text("\(sec.heat)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .chartXScale(domain: 0...112)
                    .chartXAxis(.hidden)
                    .chartYAxis {
                        AxisMarks { value in
                            AxisValueLabel {
                                if let label = value.as(String.self) {
                                    Text(label)
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .frame(height: CGFloat(max(130, situation.sectorHeat.count * 30)))

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(situation.sectorHeat) { sec in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: trendIcon(sec.trend))
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(sectorBarColor(sec))
                                    .frame(width: 14)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(sec.name)
                                            .font(.caption.weight(.semibold))
                                        Text("\(sec.count) 篇")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                    if !sec.note.isEmpty {
                                        Text(sec.note)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                HStack {
                    Label("赛道热度分布", systemImage: "chart.bar.xaxis")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("热度指数 0-100")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .textCase(nil)
            }
        }

        // 5. Core Industry Debates (Pro vs Con Split Cards)
        if !situation.debates.isEmpty {
            Section {
                ForEach(situation.debates) { debate in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(debate.topic)
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(alignment: .top, spacing: 8) {
                            stanceBox(
                                label: debate.proLabel,
                                view: debate.proView,
                                tint: .green,
                                icon: "hand.thumbsup.fill"
                            )
                            stanceBox(
                                label: debate.conLabel,
                                view: debate.conView,
                                tint: .orange,
                                icon: "exclamationmark.bubble.fill"
                            )
                        }

                        if !debate.takeaway.isEmpty {
                            HStack(alignment: .top, spacing: 5) {
                                Text("推演")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(accent.opacity(0.13), in: Capsule())
                                    .foregroundStyle(accent)
                                Text(debate.takeaway)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                HStack {
                    Label("核心博弈与分歧", systemImage: "scale.3d")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("看清正反立场")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .textCase(nil)
            }
        }

        // 6. Action & Opportunity Radar
        if !situation.actionRadar.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if !situation.actionRadar.opportunities.isEmpty {
                        radarBucket(
                            title: "值得上手 · 机会信号",
                            items: situation.actionRadar.opportunities,
                            icon: "bolt.circle.fill",
                            tint: .green
                        )
                    }
                    if !situation.actionRadar.watchClosely.isEmpty {
                        radarBucket(
                            title: "持续盯紧 · 潜在拐点",
                            items: situation.actionRadar.watchClosely,
                            icon: "eye.circle.fill",
                            tint: .blue
                        )
                    }
                    if !situation.actionRadar.risks.isEmpty {
                        radarBucket(
                            title: "风险与降温预警",
                            items: situation.actionRadar.risks,
                            icon: "shield.lefthalf.filled.trianglebadge.exclamationmark",
                            tint: .orange
                        )
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Label("行动与机会雷达", systemImage: "scope")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
        }

        // 7. Quick Jump CTA to All Articles
        Section {
            Button(action: onOpenAllArticles) {
                HStack {
                    Spacer()
                    Label("浏览本期全部 \(edition.itemCount) 篇深度拆解", systemImage: "arrow.right.circle.fill")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .padding(.vertical, 3)
            }
            .foregroundStyle(accent)
        }
    }

    // MARK: - Subcomponents

    private func wordCloudChip(_ item: RadarWordCloudTerm) -> some View {
        let color = sentimentColor(item.sentiment)
        let fontSize: CGFloat = {
            switch item.weight {
            case 9...10: return 17
            case 7...8: return 14.5
            case 5...6: return 12.5
            default: return 11.5
            }
        }()
        let fontWeight: Font.Weight = item.weight >= 8 ? .bold : (item.weight >= 6 ? .semibold : .medium)
        let bgOpacity: Double = item.weight >= 8 ? 0.16 : 0.10

        return Button {
            Haptics.selection()
            onSelectKeyword(item.term)
        } label: {
            HStack(spacing: 4) {
                Text(item.term)
                    .font(.system(size: fontSize, weight: fontWeight))
                    .foregroundStyle(color)
                if item.count > 0 {
                    Text("\(item.count)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(color.opacity(0.8))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(color.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, item.weight >= 8 ? 11 : 8)
            .padding(.vertical, item.weight >= 8 ? 6 : 4.5)
            .background(color.opacity(bgOpacity), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func legendDot(_ title: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func stanceBox(label: String, view: String, tint: Color, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: icon)
                .font(.caption2.weight(.bold))
                .foregroundStyle(tint)
                .lineLimit(1)
            Text(view)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func radarBucket(title: String, items: [String], icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.bold))
                .foregroundStyle(tint)
            ForEach(items, id: \.self) { line in
                Text("• \(line)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Style Mappers

    private func sentimentColor(_ sentiment: String) -> Color {
        switch sentiment {
        case "breakthrough": return .indigo
        case "rising": return Color(red: 0.04, green: 0.62, blue: 0.42)
        case "controversy": return .orange
        default: return .primary
        }
    }

    private func moodColor(_ tone: String) -> Color {
        switch tone {
        case "hot", "alert": return .orange
        case "breakthrough": return .indigo
        case "rising": return .green
        default: return accent
        }
    }

    private func moodIcon(_ tone: String) -> String {
        switch tone {
        case "hot": return "flame.fill"
        case "alert": return "exclamationmark.triangle.fill"
        case "breakthrough": return "sparkles"
        case "rising": return "arrow.up.right.circle.fill"
        default: return "waveform.path.ecg"
        }
    }

    private func sectorBarColor(_ sec: RadarSectorHeat) -> Color {
        switch sec.trend {
        case "hot": return .red
        case "up": return accent
        case "cooling": return .secondary
        default: return .blue
        }
    }

    private func trendIcon(_ trend: String) -> String {
        switch trend {
        case "hot": return "flame.fill"
        case "up": return "arrow.up.right"
        case "cooling": return "arrow.down.right"
        default: return "minus"
        }
    }

    private func sourceLabel(_ id: String) -> String {
        switch id {
        case "aihot": return "AIHOT"
        case "hackernews": return "HN"
        case "github": return "GitHub"
        case "papers_products": return "论文/产品"
        default: return id
        }
    }

    private func sourceColor(_ id: String) -> Color {
        switch id {
        case "aihot": return .red
        case "hackernews": return .orange
        case "github": return .purple
        case "papers_products": return .blue
        default: return accent
        }
    }
}
