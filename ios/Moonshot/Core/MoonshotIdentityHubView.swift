import SwiftUI
import UIKit

/// Unified Moonshot (流浪计划) fleet gallery, identity center & quick migration hub.
struct MoonshotIdentityHubView: View {
  @EnvironmentObject private var redlander: AppStore
  @ObservedObject var router: MoonshotRouter
  @ObservedObject var bluelanderLinks: ClientImportLinks

  @State private var copiedToast: String?
  @State private var showRedlanderIdentity = false

  private var appVersionLabel: String {
    let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    return "v\(ver) (\(build))"
  }

  private var redlanderFingerprintPreview: String {
    String(IdentityKeychain.shared.fingerprint.prefix(16)) + "…"
  }

  private var bluelanderSSHKey: String? {
    try? Identity.publicLine()
  }

  var body: some View {
    NavigationStack {
      List {
        heroSection
        activeLandersSection
        migrationSection
        identitySection
        plannedLandersSection
      }
      .navigationTitle("Moonshot")
      .sheet(isPresented: $showRedlanderIdentity) {
        IdentitySheet()
      }
      .alert(
        copiedToast ?? "",
        isPresented: Binding(get: { copiedToast != nil }, set: { if !$0 { copiedToast = nil } })
      ) {
        Button("好") {}
      }
    }
  }

  private var heroSection: some View {
    Section {
      HStack(spacing: 14) {
        ZStack {
          RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(
              LinearGradient(
                colors: [
                  Color(red: 0.07, green: 0.11, blue: 0.20),
                  Color(red: 0.11, green: 0.16, blue: 0.28),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
              )
            )
            .frame(width: 56, height: 56)
            .overlay(
              RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                  LinearGradient(
                    colors: [
                      LanderPalette.redlander.primary.opacity(0.75),
                      LanderPalette.bluelander.highlight.opacity(0.75),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                  ),
                  lineWidth: 1.2
                )
            )
          HStack(spacing: 3) {
            Circle().fill(LanderPalette.redlander.primary).frame(width: 10, height: 10)
            Circle().fill(LanderPalette.bluelander.highlight).frame(width: 10, height: 10)
          }
        }

        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text("Moonshot · 流浪计划")
              .font(.headline)
            Text(appVersionLabel)
              .font(.caption2.monospaced())
              .foregroundStyle(.secondary)
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(.quaternary, in: Capsule())
          }
          Text("统一多色 Lander 远程控制平台 · 兼容现有全部主机服务")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .padding(.vertical, 6)
    }
  }

  private var activeLandersSection: some View {
    Section("已启用 Landers") {
      ForEach(LanderRegistry.active) { lander in
        Button {
          Haptics.selection()
          if let tab = lander.tab {
            router.selectedTab = tab
          }
        } label: {
          landerRow(lander)
        }
        .buttonStyle(.plain)
      }
    }
  }

  private var migrationSection: some View {
    Section {
      Button {
        Haptics.impact(.light)
        let pasted = UIPasteboard.general.string ?? ""
        router.routePastedText(pasted, redlander: redlander, bluelanderLinks: bluelanderLinks)
      } label: {
        Label {
          VStack(alignment: .leading, spacing: 2) {
            Text("智能粘贴配对 / 配置链接")
              .font(.subheadline.weight(.medium))
            Text("自动识别 redlander://、tmuxlink:// 与 moonshot://")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
        } icon: {
          Image(systemName: "doc.on.clipboard.fill")
            .foregroundStyle(LanderPalette.bluelander.highlight)
        }
      }
    } header: {
      Text("快速迁移与导入")
    }
  }

  private var identitySection: some View {
    Section("设备身份与公钥") {
      Button {
        showRedlanderIdentity = true
      } label: {
        HStack {
          Label("Redlander 设备身份与 mTLS", systemImage: "key.radiowaves.forward.fill")
            .foregroundStyle(.primary)
          Spacer()
          Text(redlanderFingerprintPreview)
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
          Image(systemName: "chevron.right")
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
      }

      Button {
        if let key = bluelanderSSHKey {
          UIPasteboard.general.string = key
          Haptics.notify(.success)
          copiedToast = "已复制 Bluelander SSH 公钥"
        } else {
          Haptics.notify(.error)
          copiedToast = "读取 SSH 公钥失败"
        }
      } label: {
        HStack {
          Label("复制 Bluelander SSH 公钥", systemImage: "terminal")
            .foregroundStyle(.primary)
          Spacer()
          Image(systemName: "doc.on.doc")
            .font(.caption)
            .foregroundStyle(LanderPalette.bluelander.highlight)
        }
      }
    }
  }

  private var plannedLandersSection: some View {
    Section {
      ForEach(LanderRegistry.planned) { lander in
        landerRow(lander)
          .opacity(0.78)
      }
    } header: {
      Text("扩展蓝图（多色 Lander 插槽）")
    } footer: {
      Text("基于统一 LanderRegistry 插件体系，未来新增任意颜色 Lander 均可直接接入同一套外壳、路由与证书管理。")
    }
  }

  private func landerRow(_ lander: LanderDescriptor) -> some View {
    HStack(spacing: 12) {
      Image(systemName: lander.iconName)
        .font(.body.weight(.semibold))
        .foregroundStyle(.white)
        .frame(width: 36, height: 36)
        .background(lander.palette.primary.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(lander.name)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
          Text(lander.colorTag)
            .font(.system(size: 10, weight: .medium).monospaced())
            .foregroundStyle(lander.palette.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(lander.palette.primary.opacity(0.14), in: Capsule())
          Spacer(minLength: 4)
          if lander.isActive {
            Text("已就绪")
              .font(.system(size: 10, weight: .bold))
              .foregroundStyle(.green)
          } else {
            Text("预留")
              .font(.system(size: 10, weight: .medium))
              .foregroundStyle(.secondary)
          }
        }
        Text(lander.summary)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
    }
    .padding(.vertical, 4)
  }
}
