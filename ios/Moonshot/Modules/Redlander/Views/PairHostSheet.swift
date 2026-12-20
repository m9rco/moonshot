import SwiftUI

struct PairHostSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let prefilledInvite: PairingInvite?

    @State private var modeTab: Int = 0
    @State private var rawLink: String = ""
    @State private var manualName: String = ""
    @State private var manualUser: String = ""
    @State private var manualURL: String = ""
    @State private var manualPin: String = ""

    @State private var isWorking = false
    @State private var errorMessage: String?

    private var parsedInvite: PairingInvite? {
        if let prefilledInvite { return prefilledInvite }
        return PairingInvite.parse(rawLink)
    }

    var body: some View {
        NavigationStack {
            Form {
                if prefilledInvite == nil {
                    Picker("连接方式", selection: $modeTab) {
                        Text("配对链接").tag(0)
                        Text("手动直连").tag(1)
                    }
                    .pickerStyle(.segmented)
                }

                if modeTab == 0 || prefilledInvite != nil {
                    pairingLinkSection
                } else {
                    manualSection
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .interactiveDismissDisabled(isWorking)
            .navigationTitle("添加 AI 主机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isWorking)
                }
            }
        }
    }

    @ViewBuilder
    private var pairingLinkSection: some View {
        if prefilledInvite == nil {
            Section {
                HStack {
                    TextField("redlander://pair?... 或 redlander://lan?...", text: $rawLink, axis: .vertical)
                        .font(.footnote.monospaced())
                        .lineLimit(2...5)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                Button {
                    if let pasted = UIPasteboard.general.string {
                        rawLink = pasted
                    }
                } label: {
                    Label("粘贴配对链接", systemImage: "doc.on.clipboard")
                }
                if !rawLink.isEmpty && parsedInvite == nil {
                    Text("链接不完整或格式有误，请粘贴电脑生成的完整链接。")
                        .font(.footnote).foregroundStyle(.red)
                }
            } header: {
                Text("配对链接")
            } footer: {
                Text("在电脑上用 `redlander-agent pair --center <域名>` 或 `redlander-agent serve-lan` 生成链接。")
            }
        }

        if let invite = parsedInvite {
            Section("核对主机身份") {
                LabeledContent("主机名称", value: invite.name)
                LabeledContent("账号", value: invite.user)
                LabeledContent("地址", value: invite.endpointSummary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("与电脑上显示的 Ed25519 指纹核对")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(invite.pin)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            Section {
                Button {
                    Task { await confirmPairing(invite) }
                } label: {
                    HStack {
                        Spacer()
                        if isWorking {
                            ProgressView()
                                .padding(.trailing, 6)
                        }
                        Text(isWorking ? "正在配对…" : "确认配对并保存")
                            .font(.headline)
                        Spacer()
                    }
                }
                .disabled(isWorking)
            }
        }
    }

    @ViewBuilder
    private var manualSection: some View {
        Section("直连已授权的局域网主机") {
            TextField("主机名称", text: $manualName)
            TextField("用户名", text: $manualUser)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            TextField("ws://<mac-ip>:7890", text: $manualURL)
                .font(.footnote.monospaced())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            TextField("SHA256:...", text: $manualPin)
                .font(.footnote.monospaced())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }

        Section {
            Button("保存主机") {
                let pin = manualPin.trimmingCharacters(in: .whitespacesAndNewlines)
                guard PairingInvite.validFingerprint(pin) else {
                    errorMessage = "请输入电脑上显示的完整 SHA256 指纹。"
                    return
                }
                guard PairingInvite.validLANEndpoint(manualURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    errorMessage = "请输入有效的 ws:// 或 wss:// 主机地址。"
                    return
                }
                let profile = HostProfile(
                    name: manualName.trimmingCharacters(in: .whitespacesAndNewlines),
                    user: manualUser.trimmingCharacters(in: .whitespacesAndNewlines),
                    pin: pin,
                    mode: .lan(wsBaseURL: manualURL.trimmingCharacters(in: .whitespacesAndNewlines))
                )
                store.addOrUpdateHost(profile)
                dismiss()
            }
            .disabled(manualName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manualUser.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manualURL.isEmpty || manualPin.isEmpty)
        } footer: {
            Text("先在电脑上通过 `redlander-agent authorize-phone` 授权本机公钥。")
        }
    }

    private func confirmPairing(_ invite: PairingInvite) async {
        isWorking = true
        errorMessage = nil
        do {
            _ = try await store.approveAndSave(invite: invite)
            isWorking = false
            dismiss()
        } catch {
            isWorking = false
            errorMessage = error.localizedDescription
        }
    }
}
