import SwiftUI

struct HostListView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var center: TaskCenter
    @ObservedObject var router: MoonshotRouter
    @State private var showIdentitySheet = false
    @State private var pendingDeleteHost: HostProfile?

    @State private var search = ""

    private var matchingHosts: [HostProfile] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.hosts }
        return store.hosts.filter { host in
            [host.name, host.user, host.mode.subtitle, host.shortFingerprint]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        let hosts = matchingHosts
        NavigationStack(path: $router.aiPath) {
            List {
                if store.hosts.isEmpty {
                    ContentUnavailableView {
                        Label("连接 AI 主机", systemImage: "laptopcomputer").font(.subheadline.weight(.semibold))
                    } description: {
                        Text("在电脑上运行 Redlander，粘贴配对链接即可接续会话。")
                            .font(.footnote)
                    } actions: {
                        Button("添加主机") { router.showPairSheet = true }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("ai.connect")
                    }
                    .listRowBackground(Color.clear)
                } else if hosts.isEmpty {
                    Text("没有匹配的主机")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(hosts) { host in
                            NavigationLink(value: host) {
                                HostRowView(host: host, worker: center.worker(host.id),
                                            online: center.online(host.id))
                            }
                            .listRowInsets(EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 12))
                            .swipeActions(allowsFullSwipe: false) {
                                Button("移除", role: .destructive) { pendingDeleteHost = host }
                            }
                        }
                    } header: {
                        Text("已配对 · \(hosts.count)").font(.caption.weight(.medium))
                    } footer: {
                        Label("连接时验证指纹，会话端到端加密。", systemImage: "lock.shield").font(.caption)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("AI 会话")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索主机、用户或地址")
            .navigationDestination(for: HostProfile.self) { host in
                if let worker = center.worker(host.id) {
                    SessionListView(host: host)
                        .environmentObject(worker)
                        .onAppear { center.focus(host.id) }
                } else {
                    ContentUnavailableView("主机已移除", systemImage: "desktopcomputer")
                }
            }
            .navigationDestination(for: HostConversation.self) { route in
                if let worker = center.worker(route.hostID) {
                    ConversationView(initialSession: route.session)
                        .environmentObject(worker)
                        .id(HostTaskID(hostID: route.hostID, session: route.session))
                        .onAppear { center.focus(route.hostID) }
                } else {
                    ContentUnavailableView("主机已移除", systemImage: "desktopcomputer")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showIdentitySheet = true } label: {
                        Label("设备身份", systemImage: "key")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { router.showPairSheet = true } label: {
                        Label("添加 AI 主机", systemImage: "plus")
                    }
                }
            }
        }
        .sheet(isPresented: $router.showPairSheet) {
            PairHostSheet(prefilledInvite: nil)
        }
        .sheet(item: $store.incomingInvite) { invite in
            PairHostSheet(prefilledInvite: invite)
        }
        .sheet(isPresented: $showIdentitySheet) { IdentitySheet() }
        .alert("移除 AI 主机？", isPresented: Binding(
            get: { pendingDeleteHost != nil },
            set: { if !$0 { pendingDeleteHost = nil } }
        ), presenting: pendingDeleteHost) { host in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { store.deleteHost(host) }
        } message: { host in
            Text("将从此设备移除「\(host.name)」。之后可以重新配对。")
        }
        .alert("连接提示", isPresented: Binding(
            get: { store.alertMessage != nil },
            set: { if !$0 { store.alertMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(store.alertMessage ?? "")
        }
    }
}

private struct HostRowView: View {
    let host: HostProfile
    let worker: AppStore?
    let online: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var status: String {
        guard online, let worker else {
            switch worker?.connectionState {
            case .connecting: return "连接中"
            case .failed: return "连接失败"
            case .connected: return "正在同步"
            default: return "未连接"
            }
        }
        let waiting = worker.sessions.lazy.filter { $0.status == .waitingInput }.count
        if waiting > 0 { return "\(waiting) 待回复" }
        let running = worker.sessions.lazy.filter { $0.status == .running }.count
        return running > 0 ? "\(running) 运行中" : "已连接"
    }

    private var routing: String {
        switch host.mode {
        case .lan: return "局域网直连"
        case .center: return host.cachedLanURLs.isEmpty ? "中继" : "局域网优先"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(host.name)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 5) {
                    Circle().fill(online ? Color.green : .secondary).frame(width: 6, height: 6)
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            Text("\(host.user)@\(host.mode.subtitle)")
                .font(.footnote).foregroundStyle(.secondary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(.middle)
            Text("\(routing) · \(host.shortFingerprint)")
                .font(.caption).foregroundStyle(.secondary)
        }
        .privacySensitive()
    }
}
