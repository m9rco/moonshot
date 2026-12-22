import SwiftUI

/// The shell keeps a weak reference only while this conversation is visible.
@MainActor
final class ConversationReading: ObservableObject {
    let owner = UUID()
    var hostID: UUID?
    var visibleID: String?
    @Published var choice: ConversationChoice?
    @Published var awayFromBottom = false
    @Published var expandedTools = false

    func position(limit: Int) -> ConversationPosition {
        ConversationPosition(anchor: awayFromBottom ? visibleID : nil, entryLimit: limit,
                             expandedTools: expandedTools)
    }
}

struct ConversationView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: MoonshotRouter
    @EnvironmentObject private var center: TaskCenter
    @Environment(\.dismiss) private var dismiss
    let initialSession: AgentSession
    @State private var titleWidth: CGFloat = 128

    @StateObject private var reading = ConversationReading()
    @State private var initialAnchor: String?
    @State private var opened = 0
    @State private var review: HostTask?
    @State private var moving: HostTask?
    @State private var didInitialScroll = false
    @State private var showInspectorSheet = false
    @State private var showWorkspaceExplorer = false
    @State private var workspaceInitialTab: WorkspaceExplorerSheet.ExplorerTab = .git
    @State private var liveGitStatus: GitStatusResult? = nil
    @State private var showNewSessionSheet = false
    @State private var newSessionAgent: AgentKind? = nil
    @State private var newSessionCwd: String? = nil
    @State private var pushedNewSession: AgentSession? = nil
    @State private var openedWebLink: WebLinkTarget? = nil
    @State private var openedWebMedia: InlineMediaRef? = nil
    @State private var openedFileLink: RemoteFileTarget? = nil
    @State private var selectableText: String? = nil
    @State private var scrollToBottomTrigger: Int = 0
    private var session: AgentSession {
        store.activeSession ?? initialSession
    }

    private var sessionArtifactCount: Int {
        var count = 0
        for e in store.entries {
            if e.kind == .fileChange { count += 1 }
            else if e.toolName == "ImageGen" || e.toolName == "ImageView" || e.interaction?.artifactPath != nil { count += 1 }
        }
        return count
    }

    private enum DisplayItem: Identifiable {
        case single(TranscriptEntry)
        case toolGroup(id: String, items: [TranscriptEntry])

        var id: String {
            switch self {
            case let .single(e): return e.id
            case let .toolGroup(id, _): return id
            }
        }
    }

    /// Memo for `displayItems`, keyed by the store's `entries` revision, so a
    /// streaming re-render doesn't regroup the whole transcript.
    private final class DisplayItemsMemo {
        var key: (store: ObjectIdentifier, revision: Int, expanded: Bool)?
        var items: [DisplayItem] = []
    }
    @State private var displayItemsMemo = DisplayItemsMemo()

    private var displayItems: [DisplayItem] {
        let store = ObjectIdentifier(self.store), revision = self.store.entriesRevision
        let expanded = reading.expandedTools
        if let key = displayItemsMemo.key, key.store == store, key.revision == revision, key.expanded == expanded {
            return displayItemsMemo.items
        }
        let items = groupedDisplayItems
        displayItemsMemo.key = (store, revision, expanded)
        displayItemsMemo.items = items
        return items
    }

    /// Groups consecutive thinking/tool steps into a sleek collapsible pill when in Clean Mode.
    private var groupedDisplayItems: [DisplayItem] {
        if reading.expandedTools {
            return store.entries.map { .single($0) }
        }
        var out: [DisplayItem] = []
        var bucket: [TranscriptEntry] = []

        func flushBucket() {
            guard !bucket.isEmpty else { return }
            let groupId = "group-\(bucket.first!.id)"
            out.append(.toolGroup(id: groupId, items: bucket))
            bucket.removeAll()
        }

        for entry in store.entries {
            switch entry.kind {
            case .thinking, .toolCall, .toolResult, .fileChange:
                bucket.append(entry)
            case .user, .assistant, .system, .error:
                flushBucket()
                out.append(.single(entry))
            }
        }
        flushBucket()
        return out
    }

    private var composer: some View {
        ConversationComposer(draft: store.draft(for: session), session: session,
                             inspect: { showInspectorSheet = true },
                             sent: { scrollToBottomTrigger += 1 })
            .id(session.sessionListID)
    }

    var body: some View {
        VStack(spacing: 0) {

            if !store.taskSteps.isEmpty {
                TaskChecklistBanner(
                    steps: store.taskSteps,
                    liveFocus: store.liveFocus,
                    isRunning: session.status == .running && store.connectionState.isConnected,
                    tint: session.brand.tint
                )
            }

            if !store.connectionState.isConnected {
                reconnectBanner
            }

            if session.archived {
                archivedSessionBanner
            }

            if let hint = session.controlHint, !session.controllable {
                HStack(spacing: 8) {
                    Image(systemName: "eye.fill")
                        .foregroundStyle(.blue)
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.08))
            }

            transcriptScrollArea
                .environment(\.openURL, OpenURLAction { url in
                    handleOpenURL(url)
                })

            if let pending = store.pendingInteraction, pending.pending, pending.kind == "question",
               !pending.questions.isEmpty, session.status == .waitingInput, !session.archived,
               let host = store.activeHost {
                let row = HostTask(host: host, session: session, online: store.connectionState.isConnected)
                ConversationQuestionCard(row: row, store: store, request: pending) { composer }
                    .id(ConversationQuestionCardID(task: row.id, request: pending,
                          entry: store.entries.last(where: { $0.interaction == pending })?.id))
            } else if let pending = store.pendingInteraction, pending.pending,
                      session.status == .waitingInput, let host = store.activeHost {
                Button {
                    review = HostTask(host: host, session: session, online: store.connectionState.isConnected)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: pending.requiresDesktop ? "desktopcomputer" : "hand.raised")
                            .foregroundStyle(.orange)
                        Text(pending.requiresDesktop ? "请在电脑上确认" : "等待你处理")
                            .font(.footnote.weight(.semibold))
                        Text(pending.title).font(.footnote).lineLimit(1).foregroundStyle(.secondary)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .padding(.horizontal, 13).frame(minHeight: 44)
                    .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
                    .padding(.horizontal, 12)
                }
                .buttonStyle(.plain)
                if !session.archived { composer }
            } else if !session.archived {
                composer
            }
        }
        .sheet(item: $moving) { row in
            MoveSessionSheet(host: row.host, session: row.session)
        }
        .sheet(item: $review) { target in
            TaskReviewView(row: target, store: store, insideConversation: true) { _ in review = nil }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            // Leave room for Back, Float and both trailing controls even on a narrow phone.
            titleWidth = min(230, max(76, width - 256))
        }
        .navigationBarTitleDisplayMode(.inline)
        .tint(.primary)
        .toolbar(.hidden, for: .tabBar)
        .navigationDestination(item: $pushedNewSession) { created in
            ConversationView(initialSession: created)
                .environmentObject(store)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    if center.minimize(reading) {
                        Haptics.selection()
                        dismiss()
                    }
                } label: {
                    Image(systemName: "pip.enter")
                }
                .accessibilityLabel("收起到浮窗")
                .accessibilityHint("返回上一级，保留草稿和远端任务")
                .accessibilityIdentifier("conversation.minimize")
                .disabled(session.archived || session.id.hasPrefix("pending-") || store.activeSession == nil)
            }
            ToolbarItem(placement: .principal) {
                Button {
                    guard let host = store.hostBinding, center.reader === reading else { return }
                    Haptics.selection()
                    router.drawer = .sessions(host: host, owner: reading.owner)
                } label: {
                    VStack(spacing: 1) {
                        HStack(spacing: 4) {
                            Text(session.title.isEmpty ? session.brand.displayName : session.title)
                                .font(.subheadline.weight(.semibold)).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                        HStack(spacing: 4) {
                            Circle().fill(store.connectionState.isConnected ? Color.green : .orange)
                                .frame(width: 5, height: 5)
                            Text([store.activeHost?.name, session.brand.shortBadge, session.shortCwd.split(separator: "/").last.map(String.init)]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption2).lineLimit(1).minimumScaleFactor(0.85).truncationMode(.middle)
                        }
                        .foregroundStyle(.secondary)
                        .privacySensitive()
                    }
                    .foregroundStyle(Color.primary)
                    .frame(width: titleWidth)
                    .clipped()
                }
                .accessibilityIdentifier("conversation.drawer")
                .accessibilityHint("打开会话抽屉，可搜索或新建会话")
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Haptics.impact(.light)
                    workspaceInitialTab = session.cwd.isEmpty ? .session : (liveGitStatus?.isRepo == true && !(liveGitStatus?.files.isEmpty ?? true) ? .git : .session)
                    showWorkspaceExplorer = true
                } label: {
                    Image(systemName: "folder")
                }
                .accessibilityLabel("查看变更、产物和文件")

                Menu {
                    Section(session.brand.displayName) {
                        if let host = store.activeHost { Text(host.name + " · " + host.shortFingerprint) }
                        if case let .connected(ms, route) = store.connectionState {
                            Text("\(route.label) · \(ms) ms")
                        }
                        if let git = liveGitStatus, git.isRepo {
                            Button {
                                workspaceInitialTab = .git
                                showWorkspaceExplorer = true
                            } label: { Label("\(git.branch) · \(git.files.count) 项变更", systemImage: "arrow.triangle.branch") }
                        }
                        if !session.archived, let host = store.activeHost {
                            Button {
                                moving = HostTask(host: host, session: session, online: true)
                            } label: { Label("迁移目录", systemImage: "folder") }
                            .disabled(!store.connectionState.isConnected)
                            .accessibilityIdentifier("session.move")
                        }
                        if !session.cwd.isEmpty {
                            Button {
                                workspaceInitialTab = .files
                                showWorkspaceExplorer = true
                            } label: { Label("浏览工作区", systemImage: "folder") }
                        }
                        if sessionArtifactCount > 0 {
                            Button {
                                workspaceInitialTab = .session
                                showWorkspaceExplorer = true
                            } label: { Label("\(sessionArtifactCount) 项产物", systemImage: "photo.stack") }
                        }
                    }
                    Button {
                        Haptics.selection()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            reading.expandedTools.toggle()
                        }
                    } label: {
                        Label(
                            reading.expandedTools ? "折叠工具步骤" : "展开工具步骤",
                            systemImage: reading.expandedTools ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                        )
                    }
                    Button {
                        Haptics.impact(.light)
                        showInspectorSheet = true
                    } label: {
                        Label("模型、上下文与额度", systemImage: "slider.horizontal.3")
                    }
                    Button {
                        Haptics.impact(.light)
                        Task {
                            await store.openSession(session)
                            await refreshGitBadge(cwd: session.cwd)
                        }
                    } label: {
                        Label("刷新会话", systemImage: "arrow.clockwise")
                    }
                    if !session.cwd.isEmpty {
                        Button {
                            UIPasteboard.general.string = session.cwd
                            Haptics.notify(.success)
                        } label: {
                            Label("复制工作目录", systemImage: "folder")
                        }
                    }
                    Button {
                        UIPasteboard.general.string = session.id
                        Haptics.notify(.success)
                    } label: {
                        Label("复制会话 ID", systemImage: "number")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("会话选项")
            }
        }
        .sheet(isPresented: $showInspectorSheet) {
            AgentInspectorSheet(
                agent: session.agent,
                session: session,
                onCompactContext: {
                    Task { await store.sendPrompt("/compact") }
                },
                onStartNewSession: { agent, cwd in
                    newSessionAgent = agent
                    newSessionCwd = cwd
                    showNewSessionSheet = true
                }
            )
        }
        .sheet(isPresented: $showWorkspaceExplorer) {
            WorkspaceExplorerSheet(
                initialCwd: session.cwd,
                sessionEntries: store.entries,
                initialTab: workspaceInitialTab
            )
        }
        .sheet(isPresented: $showNewSessionSheet) {
            NewSessionSheet(
                initialAgent: newSessionAgent ?? session.agent,
                initialCwd: newSessionCwd ?? session.cwd
            ) { created in
                pushedNewSession = created
            }
            .environmentObject(store)
        }
        .sheet(item: $openedWebLink) { target in
            InAppSafariView(url: target.url)
                .ignoresSafeArea()
        }
        .sheet(item: $openedWebMedia) { media in
            WebMediaViewerSheet(media: media)
        }
        .sheet(item: $openedFileLink) { target in
            RemoteFileViewerSheet(initialTarget: target)
                .environment(\.openURL, OpenURLAction { url in
                    handleOpenURL(url)
                })
        }
        .sheet(isPresented: Binding(
            get: { selectableText != nil },
            set: { if !$0 { selectableText = nil } }
        )) {
            if let text = selectableText {
                SelectableTextSheet(text: text)
            }
        }
        .task {
            reading.hostID = store.hostBinding
            center.reader = reading
            store.conversationOwner = reading.owner
            if let created = store.takeCreatedSession(for: initialSession) {
                await display(created, skipFetch: true)
            } else {
                await display(initialSession)
            }
        }
        .onChange(of: reading.choice) { _, choice in
            guard let choice else { return }
            reading.choice = nil
            guard center.reader === reading, store.conversationOwner == reading.owner else { return }
            switch choice {
            case .create:
                newSessionAgent = session.agent
                newSessionCwd = session.cwd
                showNewSessionSheet = true
            case .select(let key):
                guard key != session.sessionListID,
                      let target = store.sessions.first(where: { $0.sessionListID == key }) else { return }
                if let hostID = reading.hostID, center.floating.contains(HostTaskID(hostID: hostID, session: target)) {
                    center.minimize(reading)
                }
                liveGitStatus = nil
                Task { await display(target) }
            }
        }
        .onChange(of: session) { previous, current in
            guard previous.sessionListID == current.sessionListID, previous.cwd != current.cwd else { return }
            liveGitStatus = nil
            Task { await refreshGitBadge(cwd: current.cwd) }
        }
        .onChange(of: session.status) { oldStatus, newStatus in
            if oldStatus == .running && newStatus == .idle {
                Task { await refreshGitBadge(cwd: session.cwd) }
            }
        }
        .onDisappear {
            if case let .sessions(_, owner) = router.drawer, owner == reading.owner { router.drawer = nil }
            if center.reader === reading { center.reader = nil }
            Task {
                guard store.conversationOwner == reading.owner else { return }
                store.conversationOwner = nil
                await store.closeActiveSession()
            }
        }
    }

    private func display(_ target: AgentSession, skipFetch: Bool = false) async {
        guard store.conversationOwner == reading.owner else { return }
        let position = center.resumePosition(for: target, on: store)
        initialAnchor = position.anchor
        reading.visibleID = nil
        reading.expandedTools = position.expandedTools
        reading.awayFromBottom = position.anchor != nil
        didInitialScroll = false
        if !skipFetch { await store.openSession(target, entryLimit: position.entryLimit) }
        guard !Task.isCancelled, store.conversationOwner == reading.owner,
              store.activeSession?.sessionListID == target.sessionListID else { return }
        opened += 1
        await refreshGitBadge(cwd: session.cwd)
    }

    private func refreshGitBadge(cwd: String) async {
        guard !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              store.connectionState.isConnected
        else { return }
        if let st = try? await store.fetchGitStatus(cwd: cwd), session.cwd == cwd {
            liveGitStatus = st
        }
    }

    private var archivedSessionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "archivebox.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("会话已归档")
                    .font(.caption.weight(.bold))
                Text("恢复后可继续使用此会话。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Haptics.impact(.medium)
                Task { _ = await store.setSessionArchived(session, archived: false) }
            } label: {
                Label("Restore", systemImage: "arrow.uturn.backward")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12))
    }

    private func handleOpenURL(_ url: URL) -> OpenURLAction.Result {
        Haptics.selection()
        let scheme = url.scheme?.lowercased() ?? ""
        switch scheme {
        case "http", "https":
            if let media = InlineMediaRef.from(rawTarget: url.absoluteString) {
                openedWebMedia = media
            } else {
                openedWebLink = WebLinkTarget(url: url)
            }
            return .handled
        case "file":
            openedFileLink = RemoteFileTarget.parse(fileURL: url)
            return .handled
        case "":
            let rawPath = url.path
            let chars = Array(rawPath)
            let isWin = chars.count >= 3 && chars[0].isLetter && chars[1] == ":" && (chars[2] == "/" || chars[2] == "\\")
            if rawPath.hasPrefix("/") || isWin {
                openedFileLink = RemoteFileTarget(path: rawPath, startLine: nil, endLine: nil)
                return .handled
            }
            return .discarded
        case "conversation":
            let rawId = (url.host ?? "").isEmpty
                ? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                : (url.host ?? "")
            if !rawId.isEmpty {
                let target = store.resolveSession(conversationId: rawId)
                pushedNewSession = target
                return .handled
            }
            return .discarded
        case "mailto":
            return .systemAction
        default:
            // AI output is untrusted: never hand app deep links (moonshot://,
            // magpie://, tmuxlink://, tel:, other apps) to the system.
            return .discarded
        }
    }

    private var reconnectBanner: some View {
        HStack(spacing: 8) {
            if case .connecting = store.connectionState {
                ProgressView().scaleEffect(0.75)
                Text(store.connectionStatusDetail ?? "正在重新连接…")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if let host = store.activeHost, case .center = host.mode {
                    Button("Center") {
                        Haptics.impact(.medium)
                        Task { await store.connect(to: host, preferLAN: false, preserveSessionState: true, force: true) }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            } else {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("与主机的连接已断开")
                        .font(.caption.weight(.semibold))
                    if case let .failed(reason) = store.connectionState, !reason.isEmpty {
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                Button("重新连接") {
                    Haptics.impact(.medium)
                    Task { await store.reconnectIfNeeded() }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12))
    }

    // MARK: - Transcript Scroll Area

    private var currentStage: RunStage {
        RunStage(session: session, connected: store.connectionState.isConnected,
                 focus: store.liveFocus, steps: store.taskSteps, last: store.entries.last,
                 streaming: !store.streamingBuffer.isEmpty)
    }

    private var turnStart: Date? {
        guard let start = store.entries.last(where: { $0.kind == .user })?.timestampMs, start > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(start) / 1000)
    }

    private var transcriptScrollArea: some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if store.isLoadingConversation && store.entries.isEmpty {
                            VStack(spacing: 12) {
                                ProgressView()
                                RunLabel(title: "正在读取会话")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 56)
                        } else if store.entries.isEmpty {
                            emptyTranscriptView
                        } else {
                            if store.canLoadEarlierEntries || store.isLoadingEarlierEntries {
                                HStack {
                                    Spacer()
                                    Button {
                                        let anchorId = displayItems.first?.id
                                        Haptics.impact(.light)
                                        Task {
                                            await store.loadEarlierEntries()
                                            if let anchorId {
                                                proxy.scrollTo(anchorId, anchor: .top)
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            if store.isLoadingEarlierEntries {
                                                ProgressView()
                                                    .scaleEffect(0.75)
                                                Text("正在加载…")
                                            } else {
                                                Image(systemName: "clock.arrow.circlepath")
                                                Text("加载更早消息")
                                            }
                                        }
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(Color(.secondarySystemBackground), in: Capsule())
                                        .overlay(
                                            Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(store.isLoadingEarlierEntries)
                                    Spacer()
                                }
                                .padding(.bottom, 4)
                            }

                            let lastGroupId = (session.status == .running && !reading.expandedTools) ? displayItems.last?.id : nil
                            ForEach(displayItems) { item in
                                switch item {
                                case let .single(entry):
                                    EntryBubbleView(
                                        entry: entry,
                                        agent: session.agent,
                                        onSelectText: { text in selectableText = text },
                                        onOpenArtifact: { path in
                                            openedFileLink = RemoteFileTarget(path: path, startLine: nil, endLine: nil)
                                        },
                                        onOpenSubagent: { childId, title in
                                            Haptics.impact(.light)
                                            pushedNewSession = store.resolveSubagentSession(
                                                agent: session.agent,
                                                threadId: childId,
                                                title: title,
                                                cwd: session.cwd
                                            )
                                        }
                                    )
                                        .id(entry.id)
                                case let .toolGroup(gid, items):
                                    ToolStepGroupView(
                                        entries: items,
                                        agent: session.agent,
                                        isActiveTail: gid == lastGroupId,
                                        onSelectText: { text in selectableText = text },
                                        onOpenFile: { path in
                                            openedFileLink = RemoteFileTarget(path: path, startLine: nil, endLine: nil)
                                        },
                                        onOpenSubagent: { childId, title in
                                            Haptics.impact(.light)
                                            pushedNewSession = store.resolveSubagentSession(
                                                agent: session.agent,
                                                threadId: childId,
                                                title: title,
                                                cwd: session.cwd
                                            )
                                        }
                                    )
                                        .id(gid)
                                }
                            }
                        }

                        if !store.streamingBuffer.isEmpty {
                            RichMessageView(text: store.streamingBuffer, cacheable: false)
                                .padding(.horizontal, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("streaming-tail")
                        }
                        if session.status == .running && store.connectionState.isConnected {
                            RunStatusLine(stage: currentStage, since: turnStart)
                                .id("typing-tail")
                        }

                        if !store.queuedPrompts.isEmpty {
                            let waitingDesktop = session.status == .waitingInput
                                && store.pendingInteraction?.requiresDesktop == true
                            ForEach(Array(store.queuedPrompts.enumerated()), id: \.element.id) { idx, item in
                                InlineQueuedBubbleView(
                                    item: item,
                                    position: idx + 1,
                                    totalCount: store.queuedPrompts.count,
                                    agent: session.agent,
                                    isAgentRunning: session.status == .running,
                                    isWaitingApproval: waitingDesktop,
                                    onSendNow: {
                                        scrollToBottomTrigger += 1
                                        Task { await store.sendQueuedPromptNow(item) }
                                    },
                                    onRemove: {
                                        Haptics.impact(.light)
                                        Task { await store.removeQueuedPrompt(item) }
                                    },
                                    onSelectText: { text in
                                        selectableText = text
                                    }
                                )
                                .id("queued-\(item.id)")
                                .transition(.asymmetric(
                                    insertion: .move(edge: .bottom).combined(with: .opacity),
                                    removal: .opacity
                                ))
                            }
                        }

                        if let err = store.conversationError {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .textSelection(.enabled)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                            .id("error-tail")
                        }

                        Color.clear
                            .frame(height: 10)
                            .id("bottom-anchor")
                            .onAppear { reading.awayFromBottom = false }
                            .onDisappear { reading.awayFromBottom = true }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 17)
                    .padding(.vertical, 10)
                }
                .scrollPosition(id: $reading.visibleID, anchor: .top)
                .refreshable {
                    Haptics.impact(.light)
                    await store.openSession(session)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: store.entries.count) { _, newCount in
                    guard newCount > 0 else { return }
                    if initialAnchor == nil { scrollOnOpen(proxy) }
                }
                .onChange(of: opened) { _, _ in scrollOnOpen(proxy) }
                .onChange(of: store.entries.last?.id) { oldLast, newLast in
                    guard didInitialScroll, newLast != nil, newLast != oldLast, !store.isLoadingEarlierEntries, !reading.awayFromBottom else { return }
                    withAnimation(.easeOut(duration: 0.22)) {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
                .onChange(of: store.entries.last?.text) { _, _ in
                    guard didInitialScroll, session.status == .running, !reading.awayFromBottom else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
                .onChange(of: store.streamingBuffer) { _, _ in
                    guard initialAnchor == nil, !reading.awayFromBottom, !store.isLoadingEarlierEntries else { return }
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
                .onChange(of: scrollToBottomTrigger) { _, _ in
                    didInitialScroll = true
                    DispatchQueue.main.async {
                        withAnimation(.easeOut(duration: 0.22)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: store.queuedPrompts.count) { oldCount, newCount in
                    guard didInitialScroll, newCount > oldCount, !reading.awayFromBottom else { return }
                    withAnimation(.easeOut(duration: 0.22)) {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if reading.awayFromBottom && (!store.entries.isEmpty || !store.queuedPrompts.isEmpty) {
                        Button {
                            Haptics.impact(.light)
                            withAnimation(.spring(duration: 0.25)) {
                                proxy.scrollTo("bottom-anchor", anchor: .bottom)
                            }
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.title2)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(Color(uiColor: .systemBackground), Color.primary)
                                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                                if !store.queuedPrompts.isEmpty {
                                    Text("\(store.queuedPrompts.count)")
                                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .frame(minWidth: 16, minHeight: 16)
                                        .background(Color.orange, in: Capsule())
                                        .offset(x: 4, y: -4)
                                }
                            }
                        }
                        .padding(.trailing, 14)
                        .padding(.bottom, 12)
                        .transition(.scale.combined(with: .opacity))
                    }
                }
            }
        }
    }

    private func scrollOnOpen(_ proxy: ScrollViewProxy) {
        guard !didInitialScroll, !store.entries.isEmpty, store.conversationOwner == reading.owner else { return }
        didInitialScroll = true
        defer { initialAnchor = nil }
        if let initialAnchor, displayItems.contains(where: { $0.id == initialAnchor }) {
            reading.awayFromBottom = true
            proxy.scrollTo(initialAnchor, anchor: .top)
        } else {
            reading.awayFromBottom = false
            proxy.scrollTo("bottom-anchor", anchor: .bottom)
        }
    }

    private var emptyTranscriptView: some View {
        VStack(spacing: 12) {
            AgentIcon(session, size: 42)
                .padding(14)
                .background(session.brand.tint.opacity(0.12), in: Circle())
            Text("\(session.brand.displayName) 会话")
                .font(.subheadline.weight(.semibold))
            Text("可以在下方切换模型、查看额度或发送任务。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }

}

// MARK: - Inline Queued Chat Bubble (Native Chatbox Feel)

private struct InlineQueuedBubbleView: View {
    let item: QueuedPrompt
    let position: Int
    let totalCount: Int
    let agent: AgentKind
    let isAgentRunning: Bool
    var isWaitingApproval: Bool = false
    let onSendNow: () -> Void
    let onRemove: () -> Void
    let onSelectText: (String) -> Void

    private var queueStatusLabel: String {
        if isWaitingApproval {
            return totalCount > 1
                ? "Queued #\(position) · waiting desktop"
                : "Queued · waiting desktop"
        }
        if totalCount > 1 {
            return "Queued #\(position)"
        }
        return isAgentRunning ? "Queued · next turn" : "Queued"
    }

    private var isLocalSending: Bool {
        item.id.hasPrefix("local-queued-")
    }

    private var bubbleShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 18,
            bottomLeadingRadius: 18,
            bottomTrailingRadius: 5,
            topTrailingRadius: 18
        )
    }

    var body: some View {
        HStack {
            Spacer(minLength: 42)
            VStack(alignment: .trailing, spacing: 4) {
                RichMessageView(text: item.prompt, isUserBubble: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(agent.tint.opacity(isLocalSending ? 0.85 : 0.72), in: bubbleShape)
                    .overlay(
                        bubbleShape
                            .stroke(
                                agent.tint.opacity(0.9),
                                style: StrokeStyle(lineWidth: 1, dash: isLocalSending ? [] : [5, 3])
                            )
                    )
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = item.prompt
                            Haptics.notify(.success)
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                        }
                        Button {
                            onSelectText(item.prompt)
                        } label: {
                            Label("选择文本", systemImage: "text.cursor")
                        }
                        if item.canSendNow {
                            Button {
                                onSendNow()
                            } label: {
                                Label("Send Now", systemImage: "paperplane.fill")
                            }
                        }
                        if item.removable {
                            Button(role: .destructive) {
                                onRemove()
                            } label: {
                                Label("Cancel Queued Message", systemImage: "trash")
                            }
                        }
                    }

                HStack(spacing: 6) {
                    if let m = item.model, !m.isEmpty {
                        Text(m)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                    if isLocalSending {
                        ProgressView().scaleEffect(0.55)
                        RunLabel(title: "正在发送")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "clock")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(agent.tint.opacity(0.85))
                        Text(queueStatusLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)

                        if item.canSendNow {
                            Button {
                                Haptics.impact(.medium)
                                onSendNow()
                            } label: {
                                Label("Send Now", systemImage: "paperplane.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(agent.tint)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(agent.tint.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        if item.removable {
                            Button {
                                onRemove()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Cancel Queued Message")
                        }
                    }
                }
                .padding(.trailing, 4)
            }
        }
    }
}

/// Collapses consecutive intermediate reasoning / tool steps into a crisp expandable summary pill,
/// and streams a live activity timeline inline whenever the agent is actively executing tools.
private struct ToolStepGroupView: View {
    let entries: [TranscriptEntry]
    let agent: AgentKind
    var isActiveTail: Bool = false
    var onSelectText: ((String) -> Void)? = nil
    var onOpenFile: ((String) -> Void)? = nil
    var onOpenSubagent: ((String, String) -> Void)? = nil

    @State private var expanded = false

    private var summaryTitle: String {
        let toolNames = entries.compactMap { e -> String? in
            if e.kind == .thinking { return "思考" }
            if e.kind == .fileChange { return "文件变更" }
            return e.toolName
        }
        // Prioritize recent & high-signal tools (MCP servers, Subagents, ImageView, FileChange)
        // so active MCP calls like `MCP · codebase-memory-mcp` are immediately visible.
        var unique: [String] = []
        for n in toolNames.reversed() where !unique.contains(n) {
            unique.append(n)
        }
        let preview = unique.prefix(3).joined(separator: ", ")
        let suffix = unique.count > 3 ? " +\(unique.count - 3)" : ""
        return preview.isEmpty ? "\(entries.count) 个步骤" : "\(entries.count) 个步骤 · \(preview)\(suffix)"
    }

    private var recentLiveSteps: [TranscriptEntry] {
        Array(entries.suffix(3))
    }

    private var groupImages: [InlineMediaRef] {
        var out: [InlineMediaRef] = []
        var seen = Set<String>()
        for entry in entries {
            guard entry.toolName == "ImageView" || entry.text.contains("![") else { continue }
            for ref in RichMessageView.extractAllMediaRefs(from: entry.text, maxCount: 16) {
                guard out.count < 16 else { break }
                if seen.insert(ref.rawTarget).inserted {
                    out.append(ref)
                }
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Haptics.selection()
                withAnimation(.spring(duration: 0.22)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .medium))
                    Text(summaryTitle)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let first = entries.first?.timestampMs, let last = entries.last?.timestampMs, last > first {
                        Text(Duration.seconds(Double(last - first) / 1000).formatted(.time(pattern: .minuteSecond)))
                            .font(.caption.monospacedDigit())
                    }
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 33)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isActiveTail && !expanded {
                Button {
                    expanded = true
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(recentLiveSteps) { step in
                            HStack(spacing: 7) {
                                Image(systemName: stepIcon(for: step))
                                    .font(.caption2)
                                    .frame(width: 15)
                                Text(step.toolName ?? (step.kind == .thinking ? "思考" : "操作"))
                                    .font(.footnote.weight(.medium))
                                    .lineLimit(1)
                                Text(stepSubtitle(for: step)).font(.caption).lineLimit(1)
                                Spacer(minLength: 0)
                                if step.status == "failed" || step.status == "error" {
                                    Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
                                }
                            }
                        }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.leading, 15)
                    .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 1).padding(.leading, 3) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if !expanded && !groupImages.isEmpty {
                InlineMediaGalleryStrip(items: groupImages, isUserBubble: false)
                    .padding(.horizontal, 2)
            }

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(entries) { entry in
                        EntryBubbleView(
                            entry: entry,
                            agent: agent,
                            onSelectText: onSelectText,
                            onOpenArtifact: onOpenFile,
                            onOpenSubagent: onOpenSubagent
                        )
                    }
                }
                .padding(.leading, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func stepSubtitle(for step: TranscriptEntry) -> String {
        if step.toolName == "ImageView" || step.text.hasPrefix("![") {
            return RichMessageView.extractAllMediaRefs(from: step.text, maxCount: 1).first?.filename ?? step.text
        }
        return step.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stepIcon(for step: TranscriptEntry) -> String {
        if step.kind == .thinking { return "brain.head.profile" }
        if step.kind == .fileChange { return "doc.badge.gearshape.fill" }
        let name = (step.toolName ?? "").lowercased()
        if name.contains("mcp") { return "puzzlepiece.extension.fill" }
        if name.contains("subagent") { return "person.2.fill" }
        if name.contains("image") || name.contains("photo") { return "photo.fill" }
        if name.contains("shell") || name.contains("command") || name.contains("bash") { return "terminal.fill" }
        if name.contains("web") || name.contains("search") { return "globe" }
        return "wrench.and.screwdriver.fill"
    }

}

private struct EntryBubbleView: View {
    let entry: TranscriptEntry
    let agent: AgentKind
    var onSelectText: ((String) -> Void)? = nil
    var onOpenArtifact: ((String) -> Void)? = nil
    var onOpenSubagent: ((String, String) -> Void)? = nil

    @State private var expanded = false
    @State private var copied = false

    private var formattedTime: String? {
        guard let ms = entry.timestampMs, ms > 0 else { return nil }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        return date.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        switch entry.kind {
        case .user:
            let userBubbleShape = RoundedRectangle(cornerRadius: 17, style: .continuous)
            HStack {
                Spacer(minLength: 42)
                VStack(alignment: .trailing, spacing: 4) {
                    RichMessageView(text: entry.text)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .label).opacity(0.075), in: userBubbleShape)
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = entry.text
                                Haptics.notify(.success)
                            } label: {
                                Label("复制", systemImage: "doc.on.doc")
                            }
                            if let onSelectText {
                                Button {
                                    onSelectText(entry.text)
                                } label: {
                                    Label("选择文本", systemImage: "text.cursor")
                                }
                            }
                        }

                    if entry.status == "sending" {
                        RunLabel(title: "正在发送").font(.caption2)
                    }
                }
            }

        case .assistant:
            VStack(alignment: .leading, spacing: 4) {
                RichMessageView(text: entry.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .contextMenu {
                        Button { UIPasteboard.general.string = entry.text } label: {
                            Label("复制", systemImage: "doc.on.doc")
                        }
                        if let onSelectText {
                            Button { onSelectText(entry.text) } label: { Label("选择文本", systemImage: "text.cursor") }
                        }
                        if let formattedTime { Text(formattedTime) }
                    }
                if let path = entry.interaction?.artifactPath, let onOpenArtifact {
                    Button { onOpenArtifact(path) } label: {
                        Label((path as NSString).lastPathComponent, systemImage: "doc")
                            .font(.footnote).lineLimit(1)
                    }
                }
                if entry.interaction == nil {
                    HStack(spacing: 14) {
                        Button {
                            UIPasteboard.general.string = entry.text
                            copied = true
                            Haptics.selection()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(minHeight: 28)
                        }
                        .accessibilityLabel(copied ? "已复制" : "复制")
                        if let onSelectText {
                            Button { onSelectText(entry.text) } label: {
                                Image(systemName: "text.cursor").frame(minHeight: 28)
                            }
                            .accessibilityLabel("选择文本")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                }
            }
        case .thinking:
            DisclosureGroup(isExpanded: $expanded) {
                Text(entry.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.top, 6)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain.head.profile")
                        .font(.caption)
                        .foregroundStyle(.purple)
                    Text("思考过程")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !expanded {
                        Text(entry.text)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.purple.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.purple.opacity(0.14), lineWidth: 1)
            )

        case .toolCall, .toolResult, .fileChange:
            let toolMedia = (entry.toolName == "ImageView" || entry.text.contains("!["))
                ? RichMessageView.extractAllMediaRefs(from: entry.text, maxCount: 4)
                : []
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    if !toolMedia.isEmpty {
                        InlineMediaGalleryStrip(items: toolMedia, isUserBubble: false)
                    }
                    if let subThreadId = subagentChildThreadId, let onOpenSubagent {
                        Button {
                            onOpenSubagent(subThreadId, entry.text)
                        } label: {
                            Label("打开子任务", systemImage: "arrow.up.right.square.fill")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                    } else if let openablePath = openableFilePath, let onOpenArtifact {
                        Button {
                            Haptics.selection()
                            onOpenArtifact(openablePath)
                        } label: {
                            Label("打开文件 \((openablePath as NSString).lastPathComponent)", systemImage: "doc.text.magnifyingglass")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if let args = entry.toolArgs, !args.isEmpty, subagentChildThreadId == nil {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("INPUT")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                            Text(args)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    if let output = entry.toolOutput, !output.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.kind == .fileChange ? "DIFF" : "OUTPUT")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                            if entry.kind == .fileChange {
                                DiffHighlightView(diff: output)
                            } else {
                                Text(output)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: toolIcon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(toolColor)
                        .frame(width: 24, height: 24)
                        .background(toolColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.toolName ?? "Tool")
                            .font(.caption.weight(.semibold))
                        Text(toolMedia.first?.filename ?? entry.text)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    if let subThreadId = subagentChildThreadId, let onOpenSubagent {
                        Button {
                            onOpenSubagent(subThreadId, entry.text)
                        } label: {
                            HStack(spacing: 3) {
                                Text("Inspect")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                            .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                    } else if let status = entry.status, !status.isEmpty {
                        Text(status)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(toolColor.opacity(0.12), in: Capsule())
                            .foregroundStyle(toolColor)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(toolColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(toolColor.opacity(0.14), lineWidth: 1)
            )

        case .system, .error:
            HStack {
                Spacer()
                Label(entry.text, systemImage: entry.kind == .error ? "exclamationmark.octagon.fill" : "info.circle.fill")
                    .font(.caption)
                    .foregroundStyle(entry.kind == .error ? .red : .secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        (entry.kind == .error ? Color.red : Color.secondary).opacity(0.10),
                        in: Capsule()
                    )
                Spacer()
            }
        }
    }

    private var subagentChildThreadId: String? {
        guard (entry.toolName ?? "") == "Subagent",
              let raw = entry.toolArgs?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count >= 16,
              !raw.hasPrefix("{"),
              !raw.contains(" ")
        else { return nil }
        return raw
    }

    private var openableFilePath: String? {
        guard let raw = entry.toolArgs?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !raw.contains("\n")
        else { return nil }
        let chars = Array(raw)
        let isWin = chars.count >= 3 && chars[0].isLetter && chars[1] == ":" && (chars[2] == "/" || chars[2] == "\\")
        if (raw.hasPrefix("/") || isWin),
           (entry.kind == .fileChange || ["Read", "Edit", "Write", "read_file", "edit_file", "write_file"].contains(entry.toolName ?? ""))
        {
            return raw
        }
        return nil
    }

    private var toolIcon: String {
        if entry.kind == .fileChange { return "doc.badge.gearshape.fill" }
        let name = (entry.toolName ?? "").lowercased()
        if name.contains("shell") || name.contains("command") || name.contains("bash") {
            return "terminal.fill"
        }
        if name.contains("mcp") {
            return "puzzlepiece.extension.fill"
        }
        if name.contains("subagent") {
            return "person.2.fill"
        }
        if name.contains("image") || name.contains("photo") {
            return "photo.fill"
        }
        if name.contains("read") || name.contains("view") || name.contains("grep") || name.contains("find") {
            return "doc.text.magnifyingglass"
        }
        if name.contains("edit") || name.contains("write") {
            return "pencil.and.outline"
        }
        if name.contains("web") || name.contains("search") {
            return "globe"
        }
        if entry.kind == .toolResult {
            return "checkmark.rectangle.fill"
        }
        return "wrench.and.screwdriver.fill"
    }

    private var toolColor: Color {
        let name = (entry.toolName ?? "").lowercased()
        if name.contains("mcp") {
            return .cyan
        }
        if name.contains("subagent") {
            return .orange
        }
        if name.contains("image") {
            return .green
        }
        switch entry.kind {
        case .fileChange: return .purple
        case .toolResult: return .teal
        default: return .indigo
        }
    }
}

// MARK: - Live Task Checklist & Focus Banner (Desktop Progress Parity)

private struct TaskChecklistBanner: View {
    let steps: [TaskStep]
    let liveFocus: String?
    let isRunning: Bool
    let tint: Color

    @State private var expanded = false

    private var doneCount: Int {
        steps.filter(\.isDone).count
    }

    private var activeTitle: String {
        if let f = liveFocus, !f.isEmpty { return f }
        if let active = steps.first(where: \.isInProgress) { return active.title }
        if let next = steps.first(where: { !$0.isDone && !$0.isSkipped }) { return next.title }
        return steps.last?.title ?? "已完成"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                guard !steps.isEmpty else { return }
                Haptics.selection()
                withAnimation(.spring(duration: 0.22)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    if isRunning {
                        ProgressView()
                            .scaleEffect(0.65)
                            .frame(width: 14, height: 14)
                    } else {
                        Image(systemName: doneCount == steps.count && !steps.isEmpty ? "checkmark.circle.fill" : "checklist")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(doneCount == steps.count && !steps.isEmpty ? .green : tint)
                    }

                    if !steps.isEmpty {
                        Text("\(doneCount)/\(steps.count)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(doneCount == steps.count ? .green : tint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((doneCount == steps.count ? Color.green : tint).opacity(0.14), in: Capsule())
                    }

                    RunLabel(title: activeTitle, moving: isRunning)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if !steps.isEmpty {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
            .buttonStyle(.plain)

            if expanded && !steps.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: icon(for: step))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(color(for: step))
                                .padding(.top, 1)
                            Text(step.title)
                                .font(.caption)
                                .foregroundStyle(step.isDone || step.isSkipped ? .secondary : .primary)
                                .strikethrough(step.isSkipped)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(Color(.secondarySystemBackground).opacity(0.75))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func icon(for step: TaskStep) -> String {
        if step.isDone { return "checkmark.circle.fill" }
        if step.isInProgress { return "circle.inset.filled" }
        if step.isFailed { return "xmark.circle.fill" }
        if step.isSkipped { return "minus.circle" }
        return "circle"
    }

    private func color(for step: TaskStep) -> Color {
        if step.isDone { return .green }
        if step.isInProgress { return .orange }
        if step.isFailed { return .red }
        return .secondary
    }
}
