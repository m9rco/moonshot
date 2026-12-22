import SwiftUI

struct MoonshotShellView: View {
  @ObservedObject var router: MoonshotRouter
  @ObservedObject var redlander: AppStore
  @ObservedObject var magpie: MagpieStore
  @ObservedObject var radar: RadarStore
  @ObservedObject var center: TaskCenter
  @ObservedObject var profiles: ProfileStore
  @ObservedObject private var alerts = TaskAlerts.shared
  @ObservedObject private var machineLinks = MachineLinkStore.shared
  @ObservedObject private var terminalMonitor = TerminalTaskMonitor.shared
  let bluelanderLinks: ClientImportLinks
  let bluelanderActivity: WorkspaceActivity
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TabView(selection: $router.selectedTab) {
      WorkbenchView(router: router, profiles: profiles, links: bluelanderLinks)
        .moonshotTab(.hub)

      TaskCenterView(router: router)
        .moonshotTab(.tasks)
        .badge(center.history.unread)

      HostListView(router: router)
        .moonshotTab(.redlander)

      Workspace(
        clientLinks: bluelanderLinks,
        activity: bluelanderActivity,
        store: profiles,
        path: $router.terminalRoutes
      )
      .moonshotTab(.bluelander)

      MagpieRootView(router: router)
        .moonshotTab(.magpie)
    }
    .overlay {
      // The full-screen terminal hides its own chrome; keep the AI dock off it too.
      // The terminal drawer has an "AI 会话" tile instead.
      if !center.floating.isEmpty && !router.terminalInForeground {
        FloatingConversationDock(items: center.floatingRows, restoring: center.restoring) { item in
          Task { await center.restoreFloat(item, router: router) }
        } remove: { item in
          center.removeFloat(item.id)
        }
      }
    }
    .overlay(alignment: .bottom) {
      if router.terminalLaunching {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("正在打开终端…").font(.footnote)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 64)
        .transition(.opacity)
        .accessibilityElement(children: .combine)
      }
    }
    .confirmationDialog(
      "在哪台终端主机打开？",
      isPresented: Binding(
        get: { router.terminalDirectoryRequest != nil },
        set: { if !$0 { router.terminalDirectoryRequest = nil } }
      ),
      titleVisibility: .visible,
      presenting: router.terminalDirectoryRequest
    ) { directory in
      ForEach(profiles.clients) { client in
        Button(client.name) {
          TerminalLauncher.launch(directory: directory, on: client, router: router)
        }
      }
      Button("取消", role: .cancel) {}
    } message: { directory in
      Text("将在所选主机上新建 tmux 会话，工作目录为 \(directory)。该目录须在那台主机上存在。")
    }
    .allowsHitTesting(router.drawer == nil)
    .accessibilityHidden(router.drawer != nil)
    .overlay {
      ZStack {
        switch router.drawer {
        case let .tasks(scope, query):
          TaskFilterDrawer(router: router, scope: scope, query: query)
        case let .sessions(id, owner):
          if let worker = center.worker(id), let reader = center.reader, reader.owner == owner {
            ConversationDrawer(router: router, worker: worker, reader: reader)
          }
        case nil:
          EmptyView()
        }
      }
      .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: router.drawer)
    }
    .environmentObject(router)
    .environmentObject(redlander)
    .environmentObject(magpie)
    .environmentObject(radar)
    .environmentObject(center)
    .environmentObject(profiles)
    .environmentObject(machineLinks)
    .environmentObject(terminalMonitor)
    .onChange(of: router.selectedTab) { _, _ in router.drawer = nil }
    .onChange(of: router.terminalInForeground, initial: true) { _, inForeground in
      terminalMonitor.setTerminalInForeground(inForeground)
    }
    .onChange(of: redlander.hosts, initial: true) { _, _ in
      center.synchronize(with: redlander)
      machineLinks.prune(
        validAI: Set(redlander.hosts.map(\.id)),
        validTerminals: Set(profiles.clients.map(\.id))
      )
      if case let .sessions(id, owner) = router.drawer, center.worker(id)?.conversationOwner != owner {
        router.drawer = nil
      }
    }
    .onChange(of: profiles.clients, initial: true) { _, clients in
      terminalMonitor.synchronize(clients: clients)
      machineLinks.prune(
        validAI: Set(redlander.hosts.map(\.id)),
        validTerminals: Set(clients.map(\.id))
      )
    }
    .onChange(of: [redlander.isNetworkAvailable, redlander.isOnWiFi], initial: true) { _, _ in
      center.network(available: redlander.isNetworkAvailable, wifi: redlander.isOnWiFi)
    }
    .onChange(of: alerts.destination, initial: true) { _, requested in
      if let requested {
        router.showTasks(requested)
        alerts.destination = nil
      }
    }
    .onChange(of: alerts.openRadarRequested, initial: true) { _, requested in
      if requested {
        router.openRadar()
        alerts.openRadarRequested = false
      }
    }
    .onChange(of: alerts.openMagpieRequested, initial: true) { _, requested in
      if requested {
        router.selectedTab = .magpie
        alerts.openMagpieRequested = false
      }
    }
    .onChange(of: alerts.enabled) { _, _ in center.saveCheckpoint() }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
      profiles.importBootstrapIfPresent()
    }
    .tint(MoonshotTab.hub.accentColor)
    .alert(
      router.bannerMessage ?? "",
      isPresented: Binding(
        get: { router.bannerMessage != nil },
        set: { if !$0 { router.bannerMessage = nil } }
      )
    ) {
      Button("好") {}
    }
  }
}

private extension View {
  func moonshotTab(_ tab: MoonshotTab) -> some View {
    tint(tab.accentColor)
      .tabItem { Label(tab.title, systemImage: tab.iconName) }
      .tag(tab)
  }
}
