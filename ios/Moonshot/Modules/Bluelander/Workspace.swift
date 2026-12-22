import CoreTransferable
import Darwin
import SwiftUI
import UniformTypeIdentifiers

struct ClientProfile: Codable, Hashable, Identifiable {
  var id = UUID()
  var name = ""
  var host = "center.example.com"
  var port: UInt16 = 443
  var route = ""
  var user = ""
  var pin = ""
  var requireMTLS: Bool?
  var importedIdentity: Bool?

  var relayHost: String {
    if host.contains("://") { return URLComponents(string: host)?.host?.lowercased() ?? "" }
    return host.lowercased()
  }

  var endpoint: String {
    guard !route.isEmpty else { return host }
    var url = URLComponents()
    url.scheme = "wss"
    url.host = host
    url.port = Int(port)
    url.path = "/tmux-link/" + route
    return url.string ?? ""
  }
  var valid: Bool {
    guard !name.isEmpty, !user.isEmpty, pin.hasPrefix("SHA256:"), port > 0, !host.isEmpty else {
      return false
    }
    // Preserve legacy explicit WebSocket URLs. Named routes use a host without a scheme.
    if host.hasPrefix("wss://") || host.hasPrefix("ws://") {
      return route.isEmpty && URLComponents(string: host)?.host != nil
    }
    return !host.contains(where: { $0.isWhitespace || "/?#@".contains($0) })
      && route.utf8.count <= 64
      && route.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
          || $0 == 95
      }
  }
}

enum SessionDirectory {
  static func fetch(_ client: ClientProfile) async throws -> [RemoteSession] {
    try await TerminalTransport.list(client)
  }

  static func create(_ client: ClientProfile, name: String?, directory: String?) async throws -> RemoteSession {
    try await TerminalTransport.createSession(client, name: name, directory: directory)
  }
}

/// The last time this phone reached a terminal host, and the tmux session it showed.
/// Stored apart from `ClientProfile` so imports and edits never reset it.
struct TerminalRecent: Codable, Hashable {
  var connectedAt: Date
  var session: RemoteSession?
}

final class ProfileStore: ObservableObject {
  @Published private(set) var clients: [ClientProfile]
  @Published private(set) var recents: [UUID: TerminalRecent]
  /// Hosts with a terminal that is connected right now. Not persisted.
  @Published private(set) var live: Set<UUID> = []
  private let defaults: UserDefaults
  private static let recentsKey = "clients.recent.v1"
  init(_ defaults: UserDefaults = .standard, importBootstrap: Bool = true) {
    self.defaults = defaults
    if let data = defaults.data(forKey: "clients.v1") {
      clients = (try? JSONDecoder().decode([ClientProfile].self, from: data)) ?? []
    } else {
      clients = []
    }
    let stored = defaults.data(forKey: Self.recentsKey)
      .flatMap { try? JSONDecoder().decode([String: TerminalRecent].self, from: $0) } ?? [:]
    recents = Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in
      UUID(uuidString: key).map { ($0, value) }
    })
    if importBootstrap { importBootstrapIfPresent() }
  }
  private func persist() { defaults.set(try? JSONEncoder().encode(clients), forKey: "clients.v1") }
  private func persistRecents() {
    let stored = Dictionary(uniqueKeysWithValues: recents.map { ($0.key.uuidString, $0.value) })
    defaults.set(try? JSONEncoder().encode(stored), forKey: Self.recentsKey)
  }

  func recordConnection(_ clientID: UUID, session: RemoteSession?, at date: Date = Date()) {
    guard clients.contains(where: { $0.id == clientID }) else { return }
    var row = session
    row?.activitySample = nil
    recents[clientID] = TerminalRecent(connectedAt: date, session: row)
    persistRecents()
  }

  func setLive(_ clientID: UUID, _ connected: Bool) {
    if connected { live.insert(clientID) } else { live.remove(clientID) }
  }

  /// Named tmux sessions most recently opened on this phone, newest first.
  func recentSessions(limit: Int = 3) -> [(client: ClientProfile, recent: TerminalRecent, session: RemoteSession)] {
    clients.compactMap { client in
      guard let recent = recents[client.id], let session = recent.session else { return nil }
      return (client, recent, session)
    }
    .sorted { $0.recent.connectedAt > $1.recent.connectedAt }
    .prefix(limit).map { $0 }
  }
  func importBootstrapIfPresent() {
    guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
    let file = docs.appendingPathComponent("bluelander-bootstrap-clients.json")
    guard FileManager.default.fileExists(atPath: file.path),
          let data = try? Data(contentsOf: file)
    else { return }
    let decoded: [ClientProfile]
    if let list = try? JSONDecoder().decode([ClientProfile].self, from: data) {
      decoded = list
    } else if let single = try? JSONDecoder().decode(ClientProfile.self, from: data) {
      decoded = [single]
    } else {
      return
    }
    var changed = false
    for item in decoded {
      if let idx = clients.firstIndex(where: { $0.id == item.id || ($0.host == item.host && $0.route == item.route && $0.user == item.user) }) {
        clients[idx] = item
      } else {
        clients.append(item)
      }
      changed = true
    }
    if changed { persist() }
    try? FileManager.default.removeItem(at: file)
  }
  func save(_ client: ClientProfile) {
    if let i = clients.firstIndex(where: { $0.id == client.id }) {
      clients[i] = client
    } else {
      clients.append(client)
    }
    persist()
  }
  func remove(_ id: UUID) {
    RelayIdentity.remove(id)
    clients.removeAll { $0.id == id }
    persist()
    if recents.removeValue(forKey: id) != nil { persistRecents() }
    live.remove(id)
  }
}

final class WorkspaceActivity: ObservableObject {
  @Published var isActive = false
}

private enum SessionListAvailable: EnvironmentKey {
  static let defaultValue = true
}

extension EnvironmentValues {
  var sessionListAvailable: Bool {
    get { self[SessionListAvailable.self] }
    set { self[SessionListAvailable.self] = newValue }
  }
}

struct PastedClientConfiguration: Transferable {
  let text: String

  static var transferRepresentation: some TransferRepresentation {
    ProxyRepresentation(importing: { (text: String) in Self(text: text) })
    ProxyRepresentation(importing: { (url: URL) in Self(text: url.absoluteString) })
  }
}

final class ClientImportLinks: ObservableObject {
  enum Request {
    case newClient
    case review(ClientProfile)
    case pair(HostPairing)
    case invalid(String)
  }

  @Published private(set) var requests: [Request] = []

  func requestNewClient() {
    requests.append(.newClient)
  }

  func open(_ url: URL) {
    guard url.scheme?.lowercased() == "tmuxlink" else { return }
    do {
      if url.host == "pair" { requests.append(.pair(try HostPairing.parse(url.absoluteString))) }
      else { requests.append(.review(try ClientTransfer.parse(url.absoluteString))) }
    } catch {
      requests.append(.invalid(BluelanderError.userMessage(error)))
    }
  }

  func takeNext() -> Request? {
    requests.isEmpty ? nil : requests.removeFirst()
  }
}

struct Workspace: View {
  @EnvironmentObject private var router: MoonshotRouter
  @EnvironmentObject private var catalog: AppStore
  @EnvironmentObject private var magpie: MagpieStore
  @ObservedObject var clientLinks: ClientImportLinks
  @ObservedObject var activity: WorkspaceActivity
  @ObservedObject var store: ProfileStore
  @Binding var path: [TerminalRoute]
  @State private var editor: ClientProfile?
  @State private var pairing: HostPairing?
  @State private var importedID: UUID?
  @State private var message: String?
  @State private var pendingRemoval: ClientProfile?
  @State private var showIdentity = false
  @State private var copiedID: UUID?
  @State private var search = ""

  private var matchingClients: [ClientProfile] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return store.clients }
    return store.clients.filter { client in
      [client.name, client.user, client.relayHost, client.route]
        .contains { $0.localizedCaseInsensitiveContains(query) }
    }
  }

  var body: some View {
    NavigationStack(path: $path) {
      clientList
        .navigationTitle("终端")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: "搜索主机、用户或地址")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button { showIdentity = true } label: {
              Label("设备与身份", systemImage: "person.crop.circle")
            }
            .accessibilityIdentifier("clients.identity")
          }
          ToolbarItem(placement: .topBarTrailing) {
            Button { editor = ClientProfile() } label: {
              Label("添加终端主机", systemImage: "plus")
            }
            .accessibilityIdentifier("clients.create")
          }
        }
        .navigationDestination(for: TerminalRoute.self) { route in
          switch route {
          case .client(let client):
            TerminalSessionsView(client: client).id(client)
          case .session(let client, let session):
            TerminalView(client: client, session: session)
          }
        }
        .alert(
          "移除终端主机？",
          isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
          ),
          presenting: pendingRemoval
        ) { client in
          Button("移除", role: .destructive) {
            guard store.clients.contains(client) else {
              message = "主机配置已变更，请核对后再移除。"
              return
            }
            store.remove(client.id)
          }
          Button("取消", role: .cancel) {}
        } message: { client in
          Text("将从本机移除「\(client.name)」的配置和为它导入的证书。远端 tmux 会话会继续运行。")
        }
    }
    .environment(\.sessionListAvailable, activity.isActive && editor == nil && pairing == nil && message == nil
                 && pendingRemoval == nil && !showIdentity)
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
      RelayIdentity.clearCache()
      Identity.clearCache()
    }
    .task(id: clientLinks.requests.count) { reviewNextLink() }
    .onChange(of: message) { _, current in if current == nil { reviewNextLink() } }
    .onChange(of: pendingRemoval) { _, current in if current == nil { reviewNextLink() } }
    .sheet(
      item: $editor,
      onDismiss: {
        importedID = nil
        reviewNextLink()
      }
    ) { draft in
      ProfileEditor(client: draft) { client in
        store.save(client)
        if client.id == importedID { path = TerminalRoute.stack(client) }
      }
    }
    .sheet(item: $pairing, onDismiss: { reviewNextLink() }) { offer in
      HostPairingReview(pairing: offer) { client in
        store.save(client)
        path = TerminalRoute.stack(client)
      }
    }
    .sheet(isPresented: $showIdentity, onDismiss: { reviewNextLink() }) { MoonshotIdentityHubView() }
    .alert(
      message ?? "",
      isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
    ) { Button("好") {} }
  }

  private var clientList: some View {
    let clients = matchingClients
    return List {
      if store.clients.isEmpty {
        ContentUnavailableView {
          Label("连接终端主机", systemImage: "terminal").font(.subheadline.weight(.semibold))
        } description: {
          Text("粘贴电脑生成的配对链接，核对 SSH 指纹后就能在手机上继续 tmux 会话。")
            .font(.footnote)
        } actions: {
          Button("手动添加主机") { editor = ClientProfile() }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("clients.create.empty")
        }
        .listRowBackground(Color.clear)
      } else if clients.isEmpty {
        Text("没有匹配的主机")
          .font(.subheadline).foregroundStyle(.secondary)
          .listRowBackground(Color.clear)
      } else {
        Section {
          ForEach(clients) { client in
            NavigationLink(value: TerminalRoute.client(client)) {
              ClientRow(client: client, recent: store.recents[client.id],
                        live: store.live.contains(client.id), copied: copiedID == client.id)
            }
              .listRowInsets(EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 12))
              .swipeActions(allowsFullSwipe: false) {
                Button("移除", role: .destructive) { pendingRemoval = client }
                Button("编辑") { editor = client }.tint(.blue)
              }
              .contextMenu {
                Button { editor = client } label: { Label("编辑主机", systemImage: "pencil") }
                Button { copyConfiguration(client) } label: {
                  Label("复制主机配置链接", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("clients.copy.configuration")
                Button(role: .destructive) { pendingRemoval = client } label: {
                  Label("移除主机", systemImage: "trash")
                }
              }
          }
        } header: {
          Text("终端主机 · \(clients.count)").font(.caption.weight(.medium))
        } footer: {
          Label("连接时校验 SSH 指纹，经中继端到端加密。", systemImage: "lock.shield").font(.caption)
        }
      }
      Section {
        LabeledContent("配对链接或配置") {
          PasteButton(payloadType: PastedClientConfiguration.self, onPaste: importConfiguration)
            .accessibilityLabel("粘贴配对链接或主机配置")
            .accessibilityIdentifier("clients.import.paste")
        }
        .font(.subheadline)
      } footer: {
        Text("可粘贴 tmuxlink:// 或 moonshot:// 配对链接、Bluelander 主机配置（JSON）或 WSS 地址；AI 主机链接会自动转到「AI 会话」。")
          .font(.caption)
      }
    }
    .listStyle(.insetGrouped)
  }

  private func importConfiguration(_ items: [PastedClientConfiguration]) {
    guard items.count == 1, let item = items.first else {
      message = "请每次粘贴一个链接或配置"
      return
    }
    let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
    // App links (pairing for either module, Magpie, tab links) share the global router.
    if Self.routesThroughRouter(text) {
      router.routePastedText(text, redlander: catalog, bluelanderLinks: clientLinks, magpie: magpie)
      return
    }
    do {
      review(try ClientTransfer.parse(text))
    } catch {
      message = BluelanderError.userMessage(error)
    }
  }

  static func routesThroughRouter(_ text: String) -> Bool {
    guard let scheme = URL(string: text)?.scheme?.lowercased() else { return false }
    return ["tmuxlink", "moonshot", "redlander", "magpie"].contains(scheme)
  }

  private func review(_ draft: ClientProfile) {
    importedID = draft.id
    editor = draft
  }

  private func reviewNextLink() {
    guard editor == nil, pairing == nil, message == nil, pendingRemoval == nil, !showIdentity,
          let request = clientLinks.takeNext() else { return }
    switch request {
    case .newClient: editor = ClientProfile()
    case .review(let draft): review(draft)
    case .pair(let offer): pairing = offer
    case .invalid(let error): message = error
    }
  }

  private func copyConfiguration(_ client: ClientProfile) {
    do {
      var share = client
      if RelayIdentity.requiresDeviceCertificate(client) { share.requireMTLS = true }
      UIPasteboard.general.string = try ClientTransfer.link(for: share)
      Haptics.notify(.success)
      copiedID = client.id
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(2))
        if copiedID == client.id { copiedID = nil }
      }
    } catch {
      Haptics.notify(.error)
      message = BluelanderError.userMessage(error)
    }
  }
}

private struct ClientRow: View {
  let client: ClientProfile
  let recent: TerminalRecent?
  let live: Bool
  let copied: Bool

  private var address: String {
    let port = client.port == 443 ? "" : ":\(client.port)"
    let route = client.route.isEmpty ? "" : "/" + client.route
    return "\(client.user)@\(client.relayHost)\(port)\(route)"
  }

  private var detail: String {
    var parts = [RelayIdentity.requiresDeviceCertificate(client) ? "中继 · mTLS" : "中继"]
    if let name = recent?.session?.name, !name.isEmpty { parts.append("上次 \(name)") }
    parts.append(Workbench.shortPin(client.pin))
    return parts.joined(separator: " · ")
  }

  var body: some View {
    HostStatusRow(
      name: client.name,
      status: copied ? "已复制配置" : Workbench.terminalStatus(live: live, recent: recent),
      online: live,
      subtitle: address,
      detail: detail
    )
  }
}

private struct ProfileEditor: View {
  @Environment(\.dismiss) var dismiss
  @State var client: ClientProfile
  @State private var pickingCertificate = false
  @State private var certificateFile: Data?
  @State private var passphrase = ""
  @State private var imported: RelayCredential?
  @State private var certificateError: String?
  @State private var port: String
  let save: (ClientProfile) -> Void
  init(client: ClientProfile, save: @escaping (ClientProfile) -> Void) {
    _client = State(initialValue: client)
    _port = State(initialValue: String(client.port))
    self.save = save
  }
  var body: some View {
    NavigationStack {
      Form {
        Section("终端主机") {
          TextField("名称", text: $client.name)
          TextField("远程用户名", text: $client.user)
        }
        Section("中继入口") {
          TextField("服务器地址", text: $client.host).keyboardType(.URL)
          TextField("端口", text: $port).keyboardType(.numberPad)
          TextField("主机路由（默认留空）", text: $client.route)
        }
        Section("设备认证") {
          Toggle(
            "要求 mTLS",
            isOn: Binding(
              get: { client.requireMTLS == true },
              set: { client.requireMTLS = $0 }))
          Button(client.importedIdentity == true ? "更换设备证书" : "导入设备证书 (.p12)") {
            pickingCertificate = true
          }
          if client.importedIdentity == true {
            Button("移除导入的证书", role: .destructive) {
              client.importedIdentity = nil
              imported = nil
            }
          }
        }
        Section("内网 SSH 主机指纹") {
          TextField("SHA256:…", text: $client.pin, axis: .vertical).font(.body.monospaced())
        }
      }.textInputAutocapitalization(.never).autocorrectionDisabled()
        .navigationTitle("终端主机配置").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("保存") {
              guard let value = UInt16(port) else { return }
              client.port = value
              do {
                if let imported {
                  guard imported.host == client.relayHost else {
                    throw RelayError("服务器地址已更改，请重新导入证书")
                  }
                  try RelayIdentity.save(imported, for: client.id)
                } else if client.importedIdentity != true {
                  RelayIdentity.remove(client.id)
                }
                save(client)
                dismiss()
              } catch { certificateError = error.localizedDescription }
            }.disabled(!client.valid || (UInt16(port) ?? 0) == 0)
          }
        }
    }
      .fileImporter(
        isPresented: $pickingCertificate,
        allowedContentTypes: [
          UTType(filenameExtension: "p12") ?? .data,
          UTType(filenameExtension: "pfx") ?? .data,
        ]
      ) { result in
        do {
          let url = try result.get()
          let scoped = url.startAccessingSecurityScopedResource()
          defer { if scoped { url.stopAccessingSecurityScopedResource() } }
          certificateFile = try RelayIdentity.limitedFile(url)
        } catch { certificateError = error.localizedDescription }
      }
      .alert("证书密码", isPresented: Binding(get: { certificateFile != nil }, set: { _ in })) {
        SecureField("PKCS#12 密码", text: $passphrase)
        Button("取消", role: .cancel) {
          certificateFile = nil
          passphrase = ""
        }
        Button("导入") {
          defer {
            certificateFile = nil
            passphrase = ""
          }
          guard let file = certificateFile else { return }
          do {
            imported = try RelayCredential.importPKCS12(
              file, password: passphrase, host: client.relayHost)
            client.importedIdentity = true
            client.requireMTLS = true
          } catch { certificateError = error.localizedDescription }
        }
      }
      .alert(
        certificateError ?? "",
        isPresented: Binding(
          get: { certificateError != nil },
          set: { if !$0 { certificateError = nil } })
      ) { Button("好") {} }
  }
}

@MainActor
final class TerminalNavigationStatus: ObservableObject {
  @Published private(set) var reading: TerminalActivityState?
  /// Called when the connection phase changes, including nil when the terminal stops.
  var onPhaseChange: ((TerminalActivityState.Phase?) -> Void)?

  func update(_ reading: TerminalActivityState?) {
    let previous = self.reading?.phase
    if self.reading != reading { self.reading = reading }
    if previous != reading?.phase { onPhaseChange?(reading?.phase) }
  }

  /// The terminal was torn down. Report it without republishing from inside a view update.
  func stopped() {
    onPhaseChange?(nil)
  }
}

struct TerminalView: View {
  let client: ClientProfile
  let session: RemoteSession?
  @StateObject private var status: TerminalNavigationStatus
  @State private var detail: String?
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject private var router: MoonshotRouter

  init(client: ClientProfile, session: RemoteSession?, status: TerminalNavigationStatus? = nil,
       profiles: ProfileStore = MoonshotAppDelegate.profiles) {
    self.client = client
    self.session = session
    _status = StateObject(wrappedValue: {
      let status = status ?? TerminalNavigationStatus()
      let id = client.id
      status.onPhaseChange = { [weak profiles] phase in
        // UIKit may report from inside a SwiftUI update pass; publish on the next turn.
        DispatchQueue.main.async {
          guard let profiles else { return }
          profiles.setLive(id, phase == .ready || phase == .paused)
          if phase == .ready { profiles.recordConnection(id, session: session) }
        }
      }
      return status
    }())
  }

  var body: some View {
    GeometryReader { geometry in
      let top = geometry.safeAreaInsets.top
      let inCutout = UIDevice.current.userInterfaceIdiom == .phone && top >= 44
      let cornerInset = inCutout ? top / 2 : 0
      TerminalController(client: client, session: session, status: status, leave: { dismiss() },
                         openAI: { router.selectedTab = .redlander })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
          Text(session?.name ?? client.name)
            .font(.caption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: inCutout ? geometry.size.width * 0.20 : max(0, geometry.size.width - 160),
                   alignment: inCutout ? .leading : .center)
            .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: inCutout ? .leading : .center)
            .padding(.horizontal, cornerInset).padding(.top, 1)
            .allowsHitTesting(false)
            .accessibilityAddTraits(.isHeader)
        }
        .overlay {
          if let reading = status.reading {
            TerminalStatusOverlay(reading: reading, value: accessibilityValue(reading)) {
              var lines = [reading.phase.title]
              if reading.phase == .ready {
                lines.append(reading.mtls ? "mTLS · SSH" : "SSH")
                lines.append("RTT " + reading.latencyText)
              }
              detail = lines.joined(separator: "\n")
            }
          }
        }
        .ignoresSafeArea(.container, edges: .vertical)
    }
      .ignoresSafeArea(.keyboard, edges: .bottom)
      .background(Color(uiColor: Screen.surface).ignoresSafeArea())
      .environment(\.colorScheme, .dark)
      .tint(LanderPalette.bluelander.highlight)
      .toolbar(.hidden, for: .navigationBar)
      .modifier(TerminalTabBarVisibility())
      .persistentSystemOverlays(.hidden)
      .alert(
        "连接状态",
        isPresented: Binding(
          get: { detail != nil }, set: { if !$0 { detail = nil } })
      ) {
        Button("好") {}
      } message: {
        Text(detail ?? "")
      }
  }

  private func accessibilityValue(_ reading: TerminalActivityState) -> String {
    guard reading.phase == .ready else { return reading.phase.title }
    let description: String
    if reading.timedOut {
      description = "延迟测量超时"
    } else if let ms = reading.milliseconds {
      description = "会话往返延迟 " + String(ms) + " 毫秒"
    } else {
      description = "正在测量会话往返延迟"
    }
    return reading.phase.title + "，" + description
  }
}

private struct TerminalTabBarVisibility: ViewModifier {
  func body(content: Content) -> some View {
    if #available(iOS 18.0, *) {
      content  // Screen hides and restores the tab bar with the navigation transition.
    } else {
      content.toolbar(.hidden, for: .tabBar)
    }
  }
}

// Keep the control above the terminal while letting all touches outside its bounds reach WebKit.
private struct TerminalStatusOverlay: UIViewRepresentable {
  let reading: TerminalActivityState
  let value: String
  let showDetails: () -> Void

  func makeUIView(context: Context) -> TerminalStatusControls { TerminalStatusControls() }

  func updateUIView(_ view: TerminalStatusControls, context: Context) {
    view.showDetails = showDetails
    view.update(reading, accessibilityValue: value)
  }
}

final class TerminalStatusControls: UIView {
  let button = UIButton(type: .system)
  var showDetails: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    button.accessibilityIdentifier = "terminal.status.details"
    button.accessibilityLabel = "连接详情"
    button.addTarget(self, action: #selector(open), for: .touchUpInside)
    addSubview(button)
  }

  required init?(coder: NSCoder) { nil }

  @objc private func open() { showDetails?() }

  func update(_ reading: TerminalActivityState, accessibilityValue: String) {
    var config = UIButton.Configuration.plain()
    config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4)
    config.baseForegroundColor = .secondaryLabel
    config.title = reading.phase == .ready ? reading.latencyText : reading.phase.title
    config.titleLineBreakMode = .byTruncatingTail
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var result = incoming
      result.font = UIFont.monospacedDigitSystemFont(
        ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
      return result
    }
    let tint: UIColor = reading.phase == .ready && !reading.timedOut
      ? LanderPalette.bluelander.uiHighlight
      : .systemOrange
    config.image = UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 6))?
      .withTintColor(tint, renderingMode: .alwaysOriginal)
    config.imagePadding = 4
    button.configuration = config
    button.accessibilityValue = accessibilityValue
    setNeedsLayout()
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // The SwiftUI navigation container may consume the top safe area. Position the touch
    // target using the window inset expressed in the overlay's own coordinate space.
    let top = window.map { convert(CGPoint(x: 0, y: $0.safeAreaInsets.top), from: $0).y - bounds.minY }
      ?? safeAreaInsets.top
    let available = bounds.inset(by: UIEdgeInsets(top: 0, left: safeAreaInsets.left,
                                                 bottom: 0, right: safeAreaInsets.right))
    button.frame = Self.buttonFrame(in: available, topInset: max(0, top),
                                    isPhone: traitCollection.userInterfaceIdiom == .phone,
                                    island: IslandHardware.supportedDevice, width: button.intrinsicContentSize.width)
  }

  static func buttonFrame(in bounds: CGRect, topInset: CGFloat, isPhone: Bool,
                          island: Bool, width: CGFloat) -> CGRect {
    let alongside = isPhone && island && bounds.width < bounds.height
    let top = alongside ? max(44, topInset) : topInset
    let corner = isPhone && top >= 44 ? top / 2 : 0
    let right = bounds.maxX - corner
    let left = alongside ? bounds.midX + max(64, top + 4) : bounds.minX
    let w = min(max(44, width), max(0, right - left))
    return CGRect(x: alongside ? left : right - w, y: bounds.minY + (alongside ? (top - 44) / 2 : 1),
                  width: w, height: 44)
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    button.frame.contains(point)
  }
}

private struct TerminalController: UIViewControllerRepresentable {
  let client: ClientProfile
  let session: RemoteSession?
  let status: TerminalNavigationStatus
  let leave: () -> Void
  let openAI: () -> Void
  func makeUIViewController(context: Context) -> Screen {
    Screen(client: client, session: session, navigationStatus: status, leave: leave, openAI: openAI)
  }
  func updateUIViewController(_ controller: Screen, context: Context) {}
  static func dismantleUIViewController(_ controller: Screen, coordinator: ()) { controller.stop() }
}
