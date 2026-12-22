import SwiftUI

struct WorkbenchView: View {
  @EnvironmentObject private var catalog: AppStore
  @EnvironmentObject private var magpie: MagpieStore
  @EnvironmentObject private var radar: RadarStore
  @EnvironmentObject private var center: TaskCenter
  private var store: AppStore { center.focusedStore ?? catalog }
  @ObservedObject var router: MoonshotRouter
  @ObservedObject var profiles: ProfileStore
  let links: ClientImportLinks
  @AppStorage("moonshot.pins.v1") private var pins = ""
  @State private var sheet: Panel?
  /// tmux session counts read on pull-to-refresh; -1 means the host could not be reached.
  @State private var terminalCounts: [UUID: Int] = [:]

  private enum Panel: String, Identifiable {
    case identity, compose, git, files
    var id: String { rawValue }
  }

  private var connected: HostProfile? {
    guard store.connectionState.isConnected, let current = store.activeHost,
          catalog.hosts.contains(where: { $0.id == current.id }) else { return nil }
    return current
  }

  var body: some View {
    let board = Workbench(hosts: catalog.hosts, clients: profiles.clients, pins: pins,
                          recents: profiles.recents.mapValues(\.connectedAt))
    let bannerTerminal: UUID? = if connected == nil, case .terminal(let client)? = board.targets.first {
      client.id
    } else {
      nil
    }
    NavigationStack {
      List {
        if let host = connected {
          activeHost(host)
        } else if let target = board.targets.first {
          resume(target)
        } else {
          onboarding
        }

        recentTerminalSessions(excluding: bannerTerminal)

        if !catalog.hosts.isEmpty {
          Section {
            Button { router.selectedTab = .tasks } label: {
              HStack(spacing: 10) {
                moduleIcon(.tasks)
                VStack(alignment: .leading, spacing: 3) {
                  Text("多主机任务中心").font(.subheadline.weight(.medium))
                  Text(taskSummary).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
              }
              .padding(.vertical, 1)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workbench.tasks")
          }
        }

        Section {
          Button { router.showRadar = true } label: {
            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: 10) {
                Image(systemName: "dot.radiowaves.left.and.right")
                  .font(.subheadline.weight(.medium))
                  .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                  .foregroundStyle(Color(uiColor: .systemIndigo))
                  .frame(width: 32, height: 32)
                  .background(Color(uiColor: .systemIndigo).opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
                  .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                  HStack(spacing: 6) {
                    Text("AI 视野 · 早晚报").font(.subheadline.weight(.medium))
                    if radar.hasUnreadEdition {
                      Text("新")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.red.opacity(0.15), in: Capsule())
                        .foregroundStyle(.red)
                    } else if let latest = radar.status?.latestEdition ?? radar.editions.first {
                      Text(latest.slotLabel)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color(uiColor: .systemIndigo).opacity(0.13), in: Capsule())
                        .foregroundStyle(Color(uiColor: .systemIndigo))
                    }
                  }
                  Text(radar.workbenchHeadline)
                    .font(.footnote)
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(2)
                  Text(radar.workbenchMeta)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
              }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("workbench.radar")
        }

        Section {
          Button { router.selectedTab = .magpie } label: {
            VStack(alignment: .leading, spacing: 8) {
              HStack(spacing: 10) {
                moduleIcon(.magpie)
                VStack(alignment: .leading, spacing: 3) {
                  HStack(spacing: 6) {
                    Text("Magpie 额度与网关").font(.subheadline.weight(.medium))
                    if let profile = magpie.activeProfile {
                      Text(profile.name)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(MoonshotTab.magpie.accentColor.opacity(0.13), in: Capsule())
                        .foregroundStyle(MoonshotTab.magpie.accentColor)
                    }
                  }
                  Text(magpie.workbenchSummary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
              }

              let chips = magpie.workbenchQuotaChips
              if !chips.isEmpty {
                MagpieFlowLayout(spacing: 6, rowSpacing: 5) {
                  ForEach(chips) { chip in
                    let color = MagpieQuotaStyle.color(forRemainingFraction: Double(chip.percent) / 100.0)
                    HStack(spacing: 4) {
                      if let brand = chip.brand {
                        AgentIcon(brand, size: 12)
                      } else {
                        Circle()
                          .fill(chip.hasWarning ? Color.orange : color)
                          .frame(width: 5, height: 5)
                      }
                      Text(chip.label)
                        .foregroundStyle(.secondary)
                      Text("\(chip.percent)%")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(color)
                      if chip.brand != nil && chip.hasWarning {
                        Circle()
                          .fill(Color.orange)
                          .frame(width: 5, height: 5)
                      }
                    }
                    .font(.caption2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.045), in: Capsule())
                  }
                }
                .padding(.leading, 42)
              }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("workbench.magpie")
        }

        if !board.targets.isEmpty {
          Section("我的主机") {
            ForEach(board.targets) { target in
              targetRow(target, board: board)
            }
          }
        }
      }
      .listStyle(.insetGrouped)
      .listSectionSpacing(10)
      .navigationTitle("Moonshot")
      .navigationBarTitleDisplayMode(.inline)
      .font(.subheadline)
      .navigationDestination(isPresented: $router.showRadar) {
        RadarRootView()
      }
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button { sheet = .identity } label: {
            Label("设备与身份", systemImage: "person.crop.circle")
          }
          .accessibilityIdentifier("workbench.identity")
        }
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button(action: paste) { Label("粘贴配对或配置链接", systemImage: "doc.on.clipboard") }
            Button(action: router.addHost) { Label("添加 AI 主机", systemImage: "bubble.left.and.bubble.right") }
            Button(action: addTerminal) { Label("添加终端主机", systemImage: "terminal") }
            Button { router.selectedTab = .magpie } label: { Label("打开 Magpie 网关", systemImage: "bird.fill") }
            Button { router.showRadar = true } label: { Label("打开 AI 视野早晚报", systemImage: "dot.radiowaves.left.and.right") }
          } label: {
            Label("添加主机", systemImage: "plus")
          }
          .accessibilityIdentifier("workbench.add")
        }
      }
      .sheet(item: $sheet) { panel in
        switch panel {
        case .identity: MoonshotIdentityHubView()
        case .compose:
          if let host = store.activeHost {
            NewSessionSheet { created in
              guard host.id == connected?.id else { return }
              router.open(host, session: created)
            }
            .environmentObject(store)
          }
        case .git, .files:
          ProjectPicker(
            paths: Workbench.projects(workspaces: store.workspaces, sessions: store.sessions),
            mode: panel == .git ? .git : .files
          )
          .environmentObject(store)
        }
      }
      .refreshable {
        if connected != nil { await store.refreshSessions() }
        await refreshTerminals(board)
        if magpie.isConfigured {
          await magpie.refreshAll(silent: true)
          await radar.refreshAll(using: magpie, silent: true)
        }
      }
      .task(id: router.selectedTab == .hub ? magpie.activeProfile?.id : nil) {
        guard router.selectedTab == .hub, magpie.isConfigured else { return }
        if magpie.snapshot.updatedAt == nil {
          await magpie.refreshAll(silent: true)
        }
        if radar.status == nil {
          await radar.refreshAll(using: magpie, silent: true)
        }
      }
      .task(id: center.active && router.selectedTab == .hub && sheet == nil ? connected?.id : nil) {
        guard center.active, router.selectedTab == .hub, sheet == nil, let id = connected?.id else { return }
        while !Task.isCancelled && connected?.id == id {
          if !store.isMonitored { await store.refreshSessionsSilently() }
          do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
      }
      .onChange(of: store.activeHost?.id) { _, _ in
        if sheet != .identity { sheet = nil }
      }
    }
  }

  private var taskSummary: String {
    guard !center.selected.isEmpty else { return "选择主机，集中处理审批和异常" }
    let rows = center.rows.filter(\.online)
    let online = center.selected.filter { center.online($0) }.count
    let waiting = rows.filter { $0.scope == .attention }.count
    let failed = rows.filter { $0.scope == .failures }.count
    return "\(online)/\(center.selected.count) 在线 · \(waiting) 待处理 · \(failed) 异常"
  }

  private var onboarding: some View {
    Group {
      MoonBanner(title: "连接你的电脑", detail: "在手机上接手 AI 会话和终端",
                 label: "粘贴配对链接", icon: "doc.on.clipboard", action: paste)
        .bannerRow()
      Section {
        setup(.redlander, title: "连接 AI 主机", detail: "Codex、Antigravity、CodeBuddy",
              action: router.addHost)
        setup(.bluelander, title: "添加终端主机", detail: "使用 SSH 连接 tmux 会话", action: addTerminal)
      } header: {
        Label("核对指纹后，在手机上确认配对", systemImage: "lock.shield")
          .labelStyle(.titleAndIcon)
      }
      Section {
        DisclosureGroup {
          VStack(alignment: .leading, spacing: 12) {
            Text("AI 主机").font(.subheadline.weight(.medium))
            Text("在电脑上运行 redlander-agent pair --center <域名>，或用 redlander-agent serve-lan 在局域网配对。")
            Text("终端主机").font(.subheadline.weight(.medium))
            Text("使用终端主机生成的 tmuxlink:// 配对链接。已有终端主机配置也可在「终端」中导入。")
            Text("将完整链接复制到手机，在上方粘贴。核对电脑上显示的指纹后再确认。")
          }
          .font(.subheadline)
          .padding(.vertical, 8)
        } label: {
          Label("如何获取配对链接？", systemImage: "questionmark.circle")
        }
      }
    }
  }

  private func setup(_ tab: MoonshotTab, title: String, detail: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 10) {
        moduleIcon(tab)
        VStack(alignment: .leading, spacing: 3) {
          Text(title).font(.subheadline.weight(.medium))
          Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
      }
      .padding(.vertical, 1)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("workbench.add.\(tab.rawValue)")
  }

  private func moduleIcon(_ tab: MoonshotTab) -> some View {
    Image(systemName: tab.iconName)
      .font(.subheadline.weight(.medium))
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .foregroundStyle(tab.accentColor)
      .frame(width: 32, height: 32)
      .background(tab.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
      .accessibilityHidden(true)
  }

  @ViewBuilder
  private func resume(_ target: WorkbenchTarget) -> some View {
    if case .terminal(let client) = target {
      let recent = profiles.recents[client.id]
      MoonBanner(title: client.name,
                 detail: terminalDetail(client),
                 label: recent?.session == nil ? "打开终端" : "继续终端会话",
                 icon: MoonshotTab.bluelander.iconName) {
        router.open(client, session: recent?.session)
      }
      .bannerRow()
    } else {
      aiResume(target)
    }
  }

  private func aiResume(_ target: WorkbenchTarget) -> some View {
    let item = catalog.hosts.first { $0.id == store.activeHost?.id }.map(WorkbenchTarget.ai) ?? target
    let detail: String
    switch store.connectionState {
    case .connecting: detail = "正在连接 AI 主机…"
    case .failed: detail = "AI 连接中断，打开会话重试"
    default: detail = item.detail
    }
    return MoonBanner(title: item.name, detail: detail,
                      label: item.tab == .redlander ? "打开 AI 会话" : "打开终端",
                      icon: item.tab.iconName) { open(item) }
      .bannerRow()
  }

  @ViewBuilder
  private func activeHost(_ host: HostProfile) -> some View {
    let snapshot = SessionListSnapshot(sessions: store.sessions)
    let jobs = snapshot.attention
    let detail = if snapshot.waitingCount > 0 {
      "\(snapshot.waitingCount) 个会话等你回复"
    } else if jobs.isEmpty {
      "AI 已连接，暂无进行中的任务"
    } else {
      "AI 已连接，\(jobs.count) 个活跃会话"
    }
    MoonBanner(title: host.name, detail: detail, label: "新建任务", icon: "square.and.pencil") {
      sheet = .compose
    }
    .bannerRow()

    let featured = jobs.isEmpty ? snapshot.remaining : jobs
    if !featured.isEmpty {
      Section {
        ForEach(featured.prefix(4), id: \.sessionListID) { session in
          Button {
            router.open(host, session: session)
          } label: {
            SessionShortcut(session: session)
          }
          .buttonStyle(.plain)
        }
        Button("全部会话") { router.open(host) }
      } header: {
        Text(jobs.isEmpty ? "最近会话" : "进行中的任务")
      }
    }

    if !Workbench.projects(workspaces: store.workspaces, sessions: store.sessions).isEmpty {
      Section("项目工具") {
        Button { sheet = .git } label: { Label("查看 Git 变更", systemImage: "arrow.triangle.branch") }
        Button { sheet = .files } label: { Label("浏览工作区文件", systemImage: "folder") }
      }
    }
  }

  private func targetRow(_ target: WorkbenchTarget, board: Workbench) -> some View {
    let pinned = board.pinned.contains(target.id)
    return HStack(spacing: 3) {
      Button { open(target) } label: {
        HStack(spacing: 10) {
          moduleIcon(target.tab)
          VStack(alignment: .leading, spacing: 3) {
            Text(target.name).font(.subheadline.weight(.medium))
            Text(detail(target)).font(.footnote).foregroundStyle(.secondary)
          }
          .privacySensitive()
          Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      Button {
        pins = board.toggling(target)
        Haptics.selection()
      } label: {
        Image(systemName: pinned ? "pin.fill" : "pin")
          .foregroundStyle(pinned ? MoonshotTab.hub.accentColor : Color.secondary)
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .accessibilityLabel("\(pinned ? "取消置顶" : "置顶")\(target.name) \(target.detail)")
      .buttonStyle(.borderless)
    }
  }

  private func paste() {
    router.routePastedText(UIPasteboard.general.string ?? "", redlander: catalog, bluelanderLinks: links, magpie: magpie)
  }

  private func detail(_ target: WorkbenchTarget) -> String {
    if case .terminal(let client) = target { return terminalDetail(client) }
    return target.detail
  }

  private func terminalDetail(_ client: ClientProfile) -> String {
    let base = Workbench.terminalDetail(client, recent: profiles.recents[client.id],
                                        live: profiles.live.contains(client.id))
    guard let count = terminalCounts[client.id] else { return base }
    return count < 0 ? base + " · 暂时无法连接" : base + " · \(count) 个 tmux 会话"
  }

  @ViewBuilder
  private func recentTerminalSessions(excluding bannerClient: UUID?) -> some View {
    let rows = profiles.recentSessions(limit: 3).filter { $0.client.id != bannerClient }
    if !rows.isEmpty {
      Section("最近终端会话") {
        ForEach(rows, id: \.client.id) { row in
          Button { router.open(row.client, session: row.session) } label: {
            HStack(spacing: 12) {
              Image(systemName: "rectangle.split.2x1")
                .foregroundStyle(MoonshotTab.bluelander.accentColor)
                .frame(width: 26, height: 26)
              VStack(alignment: .leading, spacing: 5) {
                Text(row.session.name).font(.subheadline.monospaced().weight(.medium)).lineLimit(1)
                Text(recentLine(row.client, recent: row.recent, session: row.session))
                  .font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
              }
              Spacer(minLength: 0)
              Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 1)
            .contentShape(Rectangle())
            .privacySensitive()
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("workbench.terminal.recent")
        }
      }
    }
  }

  private func recentLine(_ client: ClientProfile, recent: TerminalRecent, session: RemoteSession) -> String {
    let status = Workbench.terminalStatus(live: profiles.live.contains(client.id), recent: recent)
    return [client.name, status, session.directory ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// Pull-to-refresh: read the tmux session list of the two most recent terminal hosts.
  /// Only on an explicit pull, to avoid competing with live terminals for host tunnels.
  private func refreshTerminals(_ board: Workbench) async {
    let clients = board.targets.compactMap { target -> ClientProfile? in
      if case .terminal(let client) = target { return client }
      return nil
    }.prefix(2)
    for client in clients {
      let count = try? await Workbench.withTimeout(seconds: 8) {
        try await SessionDirectory.fetch(client).count
      }
      terminalCounts[client.id] = count ?? -1
    }
  }

  private func open(_ target: WorkbenchTarget) {
    switch target {
    case .ai(let host): router.open(host)
    case .terminal(let client): router.open(client)
    }
  }

  private func addTerminal() {
    router.selectedTab = .bluelander
    links.requestNewClient()
  }
}

private extension View {
  func bannerRow() -> some View {
    listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
  }
}

private extension WorkbenchTarget {
  var tab: MoonshotTab {
    switch self {
    case .ai: return .redlander
    case .terminal: return .bluelander
    }
  }
}

private struct SessionShortcut: View {
  let session: AgentSession
  private var status: String {
    switch session.status {
    case .waitingInput: return "待回复"
    case .running: return "运行中"
    case .error: return "出错"
    case .idle: return session.queuedCount > 0 ? "排队中" : "空闲"
    }
  }

  var body: some View {
    HStack(spacing: 12) {
      Group {
        if session.status == .waitingInput {
          Image(systemName: "hand.raised.fill")
            .foregroundStyle(Color.orange)
        } else {
          AgentIcon(session, size: 22)
        }
      }
      .frame(width: 26, height: 26)
      VStack(alignment: .leading, spacing: 5) {
        Text(session.title.isEmpty ? session.brand.displayName : session.title)
          .font(.subheadline.weight(.medium)).lineLimit(2)
        Text([status, session.brand.displayName, session.shortCwd].filter { !$0.isEmpty }.joined(separator: " · "))
          .font(.footnote).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
    }
    .padding(.vertical, 1)
    .contentShape(Rectangle())
    .privacySensitive()
  }
}

private struct ProjectPicker: View {
  let paths: [String]
  let mode: WorkspaceExplorerSheet.ExplorerTab
  @Environment(\.dismiss) private var dismiss
  @State private var selection: String?
  @State private var search = ""

  var body: some View {
    NavigationStack {
      List(paths.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { path in
        Button { selection = path } label: {
          Label(path, systemImage: "folder")
            .lineLimit(3).truncationMode(.middle)
        }
      }
      .font(.subheadline)
      .navigationTitle(mode == .git ? "选择 Git 项目" : "选择工作区")
      .navigationBarTitleDisplayMode(.inline)
      .searchable(text: $search, prompt: "搜索路径")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
      .sheet(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } })) {
        if let path = selection { WorkspaceExplorerSheet(initialCwd: path, initialTab: mode) }
      }
    }
  }
}
