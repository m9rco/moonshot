import SwiftUI

struct SessionListView: View {
    @EnvironmentObject private var store: AppStore
    let host: HostProfile

    @State private var scope: SessionListSnapshot.Scope = .recent(nil)
    @State private var groupByWorkspace = false
    @State private var showAgentCockpit = false
    @State private var searchText = ""
    @State private var newSessionAgent: AgentKind?
    @State private var showNewSessionSheet = false
    @State private var inspectedAgent: AgentKind?
    @State private var pushedSession: AgentSession?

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
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if connected { bottomActions }
        }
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
        .navigationDestination(item: $pushedSession) { session in
            ConversationView(initialSession: session, skipInitialFetch: true)
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Haptics.selection()
                    showAgentCockpit.toggle()
                } label: {
                    Label(
                        showAgentCockpit ? "隐藏模型与额度" : "查看模型与额度",
                        systemImage: showAgentCockpit ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.33percent"
                    )
                }
                .disabled(!isCurrentHost || store.hostOverview == nil)

                Button {
                    Haptics.selection()
                    groupByWorkspace.toggle()
                } label: {
                    Label(groupByWorkspace ? "按最近更新排序" : "按工作区分组",
                          systemImage: groupByWorkspace ? "list.bullet" : "folder")
                }
                .disabled(scope == .archived)
            }
        }
        .sheet(isPresented: $showNewSessionSheet) {
            NewSessionSheet(initialAgent: newSessionAgent) { created in
                pushedSession = created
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

    private var bottomActions: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let archived = store.recentlyArchivedSession {
                HStack {
                    Text("已归档「\(archived.title)」")
                        .font(.subheadline)
                        .lineLimit(2)
                    Spacer()
                    Button("撤销") { setArchived(false, for: archived) }
                        .font(.headline)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minHeight: 44)
                }
                .padding(.horizontal)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
            Button {
                startSession(for: scope.agent)
            } label: {
                Label("新建会话", systemImage: "square.and.pencil")
                    .font(.headline)
                    .frame(minHeight: 32)
            }
            .accessibilityIdentifier("ai.sessions.new")
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    // MARK: - Connection and filtering

    private func connectionSection(_ snapshot: SessionListSnapshot) -> some View {
        Section {
            if isCurrentHost {
                AdaptiveSessionLine {
                    HStack(spacing: 10) {
                        if case .connecting = store.connectionState {
                            ProgressView()
                        } else {
                            Image(systemName: connected ? "lock.shield.fill" : "wifi.exclamationmark")
                                .foregroundStyle(connected ? Color.green : .secondary)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(statusTitle)
                                .font(.subheadline.weight(.semibold))
                            Text(activeSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    routeButton
                }
                if case let .failed(reason) = store.connectionState {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            if isCurrentHost && (!store.sessions.isEmpty || connected || scope == .archived) {
                AdaptiveSessionLine {
                    Menu {
                        Picker("选择智能体", selection: $scope) {
                            Text("全部会话 (\(store.sessions.count))")
                                .tag(SessionListSnapshot.Scope.recent(nil))
                            ForEach(AgentKind.allCases) { kind in
                                Label("\(kind.displayName) (\(snapshot.counts[kind, default: 0]))",
                                      systemImage: kind.iconName)
                                    .tag(SessionListSnapshot.Scope.recent(kind))
                            }
                            Label("已归档", systemImage: "archivebox")
                                .tag(SessionListSnapshot.Scope.archived)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                            Text(filterTitle)
                            Image(systemName: "chevron.down").font(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("筛选智能体")
                    .accessibilityValue(filterTitle)
                    .buttonStyle(.borderless)
                    Button {
                        Haptics.selection()
                        scope = scope == .archived ? .recent(nil) : .archived
                    } label: {
                        Label(scope == .archived ? "返回会话" : "已归档",
                              systemImage: scope == .archived ? "arrow.uturn.backward" : "archivebox")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                }
                .font(.subheadline.weight(.medium))
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            }
        }
    }

    private var filterTitle: String {
        if scope == .archived { return "已归档" }
        return scope.agent?.displayName ?? "全部会话"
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
        Button(title) {
            Haptics.impact(.medium)
            Task { await store.connect(to: host, preferLAN: preferLAN, preserveSessionState: true, force: true) }
        }
        .font(.subheadline)
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private var activeSubtitle: String {
        if case .connecting = store.connectionState, let detail = store.connectionStatusDetail {
            return detail
        }
        return store.connectionState.activeRoute?.detail ?? host.mode.subtitle
    }

    private var statusTitle: String {
        switch store.connectionState {
        case let .connected(ms, route): return "\(route.isLAN ? "局域网" : "中继")已加密连接  \(ms) ms"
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
                    sessionCount: snapshot.counts[info.agent, default: 0],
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
                        Label("进行中与排队中 (\(snapshot.attention.count))，\(snapshot.waitingCount) 个待回复",
                              systemImage: "hand.raised.fill")
                    } else {
                        Label("进行中与排队中 (\(snapshot.attention.count))", systemImage: "bolt.fill")
                    }
                }
            }
            if !snapshot.groups.isEmpty {
                ForEach(snapshot.groups) { group in
                    Section {
                        sessionRows(group.sessions)
                    } header: {
                        Label("\(group.label) (\(group.sessions.count))", systemImage: "folder")
                            .textCase(nil)
                            .accessibilityLabel(group.id.isEmpty ? group.label : group.id)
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
                    onRestore: session.archived && connected ? { setArchived(false, for: session) } : nil
                )
            }
            .contextMenu {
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
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: session.archived) {
                archiveButton(for: session)
                    .tint(session.archived ? .green : .orange)
            }
        }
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
        Task { _ = await store.setSessionArchived(session, archived: archived) }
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
                VStack(alignment: .leading, spacing: 6) {
                    Label(info.displayName, systemImage: info.agent.iconName)
                        .font(.headline)
                        .foregroundStyle(info.agent.tint)
                    Text(status)
                        .font(.subheadline)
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
                        .font(.title2)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("新建 \(info.displayName) 会话")
            }
        }
        .padding(.vertical, 4)
    }
}

private struct SessionRowView: View {
    let session: AgentSession
    let onRestore: (() -> Void)?

    private var isWorkBuddy: Bool { session.agent == .codebuddy && session.source == "workbuddy" }
    private var isActive: Bool { session.status == .running || session.status == .waitingInput }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AdaptiveSessionLine {
                HStack(spacing: 5) {
                    Image(systemName: session.agent.iconName)
                        .foregroundStyle(isWorkBuddy ? Color.purple : session.agent.tint)
                    Text(isWorkBuddy ? "WorkBuddy" : session.agent.shortBadge)
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                if isActive {
                    Text(session.updatedDate, style: .relative)
                        .environment(\.locale, Locale(identifier: "zh_CN"))
                } else {
                    Text(Self.staticTimestamp(for: session.updatedDate))
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            Text(session.title.isEmpty ? session.id : session.title)
                .font(.headline)
                .lineLimit(2)

            if isActive || session.status == .error || session.queuedCount > 0 {
                AdaptiveSessionLine {
                    if session.status == .waitingInput {
                        Label("等待回复", systemImage: "hand.raised.fill")
                    } else if session.status == .running {
                        RunLabel(title: RunStage(session: session, connected: true).title).lineLimit(2)
                    } else if session.status == .error {
                        Label("运行出错", systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                    if session.queuedCount > 0 {
                        Label("\(session.queuedCount) 条排队", systemImage: "clock")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            }

            if isActive, session.status != .running, let focus = session.liveFocus, !focus.isEmpty {
                Text(focus)
                    .font(.subheadline)
                    .lineLimit(2)
            } else if !session.preview.isEmpty && session.preview != session.title {
                Text(session.preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            AdaptiveSessionLine {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                    Text(session.shortCwd)
                        .truncationMode(.middle)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let model = session.model, !model.isEmpty {
                    Text(model).lineLimit(1)
                }
                if let onRestore {
                    Button("恢复", action: onRestore)
                        .buttonStyle(.borderless)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minHeight: 44)
                } else if let context = session.contextUsage, context.usedTokens > 0 {
                    ContextMiniMeter(context: context)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("上下文用量")
                        .accessibilityValue(context.compactSummary)
                }
            }
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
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
