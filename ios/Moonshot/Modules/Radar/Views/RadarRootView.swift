import SwiftUI

struct RadarRootView: View {
    @EnvironmentObject private var store: RadarStore
    @EnvironmentObject private var magpie: MagpieStore

    @State private var viewMode: RadarViewMode = .situation
    @State private var category: RadarCategoryFilter = .all
    @State private var activeKeyword: String?
    @State private var mustReadOnly = false
    @State private var showSettings = false

    private let accent = Color(uiColor: .systemIndigo)

    var body: some View {
        Group {
            if !magpie.isConfigured {
                unconfiguredView
            } else {
                contentList
            }
        }
        .navigationTitle("AI 视野")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if magpie.isConfigured {
                    Menu {
                        Button {
                            Task { await store.triggerManualRun(using: magpie, push: false) }
                        } label: {
                            Label("立即生成一期（不推送）", systemImage: "sparkles")
                        }
                        .disabled(store.isTriggering || store.status?.running == true)

                        Button {
                            Task { await store.triggerManualRun(using: magpie, push: true) }
                        } label: {
                            Label("生成并推送到飞书/通道", systemImage: "paperplane.fill")
                        }
                        .disabled(store.isTriggering || store.status?.running == true)

                        if store.selectedEdition != nil {
                            Divider()
                            Button {
                                Task { await store.pushEdition(using: magpie) }
                            } label: {
                                Label("推送本期到飞书/通知通道", systemImage: "bell.badge.fill")
                            }
                            .disabled(store.isPushing)
                        }
                    } label: {
                        if store.isTriggering || store.isPushing || store.status?.running == true {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                        }
                    }
                    .accessibilityLabel("生成与推送")
                    .accessibilityIdentifier("radar.run")

                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("AI 视野设置")
                    .accessibilityIdentifier("radar.settings")
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            RadarSettingsSheet()
                .environmentObject(store)
                .environmentObject(magpie)
        }
        .alert(
            store.actionNotice ?? "",
            isPresented: Binding(
                get: { store.actionNotice != nil },
                set: { if !$0 { store.actionNotice = nil } }
            )
        ) {
            Button("好") {}
        }
        .task(id: magpie.activeProfile?.id) {
            if magpie.isConfigured {
                await store.refreshAll(using: magpie, silent: store.selectedEdition != nil)
                store.markLatestRead()
            }
        }
        .onChange(of: store.selectedEdition?.id) { _, _ in
            store.markLatestRead()
            activeKeyword = nil
        }
    }

    // MARK: - Unconfigured Empty State

    private var unconfiguredView: some View {
        List {
            ContentUnavailableView(
                "尚未连接主控网关",
                systemImage: "dot.radiowaves.left.and.right",
                description: Text("AI 视野复用 Magpie 的 mTLS 证书与密钥。请先在「Magpie」标签页连接网关。")
            )
            .listRowBackground(Color.clear)
            Section("思维工具") { RadarRazorGuideLink() }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Main Content (Situation Room <-> Curated 40-Article Feed)

    private var contentList: some View {
        List {
            if store.status?.running == true {
                Section {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.status?.stageLabel ?? "正在生成新一期 AI 视野…")
                                .font(.footnote.weight(.semibold))
                            if let model = store.status?.primaryModel, !model.isEmpty {
                                Text("优先模型：\(model)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
            }

            if let err = store.errorMessage {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("同步异常").font(.footnote.weight(.semibold))
                            Text(err).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button("重试") {
                            Task { await store.refreshAll(using: magpie) }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            if store.editions.count > 1 {
                editionPickerBar
                    .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                    .listRowBackground(Color.clear)
            }

            if let edition = store.selectedEdition {
                let effectiveMode: RadarViewMode = (edition.situation == nil && viewMode == .situation) ? .articles : viewMode

                if edition.situation != nil {
                    RadarModeBar(mode: $viewMode, articleCount: edition.itemCount)
                        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                        .listRowBackground(Color.clear)
                }

                heroSection(edition)

                if effectiveMode == .situation || edition.situation == nil {
                    RadarClassroomSection(edition: edition)
                }

                if effectiveMode == .situation, let situation = edition.situation {
                    RadarSituationRoomSections(
                        edition: edition,
                        situation: situation,
                        accent: accent,
                        onSelectKeyword: { term in
                            category = .all
                            mustReadOnly = false
                            activeKeyword = term
                            withAnimation(.snappy(duration: 0.22)) {
                                viewMode = .articles
                            }
                        },
                        onOpenAllArticles: {
                            activeKeyword = nil
                            withAnimation(.snappy(duration: 0.22)) {
                                viewMode = .articles
                            }
                        }
                    )
                } else {
                    articlesFeedSections(edition)
                }

                auditSection(edition)
            } else if store.isLoading {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载最新 AI 视野简报…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("尚未生成任何期次")
                            .font(.subheadline.weight(.semibold))
                        Text("按你的信源和关注方向生成简报。先看趋势，再从本期文章里选一堂课，跟着例子动手验证。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await store.triggerManualRun(using: magpie) }
                        } label: {
                            Label("立即生成首期简报", systemImage: "sparkles")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isTriggering || store.status?.running == true)
                    }
                    .padding(.vertical, 6)
                }
                Section("思维工具") { RadarRazorGuideLink() }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .font(.subheadline)
        .refreshable {
            await store.refreshAll(using: magpie)
        }
    }

    // MARK: - Articles Feed Mode

    @ViewBuilder
    private func articlesFeedSections(_ edition: RadarEdition) -> some View {
        if let kw = activeKeyword, !kw.isEmpty {
            let totalMatch = edition.sections.reduce(0) { acc, sec in
                acc + sec.items.filter { $0.matches(keyword: kw) }.count
            }
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .foregroundStyle(accent)
                    Text("词云筛选：「\(kw)」· 共 \(totalMatch) 篇相关")
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Button("清除") {
                        withAnimation(.snappy(duration: 0.2)) {
                            activeKeyword = nil
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.vertical, 1)
            }
        }

        categoryFilterBar(edition)
            .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
            .listRowBackground(Color.clear)

        let visibleSections = edition.sections.filter { sec in
            category == .all || sec.id == category.rawValue
        }
        let filteredSections: [(section: RadarSection, items: [RadarItem])] = visibleSections.compactMap { sec in
            let matched = sec.items.filter { item in
                let okKW = activeKeyword.map { item.matches(keyword: $0) } ?? true
                let okScore = !mustReadOnly || item.score >= 5
                return okKW && okScore
            }
            if activeKeyword != nil || mustReadOnly {
                return matched.isEmpty ? nil : (sec, matched)
            }
            return (sec, matched)
        }

        if filteredSections.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("当前筛选条件下暂无匹配文章。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("重置筛选查看全部") {
                        activeKeyword = nil
                        mustReadOnly = false
                        category = .all
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            }
        } else {
            ForEach(filteredSections, id: \.section.id) { pair in
                let sec = pair.section
                let items = pair.items
                Section {
                    if items.isEmpty {
                        Text("本期该栏目暂无入选条目。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            NavigationLink {
                                RadarItemDetailView(
                                    sectionID: sec.id,
                                    sectionTitle: sec.title,
                                    items: items,
                                    initialIndex: index
                                )
                            } label: {
                                radarSummaryRow(item, index: index, sectionID: sec.id)
                            }
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: sectionIcon(sec.id))
                            .foregroundStyle(sectionTint(sec.id))
                        Text(sec.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(items.count) 篇")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .textCase(nil)
                } footer: {
                    if !sec.summary.isEmpty && activeKeyword == nil && !mustReadOnly {
                        Text(sec.summary)
                    }
                }
            }
        }
    }

    // MARK: - Edition History Strip

    private var editionPickerBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(store.editions.prefix(12)) { item in
                    let active = store.selectedEdition?.id == item.id
                    Button {
                        Haptics.selection()
                        Task { await store.selectEdition(id: item.id, using: magpie) }
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(slotTint(item.slot))
                                .frame(width: 6, height: 6)
                            Text(item.shortChipTitle)
                                .font(.caption.weight(active ? .semibold : .regular))
                        }
                        .foregroundStyle(active ? .white : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            active ? accent : Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: - Hero Executive Summary Card

    private func heroSection(_ edition: RadarEdition) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(edition.slotLabel)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(slotTint(edition.slot).opacity(0.16), in: Capsule())
                        .foregroundStyle(slotTint(edition.slot))

                    if let mood = edition.situation?.mood, !mood.isEmpty {
                        Text(mood)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .foregroundStyle(.orange)
                    }

                    Text("\(edition.itemCount) 篇")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 4)

                    modelPill(edition)
                }

                Text(edition.headline)
                    .font(.headline.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)

                if !edition.executiveSummary.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(edition.executiveSummary.enumerated()), id: \.offset) { idx, bullet in
                            HStack(alignment: .top, spacing: 7) {
                                Text("\(idx + 1)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(accent)
                                    .frame(width: 16, height: 16)
                                    .background(accent.opacity(0.12), in: Circle())
                                    .padding(.top, 1)
                                Text(bullet)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, 2)
                }

                HStack(spacing: 8) {
                    if let next = store.nextRunAt {
                        Label("下期 \(MagpieFormat.shortTime(next))", systemImage: "clock")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if let pushed = edition.pushResults.first(where: \.ok) {
                        Label("已推\(pushed.channelLabel)", systemImage: "paperplane.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                    Spacer()
                    Text(MagpieFormat.shortTime(edition.createdAt))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .padding(.top, 2)
            }
            .padding(.vertical, 4)
        }
    }

    private func modelPill(_ edition: RadarEdition) -> some View {
        let brand = MagpieQuotaStyle.agentBrand(provider: edition.modelUsed, name: edition.modelUsed)
        let isFree = edition.modelUsed.lowercased().contains("free")
        let tint: Color = edition.status == "degraded" ? .red : (edition.fallbackUsed ? .orange : (isFree ? .green : accent))

        return HStack(spacing: 4) {
            if let brand {
                AgentIcon(brand, size: 12)
            } else {
                Image(systemName: edition.fallbackUsed ? "arrow.triangle.branch" : "cpu")
                    .font(.system(size: 10))
            }
            Text(edition.fallbackUsed ? "降级 · \(edition.shortModelName)" : edition.shortModelName)
                .lineLimit(1)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(tint.opacity(0.12), in: Capsule())
    }

    // MARK: - Category + Must-Read Filter Pills

    private func categoryFilterBar(_ edition: RadarEdition) -> some View {
        let availableIDs = Set(edition.sections.map(\.id))
        let filters = RadarCategoryFilter.allCases.filter { $0 == .all || availableIDs.contains($0.rawValue) }
        let mustReadCount = edition.sections.reduce(0) { acc, sec in
            acc + sec.items.filter { $0.score >= 5 }.count
        }

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if mustReadCount > 0 {
                    Button {
                        Haptics.selection()
                        withAnimation(.snappy(duration: 0.2)) {
                            mustReadOnly.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "flame.fill").font(.caption2)
                            Text("仅看必读")
                                .font(.caption.weight(mustReadOnly ? .semibold : .regular))
                            Text("\(mustReadCount)")
                                .font(.caption2.monospacedDigit())
                                .opacity(0.8)
                        }
                        .foregroundStyle(mustReadOnly ? .white : .red)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            mustReadOnly ? Color.red : Color.red.opacity(0.11),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }

                ForEach(filters) { f in
                    let selected = category == f
                    let count = f == .all
                        ? edition.itemCount
                        : (edition.sections.first(where: { $0.id == f.rawValue })?.items.count ?? 0)
                    Button {
                        Haptics.selection()
                        withAnimation(.snappy(duration: 0.2)) {
                            category = f
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: f.iconName)
                                .font(.caption2)
                            Text(f.title)
                                .font(.caption.weight(selected ? .semibold : .regular))
                            Text("\(count)")
                                .font(.caption2.monospacedDigit())
                                .opacity(0.75)
                        }
                        .foregroundStyle(selected ? .white : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            selected ? accent : Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: - Scannable Summary Card (Tap -> RadarItemDetailView)

    private func radarSummaryRow(_ item: RadarItem, index: Int, sectionID: String) -> some View {
        let tint = sectionTint(sectionID)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text("\(index + 1)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(index < 3 ? tint : .secondary)
                    .frame(width: 17, height: 17)
                    .background((index < 3 ? tint : Color.secondary).opacity(0.12), in: Circle())

                if !item.tag.isEmpty {
                    Text(item.tag)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(tint.opacity(0.13), in: Capsule())
                        .foregroundStyle(tint)
                }

                if item.score >= 5 {
                    Text("必读")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.red.opacity(0.13), in: Capsule())
                        .foregroundStyle(.red)
                }

                Spacer(minLength: 4)

                if !item.meta.isEmpty {
                    Text(item.meta)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Text(item.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)

            if !item.takeaway.isEmpty {
                Text(item.takeaway)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                if !item.keyPoints.isEmpty {
                    Label("\(item.keyPoints.count) 要点", systemImage: "list.bullet")
                }
                if !item.discussion.isEmpty {
                    Label(sectionID == "hackernews" ? "含评论争议" : "含局限评估", systemImage: "bubble.left.and.bubble.right")
                        .foregroundStyle(.orange)
                }
                if !item.whyItMatters.isEmpty {
                    Label("启发", systemImage: "lightbulb")
                        .foregroundStyle(.green)
                }
                Spacer(minLength: 0)
                if store.deepDives[item] != nil {
                    Text("已深挖")
                        .foregroundStyle(.purple)
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Model, Push & Source Diagnostics Footer

    private func auditSection(_ edition: RadarEdition) -> some View {
        Section {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("实际分析模型").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(edition.modelUsed).font(.caption.monospaced())
                    }
                    if edition.usage.totalTokens > 0 {
                        HStack {
                            Text("Token 消耗").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text("入 \(MagpieFormat.tokens(edition.usage.promptTokens)) · 出 \(MagpieFormat.tokens(edition.usage.completionTokens))")
                                .font(.caption.monospacedDigit())
                        }
                    }

                    if !edition.pushResults.isEmpty {
                        Divider()
                        Text("推送回执").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(edition.pushResults) { pr in
                            HStack(spacing: 6) {
                                Image(systemName: pr.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(pr.ok ? .green : .red)
                                Text(pr.channelLabel).font(.caption2)
                                Spacer()
                                Text(pr.ok ? MagpieFormat.latency(pr.ms) : pr.error)
                                    .font(.caption2)
                                    .foregroundStyle(pr.ok ? Color.secondary : Color.red)
                                    .lineLimit(1)
                            }
                        }
                    }

                    if !edition.attempts.isEmpty {
                        Divider()
                        Text("模型调用链").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(edition.attempts) { att in
                            HStack(spacing: 6) {
                                Image(systemName: att.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(att.ok ? .green : .red)
                                Text(att.model).font(.caption2.monospaced()).lineLimit(1)
                                Spacer()
                                Text(MagpieFormat.latency(att.ms)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            if !att.error.isEmpty {
                                Text(att.error).font(.caption2).foregroundStyle(.red).lineLimit(2)
                            }
                        }
                    }

                    if !edition.sourceStats.isEmpty {
                        Divider()
                        Text("信源抓取状态").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(edition.sourceStats.keys.sorted(), id: \.self) { key in
                            if let stat = edition.sourceStats[key] {
                                HStack(spacing: 6) {
                                    Image(systemName: stat.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(stat.ok ? .green : .orange)
                                    Text(key).font(.caption2.monospaced())
                                    Spacer()
                                    Text("\(stat.rawCount) 原始 · \(MagpieFormat.latency(stat.ms))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } label: {
                Label("本期生成、推送与降级链路", systemImage: "cpu")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Visual Helpers

    private func slotTint(_ slot: String) -> Color {
        switch slot {
        case "morning": return .orange
        case "evening": return .indigo
        default: return .teal
        }
    }

    private func sectionIcon(_ id: String) -> String {
        switch id {
        case "aihot": return "flame.fill"
        case "hackernews": return "bubble.left.and.bubble.right.fill"
        case "github": return "chevron.left.forwardslash.chevron.right"
        case "papers_products": return "doc.text.magnifyingglass"
        default: return "sparkles"
        }
    }

    private func sectionTint(_ id: String) -> Color {
        switch id {
        case "aihot": return .red
        case "hackernews": return .orange
        case "github": return .purple
        case "papers_products": return .blue
        default: return accent
        }
    }
}
