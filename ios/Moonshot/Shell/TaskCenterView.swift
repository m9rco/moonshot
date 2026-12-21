import SwiftUI

struct TaskCenterView: View {
  @EnvironmentObject private var center: TaskCenter
  @ObservedObject var router: MoonshotRouter
  @State private var scope: TaskScope = .all
  private var hostFilter: UUID? { router.taskFilter.hostID }
  @State private var query = ""
  @State private var searching = false
  @FocusState private var focusSearch: Bool
  @State private var settings = false
  @State private var activity = false
  @State private var review: HostTask?
  @State private var deleting: HostTask?

  private var hosts: [HostProfile] { center.monitored.filter { hostFilter == nil || $0.id == hostFilter } }

  var body: some View {
    NavigationStack {
      Group {
        if center.selected.isEmpty {
          onboarding
        } else {
          taskList
        }
      }
      .font(.subheadline)
      .navigationTitle("任务中心")
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(item: $router.taskConversation) { route in
        if let worker = center.worker(route.hostID) {
          ConversationView(initialSession: route.session)
            .environmentObject(worker)
            .id(HostTaskID(hostID: route.hostID, session: route.session))
        } else {
          ContentUnavailableView("主机已移除", systemImage: "desktopcomputer")
        }
      }
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          if !center.selected.isEmpty {
            Button {
              focusSearch = false
              router.drawer = .tasks(scope, query)
            } label: {
              Label("筛选主机和助手", systemImage: "sidebar.left")
            }
            .accessibilityIdentifier("tasks.drawer")
          }
        }
        ToolbarItem(placement: .principal) {
          if !center.selected.isEmpty { taskTitle }
        }
        ToolbarItem(placement: .topBarLeading) {
          Button { activity = true } label: {
            Label("任务动态", systemImage: center.history.unread > 0 ? "bell.badge.fill" : "bell")
          }
          .accessibilityIdentifier("tasks.activity")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          if !center.selected.isEmpty {
            Button {
              searching.toggle()
              if !searching { query = "" }
              focusSearch = searching
            } label: { Label("搜索任务", systemImage: searching ? "xmark" : "magnifyingglass") }
          }
          Button { settings = true } label: { Label("主机与通知", systemImage: "slider.horizontal.3") }
            .accessibilityIdentifier("tasks.settings")
        }
      }
      .sheet(isPresented: $settings) { TaskCenterSettings(router: router) }
      .modifier(FailureDeletion(target: $deleting))
      .sheet(isPresented: $activity) {
        TaskActivityView { row in
          activity = false
          review = row
        }
      }
      .sheet(item: $review) { row in
        if let worker = center.worker(row.host.id), center.selected.contains(row.host.id) {
          TaskReviewView(row: row, store: worker) { session in
            review = nil
            open(row.host, session)
          }
        } else {
          ContentUnavailableView("此主机已移除", systemImage: "desktopcomputer")
        }
      }
      .onChange(of: router.taskDestination, initial: true) { _, request in
        if let request { follow(request) }
      }
      .onChange(of: review?.id) { _, id in
        if id == nil, let request = router.taskDestination { follow(request) }
      }
      .onChange(of: center.selected) { _, selection in
        if let id = hostFilter, !selection.contains(id) { router.taskFilter.hostID = nil }
        if selection.isEmpty, case .tasks = router.drawer { router.drawer = nil }
        if let review, !selection.contains(review.host.id) { self.review = nil }
      }
    }
  }

  private func follow(_ request: TaskDestination) {
    // Don't discard an unsent approval when a notification arrives over its sheet.
    guard review == nil else { return }
    router.taskDestination = nil
    let canOpenDetail = !settings && !activity && router.taskConversation == nil
    settings = false
    activity = false
    router.taskConversation = nil
    query = ""
    searching = false
    focusSearch = false
    router.taskFilter = TaskFilter(hostID: request.hostID.flatMap { center.selected.contains($0) ? $0 : nil })
    scope = request.scope
    if canOpenDetail, let hostFilter, let key = request.fingerprint,
       let match = center.rows.first(where: {
         $0.host.id == hostFilter && $0.scope == scope && $0.id.fingerprint == key
       }) {
      review = match
    }
  }

  private var onboarding: some View {
    let empty = center.profiles.isEmpty
    return List {
      MoonBanner(title: "多主机协作", detail: "集中查看审批、异常与结果",
                 label: empty ? "添加 AI 主机" : "选择主机",
                 icon: empty ? "plus" : "desktopcomputer") {
        if empty { router.addHost() } else { settings = true }
      }
      .listRowInsets(EdgeInsets())
      .listRowBackground(Color.clear)
      Section("在手机上接手任务") {
        Label("跨主机查看进行中的任务", systemImage: "rectangle.stack")
        Label("核对请求，逐项确认或回复", systemImage: "hand.raised")
        Label("追踪异常和最近的任务结果", systemImage: "bell")
      }
    }
  }

  private var taskList: some View {
    let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let rows = center.rows.filter { router.taskFilter.matches($0) && $0.matches(search) }
    let groups = Dictionary(grouping: rows, by: \.scope)
    let disconnected = hosts.filter { !center.online($0.id) }
    let showHosts = (scope == .all || scope == .failures) && !disconnected.isEmpty
    let visible: [TaskScope] = scope == .all ? [.attention, .failures, .active, .results] : [scope]
    return List {
      overview
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)

      if showHosts {
        Section("主机连接") {
          ForEach(disconnected) { host in
            if let worker = center.worker(host.id) { connection(host, worker) }
          }
        }
      }
      if !showHosts && visible.allSatisfy({ groups[$0] == nil }) {
        ContentUnavailableView(
          search.isEmpty ? "这里暂时没有任务" : "没有匹配的任务",
          systemImage: search.isEmpty ? "checkmark.circle" : "magnifyingglass",
          description: Text(search.isEmpty ? "下拉刷新，或切换主机和状态。" : "试试其他项目、会话或主机名。")
        ).listRowBackground(Color.clear)
      }
      ForEach(visible) { section in
        if let items = groups[section] {
          Section {
            ForEach(items) { row in
              Button {
                if row.scope == .active && row.online { open(row.host, row.session) }
                else { review = row }
              } label: { HostTaskRow(row: row) }
              .buttonStyle(.plain)
              .accessibilityIdentifier("tasks.item.\(row.host.id).\(row.session.sessionListID)")
              .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if row.scope == .failures {
                  Button {
                    deleting = row
                  } label: {
                    Label("删除", systemImage: "trash")
                  }
                  .tint(.red)
                  .accessibilityIdentifier("tasks.failure.delete")
                }
              }
            }
          } header: {
            Text("\(section.heading) · \(items.count)")
          } footer: {
            if section == .results { Text("空闲会话按更新时间排列，打开可核对最后一轮输出。") }
          }
        }
      }
    }
    .listStyle(.insetGrouped)
    .listSectionSpacing(10)
    .refreshable { await center.refreshAll() }
    .scrollDismissesKeyboard(.interactively)
  }

  private var overview: some View {
    VStack(alignment: .leading, spacing: 5) {
      if searching {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("搜索主机、项目或任务", text: $query).focused($focusSearch)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(.search)
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
      }
      HStack(spacing: 2) {
        ForEach(TaskScope.allCases) { section in
          Button {
            scope = section
          } label: {
            Text(section.rawValue)
              .font(.footnote.weight(scope == section ? .semibold : .regular))
              .foregroundStyle(scope == section ? Color.primary : .secondary)
              .frame(maxWidth: .infinity, minHeight: 31)
              .background {
                if scope == section {
                  RoundedRectangle(cornerRadius: 11).fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .shadow(color: .black.opacity(0.09), radius: 2, y: 1)
                }
              }
              .contentShape(Rectangle())
          }
          .accessibilityIdentifier("tasks.scope.\(section.rawValue)")
          .accessibilityAddTraits(scope == section ? .isSelected : [])
        }
      }
      .padding(2)
      .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
    }
    .buttonStyle(.plain)
    .padding(.vertical, 3)
  }

  private var taskTitle: some View {
    let online = hosts.filter { center.online($0.id) }.count
    let label = hostFilter == nil ? "全部主机" : hosts.first?.name
    let subtitle = [label, router.taskFilter.brand?.shortBadge, "\(online)/\(hosts.count) 在线"]
      .compactMap { $0 }.joined(separator: " · ")
    return VStack(spacing: 2) {
      Text("任务中心").font(.subheadline.weight(.semibold))
      HStack(spacing: 4) {
        Circle().fill(online == hosts.count ? Color.green : .orange).frame(width: 5, height: 5)
        Text(subtitle).font(.caption2).lineLimit(1).truncationMode(.middle)
      }
      .foregroundStyle(.secondary)
    }
    .privacySensitive()
  }

  private func connection(_ host: HostProfile, _ worker: AppStore) -> some View {
    let syncing = worker.connectionState == .connecting || worker.connectionState.isConnected && worker.isNetworkAvailable
    return HStack(spacing: 12) {
      if syncing { ProgressView() } else { Image(systemName: "wifi.slash").foregroundStyle(.orange) }
      VStack(alignment: .leading, spacing: 3) {
        Text("\(host.name) · \(syncing ? "正在同步" : "离线")").font(.subheadline.weight(.medium))
        if let date = worker.lastListSync {
          Text("上次同步 \(date.formatted(date: .abbreviated, time: .shortened))")
            .font(.caption).foregroundStyle(.secondary)
        }
        if !syncing {
          Button("查看连接详情") { router.open(host) }.font(.subheadline)
        }
      }
      Spacer(minLength: 0)
      if !syncing {
        Button("重试") { Task { await center.refresh(host.id) } }.buttonStyle(.bordered)
      }
    }
    .buttonStyle(.borderless)
  }

  private func open(_ host: HostProfile, _ item: AgentSession) {
    guard center.selected.contains(host.id), center.online(host.id),
          let current = center.profiles.first(where: { $0.id == host.id }) else {
      router.bannerMessage = "主机已断开，请重连后再试。"
      return
    }
    center.focus(current.id)
    router.taskConversation = HostConversation(hostID: current.id, session: item)
  }
}

struct FailureDeletion: ViewModifier {
  @EnvironmentObject private var center: TaskCenter
  @Binding var target: HostTask?
  var onDeleted: () -> Void = {}
  @State private var stale = false

  func body(content: Content) -> some View {
    let presented = Binding(get: { target != nil }, set: { if !$0 { target = nil } })
    content
      .alert("删除这条异常任务？", isPresented: presented, presenting: target) { row in
        Button("取消", role: .cancel) {}
        Button("删除", role: .destructive) {
          if center.deleteFailure(row) { onDeleted() }
          else { stale = true }
        }
        .accessibilityIdentifier("tasks.failure.confirm")
      } message: { row in
        Text("\(row.host.name) · \(row.session.title)\n仅删除本机任务中心的这次异常记录。原会话和文件会保留。")
      }
      .alert("任务状态已变化，未删除", isPresented: $stale) {
        Button("知道了", role: .cancel) {}
      }
  }
}

private extension TaskScope {
  var heading: String {
    switch self {
    case .attention: return "待审批与回复"
    case .failures: return "任务异常"
    case .results: return "最近结果"
    default: return rawValue
    }
  }

  var color: Color {
    switch self {
    case .attention: return .orange
    case .failures: return .red
    case .active: return .indigo
    default: return .secondary
    }
  }

  var symbol: String {
    switch self {
    case .attention: return "hand.raised.fill"
    case .failures: return "exclamationmark.triangle.fill"
    case .active: return "waveform.path.ecg"
    default: return "text.alignleft"
    }
  }
}

private struct HostTaskRow: View {
  let row: HostTask
  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: row.scope.symbol)
        .font(.subheadline.weight(.medium))
        .foregroundStyle(row.scope.color)
        .frame(width: 19, height: 20)
        .accessibilityLabel(row.status)
      VStack(alignment: .leading, spacing: 3) {
        Text(row.session.title.isEmpty ? row.session.brand.displayName : row.session.title)
          .font(.subheadline.weight(.medium)).lineLimit(2)
        HStack(spacing: 4) {
          AgentIcon(row.session, size: 12)
          Text("\(row.host.name) · \(row.session.brand.displayName) · \(row.session.shortCwd)")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        if !row.online {
          Label("离线快照", systemImage: "wifi.slash").foregroundStyle(.orange).font(.caption)
        } else if row.session.queuedCount > 0 {
          Text("\(row.session.queuedCount) 条排队中").font(.caption).foregroundStyle(.secondary)
        }
        if row.online && row.session.status == .running {
          RunLabel(title: RunStage(session: row.session, connected: true).title).font(.footnote).lineLimit(1)
        } else if !row.session.preview.isEmpty {
          let preview = row.session.preview
          Text(preview).font(.footnote).lineLimit(1).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 0)
      Text(row.session.updatedDate, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
    }
    .padding(.vertical, 1)
    .contentShape(Rectangle())
    .privacySensitive()
  }
}

private struct TaskCenterSettings: View {
  @EnvironmentObject private var center: TaskCenter
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var router: MoonshotRouter
  var body: some View {
    NavigationStack {
      Form {
        Section {
          ForEach(center.profiles) { host in
            Toggle(isOn: Binding(get: { center.selected.contains(host.id) }, set: { value in
              var ids = center.selected
              if value { ids.insert(host.id) } else { ids.remove(host.id) }
              center.setSelection(ids)
            })) {
              VStack(alignment: .leading, spacing: 4) {
                Text(host.name).font(.subheadline.weight(.medium))
                Text("\(host.user) · \(host.shortFingerprint)").font(.caption).foregroundStyle(.secondary)
                if let date = center.worker(host.id)?.lastListSync {
                  Text("上次同步 \(date.formatted(date: .abbreviated, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
                }
              }
            }
          }
          if center.profiles.count > 1 && center.selected.count != center.profiles.count {
            Button("同步全部已配对主机") { center.setSelection(Set(center.profiles.map(\.id))) }
              .accessibilityIdentifier("tasks.enableAll")
          }
          Button {
            dismiss()
            router.addHost()
          } label: { Label("添加 AI 主机", systemImage: "plus") }
        } header: {
          Text("同步主机")
        } footer: {
          Text("选中的主机在前台独立刷新。关闭同步会断开当前连接，保留配对和远端任务。")
        }
        TaskIslandSettings()
        TaskAlertSettings()
      }
      .font(.subheadline)
      .listSectionSpacing(12)
      .navigationTitle("主机与通知")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
  }
}

private struct TaskActivityView: View {
  @EnvironmentObject private var center: TaskCenter
  @Environment(\.dismiss) private var dismiss
  let select: (HostTask) -> Void

  var body: some View {
    let available = Dictionary(uniqueKeysWithValues: center.rows.map { ($0.id, $0) })
    NavigationStack {
      List {
        if center.history.notices.isEmpty {
          ContentUnavailableView("暂无新动态", systemImage: "bell",
            description: Text("同步后出现的审批、异常、断线与任务结束将在这里显示。"))
            .listRowBackground(Color.clear)
        } else {
          Section {
            ForEach(center.history.notices) { event in
              let row = event.key.flatMap { available[$0] }
              let host = center.profiles.first { $0.id == event.hostID }
              Button { if let row { select(row) } } label: {
                VStack(alignment: .leading, spacing: 5) {
                  Text("\(host?.name ?? "主机") · \(event.kind.message)").font(.subheadline.weight(.medium))
                  Text(event.title).lineLimit(2)
                  Text(event.time, style: .time).font(.caption).foregroundStyle(.secondary)
                }.privacySensitive()
              }
              .buttonStyle(.plain)
              .disabled(row == nil)
            }
          } footer: { Text("本次启动内保留最近 100 条动态。") }
        }
      }
      .font(.subheadline)
      .navigationTitle("任务动态")
      .navigationBarTitleDisplayMode(.inline)
      .onAppear { center.markRead() }
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
  }
}
