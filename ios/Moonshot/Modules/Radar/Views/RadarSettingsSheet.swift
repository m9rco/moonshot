import SwiftUI

struct RadarSettingsSheet: View {
    @EnvironmentObject private var store: RadarStore
    @EnvironmentObject private var magpie: MagpieStore
    @Environment(\.dismiss) private var dismiss

    @State private var draft = RadarConfig()
    @State private var loaded = false

    private let accent = Color(uiColor: .systemIndigo)
    private let itemCountChoices = [5, 8, 10, 12, 15]

    var body: some View {
        NavigationStack {
            Form {
                if let profile = magpie.activeProfile {
                    PlaintextTransportWarning(url: MagpieGatewayProfile.normalizeBaseURL(profile.baseURL))
                }
                // 1. Primary Model & Automatic Failover Chain
                Section {
                    NavigationLink {
                        RadarModelPickerView(
                            title: "选择主分析模型",
                            models: store.availableModels,
                            selected: draft.primaryModel,
                            excluded: []
                        ) { chosen in
                            draft.primaryModel = chosen
                            draft.fallbackModels.removeAll { $0 == chosen }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            MagpieBrandBadge(
                                provider: draft.primaryModel,
                                name: draft.primaryModel,
                                fallbackSymbol: "cpu",
                                fallbackTint: accent,
                                boxSize: 28,
                                iconSize: 18
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text("主分析模型").font(.caption).foregroundStyle(.secondary)
                                HStack(spacing: 5) {
                                    Text(draft.primaryModel)
                                        .font(.subheadline.weight(.semibold).monospaced())
                                        .lineLimit(1)
                                    if draft.primaryModel.lowercased().contains("free") {
                                        Text("FREE")
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.green.opacity(0.14), in: Capsule())
                                            .foregroundStyle(.green)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text("AI 分析模型")
                } footer: {
                    Text("默认使用 workbuddy/hy4flash-free（零积分消耗）。可随时切换为 Magpie 网关上的任意模型。")
                }

                Section {
                    if draft.fallbackModels.isEmpty {
                        Text("未配置备选模型。建议至少保留 2 个备选模型防止主模型限流或无额度。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(draft.fallbackModels.enumerated()), id: \.element) { index, model in
                            HStack(spacing: 8) {
                                Text("#\(index + 1)")
                                    .font(.caption2.bold().monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                MagpieBrandBadge(
                                    provider: model,
                                    name: model,
                                    fallbackSymbol: "cpu",
                                    fallbackTint: .secondary,
                                    boxSize: 24,
                                    iconSize: 15
                                )
                                Text(model)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if index > 0 {
                                    Button {
                                        draft.fallbackModels.swapAt(index, index - 1)
                                    } label: {
                                        Image(systemName: "chevron.up").font(.caption)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                if index + 1 < draft.fallbackModels.count {
                                    Button {
                                        draft.fallbackModels.swapAt(index, index + 1)
                                    } label: {
                                        Image(systemName: "chevron.down").font(.caption)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                Button(role: .destructive) {
                                    draft.fallbackModels.remove(at: index)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }

                    NavigationLink {
                        RadarModelPickerView(
                            title: "添加备选降级模型",
                            models: store.availableModels,
                            selected: nil,
                            excluded: Set([draft.primaryModel] + draft.fallbackModels)
                        ) { chosen in
                            if !draft.fallbackModels.contains(chosen) && chosen != draft.primaryModel {
                                draft.fallbackModels.append(chosen)
                            }
                        }
                    } label: {
                        Label("添加备选模型", systemImage: "plus.circle.fill")
                            .foregroundStyle(accent)
                    }
                } header: {
                    Text("自动降级链（防断流）")
                } footer: {
                    Text("当主模型额度耗尽、触发限流或超时，服务端按此顺序自动切换下一个可用模型继续分析。")
                }

                // 2. Push Delivery Channels (Feishu + Bark + Webhook + Local Reminders)
                Section {
                    Toggle(isOn: $draft.push.feishuEnabled) {
                        HStack(spacing: 6) {
                            Text("飞书机器人自动推送")
                            Text(store.feishuConfigured ? "已就绪" : "未配置")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background((store.feishuConfigured ? Color.green : Color.orange).opacity(0.14), in: Capsule())
                                .foregroundStyle(store.feishuConfigured ? .green : .orange)
                        }
                    }

                    Toggle("手动刷新时也同步推送", isOn: $draft.push.pushOnManual)

                    TextField("Bark iOS 推送地址（可选，https://api.day.app/...）", text: $draft.push.barkURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.caption.monospaced())

                    TextField("自定义 Webhook（可选，飞书群机器人/ntfy）", text: $draft.push.webhookURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.caption.monospaced())

                    Toggle(
                        "Moonshot 本地定时提醒",
                        isOn: Binding(
                            get: { store.remindersEnabled },
                            set: { next in Task { await store.setRemindersEnabled(next) } }
                        )
                    )

                    Button {
                        Task {
                            _ = await store.saveConfig(draft, using: magpie)
                            await store.pushEdition(using: magpie)
                        }
                    } label: {
                        HStack {
                            if store.isPushing {
                                ProgressView().controlSize(.small)
                                Text("正在推送…")
                            } else {
                                Label("保存并发送测试推送", systemImage: "paperplane.fill")
                            }
                        }
                    }
                    .disabled(store.isPushing || store.isSavingConfig)
                } header: {
                    Text("多通道推送打通")
                } footer: {
                    Text("定时早晚报生成后，BJ 服务端会第一时间自动推送飞书交互卡片；填写 Bark 地址后还可直达 iOS 原生通知并点击跳转 moonshot://radar。")
                }

                // 3. Schedule & Volume
                Section {
                    Toggle("启用每日自动分析", isOn: $draft.enabled)

                    Picker("每栏目精选篇数", selection: $draft.itemsPerSection) {
                        ForEach(itemCountChoices, id: \.self) { count in
                            Text(count == 10 ? "\(count) 篇（推荐 · 约 \(count * 4) 篇/期）" : "\(count) 篇（约 \(count * 4) 篇/期）")
                                .tag(count)
                        }
                    }

                    ForEach(Array(draft.schedule.enumerated()), id: \.offset) { index, hhmm in
                        HStack {
                            DatePicker(
                                index == 0 ? "早报时间" : (index == 1 ? "晚报时间" : "推送时段 \(index + 1)"),
                                selection: Binding(
                                    get: { dateFromHHMM(hhmm) },
                                    set: { draft.schedule[index] = hhmmFromDate($0) }
                                ),
                                displayedComponents: .hourAndMinute
                            )
                            if draft.schedule.count > 1 {
                                Button(role: .destructive) {
                                    draft.schedule.remove(at: index)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }

                    if draft.schedule.count < 3 {
                        Button {
                            let nextDefault = draft.schedule.contains("08:30") ? "20:30" : "08:30"
                            draft.schedule.append(nextDefault)
                        } label: {
                            Label("新增推送时段", systemImage: "plus.circle")
                        }
                    }
                } header: {
                    Text("篇数与定时（北京时间）")
                }

                // 4. Information Source Toggles
                Section("订阅栏目（4 大信源）") {
                    Toggle("AI 行业热点（aihot.news）", isOn: $draft.sources.aihot)
                    Toggle("Hacker News 深度榜（含评论争议）", isOn: $draft.sources.hackernews)
                    Toggle("GitHub 每日热榜", isOn: $draft.sources.github)
                    Toggle("前沿论文与独立产品（HF + PH）", isOn: $draft.sources.papersProducts)
                }

                // 5. Custom Editorial Focus
                Section {
                    TextField(
                        "例如：重点关注 AI Agent、端侧推理、Swift/Rust 效率工具",
                        text: $draft.customFocus,
                        axis: .vertical
                    )
                    .lineLimit(2...4)
                } header: {
                    Text("自定义关注偏好（可选）")
                } footer: {
                    Text("填写后，AI 在筛选热点与撰写深度拆解时会优先向你的关注方向倾斜。")
                }
            }
            .navigationTitle("AI 视野配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            let ok = await store.saveConfig(draft, using: magpie)
                            if ok { dismiss() }
                        }
                    } label: {
                        if store.isSavingConfig {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("保存").fontWeight(.semibold)
                        }
                    }
                    .disabled(store.isSavingConfig)
                }
            }
            .task {
                if !loaded {
                    await store.loadConfig(using: magpie)
                    draft = store.config
                    loaded = true
                }
            }
        }
    }

    private func dateFromHHMM(_ hhmm: String) -> Date {
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = parts.count == 2 ? parts[0] : 8
        comps.minute = parts.count == 2 ? parts[1] : 30
        return Calendar.current.date(from: comps) ?? Date()
    }

    private func hhmmFromDate(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 8, comps.minute ?? 30)
    }
}

// MARK: - Searchable Live Magpie Model Picker

private struct RadarModelPickerView: View {
    let title: String
    let models: [RadarAvailableModel]
    let selected: String?
    let excluded: Set<String>
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var customModelID = ""

    private var filtered: [RadarAvailableModel] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return models.filter { item in
            !excluded.contains(item.id) && (q.isEmpty || item.id.lowercased().contains(q) || item.provider.lowercased().contains(q))
        }
    }

    var body: some View {
        let freeModels = filtered.filter(\.free)
        let otherModels = filtered.filter { !$0.free }

        List {
            if !freeModels.isEmpty {
                Section("免费模型（推荐默认）") {
                    ForEach(freeModels) { model in
                        modelRow(model)
                    }
                }
            }

            if !otherModels.isEmpty {
                Section("Magpie 全部可用模型（\(otherModels.count)）") {
                    ForEach(otherModels) { model in
                        modelRow(model)
                    }
                }
            }

            Section("手动输入模型 ID") {
                HStack {
                    TextField("如 workbuddy/hy4flash-free", text: $customModelID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption.monospaced())
                    Button("选用") {
                        let clean = customModelID.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        onSelect(clean)
                        dismiss()
                    }
                    .disabled(customModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索模型或渠道（如 hy4 / gemini / deepseek）")
    }

    private func modelRow(_ model: RadarAvailableModel) -> some View {
        Button {
            onSelect(model.id)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                MagpieBrandBadge(
                    provider: model.id,
                    name: model.provider,
                    fallbackSymbol: "cpu",
                    fallbackTint: .secondary,
                    boxSize: 26,
                    iconSize: 16
                )
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(model.shortName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if model.free {
                            Text("FREE")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.14), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                    Text(model.id)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if selected == model.id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color(uiColor: .systemIndigo))
                }
            }
        }
        .buttonStyle(.plain)
    }
}
