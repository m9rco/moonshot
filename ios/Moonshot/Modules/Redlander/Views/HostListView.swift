import SwiftUI

struct HostListView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var center: TaskCenter
    @ObservedObject var router: MoonshotRouter
    @State private var showIdentitySheet = false
    @State private var pendingDeleteHost: HostProfile?

    var body: some View {
        NavigationStack(path: $router.aiPath) {
            List {
                if store.hosts.isEmpty {
                    ContentUnavailableView {
                        Label("连接 AI 主机", systemImage: "laptopcomputer")
                    } description: {
                        Text("在电脑上运行 Redlander，再用配对链接管理 Codex、Antigravity 和 CodeBuddy 会话。")
                    } actions: {
                        Button("添加主机") { router.showPairSheet = true }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("ai.connect")
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(store.hosts) { host in
                            NavigationLink(value: host) {
                                HostRowView(host: host,
                                            connected: center.online(host.id))
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                Button("移除", role: .destructive) { pendingDeleteHost = host }
                            }
                        }
                    } header: {
                        Text("已配对的主机")
                    } footer: {
                        Label("连接时核对已保存的主机指纹。会话内容经过端到端加密。", systemImage: "lock.shield")
                    }
                }
            }
            .navigationTitle("AI 会话")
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
    let connected: Bool

    private var routing: String {
        switch host.mode {
        case .lan: return "局域网直连"
        case .center: return host.cachedLanURLs.isEmpty ? "中继" : "局域网优先"
        }
    }

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 5) {
                Text(host.name).font(.headline)
                Text("\(host.user) @ \(host.mode.subtitle)")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text("\(routing)  \(host.shortFingerprint)")
                    .font(.caption).foregroundStyle(.secondary)
                if connected {
                    Label("已连接", systemImage: "checkmark.circle.fill").font(.caption)
                }
            }
            .padding(.vertical, 5)
        } icon: {
            Image(systemName: "desktopcomputer").foregroundStyle(.tint)
        }
    }
}
