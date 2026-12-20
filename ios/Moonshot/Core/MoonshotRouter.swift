import Foundation

/// Routes incoming deep links (`moonshot://`, `redlander://`, `tmuxlink://`)
/// to the right Lander module and selects its tab automatically.
@MainActor
final class MoonshotRouter: ObservableObject {
  @Published var selectedTab: MoonshotTab = .redlander
  @Published var bannerMessage: String?

  enum RouteDecision: Equatable {
    case redlander(URL)
    case bluelander(URL)
    case selectTab(MoonshotTab)
    case unsupported(String)
  }

  static func classify(_ url: URL) -> RouteDecision {
    let scheme = (url.scheme ?? "").lowercased()
    switch scheme {
    case "redlander":
      return .redlander(url)
    case "tmuxlink":
      return .bluelander(url)
    case "moonshot":
      let host = (url.host ?? "").lowercased()
      let pathParts = url.pathComponents.filter { $0 != "/" }.map { $0.lowercased() }
      if host == "redlander" || host == "red" {
        if let rewritten = rewriteMoonshotURL(url, targetScheme: "redlander", pathParts: pathParts) {
          return .redlander(rewritten)
        }
        return .selectTab(.redlander)
      }
      if host == "bluelander" || host == "blue" || host == "tmux" || host == "tmuxlink" {
        if let rewritten = rewriteMoonshotURL(url, targetScheme: "tmuxlink", pathParts: pathParts) {
          return .bluelander(rewritten)
        }
        return .selectTab(.bluelander)
      }
      if host == "hub" || host == "landers" || host.isEmpty {
        return .selectTab(.hub)
      }
      if host == "pair" {
        // Infer Redlander vs Bluelander pairing link by query parameters.
        let queryNames = Set((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name))
        if queryNames.contains("code") || queryNames.contains("pin") && !queryNames.contains("id") {
          return .redlander(rewritingScheme(url, to: "redlander") ?? url)
        }
        return .bluelander(rewritingScheme(url, to: "tmuxlink") ?? url)
      }
      return .unsupported("未识别的 Moonshot 链接：\(url.absoluteString)")
    default:
      return .unsupported("不支持的链接协议：\(scheme)")
    }
  }

  private static func rewriteMoonshotURL(_ url: URL, targetScheme: String, pathParts: [String]) -> URL? {
    guard let action = pathParts.first, !action.isEmpty else { return nil }
    var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
    comps?.scheme = targetScheme
    comps?.host = action
    let rest = pathParts.dropFirst()
    comps?.path = rest.isEmpty ? "" : "/" + rest.joined(separator: "/")
    return comps?.url
  }

  private static func rewritingScheme(_ url: URL, to scheme: String) -> URL? {
    var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
    comps?.scheme = scheme
    return comps?.url
  }

  func route(_ url: URL, redlander: AppStore, bluelanderLinks: ClientImportLinks) {
    switch Self.classify(url) {
    case .redlander(let target):
      selectedTab = .redlander
      redlander.handleIncomingURL(target)
    case .bluelander(let target):
      selectedTab = .bluelander
      bluelanderLinks.open(target)
    case .selectTab(let tab):
      selectedTab = tab
    case .unsupported(let reason):
      bannerMessage = reason
    }
  }

  func routePastedText(_ raw: String, redlander: AppStore, bluelanderLinks: ClientImportLinks) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      bannerMessage = "剪贴板为空，请先复制配对或导入链接。"
      return
    }
    if let url = URL(string: trimmed), url.scheme != nil {
      route(url, redlander: redlander, bluelanderLinks: bluelanderLinks)
      return
    }
    bannerMessage = "请粘贴 redlander://、tmuxlink:// 或 moonshot:// 格式的配对/配置链接。"
  }
}
