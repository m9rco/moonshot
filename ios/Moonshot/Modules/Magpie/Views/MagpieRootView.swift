import Charts
import SwiftUI

struct MagpieRootView: View {
    @EnvironmentObject private var store: MagpieStore
    @ObservedObject var router: MoonshotRouter
    @State private var showManualConnect = false
    @State private var showGatewayPicker = false
    @State private var showSignIn = false
    @State private var showNewKey = false

    private let accent = MoonshotTab.magpie.accentColor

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
        List {
            Section {
                statusHeader(profile)
                Picker("模块", selection: $store.section) {
                    ForEach(MagpieControlSection.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 8, trailing: 12))
            }

            if let err = store.errorMessage {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("同步异常").font(.footnote.weight(.semibold))
                            Text(err).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button("重试") {
                            Task { await store.refreshAll() }
                        }
                        .font(.caption.weight(.semibold))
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
        .refreshable {
            await store.refreshAll()
        }
    }

    private func statusHeader(_ profile: MagpieGatewayProfile) -> some View {
        let enabledCount = store.snapshot.providers.filter(\.isEnabled).count
        let totalCount = store.snapshot.providers.count
        let models = store.snapshot.gateway?.models ?? store.snapshot.providers.reduce(0) { $0 + $1.exposed }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(store.errorMessage == nil && store.snapshot.updatedAt != nil ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(profile.endpointSummary)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if profile.useMTLS {
                    Label("mTLS", systemImage: "lock.shield.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.12), in: Capsule())
                }
                if let ms = store.snapshot.latencyMs {
                    Text("\(ms) ms")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                statPill(label: "渠道", value: "\(enabledCount)/\(totalCount)")
                statPill(label: "暴露模型", value: "\(models)")
                statPill(label: "密钥", value: "\(store.snapshot.gatewayKeys.filter(\.isEnabled).count)")
                Spacer(minLength: 0)
                if let updated = store.snapshot.updatedAt {
                    Text(updated, style: .time)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func statPill(label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold).monospacedDigit())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.secondary.opacity(0.1), in: Capsule())
    }

    // MARK: - 1. Dashboard Section

    @ViewBuilder
    private var dashboardSections: some View {
        Section {
            Picker("时间范围", selection: Binding(
                get: { store.period },
                set: { next in Task { await store.changePeriod(next) } }
            )) {
                ForEach(MagpieUsagePeriod.allCases) { p in
                    Text(p.label).tag(p)
                }
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))

            kpiGrid
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

            if !store.snapshot.usage.series.isEmpty {
                usageChart
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 10, trailing: 12))
            }
        } header: {
            Text("用量 Dashboard")
        }

        Section {
            if store.snapshot.quotas.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                        .foregroundStyle(.secondary)
                    Text("暂无订阅或余额额度卡片，可刷新额度或通过 OAuth 登录账号。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(store.snapshot.quotas) { entry in
                    quotaRow(entry)
                }
            }

            ForEach(store.snapshot.plugins) { plugin in
                pluginStatusRow(plugin)
            }

            HStack {
                Button {
                    Task { await store.forceRefreshQuotas() }
                } label: {
                    Label(store.isRefreshingQuotas ? "刷新中…" : "刷新额度", systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote.weight(.medium))
                }
                .disabled(store.isRefreshingQuotas)
                Spacer()
                Button {
                    showSignIn = true
                } label: {
                    Label("添加 OAuth 账号", systemImage: "person.badge.plus")
                        .font(.footnote.weight(.medium))
                }
            }
        } header: {
            Text("账号额度与插件")
        }

        if !store.snapshot.usage.models.isEmpty {
            Section("热门模型（\(store.period.label)）") {
                ForEach(store.snapshot.usage.models.prefix(6)) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text("\(item.calls) 次 · \(MagpieFormat.tokens(item.totalTokens)) tokens")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(MagpieFormat.usd(item.cost))
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                }
            }
        }

        if !store.snapshot.usage.providers.isEmpty {
            Section("渠道消耗（\(store.period.label)）") {
                ForEach(store.snapshot.usage.providers.prefix(6)) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.subheadline.weight(.medium))
                            Text("\(item.calls) 次 · 错误 \(item.errors)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(MagpieFormat.usd(item.cost))
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                }
            }
        }
    }

    private var kpiGrid: some View {
        let u = store.snapshot.usage
        let cacheText: String = {
            if let rate = u.cacheHitRate {
                return String(format: "%.1f%%", rate * 100)
            }
            return "—"
        }()

        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            kpiCard(
                title: "调用次数",
                value: "\(u.calls)",
                subtitle: u.errors > 0 ? "异常 \(u.errors) 次" : "全部正常",
                icon: "bolt.fill",
                tint: accent
            )
            kpiCard(
                title: "Token 总量",
                value: MagpieFormat.tokens(u.totalTokens),
                subtitle: "入 \(MagpieFormat.tokens(u.input)) · 出 \(MagpieFormat.tokens(u.output))",
                icon: "text.word.spacing",
                tint: .blue
            )
            kpiCard(
                title: "估算费用",
                value: MagpieFormat.usd(u.cost),
                subtitle: u.unpriced > 0 ? "含 \(u.unpriced) 次未定价" : "按官方价估算",
                icon: "dollarsign.circle.fill",
                tint: .green
            )
            kpiCard(
                title: "缓存命中",
                value: cacheText,
                subtitle: "读 \(MagpieFormat.tokens(u.cacheRead))",
                icon: "memorychip.fill",
                tint: .purple
            )
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.caption).foregroundStyle(tint)
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    private var usageChart: some View {
        let series = store.snapshot.usage.series
        let hasTokens = series.contains { $0.totalTokens > 0 }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(hasTokens ? "Token 趋势" : "调用趋势")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(store.snapshot.usage.bucket == "hour" ? "按小时" : "按天")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Chart(series) { point in
                BarMark(
                    x: .value("时间", point.label),
                    y: .value(hasTokens ? "Tokens" : "调用", hasTokens ? point.totalTokens : point.calls)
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
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                    AxisGridLine()
                    AxisValueLabel().font(.caption2)
                }
            }
            .frame(height: 128)
        }
    }

    private func quotaRow(_ entry: MagpieQuotaEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(entry.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let plan = entry.plan, !plan.isEmpty {
                    Text(plan.uppercased())
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.14), in: Capsule())
                        .foregroundStyle(accent)
                }
                if entry.last == true {
                    Text("当前在用")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.14), in: Capsule())
                        .foregroundStyle(.green)
                }
                Spacer(minLength: 4)
                if let bal = entry.balance {
                    Text(MagpieFormat.currency(bal, code: entry.currency))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.green)
                }
            }

            ForEach(entry.windows) { win in
                let fraction = win.usedFraction
                let color: Color = fraction >= 0.85 ? .red : (fraction >= 0.65 ? .orange : .green)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(win.name).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if let rem = win.remaining {
                            Text("余 \(Int(rem.rounded()))%")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(color)
                        } else if let used = win.used {
                            Text("已用 \(Int(used.rounded()))%")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(color)
                        }
                        if let reset = MagpieFormat.relativeReset(win.resetsAt) {
                            Text("· \(reset)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    ProgressView(value: fraction)
                        .tint(color)
                }
            }

            if let err = entry.error, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(.vertical, 3)
    }

    private func pluginStatusRow(_ plugin: MagpiePluginItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: plugin.signedIn ? "checkmark.seal.fill" : "puzzlepiece.extension.fill")
                .foregroundStyle(plugin.signedIn ? .green : accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.name).font(.subheadline.weight(.medium))
                Text(plugin.signedIn ? "已登录 · \(plugin.models) 个模型" : "插件已就绪（\(plugin.models) 个模型）· 待登录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !plugin.signedIn {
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
        Section("已注册渠道（\(store.snapshot.providers.count)）") {
            if store.snapshot.providers.isEmpty {
                Text("暂无已配置渠道。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.snapshot.providers) { provider in
                    providerCard(provider)
                }
            }
        }

        if !store.snapshot.plugins.isEmpty {
            Section("订阅插件") {
                ForEach(store.snapshot.plugins) { plugin in
                    pluginStatusRow(plugin)
                }
            }
        }

        if !store.snapshot.accounts.isEmpty {
            Section("全部凭证与账号（\(store.snapshot.accounts.count)）") {
                ForEach(store.snapshot.accounts) { acct in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(acct.providerName) · \(acct.displayName)")
                                .font(.subheadline.weight(.medium))
                            Text("\(acct.kind == "account" ? "订阅账号" : "API Key") · \(acct.pin)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(acct.on ? "启用" : "停用")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(acct.on ? .green : .secondary)
                    }
                }
            }
        }
    }

    private func providerCard(_ provider: MagpieProviderItem) -> some View {
        let isBusy = store.busyProviderIDs.contains(provider.id)
        let isTesting = store.testingProviders.contains(provider.id)
        let routingModes = ["", "smart", "order", "rotate", "usage", "pace", "fast", "drain"]

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle()
                    .fill(provider.isEnabled ? (provider.ready ? Color.green : Color.orange) : Color.secondary)
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.name).font(.subheadline.weight(.semibold))
                    Text(provider.host.isEmpty ? provider.id : provider.host)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { provider.isEnabled },
                    set: { _ in Task { await store.toggleProvider(provider) } }
                ))
                .labelsHidden()
                .disabled(isBusy)
            }

            HStack(spacing: 6) {
                ForEach(provider.speaks, id: \.self) { proto in
                    Text(proto)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.12), in: Capsule())
                        .foregroundStyle(accent)
                }
                Text("\(provider.exposed)/\(provider.totalModels) 模型")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let masked = provider.maskedKey, !masked.isEmpty {
                    Text(masked)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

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
                            Text("\(res.ms) ms")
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
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 8) {
                Button {
                    Task { await store.testProvider(provider) }
                } label: {
                    if isTesting {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("测速", systemImage: "bolt.horizontal.circle")
                    }
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isTesting || isBusy)

                Button {
                    Task { await store.refreshProviderModels(provider) }
                } label: {
                    Label("刷模型", systemImage: "arrow.clockwise")
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)

                Spacer(minLength: 0)

                Menu {
                    ForEach(routingModes, id: \.self) { mode in
                        Button {
                            Task { await store.updateProviderRouting(provider, routing: mode) }
                        } label: {
                            HStack {
                                Text(mode.isEmpty ? "默认策略" : mode)
                                if provider.routing == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label(provider.routing.isEmpty ? "策略: 默认" : "策略: \(provider.routing)", systemImage: "arrow.triangle.branch")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 3. Routing Groups

    @ViewBuilder
    private var routingSections: some View {
        Section("路由组与自动聚合（\(store.snapshot.routingGroups.count)）") {
            if store.snapshot.routingGroups.isEmpty {
                Text("暂无路由组。当多个渠道提供同一模型时，Magpie 会自动聚合容灾路由组。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.snapshot.routingGroups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(group.name).font(.subheadline.weight(.semibold))
                                    if group.auto {
                                        Text("自动")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.blue.opacity(0.12), in: Capsule())
                                            .foregroundStyle(.blue)
                                    }
                                }
                                Text(group.ref)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !group.auto {
                                Toggle("", isOn: Binding(
                                    get: { group.isEnabled },
                                    set: { _ in Task { await store.toggleRoutingGroup(group) } }
                                ))
                                .labelsHidden()
                            } else {
                                Image(systemName: group.ready ? "checkmark.circle.fill" : "exclamationmark.circle")
                                    .foregroundStyle(group.ready ? .green : .orange)
                            }
                        }

                        if !group.members.isEmpty {
                            Text(group.members.joined(separator: " → "))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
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
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(item.name).font(.subheadline.weight(.semibold))
                                    if item.isAdmin {
                                        Text("ADMIN")
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(accent.opacity(0.15), in: Capsule())
                                            .foregroundStyle(accent)
                                    } else if item.readOnly {
                                        Text("只读")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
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
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        HStack(spacing: 12) {
                            Text("今日 \(item.spendTodayCalls) 次 · \(MagpieFormat.usd(item.spendTodayCost))")
                            Text("本月 \(item.spendMonthCalls) 次 · \(MagpieFormat.usd(item.spendMonthCost))")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
                Label("创建新的客户端网关密钥", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.medium))
            }
        } header: {
            Text("网关密钥（\(store.snapshot.gatewayKeys.count)）")
        } footer: {
            Text("带 ADMIN 权限的密钥仅允许在主机 CLI 或桌面端修改或吊销，防止远程误操作锁死控制端。")
        }
    }

    // MARK: - 5. Recent Requests

    @ViewBuilder
    private var requestsSections: some View {
        Section {
            Picker("时间范围", selection: Binding(
                get: { store.period },
                set: { next in Task { await store.changePeriod(next) } }
            )) {
                ForEach(MagpieUsagePeriod.allCases) { p in
                    Text(p.label).tag(p)
                }
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))

            if store.snapshot.requests.isEmpty {
                Text("该时间段内暂无请求记录。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.snapshot.requests) { row in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(row.status > 0 ? "\(row.status)" : "ERR")
                                .font(.caption2.bold().monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background((row.isError ? Color.red : Color.green).opacity(0.14), in: Capsule())
                                .foregroundStyle(row.isError ? .red : .green)
                            Text(row.displayModel)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Text("\(row.latencyMs) ms")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            Text(row.displayProvider)
                            if row.inputTokens > 0 || row.outputTokens > 0 {
                                Text("· \(MagpieFormat.tokens(row.inputTokens))→\(MagpieFormat.tokens(row.outputTokens))")
                            }
                            if row.cost > 0 {
                                Text("· \(MagpieFormat.usd(row.cost))")
                            }
                            Spacer()
                            Text(MagpieFormat.shortTime(row.timestamp))
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                        if let err = row.error, !err.isEmpty {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("近期请求日志（共 \(store.snapshot.totalRequests) 条）")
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

// MARK: - Formatting Helpers

enum MagpieFormat {
    static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 {
            return String(format: "%.1fM", Double(n) / 1_000_000.0)
        }
        if n >= 1_000 {
            return String(format: "%.1fK", Double(n) / 1_000.0)
        }
        return "\(n)"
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
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
        guard let date else { return String(iso.prefix(16)) }
        let out = DateFormatter()
        out.dateFormat = "MM-dd HH:mm"
        return out.string(from: date)
    }

    static func relativeReset(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = formatter.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else {
            return nil
        }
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
}
