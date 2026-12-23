import SwiftUI

// MARK: - Wrapping Flow Layout

struct MagpieFlowLayout: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                maxRowWidth = max(maxRowWidth, currentX - spacing)
                currentX = 0
                currentY += rowHeight + rowSpacing
                rowHeight = 0
            }
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        maxRowWidth = max(maxRowWidth, max(0, currentX - spacing))
        return CGSize(
            width: proposal.width ?? maxRowWidth,
            height: currentY + rowHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + rowSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Top Pill Switcher (Matches TaskCenterView Aesthetic)

struct MagpieSectionBar: View {
    @Binding var selection: MagpieControlSection
    var providerAlertDot: Bool = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MagpieControlSection.allCases) { item in
                let active = selection == item
                Button {
                    guard selection != item else { return }
                    Haptics.selection()
                    withAnimation(.snappy(duration: 0.2)) {
                        selection = item
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(item.title)
                            .font(.footnote.weight(active ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if item == .providers && providerAlertDot {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 5, height: 5)
                        }
                    }
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 32)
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
                .accessibilityIdentifier("magpie.section.\(item.rawValue)")
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Compact Inline Period Chips

struct MagpiePeriodChips: View {
    let selected: MagpieUsagePeriod
    let accent: Color
    let onSelect: (MagpieUsagePeriod) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(MagpieUsagePeriod.allCases) { period in
                let isSelected = period == selected
                Button {
                    guard period != selected else { return }
                    Haptics.selection()
                    onSelect(period)
                } label: {
                    Text(period.label)
                        .font(.caption.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .white : .secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            isSelected ? accent : Color.secondary.opacity(0.11),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("magpie.period.\(period.rawValue)")
            }
        }
    }
}

// MARK: - Slim Remaining Quota Progress Bar (With Optional Time-Pace Marker)

struct MagpieRemainingBar: View {
    let remainingFraction: Double
    var timeRemainingFraction: Double? = nil
    var height: CGFloat = 5

    private var tint: Color {
        MagpieQuotaStyle.color(forRemainingFraction: remainingFraction)
    }

    var body: some View {
        let clamped = min(max(remainingFraction, 0), 1)
        let clampedTime: Double? = timeRemainingFraction.map { min(max($0, 0.03), 0.97) }

        Capsule()
            .fill(clamped <= 0.01 ? Color.red.opacity(0.16) : Color.secondary.opacity(0.16))
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    let fillWidth = clamped > 0 ? max(height, proxy.size.width * clamped) : 0
                    ZStack(alignment: .leading) {
                        if fillWidth > 0 {
                            Capsule()
                                .fill(tint.gradient)
                                .frame(width: min(proxy.size.width, fillWidth), height: height)
                        }
                        if let t = clampedTime {
                            // Subtle vertical pace tick indicating how much time remains in this reset cycle.
                            // Colored fill extending past this tick = surplus quota you can burn before reset.
                            Capsule()
                                .fill(Color(uiColor: .systemBackground))
                                .frame(width: 4, height: height + 4)
                                .overlay {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.72))
                                        .frame(width: 2, height: height + 3)
                                }
                                .offset(x: max(0, min(proxy.size.width - 4, proxy.size.width * t - 2)))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, clampedTime != nil ? 2 : 0)
    }
}

// MARK: - Quota Visual Helpers

enum MagpieQuotaStyle {
    static func color(forRemainingFraction fraction: Double) -> Color {
        if fraction <= 0.05 { return .red }
        if fraction <= 0.25 { return .orange }
        return .green
    }

    static func agentBrand(provider: String, name: String) -> AgentBrand? {
        let key = "\(provider) \(name)".lowercased()
        if key.contains("workbuddy") { return .workbuddy }
        if key.contains("codebuddy") { return .codebuddy }
        if key.contains("agy") || key.contains("agv") || key.contains("antigravity") { return .antigravity }
        if key.contains("codex") || key.contains("chatgpt") || key.contains("openai") { return .codex }
        return nil
    }

    static func agentBrand(for entry: MagpieQuotaEntry) -> AgentBrand? {
        agentBrand(provider: entry.provider, name: entry.name)
    }

    static func iconAndTint(for entry: MagpieQuotaEntry, accent: Color) -> (icon: String, tint: Color) {
        if let brand = agentBrand(for: entry) {
            return ("sparkles", brand.tint)
        }
        let key = "\(entry.provider) \(entry.name)".lowercased()
        if key.contains("claude") || key.contains("anthropic") {
            return ("brain.head.profile", .orange)
        }
        if key.contains("copilot") || key.contains("github") {
            return ("chevron.left.forwardslash.chevron.right", .blue)
        }
        if entry.balance != nil {
            return ("creditcard.fill", .teal)
        }
        return ("gauge.with.dots.needle.67percent", accent)
    }

    static func planTint(_ plan: String, accent: Color) -> Color {
        let lower = plan.lowercased()
        if lower.contains("ultra") { return .purple }
        if lower.contains("max") { return .indigo }
        if lower.contains("pro") { return accent }
        if lower.contains("plus") { return .blue }
        return .secondary
    }

    static func urgencyStyle(_ urgency: MagpieResetUrgency, accent: Color) -> (icon: String, tint: Color) {
        switch urgency {
        case .sprint: return ("flame.fill", .orange)
        case .useFirst: return ("bolt.fill", .indigo)
        case .steady: return ("checkmark.circle.fill", Color(red: 0.04, green: 0.62, blue: 0.42))
        case .tight: return ("hourglass", .orange)
        case .depleted: return ("checkmark.seal.fill", .teal)
        }
    }
}

struct MagpieBrandBadge: View {
    let provider: String
    let name: String
    var fallbackSymbol: String? = nil
    var fallbackTint: Color? = nil
    var boxSize: CGFloat = 32
    var iconSize: CGFloat = 21

    private func resolvedFallback() -> (symbol: String, tint: Color) {
        let key = "\(provider) \(name)".lowercased()
        if key.contains("claude") || key.contains("anthropic") {
            return ("brain.head.profile", .orange)
        }
        if key.contains("copilot") || key.contains("github") {
            return ("chevron.left.forwardslash.chevron.right", .blue)
        }
        if key.contains("gemini") {
            return ("sparkles", .indigo)
        }
        if key.contains("magpie") {
            return ("bird.fill", MoonshotTab.magpie.accentColor)
        }
        return (fallbackSymbol ?? "gauge.with.dots.needle.67percent", fallbackTint ?? MoonshotTab.magpie.accentColor)
    }

    var body: some View {
        let brand = MagpieQuotaStyle.agentBrand(provider: provider, name: name)
        let fallback = resolvedFallback()
        let tint = brand?.tint ?? fallback.tint
        let corner = max(7, boxSize * 0.27)

        Group {
            if let brand {
                AgentIcon(brand, size: iconSize)
            } else {
                Image(systemName: fallback.symbol)
                    .font(.system(size: iconSize * 0.68, weight: .semibold))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: boxSize, height: boxSize)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

// MARK: - Smart Compact Quota Card

struct MagpieQuotaCardView: View {
    let entry: MagpieQuotaEntry
    let accent: Color
    var onRefresh: (() -> Void)? = nil
    @State private var showModelDetails = false

    var body: some View {
        let style = MagpieQuotaStyle.iconAndTint(for: entry, accent: accent)
        VStack(alignment: .leading, spacing: 10) {
            headerRow(icon: style.icon, tint: style.tint)

            switch entry.summaryLayout {
            case let .pooled(pools):
                pooledBody(pools)
            case let .creditPool(primary, breakdown):
                creditPoolBody(primary: primary, breakdown: breakdown)
            case let .flat(primary, extra):
                flatBody(primary: primary, extra: extra)
            }

            if let err = entry.error, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    private func headerRow(icon: String, tint: Color) -> some View {
        HStack(alignment: .center, spacing: 10) {
            MagpieBrandBadge(
                provider: entry.provider,
                name: entry.name,
                fallbackSymbol: icon,
                fallbackTint: tint,
                boxSize: 32,
                iconSize: 21
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(entry.serviceDisplayName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    if let node = entry.nodeBadge {
                        Text(node)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                            .foregroundStyle(.blue)
                    }

                    if let plan = entry.shortPlanBadge {
                        let pTint = MagpieQuotaStyle.planTint(plan, accent: accent)
                        Text(plan.uppercased())
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(pTint.opacity(0.14), in: Capsule())
                            .foregroundStyle(pTint)
                    }

                    if entry.last == true {
                        Text("在用")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.green.opacity(0.14), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }

                if let subtitle = entry.accountSubtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 4)

            if let bal = entry.balance {
                Text(MagpieFormat.currency(bal, code: entry.currency))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.green)
            } else if let ts = entry.freshnessTimestamp {
                let fresh = MagpieFormat.freshnessLabel(ts, deferred: entry.readDeferred == true)
                if fresh.isStale, let onRefresh {
                    Button {
                        Haptics.selection()
                        onRefresh()
                    } label: {
                        HStack(spacing: 3) {
                            Text(fresh.text)
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("刷新该渠道实时额度")
                } else {
                    Text(fresh.text)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(fresh.isStale ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.tertiary))
                }
            }
        }
    }

    // MARK: Pooled Layout (e.g., Antigravity Gemini + Claude & GPT)

    @ViewBuilder
    private func pooledBody(_ pools: [MagpieQuotaPoolSummary]) -> some View {
        VStack(spacing: 7) {
            ForEach(pools) { pool in
                let lowest = pool.meters.map(\.remainingFraction).min() ?? 1
                let isDepleted = lowest <= 0.05
                let dotColor: Color = isDepleted ? .teal : MagpieQuotaStyle.color(forRemainingFraction: lowest)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 6, height: 6)
                        Text(pool.poolName)
                            .font(.caption.weight(.semibold))
                        Spacer(minLength: 4)
                        if isDepleted, let resetDate = pool.meters.first(where: { $0.remainingFraction <= 0.05 })?.resetPace()?.resetDate {
                            Text("\(MagpieFormat.exactResetClock(resetDate)) 满血")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.teal)
                        }
                    }

                    let longBottleneck = pool.meters
                        .filter { ($0.inferredWindowSeconds ?? 7 * 86400) > 24 * 3600 }
                        .compactMap(\.effectiveRemainingPct)
                        .min()

                    HStack(alignment: .top, spacing: 10) {
                        ForEach(pool.meters) { meter in
                            let isShort = (meter.inferredWindowSeconds ?? 7 * 86400) <= 24 * 3600
                            compactMeterTile(meter, cappedRemainingPct: isShort ? longBottleneck : nil)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            let allDetails = pools.flatMap(\.detailWindows)
            if !allDetails.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        showModelDetails.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showModelDetails ? "收起模型明细" : "展开 \(allDetails.count) 个模型窗口")
                            .font(.caption2.weight(.medium))
                        Spacer()
                        Image(systemName: showModelDetails ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showModelDetails {
                    VStack(spacing: 6) {
                        ForEach(allDetails) { win in
                            flatWindowRow(win, barHeight: 4)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    private func compactMeterTile(_ meter: MagpieQuotaWindow, cappedRemainingPct: Double? = nil) -> some View {
        let rawFrac = meter.remainingFraction
        let rawPct = meter.effectiveRemainingPct ?? (rawFrac * 100)
        let effectivePct = cappedRemainingPct.map { min(rawPct, max(0, $0)) } ?? rawPct
        let remFrac = min(max(effectivePct / 100.0, 0), 1)
        let pct = Int(effectivePct.rounded())
        let color = meter.isUnactivated ? Color.secondary : MagpieQuotaStyle.color(forRemainingFraction: remFrac)
        let pace = meter.resetPace(cappedRemainingPct: cappedRemainingPct)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(meter.shortLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if meter.isUnactivated {
                    Text("待激活")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(pct <= 0 ? "已清完" : "余 \(pct)%")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(pct <= 0 ? Color.teal : color)
                        .lineLimit(1)
                }
            }
            MagpieRemainingBar(
                remainingFraction: remFrac,
                timeRemainingFraction: pace?.timeRemainingFraction,
                height: 5
            )
            if let pace {
                HStack(spacing: 4) {
                    Text(MagpieFormat.countdown(pace.secondsRemaining))
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(pace.urgency == .sprint ? Color.orange : Color.secondary)
                        .lineLimit(1)
                    Text("· \(MagpieFormat.exactResetClock(pace.resetDate))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                if pct > 5 {
                    Text(pace.burnHint)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(pace.urgency == .sprint ? Color.orange : (pace.urgency == .useFirst ? Color.indigo : Color.secondary))
                        .lineLimit(1)
                }
            } else if meter.notReadSince != nil {
                Text("重置后未消耗")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Credit-Pool Layout (e.g., WorkBuddy)

    @ViewBuilder
    private func creditPoolBody(primary: MagpieQuotaWindow, breakdown: [MagpieQuotaWindow]) -> some View {
        let remFrac = primary.remainingFraction
        let pct = Int((primary.effectiveRemainingPct ?? (remFrac * 100)).rounded())
        let color = MagpieQuotaStyle.color(forRemainingFraction: remFrac)
        let pace = primary.resetPace()

        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(primary.shortLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let creditSummary = MagpieFormat.remainingCredits(primary) {
                        Text(creditSummary)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if let outlasts = primary.outlasts, outlasts > 0 {
                        Text("含 \(MagpieFormat.compactNumber(outlasts)) 不过期")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.10), in: Capsule())
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(pct <= 0 ? "已清完" : "余 \(pct)%")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(pct <= 0 ? Color.teal : color)
                }

                MagpieRemainingBar(
                    remainingFraction: remFrac,
                    timeRemainingFraction: pace?.timeRemainingFraction,
                    height: 6
                )

                if let pace {
                    HStack(spacing: 6) {
                        HStack(spacing: 3) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 10, weight: .semibold))
                            Text("\(MagpieFormat.exactResetClock(pace.resetDate)) 重置 · 剩 \(MagpieFormat.countdown(pace.secondsRemaining))")
                                .font(.caption2.monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(pace.urgency == .sprint ? Color.orange : Color.secondary)

                        Spacer(minLength: 4)

                        if pct > 5 {
                            Text(pace.burnHint)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(pace.urgency == .sprint ? Color.orange : accent)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
            }

            if !breakdown.isEmpty {
                let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: min(2, breakdown.count))
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(breakdown) { sub in
                        let subRem = sub.remainingFraction
                        let subPct = Int((sub.effectiveRemainingPct ?? (subRem * 100)).rounded())
                        let subColor = MagpieQuotaStyle.color(forRemainingFraction: subRem)
                        let subPace = sub.resetPace()
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Text(sub.shortLabel)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                Text("\(subPct)%")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(subColor)
                            }
                            MagpieRemainingBar(
                                remainingFraction: subRem,
                                timeRemainingFraction: subPace?.timeRemainingFraction,
                                height: 4
                            )
                            if let creditSummary = MagpieFormat.remainingCredits(sub) {
                                Text(creditSummary)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
            }
        }
    }

    // MARK: Flat Layout (Codex / Claude / Generic)

    @ViewBuilder
    private func flatBody(primary: [MagpieQuotaWindow], extra: [MagpieQuotaWindow]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(primary) { win in
                flatWindowRow(win, barHeight: 6, showPaceDetails: true)
            }
            if !extra.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        showModelDetails.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showModelDetails ? "收起附加窗口" : "展开 \(extra.count) 项附加窗口")
                            .font(.caption2.weight(.medium))
                        Spacer()
                        Image(systemName: showModelDetails ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                if showModelDetails {
                    ForEach(extra) { win in
                        flatWindowRow(win, barHeight: 4, showPaceDetails: false)
                    }
                }
            }
        }
    }

    private func flatWindowRow(_ win: MagpieQuotaWindow, barHeight: CGFloat, showPaceDetails: Bool = false) -> some View {
        let remFrac = win.remainingFraction
        let pct = Int((win.effectiveRemainingPct ?? (remFrac * 100)).rounded())
        let color = MagpieQuotaStyle.color(forRemainingFraction: remFrac)
        let pace = win.resetPace()

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(win.shortLabel)
                    .font(.caption.weight(showPaceDetails ? .semibold : .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if showPaceDetails, let pace, pace.urgency == .sprint || pace.urgency == .useFirst {
                    let st = MagpieQuotaStyle.urgencyStyle(pace.urgency, accent: accent)
                    HStack(spacing: 2.5) {
                        Image(systemName: st.icon)
                            .font(.system(size: 8.5, weight: .bold))
                        Text(pace.urgency.badgeText)
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(st.tint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(st.tint.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 4)
                Text(pct <= 0 ? "已清完" : "余 \(pct)%")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(pct <= 0 ? Color.teal : color)
                if !showPaceDetails, let reset = MagpieFormat.compactReset(win.resetsAt) {
                    Text("· \(reset)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            MagpieRemainingBar(
                remainingFraction: remFrac,
                timeRemainingFraction: showPaceDetails ? pace?.timeRemainingFraction : nil,
                height: barHeight
            )
            if showPaceDetails, let pace {
                HStack(spacing: 6) {
                    HStack(spacing: 3) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 10, weight: .semibold))
                        Text(
                            pct <= 5
                                ? "\(MagpieFormat.exactResetClock(pace.resetDate)) 满血 · 剩 \(MagpieFormat.countdown(pace.secondsRemaining))"
                                : "\(MagpieFormat.exactResetClock(pace.resetDate)) 重置 · 剩 \(MagpieFormat.countdown(pace.secondsRemaining))"
                        )
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(pct <= 5 ? Color.teal : (pace.urgency == .sprint ? Color.orange : Color.secondary))

                    Spacer(minLength: 4)

                    if pct > 5 {
                        Text(pace.burnHint)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(pace.urgency == .sprint ? Color.orange : (pace.urgency == .useFirst ? Color.indigo : Color.secondary))
                            .fixedSize()
                    }
                }
            } else if showPaceDetails, win.notReadSince != nil {
                Text("上次重置后尚未消耗")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

// MARK: - Reset Burn-Down Sprint Row (Prioritized Use-Before-Reset Queue)

struct MagpieResetSprintRow: View {
    let item: MagpieResetQueueItem
    let rank: Int
    let isReminderScheduled: Bool
    let accent: Color
    let onToggleReminder: () -> Void

    var body: some View {
        let urg = MagpieQuotaStyle.urgencyStyle(item.pace.urgency, accent: accent)
        let remColor = MagpieQuotaStyle.color(forRemainingFraction: item.remainingFraction)

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 9) {
                MagpieBrandBadge(
                    provider: item.provider,
                    name: item.entryName,
                    boxSize: 28,
                    iconSize: 18
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(item.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.86)
                        Text(item.windowLabel)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.11), in: Capsule())
                            .fixedSize()
                    }

                    HStack(spacing: 4) {
                        Text("\(MagpieFormat.exactResetClock(item.pace.resetDate)) 重置")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(item.pace.urgency == .sprint ? Color.orange : Color.secondary)
                        Text("· 剩 \(MagpieFormat.countdown(item.pace.secondsRemaining))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 4)

                Text("余 \(item.remainingPct)%")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(remColor)
                    .fixedSize()

                Button {
                    Haptics.selection()
                    onToggleReminder()
                } label: {
                    Image(systemName: isReminderScheduled ? "bell.badge.fill" : "bell")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isReminderScheduled ? Color.orange : Color.secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            (isReminderScheduled ? Color.orange.opacity(0.14) : Color.secondary.opacity(0.10)),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isReminderScheduled ? "取消重置前提醒" : "设置重置前提醒")
            }

            MagpieRemainingBar(
                remainingFraction: item.remainingFraction,
                timeRemainingFraction: item.pace.timeRemainingFraction,
                height: 6
            )

            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    Image(systemName: urg.icon)
                        .font(.system(size: 9.5, weight: .bold))
                    Text(item.pace.urgency.badgeText)
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(urg.tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(urg.tint.opacity(0.12), in: Capsule())
                .fixedSize()

                if isReminderScheduled {
                    Text("已设\(item.pace.reminderLeadLabel)提醒")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                } else if let surplus = item.pace.surplusPctPoints, surplus >= 8 {
                    Text("比时间多剩 +\(surplus)%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let surplus = item.pace.surplusPctPoints, surplus <= -12 {
                    Text("已用快于进度 \(abs(surplus))%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text(item.pace.burnHint)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(urg.tint)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Standalone 2x2 KPI Cards Grid

struct MagpieKPIGrid: View {
    let usage: MagpieUsageSummary
    let accent: Color

    var body: some View {
        let cacheText: String = {
            if let rate = usage.cacheHitRate {
                return String(format: "%.1f%%", rate * 100)
            }
            return "—"
        }()

        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            spacing: 10
        ) {
            tile(
                title: "调用次数",
                value: "\(usage.calls)",
                subtitle: usage.errors > 0 ? "异常 \(usage.errors) 次" : "全部正常",
                subtitleColor: usage.errors > 0 ? .orange : .secondary,
                icon: "bolt.fill",
                tint: accent
            )
            tile(
                title: "Token 总量",
                value: MagpieFormat.tokens(usage.totalTokens),
                subtitle: "入 \(MagpieFormat.tokens(usage.input)) · 出 \(MagpieFormat.tokens(usage.output))",
                subtitleColor: .secondary,
                icon: "text.word.spacing",
                tint: .blue
            )
            tile(
                title: "估算费用",
                value: MagpieFormat.usd(usage.cost),
                subtitle: usage.unpriced > 0 ? "含 \(usage.unpriced) 次未定价" : "按官方价估算",
                subtitleColor: .secondary,
                icon: "dollarsign.circle.fill",
                tint: .green
            )
            tile(
                title: "缓存命中",
                value: cacheText,
                subtitle: "读 \(MagpieFormat.tokens(usage.cacheRead))",
                subtitleColor: .secondary,
                icon: "memorychip.fill",
                tint: .purple
            )
        }
    }

    private func tile(
        title: String,
        value: String,
        subtitle: String,
        subtitleColor: Color,
        icon: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(subtitleColor)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }
}

// MARK: - Formatting Helpers

enum MagpieFormat {
    private static let formatterLock = NSLock()
    private static let isoWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()
    private static let todayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let fullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private static func parseISO(_ iso: String) -> Date? {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        if let date = isoWithFraction.date(from: iso) { return date }
        return isoPlain.date(from: iso)
    }

    static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 {
            return String(format: "%.1fM", Double(n) / 1_000_000.0)
        }
        if n >= 1_000 {
            return String(format: "%.1fK", Double(n) / 1_000.0)
        }
        return "\(n)"
    }

    static func compactNumber(_ value: Double) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", value / 1_000_000.0)
        }
        if value >= 10_000 {
            return String(format: "%.1fK", value / 1_000.0)
        }
        if value >= 1_000 {
            return String(format: "%.1fK", value / 1_000.0)
        }
        return "\(Int(value.rounded()))"
    }

    static func remainingCredits(_ window: MagpieQuotaWindow) -> String? {
        guard let limit = window.limit, limit > 0, let usedAmount = window.amount else { return nil }
        let rem = max(0, limit - usedAmount)
        return "\(compactNumber(rem)) / \(compactNumber(limit))"
    }

    static func latency(_ ms: Int) -> String {
        if ms >= 1_000 {
            return String(format: "%.1fs", Double(ms) / 1_000.0)
        }
        return "\(ms)ms"
    }

    static func usd(_ value: Double) -> String {
        if value == 0 { return "$0.00" }
        if value < 0.01 { return String(format: "$%.4f", value) }
        return String(format: "$%.2f", value)
    }

    static func currency(_ value: Double, code: String?) -> String {
        let upper = (code ?? "USD").uppercased()
        if upper == "CNY" || upper == "RMB" || upper == "¥" {
            return String(format: "¥%.2f", value)
        }
        return usd(value)
    }

    static func shortTime(_ iso: String) -> String {
        guard let date = parseISO(iso) else { return String(iso.prefix(16)) }
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return Calendar.current.isDateInToday(date)
            ? todayFormatter.string(from: date)
            : fullDateFormatter.string(from: date)
    }

    static func clockTime(_ iso: String) -> String {
        guard let date = parseISO(iso) else { return "" }
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return todayFormatter.string(from: date)
    }

    /// Distinguishes today's live readings (`12:19`) from stale or deferred snapshots (`12-21 · 待刷新`).
    static func freshnessLabel(
        _ iso: String,
        deferred: Bool = false,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> (text: String, isStale: Bool) {
        guard let date = parseISO(iso) else {
            return (deferred ? "待刷新" : "", deferred)
        }
        let age = referenceDate.timeIntervalSince(date)
        let isOld = age > 6 * 3600 || !calendar.isDate(date, inSameDayAs: referenceDate)
        let isStale = deferred || age > 6 * 3600
        formatterLock.lock()
        let base = isOld ? fullDateFormatter.string(from: date) : todayFormatter.string(from: date)
        formatterLock.unlock()
        if deferred {
            return ("\(base) · 待刷新", true)
        }
        return (base, isStale)
    }

    static func relativeReset(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty, let date = parseISO(iso) else { return nil }
        let delta = Int(date.timeIntervalSinceNow)
        if delta <= 0 { return "即将重置" }
        let hours = delta / 3600
        let minutes = (delta % 3600) / 60
        if hours >= 24 {
            return "\(hours / 24)天\(hours % 24)时后重置"
        }
        if hours > 0 {
            return "\(hours)时\(minutes)分后重置"
        }
        return "\(max(1, minutes))分后重置"
    }

    static func compactReset(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty, let date = parseISO(iso) else { return nil }
        let delta = Int(date.timeIntervalSinceNow)
        if delta <= 0 { return "即将" }
        let hours = delta / 3600
        let minutes = (delta % 3600) / 60
        if hours >= 24 {
            let days = hours / 24
            let remHours = hours % 24
            return remHours > 0 ? "\(days)天\(remHours)时后" : "\(days)天后"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)时\(minutes)分后" : "\(hours)时后"
        }
        return "\(max(1, minutes))分后"
    }

    static func countdown(_ seconds: TimeInterval) -> String {
        let delta = Int(seconds)
        if delta <= 0 { return "即将" }
        let hours = delta / 3600
        let minutes = (delta % 3600) / 60
        if hours >= 24 {
            let days = hours / 24
            let remHours = hours % 24
            return remHours > 0 ? "\(days)天\(remHours)时" : "\(days)天"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)时\(minutes)分" : "\(hours)时"
        }
        return "\(max(1, minutes))分"
    }

    /// Human-friendly exact reset clock: `今天 22:59`, `明天 08:00`, `周日 05:58`, or `01/12 13:54`.
    static func exactResetClock(_ date: Date, referenceDate: Date = Date(), calendar: Calendar = .current) -> String {
        formatterLock.lock()
        let hhmm = todayFormatter.string(from: date)
        let mmdd = fullDateFormatter.string(from: date).replacingOccurrences(of: "-", with: "/")
        formatterLock.unlock()

        if calendar.isDate(date, inSameDayAs: referenceDate) {
            return "今天 \(hhmm)"
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: referenceDate),
           calendar.isDate(date, inSameDayAs: tomorrow)
        {
            return "明天 \(hhmm)"
        }
        let deltaDays = date.timeIntervalSince(referenceDate) / 86400.0
        if deltaDays > 0 && deltaDays <= 6.8 {
            let weekday = calendar.component(.weekday, from: date)
            let zhWeekdays = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            if weekday >= 1 && weekday < zhWeekdays.count {
                return "\(zhWeekdays[weekday]) \(hhmm)"
            }
        }
        return mmdd
    }
}
