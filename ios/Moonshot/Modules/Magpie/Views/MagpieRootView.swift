import Charts
import SwiftUI

struct MagpieRootView: View {
    @EnvironmentObject private var store: MagpieStore
    @ObservedObject var router: MoonshotRouter

    @State private var showManualConnect = false
    @State private var showGatewayPicker = false
    @State private var showSignIn = false
    @State private var showNewKey = false

    @State private var chartMetric: ChartMetric = .tokens
    @State private var rankingTab: RankingTab = .models
    @State private var routingQuery = ""
    @State private var showErrorsOnly = false
    @State private var expandedRequestIDs: Set<String> = []
    @State private var showAccountsList = false
    @State private var resetQueueSort: MagpieResetQueueSort = .burnPriority
    @State private var showAllResetItems = false
    @State private var sortQuotasByReset = false

    private let accent = MoonshotTab.magpie.accentColor

    private enum ChartMetric: String, CaseIterable, Identifiable {
        case tokens = "Tokens"
        case calls = "调用"
        case cost = "费用"
        var id: String { rawValue }
    }

    private enum RankingTab: String, CaseIterable, Identifiable {
        case models = "模型"
        case providers = "渠道"
        var id: String { rawValue }
    }

    private let routingChoices: [(value: String, short: String, title: String)] = [
        ("", "默认", "默认策略"),
        ("smart", "智能", "智能 (smart)"),
        ("fast", "最快", "最快优先 (fast)"),
        ("order", "顺序", "固定顺序 (order)"),
        ("rotate", "轮询", "轮询 (rotate)"),
        ("usage", "按量", "按量均衡 (usage)"),
        ("pace", "匀速", "按速率 (pace)"),
        ("drain", "耗尽切", "耗尽切换 (drain)"),
    ]

    var body: some View {
        NavigationStack {
            Group {
                if let profile = store.activeProfile {
                    connectedContent(profile)
                } else {
                    onboardingView
                }
            }
            .navigationTitle(store.activeProfile?.name ?? "Magpie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !store.profiles.isEmpty {
                        Button { showGatewayPicker = true } label: {
                            Label("切换网关", systemImage: "server.rack")
                        }
                        .accessibilityIdentifier("magpie.gateways")
                    }
                }
                ToolbarItem(placement: .principal) {
                    if let profile = store.activeProfile {
                        navPrincipalTitle(profile)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if store.isConfigured {
                        Button {
                            Task { await store.refreshAll() }
                        } label: {
                            if store.isLoading {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(store.isLoading)
                        .accessibilityIdentifier("magpie.refresh")
                    }
                    Menu {
                        Button(action: pasteLink) {
                            Label("粘贴 Magpie 配置链接", systemImage: "doc.on.clipboard")
                        }
                        Button { showManualConnect = true } label: {
                            Label("手动添加网关", systemImage: "plus.circle")
                        }
                        if store.isConfigured {
                            Divider()
                            Button { showSignIn = true } label: {
                                Label("远程 OAuth 登录账号", systemImage: "person.badge.plus")
                            }
                            Button { showNewKey = true } label: {
                                Label("新建客户端密钥", systemImage: "key.fill")
                            }
                            Button {
                                Task { await store.forceRefreshQuotas() }
                            } label: {
                                Label("立即刷新全部额度", systemImage: "gauge.with.dots.needle.67percent")
                            }
                        }
                    } label: {
                        Label("操作", systemImage: "plus")
                    }
                    .accessibilityIdentifier("magpie.add")
                }
            }
            .sheet(item: $store.incomingInvite) { invite in
                MagpieConnectSheet(invite: invite)
                    .environmentObject(store)
            }
            .sheet(isPresented: $showManualConnect) {
                MagpieConnectSheet(invite: nil)
                    .environmentObject(store)
            }
            .sheet(isPresented: $showGatewayPicker) {
                MagpieGatewayListSheet(onAddNew: {
                    showGatewayPicker = false
                    showManualConnect = true
                })
                .environmentObject(store)
            }
            .sheet(isPresented: $showSignIn) {
                MagpieSignInSheet()
                    .environmentObject(store)
            }
            .sheet(isPresented: $showNewKey) {
                MagpieNewKeySheet()
                    .environmentObject(store)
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
            .task(id: store.activeProfile?.id) {
                if store.isConfigured && store.snapshot.updatedAt == nil {
                    await store.refreshAll()
                }
            }
        }
    }

    // MARK: - Nav Bar Principal Status Title

    private func navPrincipalTitle(_ profile: MagpieGatewayProfile) -> some View {
        let enabledCount = store.snapshot.providers.filter(\.isEnabled).count
        let totalCount = store.snapshot.providers.count
        let models = store.snapshot.gateway?.models ?? store.snapshot.providers.reduce(0) { $0 + $1.exposed }
        let healthy = store.errorMessage == nil && store.snapshot.updatedAt != nil

        return VStack(spacing: 1) {
            Text(profile.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)

            HStack(spacing: 4) {
                Circle()
                    .fill(healthy ? Color.green : Color.orange)
                    .frame(width: 6, height: 6)
                if totalCount > 0 {
                    Text("\(enabledCount)/\(totalCount) 渠道 · \(models) 模型")
                        .lineLimit(1)
                } else {
                    Text(profile.host)
                        .lineLimit(1)
                }
                if profile.useMTLS {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.green)
                }
                if let ms = store.snapshot.latencyMs {
                    Text(MagpieFormat.latency(ms))
                        .monospacedDigit()
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Onboarding

    private var onboardingView: some View {
        List {
            MoonBanner(
                title: "接入 Magpie 网关",
                detail: "在手机上查看实时额度、用量走势与远端渠道控制",
                label: "粘贴配置链接",
                icon: "doc.on.clipboard",
                action: pasteLink
            )
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            Section {
                Button { showManualConnect = true } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("手动填写网关地址与密钥").font(.subheadline.weight(.medium))
                            Text("支持中继 mTLS 双向认证或局域网直连")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundStyle(accent)
                    }
                }
                .buttonStyle(.plain)
            } header: {
                Text("连接方式")
            }

            Section("当前设备 mTLS 证书") {
                if let host = RelayClientCertificateStore.shared.enrolledHost {
                    LabeledContent("已登记主机", value: host)
                    Label(
                        RelayClientCertificateStore.shared.hasActiveIdentity ? "设备证书就绪，可直接复用" : "证书已保存但钥匙串身份不可用",
                        systemImage: RelayClientCertificateStore.shared.hasActiveIdentity ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(RelayClientCertificateStore.shared.hasActiveIdentity ? .green : .orange)
                } else {
                    Text("尚未登记 mTLS 设备证书。若连接公网 mTLS 网关，请先在工作台「设备与身份」确认证书。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .font(.subheadline)
    }

    // MARK: - Connected Main Layout

    private func connectedContent(_ profile: MagpieGatewayProfile) -> some View {
        let hasProviderIssue = store.snapshot.providers.contains { $0.isEnabled && !$0.ready }

        return List {
            MagpieSectionBar(selection: $store.section, providerAlertDot: hasProviderIssue)
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)

            if let err = store.errorMessage {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("同步异常").font(.footnote.weight(.semibold))
                            Text(err).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button("重试") {
                            Task { await store.refreshAll() }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
            }

            switch store.section {
            case .dashboard:
                dashboardSections
            case .providers:
                providersSections
            case .routing:
                routingSections
            case .keys:
                keysSections
            case .requests:
                requestsSections
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .font(.subheadline)
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            await store.refreshAll()
        }
    }

    // MARK: - 1. Dashboard (Quota-First Mobile Hierarchy)

    @ViewBuilder
    private var dashboardSections: some View {
        let rawActiveQuotas = store.snapshot.quotas.filter(\.hasLiveQuota)
        let activeQuotas: [MagpieQuotaEntry] = {
            guard sortQuotasByReset else { return rawActiveQuotas }
            return rawActiveQuotas.sorted { lhs, rhs in
                switch (lhs.soonestActiveResetDate(), rhs.soonestActiveResetDate()) {
                case let (l?, r?): return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.serviceDisplayName < rhs.serviceDisplayName
                }
            }
        }()
        let resetQueue = MagpieResetQueueItem.buildQueue(from: rawActiveQuotas, sort: resetQueueSort)
        let noticeQuotas = store.snapshot.quotas.filter { !$0.hasLiveQuota }
        let unsignedPlugins = store.snapshot.actionableUnsignedPlugins

        // 0) Reset Burn-Down Sprint Queue (Use-Before-Reset Priority)
        if !resetQueue.isEmpty {
            let visibleResetItems = showAllResetItems ? resetQueue : Array(resetQueue.prefix(4))
            Section {
                ForEach(Array(visibleResetItems.enumerated()), id: \.element.id) { index, item in
                    MagpieResetSprintRow(
                        item: item,
                        rank: index + 1,
                        isReminderScheduled: store.scheduledReminderIDs.contains(item.notificationIdentifier),
                        accent: accent
                    ) {
                        Task { await store.toggleResetReminder(for: item) }
                    }
                }

                if resetQueue.count > 4 {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            showAllResetItems.toggle()
                        }
                    } label: {
                        HStack {
                            Text(showAllResetItems ? "收起其余窗口" : "展开全部 \(resetQueue.count) 个待重置窗口")
                                .font(.caption.weight(.medium))
                            Spacer()
                            Image(systemName: showAllResetItems ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "flame.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                        Text("重置清仓建议")
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 2) {
                        ForEach(MagpieResetQueueSort.allCases) { mode in
                            let selected = resetQueueSort == mode
                            Button {
                                guard resetQueueSort != mode else { return }
                                Haptics.selection()
                                withAnimation(.snappy(duration: 0.2)) {
                                    resetQueueSort = mode
                                }
                            } label: {
                                Text(mode.rawValue)
                                    .font(.caption2.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? .white : .secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(selected ? accent : Color.secondary.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .textCase(nil)
            } footer: {
                Text("进度条竖线代表本周期剩余时间占比；彩色条超出竖线越多，越建议重置前优先用完。点右侧铃铛可设重置前清仓提醒。")
                    .font(.caption2)
            }
        }

        // 1) Live Subscription & Balance Quotas — Above the Fold!
        Section {
            if activeQuotas.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "gauge.with.dots.needle.33percent")
                            .foregroundStyle(.secondary)
                        Text("暂无订阅或余额额度卡片，可刷新额度或通过 OAuth 登录账号。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        Button {
                            Task { await store.forceRefreshQuotas() }
                        } label: {
                            Label(store.isRefreshingQuotas ? "刷新中…" : "刷新额度", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isRefreshingQuotas)

                        Button {
                            showSignIn = true
                        } label: {
                            Label("OAuth 登录", systemImage: "person.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(activeQuotas) { entry in
                    MagpieQuotaCardView(entry: entry, accent: accent) {
                        Task { await store.refreshQuotaProvider(entry.provider) }
                    }
                }
            }

            ForEach(unsignedPlugins) { plugin in
                pluginStatusRow(plugin)
            }

            if !noticeQuotas.isEmpty {
                DisclosureGroup {
                    ForEach(noticeQuotas) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.serviceDisplayName)
                                .font(.caption.weight(.semibold))
                            Text(item.error ?? "该渠道未返回独立余额信息，可正常转发调用。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                } label: {
                    let names = noticeQuotas.map(\.serviceDisplayName).joined(separator: "、")
                    Label("\(names) 无独立余额查询", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack(spacing: 8) {
                Text("订阅与额度")
                Spacer()
                if rawActiveQuotas.count > 1 {
                    Button {
                        Haptics.selection()
                        withAnimation(.snappy(duration: 0.2)) {
                            sortQuotasByReset.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 10, weight: .semibold))
                            Text(sortQuotasByReset ? "按重置排" : "默认顺序")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(sortQuotasByReset ? accent : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            (sortQuotasByReset ? accent.opacity(0.13) : Color.secondary.opacity(0.10)),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    Task { await store.forceRefreshQuotas() }
                } label: {
                    HStack(spacing: 4) {
                        if store.isRefreshingQuotas {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption2.weight(.semibold))
                        }
                        Text(store.isRefreshingQuotas ? "刷新中" : "刷新")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .disabled(store.isRefreshingQuotas)
            }
            .textCase(nil)
        }

        // 2) Usage Overview (Period Chips + Crisp 2x2 KPI Cards)
        Section {
            MagpieKPIGrid(usage: store.snapshot.usage, accent: accent)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        } header: {
            HStack(spacing: 8) {
                Text("用量统计")
                Spacer(minLength: 4)
                MagpiePeriodChips(selected: store.period, accent: accent) { next in
                    Task { await store.changePeriod(next) }
                }
            }
            .textCase(nil)
        }

        // 3) Trend Chart (Only when period actually has non-zero activity)
        if store.snapshot.usage.series.contains(where: { $0.calls > 0 || $0.totalTokens > 0 || $0.cost > 0 }) {
            Section {
                usageChart
                    .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 12, trailing: 14))
            }
        }

        // 4) Unified Models & Providers Breakdown
        let hasModels = !store.snapshot.usage.models.isEmpty
        let hasProviders = !store.snapshot.usage.providers.isEmpty
        if hasModels || hasProviders {
            let activeTab: RankingTab = {
                if rankingTab == .models && !hasModels { return .providers }
                if rankingTab == .providers && !hasProviders { return .models }
                return rankingTab
            }()
            let items = activeTab == .models ? store.snapshot.usage.models : store.snapshot.usage.providers
            let maxMetric = max(1.0, items.map { $0.cost > 0 ? $0.cost : Double($0.totalTokens > 0 ? $0.totalTokens : $0.calls) }.max() ?? 1.0)

            Section {
                ForEach(Array(items.prefix(6).enumerated()), id: \.element.id) { index, item in
                    let val = item.cost > 0 ? item.cost : Double(item.totalTokens > 0 ? item.totalTokens : item.calls)
                    let ratio = min(max(val / maxMetric, 0.04), 1.0)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text("\(index + 1)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(index == 0 ? accent : .secondary)
                                .frame(width: 18, height: 18)
                                .background(
                                    (index == 0 ? accent : Color.secondary).opacity(0.12),
                                    in: Circle()
                                )

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(
                                    activeTab == .models
                                        ? "\(item.calls) 次 · \(MagpieFormat.tokens(item.totalTokens)) tokens"
                                        : "\(item.calls) 次 · \(MagpieFormat.tokens(item.totalTokens)) tokens" + (item.errors > 0 ? " · 异常 \(item.errors)" : "")
                                )
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Text(MagpieFormat.usd(item.cost))
                                .font(.caption.monospacedDigit().weight(.semibold))
                        }

                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.secondary.opacity(0.10))
                                Capsule()
                                    .fill(accent.opacity(index == 0 ? 0.85 : 0.45))
                                    .frame(width: max(4, proxy.size.width * ratio))
                            }
                        }
                        .frame(height: 3)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                HStack {
                    Text("消耗排行（\(store.period.label)）")
                    Spacer()
                    if hasModels && hasProviders {
                        HStack(spacing: 2) {
                            ForEach(RankingTab.allCases) { tab in
                                let active = activeTab == tab
                                Button {
                                    rankingTab = tab
                                } label: {
                                    Text(tab.rawValue)
                                        .font(.caption2.weight(active ? .semibold : .regular))
                                        .foregroundStyle(active ? .white : .secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(active ? accent : Color.secondary.opacity(0.12), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .textCase(nil)
            }
        }
    }

    private var usageChart: some View {
        let series = store.snapshot.usage.series

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("用量趋势")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(store.snapshot.usage.bucket == "hour" ? "· 按小时" : "· 按天")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                HStack(spacing: 2) {
                    ForEach(ChartMetric.allCases) { m in
                        let selected = chartMetric == m
                        Button {
                            chartMetric = m
                        } label: {
                            Text(m.rawValue)
                                .font(.caption2.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    selected ? Color.secondary.opacity(0.18) : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Chart(series) { point in
                let yVal: Double = {
                    switch chartMetric {
                    case .tokens: return Double(point.totalTokens)
                    case .calls: return Double(point.calls)
                    case .cost: return point.cost
                    }
                }()
                BarMark(
                    x: .value("时间", point.label),
                    y: .value(chartMetric.rawValue, yVal)
                )
                .foregroundStyle(accent.gradient)
                .cornerRadius(3)
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) {
                    AxisValueLabel().font(.caption2)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let num = value.as(Double.self) {
                            switch chartMetric {
                            case .tokens: Text(MagpieFormat.tokens(Int(num))).font(.caption2)
                            case .calls: Text("\(Int(num))").font(.caption2)
                            case .cost: Text(MagpieFormat.usd(num)).font(.caption2)
                            }
                        }
                    }
                }
            }
            .frame(height: 132)
        }
    }

    private func pluginStatusRow(_ plugin: MagpiePluginItem, isOptionalSibling: Bool = false) -> some View {
        HStack(spacing: 10) {
            MagpieBrandBadge(
                provider: plugin.id,
                name: plugin.name,
                fallbackSymbol: plugin.signedIn ? "checkmark.seal.fill" : "puzzlepiece.extension.fill",
                fallbackTint: plugin.signedIn ? .green : (isOptionalSibling ? .secondary : accent),
                boxSize: 28,
                iconSize: 18
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.name).font(.subheadline.weight(.medium))
                Text(
                    plugin.signedIn
                        ? "已登录 · \(plugin.models) 个模型"
                        : (isOptionalSibling
                            ? "同插件包可选版本（\(plugin.models) 个模型）· 未启用"
                            : "插件已就绪（\(plugin.models) 个模型）· 待登录")
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if plugin.signedIn {
                Text("已登录")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.12), in: Capsule())
                    .foregroundStyle(.green)
            } else if !isOptionalSibling {
                Button("去登录") {
                    showSignIn = true
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 2. Providers Control Plane

    @ViewBuilder
    private var providersSections: some View {
        let enabledCount = store.snapshot.providers.filter(\.isEnabled).count
        let pluginIDs = Set(store.snapshot.plugins.map(\.id))

        Section {
            if store.snapshot.providers.isEmpty {
                Text("暂无已配置渠道。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.snapshot.providers) { provider in
                    providerCard(provider, isPlugin: pluginIDs.contains(provider.id))
                }
            }
        } header: {
            Text("已注册渠道 · \(enabledCount)/\(store.snapshot.providers.count) 启用")
                .textCase(nil)
        }

        if !store.snapshot.plugins.isEmpty {
            let signedPlugins = store.snapshot.plugins.filter(\.signedIn)
            let actionable = store.snapshot.actionableUnsignedPlugins
            let siblings = store.snapshot.optionalSiblingPlugins

            Section("订阅插件") {
                ForEach(signedPlugins) { plugin in
                    pluginStatusRow(plugin)
                }
                ForEach(actionable) { plugin in
                    pluginStatusRow(plugin)
                }
                if !siblings.isEmpty {
                    DisclosureGroup {
                        ForEach(siblings) { plugin in
                            pluginStatusRow(plugin, isOptionalSibling: true)
                        }
                    } label: {
                        Text("同插件包其他未启用版本（\(siblings.count)）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }

        if !store.snapshot.accounts.isEmpty {
            Section {
                DisclosureGroup(isExpanded: $showAccountsList) {
                    ForEach(store.snapshot.accounts) { acct in
                        HStack(spacing: 10) {
                            MagpieBrandBadge(
                                provider: acct.provider,
                                name: acct.providerName,
                                fallbackSymbol: acct.kind == "account" ? "person.crop.circle.fill" : "key.fill",
                                fallbackTint: acct.kind == "account" ? accent : .secondary,
                                boxSize: 26,
                                iconSize: 17
                            )

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(acct.providerName)
                                        .font(.subheadline.weight(.medium))
                                    if let plan = acct.plan, !plan.isEmpty {
                                        Text(plan)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(accent.opacity(0.12), in: Capsule())
                                            .foregroundStyle(accent)
                                    }
                                }
                                Text(acct.displayName)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Text(acct.on ? "启用" : "停用")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background((acct.on ? Color.green : Color.secondary).opacity(0.12), in: Capsule())
                                .foregroundStyle(acct.on ? .green : .secondary)
                        }
                    }
                } label: {
                    HStack {
                        Text("全部凭证与账号")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text("\(store.snapshot.accounts.count) 项")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func providerCard(_ provider: MagpieProviderItem, isPlugin: Bool) -> some View {
        let isBusy = store.busyProviderIDs.contains(provider.id)
        let isTesting = store.testingProviders.contains(provider.id)
        let isFederated = provider.id == "sg" || provider.chat.contains("/magpie-api") || provider.name.lowercased().contains("magpie")
        let routingShort = routingChoices.first(where: { $0.value == provider.routing })?.short ?? provider.routing

        return VStack(alignment: .leading, spacing: 9) {
            // Row 1: Identity + Status Toggle
            HStack(alignment: .center, spacing: 9) {
                if let brand = MagpieQuotaStyle.agentBrand(provider: provider.id, name: provider.name) {
                    ZStack(alignment: .bottomTrailing) {
                        MagpieBrandBadge(
                            provider: provider.id,
                            name: provider.name,
                            fallbackTint: brand.tint,
                            boxSize: 28,
                            iconSize: 18
                        )
                        Circle()
                            .fill(provider.isEnabled ? (provider.ready ? Color.green : Color.orange) : Color.secondary.opacity(0.5))
                            .frame(width: 7, height: 7)
                            .overlay(Circle().stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 1.5))
                    }
                } else {
                    Circle()
                        .fill(provider.isEnabled ? (provider.ready ? Color.green : Color.orange) : Color.secondary.opacity(0.45))
                        .frame(width: 8, height: 8)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(provider.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if isFederated {
                            providerTag("远程联邦", tint: .blue)
                        } else if isPlugin {
                            providerTag("插件订阅", tint: .purple)
                        }
                    }
                    Text(provider.host.isEmpty ? provider.id : provider.host)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                Toggle("", isOn: Binding(
                    get: { provider.isEnabled },
                    set: { _ in Task { await store.toggleProvider(provider) } }
                ))
                .labelsHidden()
                .disabled(isBusy)
            }

            // Row 2: Protocols + Models + Masked Key (Flow Layout — never clips on narrow phones)
            MagpieFlowLayout(spacing: 6, rowSpacing: 5) {
                ForEach(provider.speaks, id: \.self) { proto in
                    Text(proto)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.12), in: Capsule())
                        .foregroundStyle(accent)
                }

                Text("\(provider.exposed)/\(provider.totalModels) 模型")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.10), in: Capsule())
                    .foregroundStyle(.secondary)

                if let masked = provider.maskedKey, !masked.isEmpty {
                    Text(masked)
                        .font(.caption2.monospaced())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.08), in: Capsule())
                        .foregroundStyle(.tertiary)
                }
            }

            // Optional Test Results Box
            if let results = store.providerTests[provider.id], !results.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(results) { res in
                        HStack(spacing: 6) {
                            Image(systemName: res.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(res.ok ? .green : .red)
                                .font(.caption)
                            Text("\(res.protocolName) · \(res.model.isEmpty ? "HTTP \(res.status)" : res.model)")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Text(MagpieFormat.latency(res.ms))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if let err = res.error, !err.isEmpty {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                    }
                }
                .padding(8)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            // Row 3: Clean Action Bar (fits cleanly on 375pt iPhone SE)
            HStack(spacing: 8) {
                Button {
                    Task { await store.testProvider(provider) }
                } label: {
                    HStack(spacing: 4) {
                        if isTesting {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "bolt.horizontal.circle")
                        }
                        Text("测速").lineLimit(1)
                    }
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isTesting || isBusy)

                Button {
                    Task { await store.refreshProviderModels(provider) }
                } label: {
                    Label("刷模型", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)

                Spacer(minLength: 4)

                Menu {
                    ForEach(routingChoices, id: \.value) { choice in
                        Button {
                            Task { await store.updateProviderRouting(provider, routing: choice.value) }
                        } label: {
                            HStack {
                                Text(choice.title)
                                if provider.routing == choice.value {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(routingShort).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9))
                    }
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
            }
        }
        .padding(.vertical, 4)
    }

    private func providerTag(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(tint.opacity(0.12), in: Capsule())
            .foregroundStyle(tint)
    }

    // MARK: - 3. Routing Groups

    @ViewBuilder
    private var routingSections: some View {
        let query = routingQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allGroups = store.snapshot.routingGroups
        let filtered = query.isEmpty ? allGroups : allGroups.filter { group in
            group.name.lowercased().contains(query)
                || group.ref.lowercased().contains(query)
                || group.members.contains { $0.lowercased().contains(query) }
        }
        let manualGroups = filtered.filter { !$0.auto }
        let autoGroups = filtered.filter(\.auto)

        if allGroups.count > 4 {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                TextField("搜索路由组、模型或渠道", text: $routingQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !routingQuery.isEmpty {
                    Button {
                        routingQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
        }

        if filtered.isEmpty {
            Section {
                Text(allGroups.isEmpty ? "暂无路由组。当多个渠道提供同一模型时，Magpie 会自动聚合容灾路由组。" : "没有匹配「\(routingQuery)」的路由组。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else {
            if !manualGroups.isEmpty {
                Section("自定义路由组（\(manualGroups.count)）") {
                    ForEach(manualGroups) { group in
                        routingGroupRow(group)
                    }
                }
            }

            if !autoGroups.isEmpty {
                Section("自动容灾聚合（\(autoGroups.count)）") {
                    ForEach(autoGroups) { group in
                        routingGroupRow(group)
                    }
                }
            }
        }
    }

    private func routingGroupRow(_ group: MagpieRoutingGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(group.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if group.auto {
                            Text("自动")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.blue.opacity(0.12), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                    }
                    Text(group.ref)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if !group.auto {
                    Toggle("", isOn: Binding(
                        get: { group.isEnabled },
                        set: { _ in Task { await store.toggleRoutingGroup(group) } }
                    ))
                    .labelsHidden()
                } else {
                    Image(systemName: group.ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(group.ready ? .green : .orange)
                }
            }

            if !group.displayMembers.isEmpty {
                MagpieFlowLayout(spacing: 6, rowSpacing: 5) {
                    ForEach(group.displayMembers) { member in
                        HStack(spacing: 4) {
                            if let brand = MagpieQuotaStyle.agentBrand(provider: member.providerLabel, name: member.modelLabel) {
                                AgentIcon(brand, size: 11)
                            } else {
                                Circle()
                                    .fill(member.ready ? Color.green : Color.orange)
                                    .frame(width: 5, height: 5)
                            }
                            Text(member.providerLabel)
                                .font(.caption2.weight(.medium))
                            if !member.modelLabel.isEmpty {
                                Text("· \(member.modelLabel)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.045), in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: - 4. Gateway Keys

    @ViewBuilder
    private var keysSections: some View {
        Section {
            if store.snapshot.gatewayKeys.isEmpty {
                Text("暂无网关密钥。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.snapshot.gatewayKeys) { item in
                    let busy = store.busyKeyIDs.contains(item.id)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.semibold))
                                    if item.isAdmin {
                                        Text("ADMIN")
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(accent.opacity(0.15), in: Capsule())
                                            .foregroundStyle(accent)
                                    } else if item.readOnly {
                                        Text("只读")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Color.secondary.opacity(0.15), in: Capsule())
                                    }
                                }
                                Text(item.masked)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !item.isAdmin {
                                Toggle("", isOn: Binding(
                                    get: { item.isEnabled },
                                    set: { _ in Task { await store.toggleGatewayKey(item) } }
                                ))
                                .labelsHidden()
                                .disabled(busy)
                            } else {
                                Label("受保护", systemImage: "lock.fill")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.secondary.opacity(0.10), in: Capsule())
                            }
                        }

                        HStack(spacing: 8) {
                            keySpendPill(title: "今日", calls: item.spendTodayCalls, cost: item.spendTodayCost)
                            keySpendPill(title: "本月", calls: item.spendMonthCalls, cost: item.spendMonthCost)
                        }
                    }
                    .padding(.vertical, 3)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !item.isAdmin {
                            Button(role: .destructive) {
                                Task { await store.deleteGatewayKey(item) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }

            Button {
                showNewKey = true
            } label: {
                HStack {
                    Spacer()
                    Label("新建客户端网关密钥", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .padding(.vertical, 2)
            }
            .foregroundStyle(accent)
        } header: {
            Text("网关密钥（\(store.snapshot.gatewayKeys.count)）")
        } footer: {
            Text("带 ADMIN 权限的密钥仅允许在主机 CLI 或桌面端修改或吊销，防止远程误操作锁死控制端。")
        }
    }

    private func keySpendPill(title: String, calls: Int, cost: Double) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .foregroundStyle(.tertiary)
            Spacer(minLength: 2)
            Text("\(calls) 次 · \(MagpieFormat.usd(cost))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .font(.caption2)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 5. Recent Requests

    @ViewBuilder
    private var requestsSections: some View {
        let allRows = store.snapshot.requests
        let errorCount = allRows.filter(\.isError).count
        let visibleRows = showErrorsOnly ? allRows.filter(\.isError) : allRows

        Section {
            if visibleRows.isEmpty {
                Text(showErrorsOnly ? "该时间段内暂无异常请求。" : "该时间段内暂无请求记录。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(visibleRows) { row in
                    let expanded = expandedRequestIDs.contains(row.id)
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            if expanded {
                                expandedRequestIDs.remove(row.id)
                            } else {
                                expandedRequestIDs.insert(row.id)
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(row.status > 0 ? "\(row.status)" : "ERR")
                                    .font(.caption2.bold().monospacedDigit())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((row.isError ? Color.red : Color.green).opacity(0.14), in: Capsule())
                                    .foregroundStyle(row.isError ? .red : .green)
                                Text(row.displayModel)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(MagpieFormat.latency(row.latencyMs))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            HStack(spacing: 5) {
                                if let brand = MagpieQuotaStyle.agentBrand(provider: "\(row.provider) \(row.model)", name: row.displayProvider) {
                                    AgentIcon(brand, size: 11)
                                }
                                Text(row.displayProvider)
                                    .lineLimit(1)
                                if row.inputTokens > 0 || row.outputTokens > 0 {
                                    Text("· \(MagpieFormat.tokens(row.inputTokens))→\(MagpieFormat.tokens(row.outputTokens))")
                                        .monospacedDigit()
                                }
                                if row.cost > 0 {
                                    Text("· \(MagpieFormat.usd(row.cost))")
                                        .monospacedDigit()
                                }
                                Spacer(minLength: 4)
                                Text(MagpieFormat.shortTime(row.timestamp))
                                    .monospacedDigit()
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                            if let err = row.error, !err.isEmpty {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                                    .lineLimit(expanded ? 8 : 2)
                            }

                            if expanded {
                                VStack(alignment: .leading, spacing: 4) {
                                    Divider()
                                    if !row.model.isEmpty {
                                        detailPair("原始模型", row.model)
                                    }
                                    if !row.endpoint.isEmpty {
                                        detailPair("接口", row.endpoint)
                                    }
                                    if let agent = row.agentName, !agent.isEmpty {
                                        detailPair("调用方", agent)
                                    } else if !row.agent.isEmpty {
                                        detailPair("调用方", row.agent)
                                    }
                                    if row.cacheRead > 0 || row.cacheWrite > 0 {
                                        detailPair("缓存", "读 \(MagpieFormat.tokens(row.cacheRead)) · 写 \(MagpieFormat.tokens(row.cacheWrite))")
                                    }
                                }
                                .padding(.top, 2)
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("请求日志（共 \(store.snapshot.totalRequests) 条）")
                    Spacer()
                    if errorCount > 0 || showErrorsOnly {
                        Button {
                            showErrorsOnly.toggle()
                        } label: {
                            HStack(spacing: 3) {
                                Circle().fill(Color.red).frame(width: 5, height: 5)
                                Text("仅异常 (\(errorCount))")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(showErrorsOnly ? .white : .red)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(showErrorsOnly ? Color.red : Color.red.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                MagpiePeriodChips(selected: store.period, accent: accent) { next in
                    Task { await store.changePeriod(next) }
                }
            }
            .textCase(nil)
            .padding(.bottom, 2)
        }
    }

    private func detailPair(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private func pasteLink() {
        let raw = UIPasteboard.general.string ?? ""
        guard let invite = MagpieConnectInvite.parse(raw) else {
            router.bannerMessage = "剪贴板中未检测到有效的 moonshot://magpie/connect 配置链接。"
            return
        }
        store.incomingInvite = invite
    }
}
