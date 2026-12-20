import SwiftUI

struct MoonshotShellView: View {
  @ObservedObject var router: MoonshotRouter
  @ObservedObject var redlander: AppStore
  @ObservedObject var center: TaskCenter
  @ObservedObject private var alerts = TaskAlerts.shared
  let bluelanderEnrollment: EnrollmentStatus
  let bluelanderLinks: ClientImportLinks
  let bluelanderActivity: WorkspaceActivity
  @StateObject private var profiles = ProfileStore()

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
        enrollment: bluelanderEnrollment,
        clientLinks: bluelanderLinks,
        activity: bluelanderActivity,
        store: profiles,
        path: $router.terminalPath
      )
      .moonshotTab(.bluelander)
    }
    .environmentObject(redlander)
    .environmentObject(center)
    .onChange(of: redlander.hosts, initial: true) { _, _ in center.synchronize(with: redlander) }
    .onChange(of: [redlander.isNetworkAvailable, redlander.isOnWiFi], initial: true) { _, _ in
      center.network(available: redlander.isNetworkAvailable, wifi: redlander.isOnWiFi)
    }
    .onChange(of: alerts.destination, initial: true) { _, requested in
      if let requested {
        router.showTasks(requested)
        alerts.destination = nil
      }
    }
    .onChange(of: alerts.enabled) { _, _ in center.saveCheckpoint() }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
      profiles.importBootstrapIfPresent()
    }
    .tint(router.selectedTab.accentColor)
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
    tabItem { Label(tab.title, systemImage: tab.iconName) }.tag(tab)
  }
}
