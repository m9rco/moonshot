import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct NewSessionSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    var initialAgent: AgentKind? = nil
    var initialCwd: String? = nil
    let onCreated: (AgentSession) -> Void

    @State private var selectedAgent: AgentKind
    @State private var cwd: String
    @State private var selectedModel: String = ""
    @State private var customModel: String = ""
    @State private var prompt: String = ""
    @State private var pendingAttachments: [PendingAttachment] = []
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var isCreating = false
    @State private var errorMessage: String?
    @State private var didInitialize = false

    init(
        initialAgent: AgentKind? = nil,
        initialCwd: String? = nil,
        onCreated: @escaping (AgentSession) -> Void
    ) {
        self.initialAgent = initialAgent
        self.initialCwd = initialCwd
        self.onCreated = onCreated
        _selectedAgent = State(initialValue: initialAgent ?? .codex)
        _cwd = State(initialValue: initialCwd ?? "")
    }

    private let starterTemplates: [(title: String, text: String)] = [
        ("审阅变更", "检查 Git 状态和近期变更，列出风险与下一步建议。先不要修改文件。"),
        ("运行测试", "运行项目测试，定位失败原因并修复失败项。"),
        ("了解项目", "概括代码仓库的架构、关键模块及其职责。"),
    ]

    private var modelsForAgent: [AgentModelOption] {
        store.availableModels(for: selectedAgent)
    }

    private var selectedRuntime: AgentRuntimeInfo? {
        store.runtimeInfo(for: selectedAgent)
    }

    private var resolvedModel: String? {
        let custom = customModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        let picked = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return picked.isEmpty ? nil : picked
    }

    var body: some View {
        NavigationStack {
            Form {
                targetSection
                promptSection
                workspaceSection
                modelSection
            }
            .font(.subheadline)
            .listSectionSpacing(12)
            .scrollDismissesKeyboard(.interactively)
            .disabled(isCreating)
            .interactiveDismissDisabled(isCreating)
            .navigationTitle("新建 AI 任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isCreating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit() }
                    } label: {
                        if isCreating {
                            ProgressView()
                        } else {
                            Label("发送给 \(selectedAgent.shortBadge)", systemImage: "paperplane.fill")
                                .fontWeight(.semibold)
                                .foregroundStyle(selectedAgent.tint)
                        }
                    }
                    .accessibilityIdentifier("newSession.send")
                    .disabled(
                        isCreating || !selectedPhotoItems.isEmpty || !store.connectionState.isConnected
                            || (prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingAttachments.isEmpty)
                            || selectedRuntime?.controllable == false
                    )
                }
            }
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $selectedPhotoItems,
                maxSelectionCount: 5,
                matching: .any(of: [.images, .videos])
            )
            .onChange(of: selectedPhotoItems) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    for (idx, item) in items.enumerated() {
                        do {
                            if let att = try await AttachmentLoader.fromPhotosItem(item, index: idx) {
                                try AttachmentLoader.append(att, to: &pendingAttachments)
                            }
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    selectedPhotoItems = []
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case let .success(urls):
                    Task {
                        for url in urls.prefix(5) {
                            do {
                                let att = try await AttachmentLoader.fromFileURL(url)
                                try AttachmentLoader.append(att, to: &pendingAttachments)
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                case let .failure(err):
                    errorMessage = err.localizedDescription
                }
            }
            .onAppear {
                guard !didInitialize else { return }
                didInitialize = true
                if let initialAgent {
                    selectedAgent = initialAgent
                } else if let firstReady = store.hostOverview?.agents.first(where: { $0.controllable }) {
                    selectedAgent = firstReady.agent
                }
                if let initialCwd, !initialCwd.isEmpty {
                    cwd = initialCwd
                } else if cwd.isEmpty, let first = store.workspaces.first {
                    cwd = first
                }
                syncDefaultModel(for: selectedAgent)
            }
        }
    }

    private func availability(_ kind: AgentKind) -> String {
        guard let info = store.runtimeInfo(for: kind) else { return "状态未知" }
        return info.controllable ? "可用" : (info.installed ? "只读" : "未安装")
    }

    private var targetSection: some View {
        Section {
            if let host = store.activeHost {
                LabeledContent("目标主机", value: host.name).privacySensitive()
            }
            Menu {
                Picker("AI 助手", selection: Binding(get: { selectedAgent }, set: { kind in
                    guard kind != selectedAgent else { return }
                    Haptics.selection()
                    selectedAgent = kind
                    customModel = ""
                    syncDefaultModel(for: kind)
                })) {
                    ForEach(AgentKind.allCases) { kind in
                        Label("\(kind.displayName) · \(availability(kind))", image: kind.menuIconAssetName)
                            .tag(kind)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text("AI 助手").foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    AgentIcon(selectedAgent, size: 17)
                    Text(selectedAgent.shortBadge).fontWeight(.medium)
                    Text(availability(selectedAgent)).font(.caption).foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("newSession.agent")
            .listRowInsets(compactInsets)
            if let quota = selectedRuntime?.quota, let badge = quota.compactBadgeText {
                LabeledContent(quota.planLabel ?? "额度", value: badge)
                    .font(.footnote.monospacedDigit())
            }
        }
    }

    private var compactInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
    }

    private var promptSection: some View {
        Section {
            TextField("要让 \(store.activeHost?.name ?? "主机") 做什么？", text: $prompt, axis: .vertical)
                .lineLimit(3...9)
                .accessibilityIdentifier("newSession.prompt")
            HStack(spacing: 6) {
                attachmentMenu
                if selectedPhotoItems.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(starterTemplates, id: \.title) { tpl in
                                Button {
                                    Haptics.selection()
                                    prompt = prompt.isEmpty ? tpl.text : prompt + "\n" + tpl.text
                                } label: {
                                    Text(tpl.title)
                                        .font(.footnote.weight(.medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(Color(.tertiarySystemFill), in: Capsule())
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                } else {
                    ProgressView("正在载入附件…").font(.footnote)
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 8))
            if !pendingAttachments.isEmpty {
                AttachmentPreviewStrip(attachments: pendingAttachments) { target in
                    pendingAttachments.removeAll { $0.id == target.id }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.footnote)
            }
        } header: {
            Text("任务内容").font(.caption.weight(.medium))
        }
    }

    private var attachmentMenu: some View {
        Menu {
            Button { showPhotoPicker = true } label: { Label("照片", systemImage: "photo") }
            Button { showFileImporter = true } label: { Label("文件", systemImage: "doc") }
            if UIPasteboard.general.hasImages {
                Button {
                    if let img = UIPasteboard.general.image,
                       let att = AttachmentLoader.fromUIImage(img, filename: "clipboard-\(Int(Date().timeIntervalSince1970)).jpg") {
                        pendingAttachments.append(att)
                        Haptics.notify(.success)
                    }
                } label: {
                    Label("粘贴图片", systemImage: "doc.on.clipboard")
                }
            }
        } label: {
            Image(systemName: "paperclip")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("添加附件")
        .disabled(!selectedPhotoItems.isEmpty)
    }

    private var workspaceSection: some View {
        Section {
            HStack(spacing: 4) {
                TextField("/Users/you/project", text: $cwd)
                    .font(.footnote.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("工作目录")
                    .accessibilityIdentifier("newSession.cwd")
                if !store.workspaces.isEmpty {
                    Menu {
                        ForEach(store.workspaces, id: \.self) { path in
                            Button {
                                Haptics.selection()
                                cwd = path
                            } label: {
                                Label(path, systemImage: cwd == path ? "checkmark" : "folder")
                            }
                        }
                    } label: {
                        Image(systemName: "folder")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("选择工作目录")
                    .accessibilityIdentifier("newSession.chooseFolder")
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 6))
        } header: {
            Text("工作目录").font(.caption.weight(.medium))
        } footer: {
            if selectedAgent == .agv {
                Text(cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? "未选择工作目录，Antigravity 将创建独立会话。"
                     : "主机会先核对目录。未登记的目录会在 Antigravity 中创建本地项目。")
                    .font(.caption)
            }
        }
    }

    private var modelSection: some View {
        Section {
            if !modelsForAgent.isEmpty {
                Picker("模型", selection: Binding(
                    get: { selectedModel },
                    set: { value in
                        selectedModel = value
                        customModel = ""
                    }
                )) {
                    Text("默认模型 (\(selectedRuntime?.defaultModel ?? "自动"))").tag("")
                    ForEach(modelsForAgent) { model in
                        Text(model.displayName + (model.shortContextBadge.map { " · \($0)" } ?? ""))
                            .tag(model.id)
                    }
                }
                .pickerStyle(.menu)
            }
            TextField("输入其他模型 ID（可选）", text: $customModel)
                .font(.footnote.monospaced())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
    }

    private func syncDefaultModel(for agent: AgentKind) {
        if let def = store.runtimeInfo(for: agent)?.defaultModel,
           store.availableModels(for: agent).contains(where: { $0.id == def })
        {
            selectedModel = def
        } else {
            selectedModel = ""
        }
    }

    private func submit() async {
        guard !isCreating, selectedPhotoItems.isEmpty else { return }
        isCreating = true
        errorMessage = nil
        do {
            let created = try await store.createNewSession(
                agent: selectedAgent,
                cwd: cwd.trimmingCharacters(in: .whitespacesAndNewlines),
                prompt: prompt,
                model: resolvedModel,
                attachments: pendingAttachments
            )
            Haptics.notify(.success)
            isCreating = false
            dismiss()
            onCreated(created)
        } catch {
            Haptics.notify(.error)
            isCreating = false
            errorMessage = error.localizedDescription
        }
    }
}
