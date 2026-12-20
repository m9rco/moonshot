import SwiftUI

/// Unified root shell hosting all color-coded Landers under Moonshot (流浪计划).
struct MoonshotShellView: View {
  @ObservedObject var router: MoonshotRouter
  @ObservedObject var redlander: AppStore
  @ObservedObject var bluelanderEnrollment: EnrollmentStatus
  @ObservedObject var bluelanderLinks: ClientImportLinks
  @ObservedObject var bluelanderActivity: WorkspaceActivity

  var body: some View {
    TabView(selection: $router.selectedTab) {
      HostListView()
        .environmentObject(redlander)
        .tabItem {
          Label(MoonshotTab.redlander.title, systemImage: MoonshotTab.redlander.iconName)
        }
        .tag(MoonshotTab.redlander)

      Workspace(
        enrollment: bluelanderEnrollment,
        clientLinks: bluelanderLinks,
        activity: bluelanderActivity
      )
      .tabItem {
        Label(MoonshotTab.bluelander.title, systemImage: MoonshotTab.bluelander.iconName)
      }
      .tag(MoonshotTab.bluelander)

      MoonshotIdentityHubView(
        router: router,
        bluelanderLinks: bluelanderLinks
      )
      .environmentObject(redlander)
      .tabItem {
        Label(MoonshotTab.hub.title, systemImage: MoonshotTab.hub.iconName)
      }
      .tag(MoonshotTab.hub)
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
