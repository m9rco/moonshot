import SwiftUI
import UIKit

/// Visual identity palette for any color-coded Lander inside Moonshot (流浪计划).
struct LanderPalette: Hashable {
  let primaryHex: String
  let primary: Color
  let highlight: Color
  let surface: Color
  let panel: Color
  let uiPrimary: UIColor
  let uiHighlight: UIColor
  let uiSurface: UIColor

  static let redlander = LanderPalette(
    primaryHex: "#E14B32",
    primary: Color(red: 0.882, green: 0.294, blue: 0.196),
    highlight: Color(red: 0.973, green: 0.443, blue: 0.443),
    surface: Color(red: 0.09, green: 0.05, blue: 0.05),
    panel: Color(red: 0.14, green: 0.08, blue: 0.08),
    uiPrimary: UIColor(red: 0.882, green: 0.294, blue: 0.196, alpha: 1),
    uiHighlight: UIColor(red: 0.973, green: 0.443, blue: 0.443, alpha: 1),
    uiSurface: UIColor(red: 0.09, green: 0.05, blue: 0.05, alpha: 1)
  )

  /// Bluelander (former Tmux Link, re-themed in deep Ocean Blue).
  static let bluelander = LanderPalette(
    primaryHex: "#0EA5E9",
    primary: Color(red: 0.055, green: 0.647, blue: 0.914),
    highlight: Color(red: 0.220, green: 0.741, blue: 0.973),
    surface: Color(red: 7.0 / 255.0, green: 17.0 / 255.0, blue: 28.0 / 255.0),
    panel: Color(red: 13.0 / 255.0, green: 27.0 / 255.0, blue: 42.0 / 255.0),
    uiPrimary: UIColor(red: 0.055, green: 0.647, blue: 0.914, alpha: 1),
    uiHighlight: UIColor(red: 0.220, green: 0.741, blue: 0.973, alpha: 1),
    uiSurface: UIColor(red: 7.0 / 255.0, green: 17.0 / 255.0, blue: 28.0 / 255.0, alpha: 1)
  )

  static let greenlander = LanderPalette(
    primaryHex: "#10B981",
    primary: Color(red: 0.063, green: 0.725, blue: 0.506),
    highlight: Color(red: 0.204, green: 0.827, blue: 0.600),
    surface: Color(red: 0.04, green: 0.10, blue: 0.08),
    panel: Color(red: 0.07, green: 0.16, blue: 0.12),
    uiPrimary: UIColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 1),
    uiHighlight: UIColor(red: 0.204, green: 0.827, blue: 0.600, alpha: 1),
    uiSurface: UIColor(red: 0.04, green: 0.10, blue: 0.08, alpha: 1)
  )

  static let amberlander = LanderPalette(
    primaryHex: "#F59E0B",
    primary: Color(red: 0.961, green: 0.620, blue: 0.043),
    highlight: Color(red: 0.984, green: 0.749, blue: 0.141),
    surface: Color(red: 0.11, green: 0.08, blue: 0.03),
    panel: Color(red: 0.17, green: 0.12, blue: 0.05),
    uiPrimary: UIColor(red: 0.961, green: 0.620, blue: 0.043, alpha: 1),
    uiHighlight: UIColor(red: 0.984, green: 0.749, blue: 0.141, alpha: 1),
    uiSurface: UIColor(red: 0.11, green: 0.08, blue: 0.03, alpha: 1)
  )

  static let violetlander = LanderPalette(
    primaryHex: "#8B5CF6",
    primary: Color(red: 0.545, green: 0.361, blue: 0.965),
    highlight: Color(red: 0.655, green: 0.545, blue: 0.980),
    surface: Color(red: 0.07, green: 0.05, blue: 0.12),
    panel: Color(red: 0.11, green: 0.08, blue: 0.18),
    uiPrimary: UIColor(red: 0.545, green: 0.361, blue: 0.965, alpha: 1),
    uiHighlight: UIColor(red: 0.655, green: 0.545, blue: 0.980, alpha: 1),
    uiSurface: UIColor(red: 0.07, green: 0.05, blue: 0.12, alpha: 1)
  )
}

/// Top-level tabs in the Moonshot unified shell.
enum MoonshotTab: String, CaseIterable, Identifiable, Hashable {
  case hub
  case tasks
  case redlander
  case bluelander
  case magpie

  var id: String { rawValue }

  var title: String {
    switch self {
    case .hub: return "工作台"
    case .tasks: return "任务中心"
    case .redlander: return "AI 会话"
    case .bluelander: return "终端"
    case .magpie: return "Magpie"
    }
  }

  var iconName: String {
    switch self {
    case .redlander: return "bubble.left.and.bubble.right.fill"
    case .bluelander: return "terminal.fill"
    case .hub: return "square.grid.2x2.fill"
    case .tasks: return "checklist"
    case .magpie: return "bird.fill"
    }
  }

  var accentColor: Color {
    switch self {
    case .redlander: return Color(uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark ? LanderPalette.redlander.uiHighlight
        : UIColor(red: 0.76, green: 0.22, blue: 0.12, alpha: 1)
    })
    case .bluelander: return Color(uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark ? LanderPalette.bluelander.uiHighlight
        : UIColor(red: 0.02, green: 0.40, blue: 0.64, alpha: 1)
    })
    case .magpie: return Color(uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark ? LanderPalette.amberlander.uiHighlight
        : UIColor(red: 0.71, green: 0.33, blue: 0.04, alpha: 1)
    })
    case .hub: return Color(uiColor: .systemIndigo)
    case .tasks: return Color(uiColor: .systemIndigo)
    }
  }
}

/// Extensible descriptor for every installed or planned color-coded Lander module.
struct LanderDescriptor: Identifiable, Hashable {
  enum Availability: String, Hashable {
    case active
    case planned
  }

  let id: String
  let name: String
  let colorTag: String
  let subtitle: String
  let summary: String
  let iconName: String
  let palette: LanderPalette
  let tab: MoonshotTab?
  let urlSchemes: [String]
  let availability: Availability

  var isActive: Bool { availability == .active }
}

/// Central plugin registry for all Landers in Moonshot.
/// Adding a new colored Lander (e.g., Greenlander for Braid Cluster or Amberlander for Files/Docker)
/// registers a descriptor here and wires a tab/route without rewriting the shell.
enum LanderRegistry {
  static let all: [LanderDescriptor] = [
    LanderDescriptor(
      id: "redlander",
      name: "Redlander",
      colorTag: "Crimson · #E14B32",
      subtitle: "AI Coding Agents",
      summary: "端到端加密远程控制本机 Codex、Antigravity 与 CodeBuddy 会话，支持流式输出、媒体预览、Git 审阅与桌面审批联动。",
      iconName: "cpu.fill",
      palette: .redlander,
      tab: .redlander,
      urlSchemes: ["redlander", "moonshot"],
      availability: .active
    ),
    LanderDescriptor(
      id: "bluelander",
      name: "Bluelander",
      colorTag: "Ocean · #0EA5E9",
      subtitle: "Encrypted tmux Terminal",
      summary: "原 Tmux Link 湛蓝焕新版：mTLS + SSH 指纹固定远程终端，支持新建会话、分组快捷栏与 Wi-Fi/4G 无缝自动重连。",
      iconName: "terminal.fill",
      palette: .bluelander,
      tab: .bluelander,
      urlSchemes: ["tmuxlink", "moonshot"],
      availability: .active
    ),
    LanderDescriptor(
      id: "magpie",
      name: "Magpie",
      colorTag: "Amber · #F59E0B",
      subtitle: "AI Gateway & Quota Control",
      summary: "复用 mTLS 设备证书接入 Magpie 网关，实时查看账号额度与用量 Dashboard，并远程启停渠道、测速、管理密钥与发起 OAuth 登录。",
      iconName: "bird.fill",
      palette: .amberlander,
      tab: .magpie,
      urlSchemes: ["magpie", "moonshot"],
      availability: .active
    ),
    LanderDescriptor(
      id: "greenlander",
      name: "Greenlander",
      colorTag: "Emerald · #10B981",
      subtitle: "Braid Mesh & Nodes",
      summary: "预留扩展槽：多机算力集群状态、GPU/内存遥测与跨机任务编排。",
      iconName: "network",
      palette: .greenlander,
      tab: nil,
      urlSchemes: ["moonshot"],
      availability: .planned
    ),
    LanderDescriptor(
      id: "amberlander",
      name: "Amberlander",
      colorTag: "Amber · #F59E0B",
      subtitle: "Services & Containers",
      summary: "预留扩展槽：远端进程、Docker 容器与日志流实时管理。",
      iconName: "shippingbox.fill",
      palette: .amberlander,
      tab: nil,
      urlSchemes: ["moonshot"],
      availability: .planned
    ),
    LanderDescriptor(
      id: "violetlander",
      name: "Violetlander",
      colorTag: "Violet · #8B5CF6",
      subtitle: "Remote Files & Preview",
      summary: "预留扩展槽：跨机工作区文件浏览、快速传输与剪贴板同步。",
      iconName: "folder.badge.gearshape",
      palette: .violetlander,
      tab: nil,
      urlSchemes: ["moonshot"],
      availability: .planned
    ),
  ]

  static var active: [LanderDescriptor] {
    all.filter(\.isActive)
  }

  static var planned: [LanderDescriptor] {
    all.filter { !$0.isActive }
  }

  static func descriptor(for id: String) -> LanderDescriptor? {
    all.first { $0.id == id }
  }
}
