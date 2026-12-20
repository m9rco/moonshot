import SwiftUI
import UIKit

@main
final class MoonshotAppDelegate: UIResponder, UIApplicationDelegate {
  func application(
    _ app: UIApplication,
    didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    NativeWebSocketBridge.register()
    if #available(iOS 16.1, *) { TerminalIsland.clearPreviousLaunch() }
    #if DEBUG
      do {
        let documents = try FileManager.default.url(
          for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        try Identity.publicLine().write(
          to: documents.appendingPathComponent("bluelander-public-key.pub"),
          atomically: true, encoding: .utf8)
      } catch {
        NSLog("Development public-key export failed: %@", error.localizedDescription)
      }
    #endif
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
  private let redlander = AppStore()
  private let bluelanderActivity = WorkspaceActivity()
  private let bluelanderEnrollment = EnrollmentStatus()
  private let bluelanderLinks = ClientImportLinks()

  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    for context in contexts {
      router.route(context.url, redlander: redlander, bluelanderLinks: bluelanderLinks)
    }
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    bluelanderActivity.isActive = true
    redlander.refreshDeviceIdentityAndBootstrap()
    Task { @MainActor in
      await redlander.reconnectIfNeeded()
    }
  }

  func sceneWillResignActive(_ scene: UIScene) {
    bluelanderActivity.isActive = false
  }

  func sceneWillEnterForeground(_ scene: UIScene) {
    do {
      try RelayIdentity.processEnrollment()
      bluelanderEnrollment.error = nil
    } catch {
      bluelanderEnrollment.error = "设备证书注册失败：" + error.localizedDescription
    }
  }

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene else { return }
    for context in connectionOptions.urlContexts {
      router.route(context.url, redlander: redlander, bluelanderLinks: bluelanderLinks)
    }
    let window = UIWindow(windowScene: windowScene)
    let shell = MoonshotShellView(
      router: router,
      redlander: redlander,
      bluelanderEnrollment: bluelanderEnrollment,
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
