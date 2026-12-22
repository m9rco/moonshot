import SwiftUI
import UIKit
import UserNotifications

@main
final class MoonshotAppDelegate: UIResponder, UIApplicationDelegate {
  static let catalog = AppStore()
  static let magpie = MagpieStore()
  static let radar = RadarStore()
  /// Terminal hosts, app-level like the other module stores so every surface sees the same list.
  static let profiles = ProfileStore()

  func application(
    _ app: UIApplication,
    didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = TaskAlerts.shared
    NativeWebSocketBridge.register()
    TaskCenter.shared.synchronize(with: Self.catalog)
    TaskBackgroundRefresh.shared.register()
    if ProcessInfo.processInfo.arguments.contains("--check-status-extension") {
      print("Moonshot status extension installed: \(TaskIsland.installed)")
    }
    if #available(iOS 16.1, *) { TerminalIsland.clearPreviousLaunch() }
    // Export only the public SSH key (never the private seed) so paired Macs can inspect it via devicectl.
    do {
      let documents = try FileManager.default.url(
        for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      let target = documents.appendingPathComponent("bluelander-public-key.pub")
      let content = Data((try Identity.publicLine() + "\n").utf8)
      if (try? Data(contentsOf: target)) != content {
        try content.write(to: target, options: .atomic)
      }
    } catch {
      NSLog("Bluelander public-key export failed: %@", error.localizedDescription)
    }
    return true
  }

  func application(
    _ application: UIApplication, configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: "Moonshot", sessionRole: session.role)
    configuration.delegateClass = MoonshotSceneDelegate.self
    return configuration
  }
}

final class MoonshotSceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private let router = MoonshotRouter()
  private let redlander = MoonshotAppDelegate.catalog
  private let magpie = MoonshotAppDelegate.magpie
  private let radar = MoonshotAppDelegate.radar
  private let center = TaskCenter.shared
  private let profiles = MoonshotAppDelegate.profiles
  private let bluelanderActivity = WorkspaceActivity()
  private let bluelanderLinks = ClientImportLinks()
  private var lastEnrollmentError: String?

  func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                   completionHandler: @escaping (Bool) -> Void) {
    completionHandler(router.openShortcut(shortcutItem.type))
  }

  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    for context in contexts {
      router.route(context.url, redlander: redlander, bluelanderLinks: bluelanderLinks, magpie: magpie)
    }
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    TaskBackgroundRefresh.shared.cancel()
    bluelanderActivity.isActive = true
    redlander.refreshDeviceIdentityAndBootstrap()
    center.synchronize(with: redlander)
    center.foreground(true)
    TerminalTaskMonitor.shared.setForeground(true)
    if magpie.isConfigured {
      Task {
        await magpie.refreshAll(silent: true)
        await radar.refreshAll(using: magpie, silent: true)
      }
    }
  }

  func sceneWillResignActive(_ scene: UIScene) {
    bluelanderActivity.isActive = false
    center.foreground(false)
    TerminalTaskMonitor.shared.setForeground(false)
  }

  func sceneDidEnterBackground(_ scene: UIScene) {
    center.saveCheckpoint()
    TaskBackgroundRefresh.shared.schedule()
  }

  func sceneWillEnterForeground(_ scene: UIScene) {
    do {
      try RelayIdentity.processEnrollment()
      lastEnrollmentError = nil
    } catch {
      // Report each distinct failure once instead of on every return to the foreground.
      let message = "终端设备证书登记失败：" + BluelanderError.userMessage(error)
      if message != lastEnrollmentError { router.bannerMessage = message }
      lastEnrollmentError = message
    }
  }

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene else { return }
    if let response = connectionOptions.notificationResponse {
      TaskAlerts.shared.receive(category: response.notification.request.content.categoryIdentifier,
                                action: response.actionIdentifier, identifier: response.notification.request.identifier)
    }
    if let shortcut = connectionOptions.shortcutItem {
      router.openShortcut(shortcut.type)
    }
    for context in connectionOptions.urlContexts {
      router.route(context.url, redlander: redlander, bluelanderLinks: bluelanderLinks, magpie: magpie)
    }
    let window = UIWindow(windowScene: windowScene)
    let shell = MoonshotShellView(
      router: router,
      redlander: redlander,
      magpie: magpie,
      radar: radar,
      center: center,
      profiles: profiles,
      bluelanderLinks: bluelanderLinks,
      bluelanderActivity: bluelanderActivity
    )
    window.rootViewController = RootHostingController(rootView: shell)
    window.makeKeyAndVisible()
    self.window = window
  }
}

/// Shared root hosting controller preserving Bluelander's immersive terminal status-bar toggling
/// while hosting the unified multi-Lander shell.
final class RootHostingController: UIHostingController<MoonshotShellView> {
  static weak var shared: RootHostingController?
  private(set) var statusBarHidden = false

  func setStatusBarHidden(_ hidden: Bool) {
    guard statusBarHidden != hidden else { return }
    statusBarHidden = hidden
    setNeedsStatusBarAppearanceUpdate()
  }

  override var prefersStatusBarHidden: Bool { statusBarHidden }
  override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

  override init(rootView: MoonshotShellView) {
    super.init(rootView: rootView)
    Self.shared = self
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
