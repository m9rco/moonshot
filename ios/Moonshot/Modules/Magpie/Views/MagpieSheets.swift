import SwiftUI

// MARK: - Connect / Pair Sheet

struct MagpieConnectSheet: View {
    let invite: MagpieConnectInvite?
    @EnvironmentObject private var store: MagpieStore
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var baseURL: String = {
        if let host = RelayClientCertificateStore.shared.enrolledHost, !host.isEmpty {
            return "https://\(host)/magpie-api"
        }
        return ""
    }()
    @State private var apiKey: String = ""
    @State private var useMTLS: Bool = true
    @State private var fallbackPort: String = "8443"
    @State private var saving = false
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            Form {
                if let invite {
                    Section("确认导入 Magpie 网关") {
                        LabeledContent("名称", value: invite.name)
                        LabeledContent("地址", value: invite.baseURL)
                        LabeledContent("鉴权密钥", value: invite.maskedKey)
                        LabeledContent("mTLS 证书", value: invite.useMTLS ? "已启用" : "未启用")
                        if let alt = invite.fallbackPort {
                            LabeledContent("备用端口", value: "\(alt)")
                        }
                    }

                    PlaintextTransportWarning(url: invite.baseURL)

                    if invite.useMTLS {
                        mtlsCheckSection(host: invite.host)
                    }

                    Section {
                        Button {
                            saving = true
                            Task {
                                await store.acceptInvite(invite)
                                saving = false
                                dismiss()
                            }
                        } label: {
                            HStack {
                                Spacer()
                                if saving {
                                    ProgressView()
                                } else {
                                    Text("确认保存并连接").font(.subheadline.weight(.semibold))
                                }
                                Spacer()
                            }
                        }
                        .disabled(saving)
                    }
                } else {
                    Section("网关信息") {
                        TextField("显示名称（如主控 Magpie）", text: $name)
                        TextField("网关地址（https://center.example.com/magpie-api）", text: $baseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        SecureField("Admin Gateway Key（sk-magpie-…）", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    Section("传输与安全") {
                        Toggle("使用 Moonshot mTLS 设备证书", isOn: $useMTLS)
                        TextField("HTTPS 备用端口（可选，如 8443）", text: $fallbackPort)
                            .keyboardType(.numberPad)
                    }

                    PlaintextTransportWarning(url: MagpieGatewayProfile.normalizeBaseURL(baseURL))

                    if useMTLS, let host = URL(string: baseURL)?.host {
                        mtlsCheckSection(host: host)
                    }

                    if let localError {
                        Section {
                            Text(localError).font(.footnote).foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle(invite == nil ? "添加 Magpie 网关" : "确认 Magpie 配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                if invite == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { saveManual() }
                            .disabled(saving || baseURL.trimmingCharacters(in: .whitespaces).isEmpty || apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func mtlsCheckSection(host: String) -> some View {
        let ready = RelayClientCertificateStore.shared.urlCredential(for: host) != nil
        Section("设备证书校验") {
            Label(
                ready ? "本机已持有 \(host) 的有效 mTLS 证书" : "未找到匹配 \(host) 的 mTLS 证书，连接可能返回 403",
                systemImage: ready ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
            )
            .font(.footnote)
            .foregroundStyle(ready ? .green : .orange)
        }
    }

    private func saveManual() {
        localError = nil
        let cleanURL = MagpieGatewayProfile.normalizeBaseURL(baseURL)
        guard let parsed = URL(string: cleanURL),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              parsed.host != nil
        else {
            localError = "请输入有效的 http:// 或 https:// 网关地址。"
            return
        }
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanKey.count >= 8 else {
            localError = "请输入有效的 Magpie 网关密钥。"
            return
        }
        let alt: Int? = fallbackPort.trimmingCharacters(in: .whitespaces).isEmpty ? nil : Int(fallbackPort.trimmingCharacters(in: .whitespaces))
        saving = true
        Task {
            do {
                _ = try store.saveProfile(name: name, baseURL: cleanURL, apiKey: cleanKey, useMTLS: useMTLS, fallbackPort: alt)
                await store.refreshAll()
                dismiss()
            } catch {
                localError = error.localizedDescription
            }
            saving = false
        }
    }
}

// MARK: - Gateway Picker Sheet

struct MagpieGatewayListSheet: View {
    let onAddNew: () -> Void
    @EnvironmentObject private var store: MagpieStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("已保存的 Magpie 网关") {
                    ForEach(store.profiles) { profile in
                        Button {
                            Task {
                                await store.selectProfile(profile.id)
                                dismiss()
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(profile.name).font(.subheadline.weight(.medium))
                                    Text(profile.endpointSummary)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    if TransportSecurity.isPlaintextToPublicHost(URL(string: profile.baseURL)) {
                                        Label("明文传输（http），建议改用 https", systemImage: "exclamationmark.triangle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                                Spacer()
                                if profile.id == store.activeProfile?.id {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(MoonshotTab.magpie.accentColor)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.removeProfile(profile)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                Section {
                    Button(action: onAddNew) {
                        Label("添加新网关", systemImage: "plus.circle")
                    }
                }
            }
            .navigationTitle("Magpie 网关")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Create Gateway Key Sheet

struct MagpieNewKeySheet: View {
    @EnvironmentObject private var store: MagpieStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var creating = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                if let created = store.newlyCreatedKeySecret {
                    Section("已创建客户端密钥") {
                        LabeledContent("名称", value: created.name)
                        Text(created.secret)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Button {
                            // Secrets stay on this device and expire from the clipboard.
                            UIPasteboard.general.setItems(
                                [["public.utf8-plain-text": created.secret]],
                                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
                            )
                            copied = true
                            Haptics.notify(.success)
                        } label: {
                            Label(copied ? "已复制密钥" : "复制一次性密钥", systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc")
                        }
                    }
                    Section {
                        Text("此密钥仅展示一次，关闭后无法再次查看完整明文。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("新网关密钥") {
                        TextField("用途名称（如 Work Mac / Home Win）", text: $name)
                    }
                    Section {
                        Button {
                            creating = true
                            Task {
                                await store.createGatewayKey(name: name)
                                creating = false
                            }
                        } label: {
                            HStack {
                                Spacer()
                                if creating {
                                    ProgressView()
                                } else {
                                    Text("生成密钥").font(.subheadline.weight(.semibold))
                                }
                                Spacer()
                            }
                        }
                        .disabled(creating || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationTitle("新建客户端密钥")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        store.newlyCreatedKeySecret = nil
                        dismiss()
                    }
                }
            }
            .onDisappear {
                store.newlyCreatedKeySecret = nil
            }
        }
    }
}

// MARK: - Remote OAuth Sign-In Sheet

struct MagpieSignInSheet: View {
    @EnvironmentObject private var store: MagpieStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var callbackURL = ""
    @State private var busy = false

    private let agents: [(id: String, title: String, subtitle: String)] = [
        ("codex", "ChatGPT / Codex", "OAuth 授权，不踢掉本机已登录会话"),
        ("claude", "Claude 订阅", "Anthropic OAuth 账号池"),
        ("copilot", "GitHub Copilot", "GitHub 设备码登录"),
        ("gemini", "Google Gemini", "Code Assist 订阅"),
        ("qoder", "Qoder", "设备码授权登录"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                if let session = store.activeSignIn {
                    Section("正在授权：\(session.agent)") {
                        LabeledContent("状态", value: session.state)
                        if let code = session.code, !code.isEmpty {
                            HStack {
                                Text("验证码").foregroundStyle(.secondary)
                                Spacer()
                                Text(code).font(.headline.monospaced())
                                Button("复制") {
                                    UIPasteboard.general.setItems(
                                        [["public.utf8-plain-text": code]],
                                        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
                                    )
                                    Haptics.notify(.success)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        if let urlStr = session.url, let url = URL(string: urlStr) {
                            Button {
                                openURL(url)
                            } label: {
                                Label("在浏览器打开授权页", systemImage: "safari.fill")
                            }
                            Button {
                                UIPasteboard.general.string = urlStr
                                Haptics.selection()
                            } label: {
                                Label("复制授权链接", systemImage: "doc.on.doc")
                            }
                        }
                        if let err = session.error, !err.isEmpty {
                            Text(err).font(.caption).foregroundStyle(.red)
                        }
                    }

                    if session.pasteCallback {
                        Section("粘贴回调地址") {
                            TextField("http://localhost:.../callback?code=...", text: $callbackURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("提交回调完成登录") {
                                busy = true
                                Task {
                                    await store.submitSignInCallback(callbackURL)
                                    busy = false
                                }
                            }
                            .disabled(busy || callbackURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    Section {
                        Button("刷新授权状态") {
                            Task { await store.pollActiveSignIn() }
                        }
                        Button("取消本次登录", role: .destructive) {
                            Task { await store.cancelActiveSignIn() }
                        }
                    }
                } else {
                    Section("通过 Magpie 远程 OAuth 登录") {
                        ForEach(agents, id: \.id) { item in
                            Button {
                                busy = true
                                Task {
                                    await store.startSignIn(agent: item.id)
                                    busy = false
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    MagpieBrandBadge(
                                        provider: item.id,
                                        name: item.title,
                                        fallbackSymbol: "person.badge.key.fill",
                                        fallbackTint: MoonshotTab.magpie.accentColor,
                                        boxSize: 28,
                                        iconSize: 18
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title).font(.subheadline.weight(.medium))
                                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(busy)
                        }
                    }

                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("WorkBuddy / Antigravity (agy-tui)").font(.subheadline.weight(.semibold))
                            Text("社区插件驱动的订阅账号需在对应主机终端完成一次交互授权：")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("magpie plugin login workbuddy --no-open\nmagpie plugin login agy-tui --no-open")
                                .font(.caption.monospaced())
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    } header: {
                        Text("插件类账号")
                    }
                }
            }
            .navigationTitle("远程登录账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
