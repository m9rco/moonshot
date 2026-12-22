import SwiftUI

struct MoonshotIdentityHubView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var profiles = MoonshotAppDelegate.profiles
  @State private var showIdentity = false
  @State private var copyFailed = false
  @State private var copied = false
  @State private var relays: [(host: String, installed: Bool, sharedFallback: Bool)] = []
  @State private var sharedFallbackHost: String?

  var body: some View {
    NavigationStack {
      List {
        Section {
          Button { showIdentity = true } label: {
            Label("AI 公钥与设备证书", systemImage: "key")
              .font(.subheadline)
          }
          Button {
            do {
              UIPasteboard.general.string = try Identity.publicLine()
              copied = true
              Haptics.notify(.success)
            } catch {
              copyFailed = true
            }
          } label: {
            Label(copied ? "已复制 SSH 公钥" : "复制终端 SSH 公钥",
                  systemImage: copied ? "checkmark.circle" : "doc.on.doc")
              .font(.subheadline)
          }
        }
        terminalCertificates
        Section("已启用的模块") {
          ForEach(LanderRegistry.active) { item in
            Label {
              VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.subheadline.weight(.medium))
                Text(item.subtitle).font(.footnote).foregroundStyle(.secondary)
              }
            } icon: {
              Image(systemName: item.iconName).font(.subheadline)
                .foregroundStyle(item.tab?.accentColor ?? .primary)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
          }
        }
        Section {
          DisclosureGroup("规划中的模块") {
            ForEach(LanderRegistry.planned) { item in
              Label(item.subtitle, systemImage: item.iconName)
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
          }
          .font(.subheadline)
          let info = Bundle.main.infoDictionary
          let version = info?["CFBundleShortVersionString"] as? String ?? "—"
          let build = info?["CFBundleVersion"] as? String ?? "—"
          LabeledContent("Moonshot", value: "\(version) (\(build))")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
      .listSectionSpacing(12)
      .navigationTitle("设备与身份")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
      .sheet(isPresented: $showIdentity) { IdentitySheet() }
      .onAppear {
        let enrolled = RelayIdentity.enrolledRelays()
        relays = enrolled.map { item in
          (item.host, item.installed, !item.installed && RelayIdentity.sharedFallbackHost(for: item.host))
        }
        if let universalHost = RelayClientCertificateStore.shared.enrolledHost?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !universalHost.isEmpty,
           !enrolled.contains(where: { $0.host == universalHost }),
           RelayIdentity.sharedFallbackHost(for: universalHost) {
          sharedFallbackHost = universalHost
        } else {
          sharedFallbackHost = nil
        }
      }
      .alert("无法读取 SSH 公钥，请解锁设备后重试。", isPresented: $copyFailed) {
        Button("好") {}
      }
    }
  }

  /// Bluelander's per-relay mTLS certificates, with read-only fallback to Moonshot's universal device cert.
  private var terminalCertificates: some View {
    let imported = profiles.clients.filter { $0.importedIdentity == true }
    return Section {
      if relays.isEmpty && imported.isEmpty && sharedFallbackHost == nil {
        Text("尚未登记终端设备证书。中继要求 mTLS 时，用「文件」App 中 Moonshot 目录里的 tmux-link-device-public.pem 在电脑上签发证书并放回同一目录。")
          .font(.footnote).foregroundStyle(.secondary)
      }
      ForEach(relays, id: \.host) { relay in
        let users = profiles.clients.filter { $0.relayHost == relay.host && $0.importedIdentity != true }.count
        LabeledContent {
          if relay.installed {
            Label("已登记", systemImage: "checkmark.seal")
              .font(.caption)
              .foregroundStyle(Color.secondary)
          } else if relay.sharedFallback {
            Label("已复用 Moonshot 通用设备证书", systemImage: "checkmark.seal")
              .font(.caption)
              .foregroundStyle(Color.secondary)
          } else {
            Label("证书缺失", systemImage: "exclamationmark.triangle")
              .font(.caption)
              .foregroundStyle(Color.orange)
          }
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(relay.host).font(.subheadline.monospaced()).lineLimit(1).truncationMode(.middle)
            Text(users > 0 ? "\(users) 台终端主机使用" : "中继设备证书").font(.caption).foregroundStyle(.secondary)
          }
        }
        .privacySensitive()
      }
      if let fallbackHost = sharedFallbackHost {
        let users = profiles.clients.filter { $0.relayHost == fallbackHost && $0.importedIdentity != true }.count
        LabeledContent {
          Label("已复用 Moonshot 通用设备证书", systemImage: "checkmark.seal")
            .font(.caption)
            .foregroundStyle(Color.secondary)
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(fallbackHost).font(.subheadline.monospaced()).lineLimit(1).truncationMode(.middle)
            Text(users > 0 ? "\(users) 台终端主机使用" : "中继设备证书").font(.caption).foregroundStyle(.secondary)
          }
        }
        .privacySensitive()
      }
      ForEach(imported) { client in
        LabeledContent {
          Label("已导入 .p12", systemImage: "checkmark.seal").font(.caption).foregroundStyle(.secondary)
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(client.name).font(.subheadline).lineLimit(1)
            Text(client.relayHost).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        .privacySensitive()
      }
    } header: {
      Text("终端证书")
    } footer: {
      Text("终端主机经中继连接时优先使用专属证书；未单独登记时会自动复用同一中继域名的 Moonshot 通用设备证书。")
    }
  }
}
