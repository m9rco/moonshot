import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// A single draft is observed by one composer. Keystrokes don't re-render the transcript.
@MainActor
final class ConversationDraft: ObservableObject {
    @Published var text = ""
    @Published var files: [PendingAttachment] = []
    @Published var submitting = false

    var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty }
}

struct ConversationComposer: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: MoonshotRouter
    @ObservedObject var draft: ConversationDraft
    let session: AgentSession
    let inspect: () -> Void
    let sent: () -> Void
    @State private var photos: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    private var waitingDesktop: Bool { session.status == .waitingInput && store.pendingInteraction?.requiresDesktop == true }
    private var busy: Bool { session.status == .running }
    private var canStop: Bool { (busy || waitingDesktop) && session.agent != .agv }
    private var current: Bool {
        store.activeSession?.sessionListID == session.sessionListID && store.connectionState.isConnected &&
        !session.archived && session.controllable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !draft.files.isEmpty {
                AttachmentPreviewStrip(attachments: draft.files) { target in
                    draft.files.removeAll { $0.id == target.id }
                }
            }
            TextField(waitingDesktop ? "等待电脑确认，可补充说明" : busy ? "补充说明，加入队列" : "给 \(session.brand.shortBadge) 发送消息",
                      text: $draft.text, axis: .vertical)
                .font(.subheadline)
                .lineLimit(1...6)
                .focused($focused)
                .padding(.horizontal, 14)
                .padding(.top, 11)
                .padding(.bottom, 3)
                .accessibilityIdentifier("conversation.input")
            HStack(spacing: 1) {
                addMenu
                modelMenu
                Spacer(minLength: 2)
                if let ctx = session.contextUsage, let fraction = ctx.usageFraction, ctx.usedTokens > 0 {
                    Button(action: inspect) {
                        ZStack {
                            Circle().stroke(.quaternary, lineWidth: 2)
                            Circle().trim(from: 0, to: min(1, max(0.03, fraction)))
                                .stroke(ctx.meterColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 13, height: 13)
                        .frame(width: 36, height: 42)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("上下文已用 \(ctx.percentInt ?? 0)%")
                }
                if canStop {
                    Button {
                        guard current else { return }
                        let target = session
                        Task { await store.cancelRun(for: target) }
                    } label: { actionIcon("stop.fill", enabled: current) }
                    .disabled(!current)
                    .accessibilityLabel("停止运行")
                }
                if !canStop || !draft.empty {
                    Button(action: submit) {
                        actionIcon("arrow.up", enabled: current && !draft.empty && !draft.submitting)
                    }
                    .disabled(!current || draft.empty || draft.submitting)
                    .accessibilityLabel(busy ? "发送补充说明" : "发送")
                    .accessibilityIdentifier("conversation.send")
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(.bottom, 1)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 21))
        .overlay(RoundedRectangle(cornerRadius: 21).stroke(Color.primary.opacity(0.13), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.055), radius: 8, y: 2)
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .padding(.bottom, 6)
        .photosPicker(isPresented: $showPhotos, selection: $photos, maxSelectionCount: 5, matching: .any(of: [.images, .videos]))
        .onChange(of: router.drawer) { _, drawer in
            if drawer != nil { focused = false }
        }
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            let target = draft
            Task {
                for (idx, item) in items.enumerated() {
                    do {
                        if let file = try await AttachmentLoader.fromPhotosItem(item, index: idx) {
                            try AttachmentLoader.append(file, to: &target.files)
                        }
                    } catch { failure = error.localizedDescription }
                }
                photos = []
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            let target = draft
            Task {
                do {
                    for url in try result.get().prefix(5) {
                        let file = try await AttachmentLoader.fromFileURL(url)
                        try AttachmentLoader.append(file, to: &target.files)
                    }
                } catch { failure = error.localizedDescription }
            }
        }
        .alert("附件加载失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func actionIcon(_ icon: String, enabled: Bool) -> some View {
        Image(systemName: icon)
            .font(.system(size: icon == "stop.fill" ? 12 : 16, weight: .semibold))
            .foregroundStyle(Color(uiColor: .systemBackground))
            .frame(width: 31, height: 31)
            .background(Color.primary.opacity(enabled ? 1 : 0.23), in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private var addMenu: some View {
        Menu {
            Button { showPhotos = true } label: { Label("照片与视频", systemImage: "photo") }
            Button { showFiles = true } label: { Label("选择文件", systemImage: "doc") }
            Button {
                if let image = UIPasteboard.general.image,
                   let file = AttachmentLoader.fromUIImage(image, filename: "clipboard-\(Int(Date().timeIntervalSince1970)).jpg") {
                    do { try AttachmentLoader.append(file, to: &draft.files) } catch { failure = error.localizedDescription }
                } else { failure = "剪贴板中没有可用的图片。" }
            } label: { Label("粘贴图片", systemImage: "doc.on.clipboard") }
            Section("插入快捷指令") {
                Button("继续") { insert("继续") }
                Button("总结进度") { insert("请总结当前进度和下一步。") }
                Button("测试并验证") { insert("运行相关测试并核对结果。") }
                Button("压缩上下文") { insert("/compact") }
            }
        } label: {
            Image(systemName: "plus").font(.body.weight(.medium)).foregroundStyle(.primary)
                .frame(width: 42, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("附件与快捷指令")
    }

    private func insert(_ value: String) {
        draft.text += (draft.text.isEmpty ? "" : "\n") + value
        focused = true
    }

    private var modelMenu: some View {
        let model = store.effectiveModel(for: session)
        let effort = store.effectiveEffort(for: session)
        let levels = ["low": "低", "medium": "中", "high": "高", "xhigh": "超高"]
        let mode = store.effectivePermissionMode(for: session)
        return Menu {
            Section("模型") {
                ForEach(store.availableModels(for: session.agent)) { option in
                    Button { store.setModelOverride(option.id, for: session) } label: {
                        if model == option.id { Label(option.displayName, systemImage: "checkmark") }
                        else { Text(option.displayName) }
                    }
                }
            }
            if session.agent != .agv {
                Picker("推理强度", selection: Binding(
                    get: { effort ?? "" },
                    set: { store.setEffortOverride($0.isEmpty ? nil : $0, for: session) }
                )) {
                    Text("默认").tag("")
                    ForEach(["low", "medium", "high", "xhigh"], id: \.self) { level in
                        Text(levels[level] ?? level).tag(level)
                    }
                }.pickerStyle(.menu)
            }
            if session.agent == .codebuddy {
                Picker("模式", selection: Binding(
                    get: { mode ?? "" },
                    set: { store.setPermissionModeOverride($0.isEmpty ? nil : $0, for: session) }
                )) {
                    Text("默认").tag("")
                    Text("自动").tag("auto")
                    Text("计划").tag("plan")
                }.pickerStyle(.menu)
            }
            if let quota = store.runtimeInfo(for: session.agent)?.quota?.compactBadgeText { Text(quota) }
            Button(action: inspect) { Label("模型、上下文与额度", systemImage: "slider.horizontal.3") }
        } label: {
            HStack(spacing: 5) {
                AgentIcon(session, size: 14)
                Text([model ?? session.brand.shortBadge, effort.map { levels[$0] ?? $0 }, mode].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .foregroundStyle(.secondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("conversation.model")
    }

    private func submit() {
        guard current, !draft.empty, !draft.submitting else { return }
        let target = draft
        let key = session.sessionListID
        let text = target.text
        let files = target.files
        target.submitting = true
        target.text = ""
        target.files = []
        focused = false
        Haptics.impact(.light)
        sent()
        Task {
            defer { target.submitting = false }
            if store.activeSession?.sessionListID == key, store.connectionState.isConnected,
               await store.sendPrompt(text, queueIfBusy: true, attachments: files) { return }
            // Preserve work on a failed send without overwriting a new draft or retrying it.
            target.text = text + (target.text.isEmpty ? "" : "\n" + target.text)
            target.files.insert(contentsOf: files, at: 0)
        }
    }
}
