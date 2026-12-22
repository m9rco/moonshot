import SwiftUI

struct SessionListView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var center: TaskCenter
    @EnvironmentObject private var router: MoonshotRouter
    let host: HostProfile

    @State private var scope: SessionListSnapshot.Scope = .recent(nil)
    @AppStorage("moonshot.sessions.groupByWorkspace") private var groupByWorkspace = true
    @State private var showAgentCockpit = false
    @State private var searchText = ""
    @State private var newSessionAgent: AgentKind?
    @State private var showNewSessionSheet = false
    @State private var inspectedAgent: AgentKind?
    @State private var movingSession: AgentSession?

    private var isCurrentHost: Bool { store.activeHost?.id == host.id }
    private var connected: Bool { isCurrentHost && store.connectionState.isConnected }
    private var isLoading: Bool {
        !isCurrentHost || (scope == .archived ? store.isLoadingArchived : store.isLoadingSessions)
    }

    var body: some View {
        let snapshot = SessionListSnapshot(
            sessions: isCurrentHost ? store.sessions : [],
            archived: isCurrentHost ? store.archivedSessions : [],
            scope: scope,
            search: searchText,
            groupByWorkspace: groupByWorkspace
        )
        let pollFast = snapshot.activeCount > 0

        List {
            connectionSection(snapshot)
            if showAgentCockpit, isCurrentHost, let overview = store.hostOverview {
                agentSection(overview: overview, snapshot: snapshot)
            }
            sessionSections(snapshot)
        }
        .listStyle(.plain)
        .listSectionSpacing(8)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if connected, let archived = store.recentlyArchivedSession {
                HStack {
                    Text("已归档「\(archived.title)」").font(.footnote).lineLimit(2)
                    Spacer()
                    Button("撤销") { setArchived(false, for: archived) }
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minHeight: 44)
                }
                .padding(.horizontal)
                .background(.regularMaterial)
            }
        }
        .modifier(WorkspaceControls(store))
        .navigationTitle(host.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索会话、模型或路径")
        .refreshable {
            Haptics.impact(.light)
            if !connected {
                await store.connect(to: host, preserveSessionState: isCurrentHost, force: true)
            } else if scope == .archived {
                await store.loadArchivedSessions()
            } else {
                await store.refreshSessions()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Haptics.selection()
                        groupByWorkspace.toggle()
                    } label: {
                        Label(groupByWorkspace ? "按最近更新排序" : "按工作区分组",
                              systemImage: groupByWorkspace ? "list.bullet" : "folder")
                    }
                    .disabled(scope == .archived)
                    Button {
                        Haptics.selection()
                        showAgentCockpit.toggle()
                    } label: {
                        Label(showAgentCockpit ? "隐藏模型与额度" : "查看模型与额度",
                              systemImage: "gauge.with.dots.needle.67percent")
                    }
                    .disabled(!isCurrentHost || store.hostOverview == nil)
                    if connected { routeButton }
                } label: {
                    Label("会话显示与连接", systemImage: "ellipsis.circle")
                }
                if connected {
                    Button {
                        // Only actual runtimes can be preselected when starting a task.
                        startSession(for: AgentKind.allCases.first { $0.brand == scope.brand })
                    } label: {
                        Label("新建会话", systemImage: "square.and.pencil")
                    }
                    .accessibilityIdentifier("ai.sessions.new")
                }
            }
        }
        .sheet(isPresented: $showNewSessionSheet) {
            NewSessionSheet(initialAgent: newSessionAgent) { created in
                guard center.worker(host.id) === store, store.hostBinding == host.id else { return }
                router.aiPath.append(HostConversation(hostID: host.id, session: created))
            }
            .environmentObject(store)
        }
        .sheet(item: $movingSession) { session in
            MoveSessionSheet(host: host, session: session) {
                searchText = ""
            }
        }
        .sheet(item: $inspectedAgent) { kind in
            AgentInspectorSheet(
                agent: kind,
                session: nil,
                onStartNewSession: { agentKind, _ in startSession(for: agentKind) }
            )
        }
        .task {
            if !connected {
                await store.connect(to: host)
            } else if !store.isMonitored {
                await store.refreshSessionsSilently()
            }
        }
        .task(id: scope == .archived && connected) {
            if scope == .archived, connected { await store.loadArchivedSessions() }
        }
        .task(id: "\(pollFast)-\(connected && scope != .archived)") {
            while !Task.isCancelled && connected && scope != .archived {
                try? await Task.sleep(nanoseconds: pollFast ? 3_500_000_000 : 10_000_000_000)
                guard !Task.isCancelled, connected else { return }
                if !store.isMonitored { await store.refreshSessionsSilently() }
            }
        }
        .alert("连接提示", isPresented: Binding(
            get: { store.alertMessage != nil }, set: { if !$0 { store.alertMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: { Text(store.alertMessage ?? "") }
    }

    private func startSession(for agent: AgentKind?) {
        guard connected else { return }
        Haptics.impact(.medium)
        newSessionAgent = agent
        showNewSessionSheet = true
    }

    // MARK: - Connection and filtering

    @ViewBuilder
    private func connectionSection(_ snapshot: SessionListSnapshot) -> some View {
        if isCurrentHost {
            AdaptiveSessionLine {
                HStack(spacing: 7) {
                    if case .connecting = store.connectionState {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: connected ? "lock.shield.fill" : "wifi.exclamationmark")
                            .font(.footnote)
                            .foregroundStyle(connected ? Color.green : .secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusTitle).font(.footnote.weight(.medium))
                        Text(activeSubtitle)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(connected ? 1 : 2).truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if connected {
                    filterMenu(snapshot)
                } else {
                    routeButton
                }
            }
            .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
            if case let .failed(reason) = store.connectionState {
                Text(reason).font(.footnote).foregroundStyle(.red)
            }
            if !connected && (!store.sessions.isEmpty || scope == .archived) {
                filterMenu(snapshot)
            }
        }
    }

    private func filterMenu(_ snapshot: SessionListSnapshot) -> some View {
        Menu {
            Picker("筛选智能体", selection: $scope) {
                Text("全部会话 (\(store.sessions.count))")
                    .tag(SessionListSnapshot.Scope.recent(nil))
                ForEach(AgentBrand.allCases) { brand in
                    Label("\(brand.displayName) (\(snapshot.counts[brand, default: 0]))",
                          image: brand.menuIconAssetName)
                        .tag(SessionListSnapshot.Scope.recent(brand))
                }
                Label("已归档", systemImage: "archivebox")
                    .tag(SessionListSnapshot.Scope.archived)
            }
        } label: {
            HStack(spacing: 4) {
                if let brand = scope.brand { AgentIcon(brand, size: 14) }
                Text(filterTitle)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .font(.footnote.weight(.medium))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("筛选智能体")
        .accessibilityValue(filterTitle)
        .buttonStyle(.borderless)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var filterTitle: String {
        if scope == .archived { return "已归档" }
        return scope.brand?.displayName ?? "全部会话"
    }

    @ViewBuilder
    private var routeButton: some View {
        switch store.connectionState {
        case .failed, .disconnected:
            routeButton("重新连接", preferLAN: store.isOnWiFi)
        case .connecting:
            if case .center = host.mode { routeButton("改用中继", preferLAN: false) }
        case let .connected(_, route):
            if route.isLAN {
                if case .center = host.mode { routeButton("切换中继", preferLAN: false) }
            } else if store.isOnWiFi && !(store.hostOverview?.lanEndpoints ?? []).isEmpty {
                routeButton("切换局域网", preferLAN: true)
            }
        }
    }

    private func routeButton(_ title: String, preferLAN: Bool) -> some View {
        Button {
            Haptics.impact(.medium)
            Task { await store.connect(to: host, preferLAN: preferLAN, preserveSessionState: true, force: true) }
        } label: {
            Text(title).font(.footnote.weight(.medium)).frame(minHeight: 44)
        }
        .buttonStyle(.borderless)
    }

    private var activeSubtitle: String {
        if case .connecting = store.connectionState, let detail = store.connectionStatusDetail {
            return detail
        }
        return store.connectionState.activeRoute?.detail ?? host.mode.subtitle
    }

    private var statusTitle: String {
        switch store.connectionState {
        case let .connected(ms, route): return "\(route.isLAN ? "局域网" : "中继")加密 · \(ms) ms"
        case .connecting: return "正在建立加密连接…"
        case .failed: return "连接失败"
        case .disconnected: return "连接已断开"
        }
    }

    private func agentSection(overview: HostOverview, snapshot: SessionListSnapshot) -> some View {
        Section("模型与额度") {
            ForEach(overview.agents) { info in
                AgentSummaryRow(
                    info: info,
                    sessionCount: snapshot.counts[info.agent.brand, default: 0],
                    canStart: connected && info.controllable,
                    onInspect: {
                        Haptics.impact(.light)
                        inspectedAgent = info.agent
                    },
                    onNewSession: { startSession(for: info.agent) }
                )
            }
        }
    }

    // MARK: - Session sections and actions

    @ViewBuilder
    private func sessionSections(_ snapshot: SessionListSnapshot) -> some View {
        if snapshot.isEmpty {
            emptyState(snapshot)
        } else {
            if !snapshot.attention.isEmpty {
                Section {
                    sessionRows(snapshot.attention)
                } header: {
                    if snapshot.waitingCount > 0 {
                        Text("进行中与排队 · \(snapshot.attention.count)  /  待回复 · \(snapshot.waitingCount)")
                    } else {
                        Text("进行中与排队 · \(snapshot.attention.count)")
                    }
                }
            }
            if !snapshot.groups.isEmpty {
                ForEach(snapshot.groups) { group in
                    WorkspaceSessionSection(group, hostID: host.id, searching: snapshot.hasSearch, location: .list) {
                        sessionRows(group.sessions)
                    }
                }
            } else if !snapshot.remaining.isEmpty {
                Section {
                    sessionRows(snapshot.remaining)
                } header: {
                    Text(scope == .archived
                         ? "已归档 (\(snapshot.remaining.count))"
                         : "最近会话 (\(snapshot.remaining.count))")
                } footer: {
                    if scope == .archived { Text("左滑或轻点“恢复”，将会话移回最近列表。") }
                }
            }
        }
        if connected && scope != .archived {
            Button {
                Haptics.selection()
                store.includeOlderSessions.toggle()
                Task { await store.refreshSessions() }
            } label: {
                Label(store.includeOlderSessions ? "仅看最近 30 天" : "查看更早的会话", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(isLoading)
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private func emptyState(_ snapshot: SessionListSnapshot) -> some View {
        Group {
            if isLoading || store.connectionState == .connecting {
                ProgressView(scope == .archived ? "正在加载归档…" : "正在同步会话…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else if !connected {
                ContentUnavailableView("主机未连接", systemImage: "wifi.slash",
                                       description: Text("重新连接后可同步会话。"))
            } else if snapshot.hasSearch {
                ContentUnavailableView("没有匹配的会话", systemImage: "magnifyingglass",
                                       description: Text("试试其他关键词，或清除当前筛选。"))
            } else if scope == .archived {
                ContentUnavailableView("暂无归档", systemImage: "archivebox",
                                       description: Text("在会话上左滑即可归档。"))
            } else {
                ContentUnavailableView("暂无会话", systemImage: "bubble.left.and.bubble.right",
                                       description: Text(store.includeOlderSessions
                                                         ? "新建会话，开始一项任务。"
                                                         : "最近 30 天没有活动，可以新建会话或查看更早的记录。"))
            }
        }
        .listRowBackground(Color.clear)
    }

    private func sessionRows(_ sessions: [AgentSession]) -> some View {
        ForEach(sessions, id: \.sessionListID) { session in
            NavigationLink(value: HostConversation(hostID: host.id, session: session)) {
                SessionRowView(
                    session: session,
                    connected: connected,
                    onRestore: session.archived && connected ? { setArchived(false, for: session) } : nil
                )
                .contentShape(Rectangle())
                .modifier(WorkspaceDrag(session: session, hostID: host.id,
                                        enabled: connected && groupByWorkspace && scope != .archived))
            }
            .listRowInsets(EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 12))
            .accessibilityIdentifier("ai.session." + session.sessionListID)
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                if !session.archived { moveButton(for: session).tint(.indigo) }
            }
            .contextMenu {
                if !session.archived { moveButton(for: session) }
                if session.status == .running && session.agent != .agv {
                    Button(role: .destructive) {
                        Haptics.notify(.warning)
                        Task { await store.cancelRun(for: session) }
                    } label: {
                        Label("停止运行", systemImage: "stop.circle")
                    }
                    .disabled(!connected)
                }
                archiveButton(for: session)
                if !session.cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        TerminalLauncher.request(
                            directory: session.cwd,
                            forAIHostID: store.activeHost?.id ?? host.id,
                            clients: MoonshotAppDelegate.profiles.clients,
                            links: MachineLinkStore.shared,
                            router: router
                        )
                    } label: {
                        Label("在终端中打开此目录", systemImage: "terminal")
                    }
                    .accessibilityIdentifier("session.openInTerminal")
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: session.archived) {
                archiveButton(for: session)
                    .tint(session.archived ? .green : .orange)
            }
        }
    }

    private func moveButton(for session: AgentSession) -> some View {
        Button { movingSession = session } label: {
            Label("迁移目录", systemImage: "folder")
        }
        .disabled(!connected)
        .accessibilityIdentifier("session.move")
    }

    private func archiveButton(for session: AgentSession) -> some View {
        Button {
            setArchived(!session.archived, for: session)
        } label: {
            Label(session.archived ? "恢复" : "归档",
                  systemImage: session.archived ? "arrow.uturn.backward.circle" : "archivebox")
        }
        .disabled(!connected)
    }

    private func setArchived(_ archived: Bool, for session: AgentSession) {
        guard connected else { return }
        Haptics.impact(.medium)
        Task {
            if await store.setSessionArchived(session, archived: archived), archived {
                center.removeFloat(HostTaskID(hostID: host.id, session: session))
            }
        }
    }
}

private struct AdaptiveSessionLine<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: () -> Content

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        layout { content() }
    }
}

private struct AgentSummaryRow: View {
    let info: AgentRuntimeInfo
    let sessionCount: Int
    let canStart: Bool
    let onInspect: () -> Void
    let onNewSession: () -> Void

    private var status: String {
        if info.controllable { return "可用，\(sessionCount) 个会话" }
        return info.installed ? "只读" : "未安装"
    }

    var body: some View {
        AdaptiveSessionLine {
            Button(action: onInspect) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        AgentIcon(info.agent, size: 18)
                        Text(info.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(info.agent.tint)
                    }
                    Text(status).font(.footnote)
                    Text(info.defaultModel ?? (info.controllable ? "默认模型" : "仅可查看历史"))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    if !info.availableModels.isEmpty {
                        Text("\(info.availableModels.count) 个可选模型").font(.caption)
                    }
                    if let quota = info.quota {
                        if let summary = quota.compactBadgeText {
                            Text(summary).font(.caption.monospacedDigit())
                        }
                        if let used = quota.primaryUsedPercent {
                            ProgressView(value: min(100, max(0, used)), total: 100)
                                .tint(used >= 90 ? .red : (used >= 70 ? .orange : .green))
                                .accessibilityLabel("已用额度")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看模型与额度详情")

            if canStart {
                Button(action: onNewSession) {
                    Image(systemName: "plus.circle.fill")
                        .font(.body)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("新建 \(info.displayName) 会话")
            }
        }
    }
}

private struct SessionRowView: View {
    let session: AgentSession
    let connected: Bool
    let onRestore: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isActive: Bool { session.status == .running || session.status == .waitingInput }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AdaptiveSessionLine {
                Text(session.title.isEmpty ? session.id : session.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if connected && isActive {
                        Text(session.updatedDate, style: .relative)
                            .environment(\.locale, Locale(identifier: "zh_CN"))
                    } else {
                        Text(Self.staticTimestamp(for: session.updatedDate))
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            }

            if isActive || session.status == .error || session.queuedCount > 0 {
                AdaptiveSessionLine {
                    if !connected {
                        Label("离线快照", systemImage: "wifi.slash").foregroundStyle(.secondary)
                    } else if session.status == .waitingInput {
                        Label("等待回复", systemImage: "hand.raised.fill").foregroundStyle(.orange)
                    } else if session.status == .running {
                        RunLabel(title: RunStage(session: session, connected: connected).title)
                            .lineLimit(2)
                    } else if session.status == .error {
                        Label("运行出错", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                    }
                    if session.queuedCount > 0 {
                        Label("\(session.queuedCount) 条排队", systemImage: "clock")
                    }
                }
                .font(.footnote.weight(.medium))
            }

            if session.status == .waitingInput, let focus = session.liveFocus, !focus.isEmpty {
                Text(focus).font(.footnote).lineLimit(2)
            } else if !session.preview.isEmpty && session.preview != session.title &&
                        !(connected && session.status == .running && session.liveFocus?.isEmpty == false) {
                Text(session.preview)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize || session.status == .error ? 2 : 1)
            }

            AdaptiveSessionLine {
                HStack(spacing: 5) {
                    AgentIcon(session, size: 14)
                    Text(session.brand.shortBadge)
                        .fontWeight(.medium)
                }
                .fixedSize(horizontal: true, vertical: false)
                if !session.shortCwd.isEmpty {
                    Text(session.shortCwd)
                        .truncationMode(.middle)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let model = session.model, !model.isEmpty {
                    Text(model).truncationMode(.middle)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                }
                if let onRestore {
                    Button("恢复", action: onRestore)
                        .buttonStyle(.borderless)
                        .font(.footnote.weight(.medium))
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 44, minHeight: 44)
                } else if let context = session.contextUsage, context.usedTokens > 0 {
                    ContextMiniMeter(context: context)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("上下文用量")
                        .accessibilityValue(context.compactSummary)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .privacySensitive()
    }

    /// Finished sessions don't need an updating relative timestamp.
    private static func staticTimestamp(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) {
            return "昨天 \(date.formatted(date: .omitted, time: .shortened))"
        }
        return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
    }
}

private struct ContextMiniMeter: View {
    let context: ContextUsageInfo

    var body: some View {
        HStack(spacing: 5) {
            if let frac = context.usageFraction {
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.18))
                        .frame(width: 28, height: 5)
                    Capsule()
                        .fill(context.meterColor)
                        .frame(width: max(3, 28 * frac), height: 5)
                }
            }
            Text(context.percentInt.map { "\($0)%" } ?? TokenFormatter.compact(context.usedTokens))
                .font(.caption.monospacedDigit())
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}
