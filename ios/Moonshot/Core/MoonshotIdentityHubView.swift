import SwiftUI

struct MoonshotIdentityHubView: View {
  @Environment(\.dismiss) private var dismiss
  @State private var showIdentity = false
  @State private var copyFailed = false
  @State private var copied = false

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
      .alert("无法读取 SSH 公钥，请解锁设备后重试。", isPresented: $copyFailed) {
        Button("好") {}
      }
    }
  }
}
