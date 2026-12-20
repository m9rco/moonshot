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

final class ProfileStore: ObservableObject {
  @Published private(set) var clients: [ClientProfile]
  private let defaults: UserDefaults
  init(_ defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let data = defaults.data(forKey: "clients.v1") {
      clients = (try? JSONDecoder().decode([ClientProfile].self, from: data)) ?? []
    } else if let pin = defaults.string(forKey: "内网 SSH 主机指纹 SHA256:…"),
      let user = defaults.string(forKey: "远程用户名") ?? defaults.string(forKey: "Linux 用户名")
    {
      let host = defaults.string(forKey: "公网中心地址") ?? "center.example.com"
      clients = [
        ClientProfile(
          name: user + " @ " + host, host: host,
          port: UInt16(defaults.string(forKey: "端口") ?? "") ?? 443, user: user, pin: pin)
      ]
      persist()
    } else {
      clients = []
    }
    importBootstrapIfPresent()
  }
  private func persist() { defaults.set(try? JSONEncoder().encode(clients), forKey: "clients.v1") }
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

final class EnrollmentStatus: ObservableObject {
  @Published var error: String?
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
      requests.append(.invalid(error.localizedDescription))
    }
  }

  func takeNext() -> Request? {
    requests.isEmpty ? nil : requests.removeFirst()
  }
}

struct Workspace: View {
  @ObservedObject var enrollment: EnrollmentStatus
  @ObservedObject var clientLinks: ClientImportLinks
  @ObservedObject var activity: WorkspaceActivity
  @ObservedObject var store: ProfileStore
  @Binding var path: [ClientProfile]
  @State private var editor: ClientProfile?
  @State private var pairing: HostPairing?
  @State private var importedID: UUID?
  @State private var message: String?
  @State private var pendingRemoval: ClientProfile?

  var body: some View {
    NavigationStack(path: $path) {
      clientList
        .navigationTitle("终端")
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button(action: copyKey) {
              Label("复制手机 SSH 公钥", systemImage: "key")
            }
          }
          ToolbarItem(placement: .topBarTrailing) {
            Button { editor = ClientProfile() } label: {
              Label("添加终端主机", systemImage: "plus")
            }
            .accessibilityIdentifier("clients.create")
          }
        }
        .navigationDestination(for: ClientProfile.self) { TerminalSessionsView(client: $0).id($0) }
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
    .environment(\.sessionListAvailable, activity.isActive && editor == nil && pairing == nil && message == nil && pendingRemoval == nil)
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
      RelayIdentity.clearCache()
      Identity.clearCache()
    }
    .onReceive(enrollment.$error) { if let error = $0 { message = error } }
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
        if client.id == importedID { path = [client] }
      }
    }
    .sheet(item: $pairing, onDismiss: { reviewNextLink() }) { offer in
      HostPairingReview(pairing: offer) { client in
        store.save(client)
        path = [client]
      }
    }
    .alert(
      message ?? "",
      isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
    ) { Button("好") {} }
  }

  private var clientList: some View {
    List {
      if store.clients.isEmpty {
        ContentUnavailableView {
          Label("连接终端主机", systemImage: "terminal")
        } description: {
          Text("粘贴电脑生成的配对链接，核对 SSH 指纹后就能在手机上继续 tmux 会话。")
        } actions: {
          Button("手动添加主机") { editor = ClientProfile() }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("clients.create.empty")
        }
        .listRowBackground(Color.clear)
      } else {
        Section("终端主机") {
          ForEach(store.clients) { client in
            NavigationLink(value: client) { ClientRow(client: client) }
              .swipeActions(allowsFullSwipe: false) {
                Button("移除", role: .destructive) { pendingRemoval = client }
                Button("编辑") { editor = client }.tint(.blue)
              }
              .contextMenu {
                Button { editor = client } label: { Label("编辑主机", systemImage: "pencil") }
                Button { copyConfiguration(client) } label: {
                  Label("复制客户端配置", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("clients.copy.configuration")
                Button(role: .destructive) { pendingRemoval = client } label: {
                  Label("移除主机", systemImage: "trash")
                }
              }
          }
        }
      }
      Section {
        LabeledContent("配对链接或配置") {
          PasteButton(payloadType: PastedClientConfiguration.self, onPaste: importConfiguration)
            .accessibilityLabel("粘贴配对链接或客户端配置")
            .accessibilityIdentifier("clients.import.paste")
        }
      } footer: {
        Text("可导入 Tmux Link 共享链接、JSON 配置或 WSS 地址。")
      }
    }
    .listStyle(.insetGrouped)
  }

  private func importConfiguration(_ items: [PastedClientConfiguration]) {
    guard items.count == 1, let item = items.first else {
      message = "请每次粘贴一个客户端配置"
      return
    }
    do {
      if let url = URL(string: item.text.trimmingCharacters(in: .whitespacesAndNewlines)),
        url.scheme == "tmuxlink", url.host == "pair" {
        pairing = try HostPairing.parse(url.absoluteString)
      } else {
        review(try ClientTransfer.parse(item.text))
      }
    } catch {
      message = error.localizedDescription
    }
  }

  private func review(_ draft: ClientProfile) {
    importedID = draft.id
    editor = draft
  }

  private func reviewNextLink() {
    guard editor == nil, pairing == nil, message == nil, pendingRemoval == nil,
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
      message = "客户端配置已复制"
    } catch { message = error.localizedDescription }
  }

  private func copyKey() {
    do {
      UIPasteboard.general.string = try Identity.publicLine()
      message = "SSH 公钥已复制"
    } catch { message = error.localizedDescription }
  }
}

private struct ClientRow: View {
  let client: ClientProfile
  private var address: String {
    let port = client.port == 443 ? "" : ":\(client.port)"
    let route = client.route.isEmpty ? "" : "/" + client.route
    return "\(client.user)@\(client.relayHost)\(port)\(route)"
  }
  var body: some View {
    Label {
      VStack(alignment: .leading, spacing: 5) {
        Text(client.name).font(.headline)
        Text(address).font(.subheadline.monospaced()).foregroundStyle(.secondary)
          .lineLimit(2).truncationMode(.middle)
      }
      .padding(.vertical, 5)
    } icon: {
      Image(systemName: "server.rack").foregroundStyle(.tint)
    }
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
        Section("客户端") {
          TextField("名称", text: $client.name)
          TextField("远程用户名", text: $client.user)
        }
        Section("中转入口") {
          TextField("服务器地址", text: $client.host).keyboardType(.URL)
          TextField("端口", text: $port).keyboardType(.numberPad)
          TextField("客户端路由（默认留空）", text: $client.route)
        }
        Section("设备认证") {
          Toggle(
            "要求 mTLS",
            isOn: Binding(
              get: { client.requireMTLS == true },
              set: { client.requireMTLS = $0 }))
          Button(client.importedIdentity == true ? "更换客户端证书" : "导入客户端证书 (.p12)") {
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
        .navigationTitle("客户端配置").navigationBarTitleDisplayMode(.inline)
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

  func update(_ reading: TerminalActivityState?) {
    if self.reading != reading { self.reading = reading }
  }
}

struct TerminalView: View {
  let client: ClientProfile
  let session: RemoteSession?
  @StateObject private var status: TerminalNavigationStatus
  @State private var detail: String?
  @Environment(\.dismiss) private var dismiss

  init(client: ClientProfile, session: RemoteSession?, status: TerminalNavigationStatus? = nil) {
    self.client = client
    self.session = session
    _status = StateObject(wrappedValue: status ?? TerminalNavigationStatus())
  }

  var body: some View {
    GeometryReader { geometry in
      let top = geometry.safeAreaInsets.top
      let inCutout = UIDevice.current.userInterfaceIdiom == .phone && top >= 44
      let cornerInset = inCutout ? top / 2 : 0
      TerminalController(client: client, session: session, status: status, leave: { dismiss() })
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
      .toolbar(.hidden, for: .tabBar)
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
  func makeUIViewController(context: Context) -> Screen {
    Screen(client: client, session: session, navigationStatus: status, leave: leave)
  }
  func updateUIViewController(_ controller: Screen, context: Context) {}
  static func dismantleUIViewController(_ controller: Screen, coordinator: ()) { controller.stop() }
}
