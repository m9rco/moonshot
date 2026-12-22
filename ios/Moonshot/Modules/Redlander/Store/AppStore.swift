import CryptoKit
import Foundation
import SwiftUI
import UIKit

enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected(latencyMs: Int, route: ActiveRoute)
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var activeRoute: ActiveRoute? {
        if case let .connected(_, route) = self { return route }
        return nil
    }
}

@MainActor
final class AppStore: ObservableObject {
    private let hostsStorageKey = "redlander.hosts.v1"

    @Published var hosts: [HostProfile] = []
    @Published var activeHost: HostProfile?
    @Published var connectionState: ConnectionState = .disconnected {
        didSet { if oldValue != connectionState { onStateChange?() } }
    }
    @Published var connectionStatusDetail: String?
    @Published var hostOverview: HostOverview?
    @Published var workspaces: [String] = []
    let workspaceActions = WorkspaceActions()
    @Published var sessions: [AgentSession] = [] {
        didSet {
            sessionsRevision &+= 1
            if oldValue != sessions { onStateChange?() }
        }
    }
    /// Bumped on every `sessions` write; lets `TaskCenter.rows` reuse its last result.
    private(set) var sessionsRevision = 0
    // Only a completed list RPC advances freshness. A cached or optimistic update cannot do so.
    private(set) var lastListSync: Date?
    var onListSync: (() -> Void)?
    var onStateChange: (() -> Void)?
    private weak var catalog: AppStore?
    private(set) var hostBinding: UUID?
    private var retired = false
    private var listRevision = 0
    // session.create subscribes before returning. Keep the first bubble until
    // navigation adopts the same store and the native list catches up.
    private var createdRoute: String?
    private var waitingForIndex: [String: Date] = [:]
    private var creating = false
    private var earlyBindings: [String: SessionStreamEvent] = [:]
    private var archiveRevision = 0
    private var applyingWorkspaceArchive = false
    private var polling = false
    var isMonitored = false
    var conversationOwner: UUID?

    convenience init(boundTo host: HostProfile, catalog: AppStore) {
        self.init(prepareDevice: false)
        hostBinding = host.id
        self.catalog = catalog
        hosts = [host]
        isOnWiFi = catalog.isOnWiFi
        isNetworkAvailable = catalog.isNetworkAvailable
    }

    func retire() {
        retired = true
        onListSync = nil
        onStateChange = nil
        disconnect()
    }

    private func recordList(_ list: [AgentSession], hostID: UUID) {
        let indexed = Set(list.map(\.sessionListID))
        let now = Date()
        waitingForIndex = waitingForIndex.filter { !indexed.contains($0.key) && $0.value > now }
        let recent = sessions.filter { waitingForIndex[$0.sessionListID] != nil && !$0.archived }
        sessions = recent + list
        cachedSessionsByHost[hostID] = sessions
        lastListSync = Date()
        onListSync?()
    }
    @Published var archivedSessions: [AgentSession] = []
    @Published var isLoadingSessions = false
    @Published var isLoadingArchived = false
    /// By default only sessions active within the last 30 days are surfaced.
    @Published var includeOlderSessions = false
    /// Non-nil for a few seconds after archiving a session so the user can 1-tap Undo/Restore.
    @Published var recentlyArchivedSession: AgentSession?

    @Published var activeSession: AgentSession?
    @Published var entries: [TranscriptEntry] = [] {
        didSet { entriesRevision &+= 1 }
    }
    /// Bumped on every `entries` write so views can memoize derived layouts cheaply.
    private(set) var entriesRevision = 0
    @Published var pendingInteraction: AgentInteraction?
    @Published var liveFocus: String?
    @Published var taskSteps: [TaskStep] = []
    @Published var queuedPrompts: [QueuedPrompt] = []
    @Published var selectedModelOverrides: [String: String] = [:]
    @Published var selectedEffortOverrides: [String: String] = [:]
    @Published var selectedPermissionModeOverrides: [String: String] = [:]
    @Published var isLoadingConversation = false
    @Published var loadedEntryLimit: Int = 150
    @Published var isLoadingEarlierEntries = false
    @Published var hasReachedHistoryStart = false
    /// Published, throttled copy of the in-progress assistant text (see `appendStreamDelta`).
    @Published var streamingBuffer: String = ""
    @Published var conversationError: String?

    /// Authoritative streaming text. Deltas land here immediately and are
    /// published to `streamingBuffer` at most every `streamFlushInterval`.
    private var liveStream = ""
    private var streamFlushTask: Task<Void, Never>?
    private var lastStreamFlush: TimeInterval = 0
    static let streamFlushInterval: TimeInterval = 0.08

    var canLoadEarlierEntries: Bool {
        !hasReachedHistoryStart
            && !isLoadingConversation
            && !entries.isEmpty
            && entries.count >= loadedEntryLimit
            && loadedEntryLimit < 2000
    }

    @Published var incomingInvite: PairingInvite?
    @Published var alertMessage: String?
    /// Live network interface state from NWPathMonitor for instant Wi-Fi <-> Cellular handover.
    @Published var isOnWiFi: Bool = true
    @Published var isNetworkAvailable: Bool = true

    // A client belongs to exactly one connection. Its identity also fences late RPCs
    // and stream events, even if the user reconnects to the same host.
    private var client = AgentClient()
    private var networkObserver: NetworkMonitorObserverToken?
    private var hasReceivedInitialPath = false
    private var activeSubscribedKey: (AgentKind, String)?
    private var isConnecting: Bool { activeConnectTask != nil }
    private var activeConnectTask: Task<Void, Never>?
    /// Stale-while-revalidate memory caches so switching hosts or reopening chats renders at 0ms.
    private var cachedOverviewByHost: [UUID: HostOverview] = [:]
    private var cachedSessionsByHost: [UUID: [AgentSession]] = [:]
    private var cachedEntriesBySession = LRUCache<String, [TranscriptEntry]>(capacity: AppStore.sessionCacheCapacity)
    static let sessionCacheCapacity = 24
    private var memoryObserver: MemoryPressureObserver?

    init(prepareDevice: Bool = true) {
        memoryObserver = MemoryPressureObserver { [weak self] in self?.purgeCachesForMemoryPressure() }
        guard prepareDevice else { return }
        loadHosts()
        refreshDeviceIdentityAndBootstrap()
        startNetworkMonitor()
    }

    private func installHandlers(on client: AgentClient) async {
        await client.setHandlers(
            onEvent: { [weak self, weak client] event in
                Task { @MainActor in
                    guard let self, self.client === client else { return }
                    self.handleStreamEvent(event)
                }
            },
            onDisconnect: { [weak self, weak client] reason in
                Task { @MainActor in
                    guard let self, self.client === client else { return }
                    let wasConnected = self.connectionState.isConnected
                    guard let reason else {
                        self.connectionState = .disconnected
                        return
                    }
                    self.connectionState = .failed(reason)
                    if wasConnected, let host = self.activeHost, self.isNetworkAvailable, !self.isConnecting {
                        await self.connect(to: host, preferLAN: self.isOnWiFi, preserveSessionState: true, force: true)
                    }
                }
            }
        )
    }

    private func invalidateConnection() {
        listRevision += 1
        polling = false
        activeConnectTask?.cancel()
        activeConnectTask = nil
        let previous = client
        client = AgentClient()
        Task { await previous.disconnect(notify: false) }
        activeSubscribedKey = nil
        isLoadingSessions = false
        isLoadingArchived = false
        isLoadingConversation = false
        isLoadingEarlierEntries = false
        recentlyArchivedSession = nil
        connectionStatusDetail = nil
    }

    private func startNetworkMonitor() {
        isNetworkAvailable = NetworkMonitor.shared.isAvailable
        isOnWiFi = NetworkMonitor.shared.isOnWiFi
        let tokenID = NetworkMonitor.shared.addObserver(deliverCurrentIfAvailable: true) { [weak self] transition in
            let available = transition.snapshot.isAvailable
            let onWiFi = transition.snapshot.isOnWiFi
            Task { @MainActor [weak self] in
                self?.handleNetworkPathChange(available: available, onWiFi: onWiFi)
            }
        }
        networkObserver = NetworkMonitorObserverToken(tokenID)
        NetworkMonitor.shared.start()
    }

    func handleNetworkPathChange(available: Bool, onWiFi: Bool) {
        let wasAvailable = isNetworkAvailable
        let wasWiFi = isOnWiFi
        isNetworkAvailable = available
        isOnWiFi = onWiFi

        let isInitial = !hasReceivedInitialPath
        hasReceivedInitialPath = true
        guard let host = activeHost else { return }

        // Left Wi-Fi (or cold-launched off Wi-Fi) while connected over LAN -> immediately switch to Center!
        if (!onWiFi && (wasWiFi || isInitial)), available {
            if case let .connected(_, route) = connectionState, route.isLAN {
                Task { @MainActor [weak self, client] in
                    guard let self, self.client === client else { return }
                    await self.connect(to: host, preferLAN: false, preserveSessionState: true, force: true)
                }
                return
            }
        }

        // Network recovered (e.g. cellular came up or switched Wi-Fi) while disconnected/failed -> auto-reconnect!
        if !isInitial, available && (!wasAvailable || wasWiFi != onWiFi) {
            if case .failed = connectionState {
                Task { @MainActor [weak self, client] in
                    guard let self, self.client === client else { return }
                    await self.connect(to: host, preferLAN: onWiFi, preserveSessionState: true, force: true)
                }
            }
        }
    }

    func refreshDeviceIdentityAndBootstrap() {
        IdentityKeychain.shared.exportPublicKey()
        RelayClientCertificateStore.shared.prepareAndProcessEnrollment()
        importBootstrapHostIfPresent()
    }

    /// Imports optional public host profile(s) pushed via `devicectl` (`Documents/redlander-bootstrap-host.json`).
    private func importBootstrapHostIfPresent() {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        let file = docs.appendingPathComponent("redlander-bootstrap-host.json")
        guard FileManager.default.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file)
        else {
            return
        }
        struct BootstrapHost: Decodable {
            let name: String
            let user: String
            let pin: String
            let center: String
            let port: Int
            let host_id: String
            let insecure_ws: Bool?
            let lan_urls: [String]?
        }
        let items: [BootstrapHost]
        if let list = try? JSONDecoder().decode([BootstrapHost].self, from: data) {
            items = list
        } else if let single = try? JSONDecoder().decode(BootstrapHost.self, from: data) {
            items = [single]
        } else {
            return
        }
        for item in items {
            let profile = HostProfile(
                name: item.name,
                user: item.user,
                pin: item.pin,
                mode: .center(
                    host: item.center,
                    port: item.port,
                    hostId: item.host_id,
                    insecureWS: item.insecure_ws ?? false
                ),
                cachedLanURLs: item.lan_urls ?? []
            )
            addOrUpdateHost(profile)
        }
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: - Persistence

    private func loadHosts() {
        guard let data = UserDefaults.standard.data(forKey: hostsStorageKey),
              let decoded = try? JSONDecoder().decode([HostProfile].self, from: data)
        else {
            return
        }
        hosts = decoded
    }

    private func saveHosts() {
        guard hostBinding == nil else { return }
        if let data = try? JSONEncoder().encode(hosts) {
            UserDefaults.standard.set(data, forKey: hostsStorageKey)
        }
    }

    @discardableResult
    func addOrUpdateHost(_ host: HostProfile) -> HostProfile {
        let saved: HostProfile
        if let idx = hosts.firstIndex(where: { $0.pin == host.pin && $0.mode == host.mode }) {
            saved = hosts[idx].updatingDetails(from: host)
            hosts[idx] = saved
            if activeHost?.id == saved.id { activeHost = saved }
        } else {
            saved = host
            hosts.insert(host, at: 0)
        }
        saveHosts()
        return saved
    }

    func deleteHosts(at offsets: IndexSet) {
        for idx in offsets {
            if hosts[idx].id == activeHost?.id {
                disconnect()
            }
        }
        hosts.remove(atOffsets: offsets)
        saveHosts()
    }

    func deleteHost(_ host: HostProfile) {
        if host.id == activeHost?.id {
            disconnect()
        }
        hosts.removeAll { $0.id == host.id }
        saveHosts()
    }

    // MARK: - Deep Link & Pairing

    func approveAndSave(invite: PairingInvite) async throws -> HostProfile {
        let profile = try await AgentClient.approvePairing(invite: invite)
        return addOrUpdateHost(profile)
    }

    // MARK: - Connection Lifecycle (LAN-first with automatic Center fallback)

    private var effectiveMaxAgeDays: Int {
        includeOlderSessions ? 0 : 30
    }

    func connect(
        to host: HostProfile,
        preferLAN: Bool? = nil,
        preserveSessionState: Bool = false,
        force: Bool = false
    ) async {
        guard !Task.isCancelled else { return }
        if let hostBinding {
            guard !retired, hostBinding == host.id, let saved = catalog?.hosts.first(where: { $0.id == host.id }),
                  saved.pin == host.pin, saved.mode == host.mode else { return }
        }
        if isConnecting && activeHost?.id == host.id && !force {
            await activeConnectTask?.value
            return
        }
        invalidateConnection()
        let client = self.client
        let latestHost = hosts.first(where: { $0.id == host.id }) ?? host
        let switchingHost = activeHost?.id != latestHost.id
        activeHost = latestHost
        connectionState = .connecting
        if switchingHost { waitingForIndex.removeAll() }
        if switchingHost || !preserveSessionState {
            hostOverview = cachedOverviewByHost[latestHost.id]
            sessions = cachedSessionsByHost[latestHost.id] ?? []
            archivedSessions = []
            workspaces = []
            resetConversation()
        }
        isLoadingSessions = sessions.isEmpty

        let task = Task { @MainActor [weak self] in
            guard let self, self.client === client else { return }
            defer {
                if self.client === client {
                    self.activeConnectTask = nil
                }
            }

            await self.installHandlers(on: client)

            let useLAN = preferLAN ?? self.isOnWiFi
            let retryDelaysNs: [UInt64] = [0, 450_000_000]
            var lastError: Error?

            for (attempt, delayNs) in retryDelaysNs.enumerated() {
                guard self.client === client, !Task.isCancelled else { return }
                if delayNs > 0 {
                    self.connectionStatusDetail = "Retrying via \(latestHost.mode.subtitle) (\(attempt + 1)/\(retryDelaysNs.count))…"
                    try? await Task.sleep(nanoseconds: delayNs)
                    guard self.client === client, !Task.isCancelled else { return }
                } else {
                    self.connectionStatusDetail = useLAN && !latestHost.cachedLanURLs.isEmpty
                        ? "Probing LAN & \(latestHost.mode.subtitle)…"
                        : "Dialing \(latestHost.mode.subtitle)…"
                }
                do {
                    let route = try await client.connect(to: latestHost, preferLAN: useLAN && attempt == 0)
                    guard self.client === client, !Task.isCancelled else {
                        // A handshake can finish after its cancellation handler ran.
                        await client.disconnect()
                        return
                    }

                    self.connectionStatusDetail = "Syncing \(route.label) session…"
                    // Pipeline ping + info + sessions + workspaces concurrently (FIFO AEAD write queue guarantees nonce order).
                    let maxAge = self.effectiveMaxAgeDays
                    let revision = self.listRevision
                    async let pingTask = client.pingLatencyMs(timeoutSeconds: 6.0)
                    async let infoTask = client.hostInfo()
                    async let sessionsTask = client.listSessions(limit: 80, maxAgeDays: maxAge)
                    async let workspacesTask = client.listWorkspaces()

                    let latency = try await pingTask
                    guard self.client === client, !Task.isCancelled else { return }
                    self.connectionState = .connected(latencyMs: latency, route: route)
                    self.connectionStatusDetail = nil

                    let overview = try? await infoTask
                    guard self.client === client, !Task.isCancelled else { return }
                    if let overview {
                        self.hostOverview = overview
                        self.cachedOverviewByHost[latestHost.id] = overview
                    }

                    var updatedHost = latestHost
                    updatedHost.lastConnectedAt = Date()
                    if let discoveredLan = overview?.lanEndpoints, !discoveredLan.isEmpty {
                        updatedHost.cachedLanURLs = discoveredLan
                    }
                    if let catalog = self.catalog {
                        guard let current = catalog.hosts.first(where: { $0.id == latestHost.id }),
                              current.pin == latestHost.pin, current.mode == latestHost.mode else { return }
                        updatedHost.name = current.name
                        updatedHost.user = current.user
                        catalog.addOrUpdateHost(updatedHost)
                    }
                    self.addOrUpdateHost(updatedHost)

                    let loadedSessions = try await sessionsTask
                    guard self.client === client, !Task.isCancelled else { return }
                    if self.listRevision == revision {
                        self.recordList(loadedSessions, hostID: latestHost.id)
                    }
                    let workspaces = (try? await workspacesTask) ?? []
                    guard self.client === client, !Task.isCancelled else { return }
                    self.workspaces = workspaces
                    self.onStateChange?()
                    self.isLoadingSessions = false

                    // If we reconnected while viewing a conversation, seamlessly refresh & resubscribe in 1 RPC.
                    await self.resumeConversation(on: client)
                    return
                } catch {
                    if Task.isCancelled { return }
                    lastError = error
                    if let cryptoErr = error as? RedlanderCryptoError {
                        switch cryptoErr {
                        case .fingerprintMismatch, .invalidServerSignature:
                            break
                        default:
                            if attempt < retryDelaysNs.count - 1 { continue }
                        }
                        break
                    }
                }
            }

            guard self.client === client, !Task.isCancelled else { return }
            self.isLoadingSessions = false
            self.connectionStatusDetail = nil
            self.connectionState = .failed(self.friendlyConnectionError(lastError, host: latestHost))
        }
        activeConnectTask = task
        await task.value
    }

    private func friendlyConnectionError(_ error: Error?, host: HostProfile) -> String {
        guard let error else { return "Connection failed." }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorNotConnectedToInternet && !isOnWiFi {
            return "Network unavailable on Cellular. Check iOS Settings → Redlander → Wireless Data → WLAN & Cellular."
        }
        if case .center = host.mode, !RelayClientCertificateStore.shared.hasActiveIdentity {
            return "\(error.localizedDescription) (mTLS client cert missing — re-enroll device)"
        }
        return error.localizedDescription
    }

    /// Probes an active socket after foregrounding or automatically reconnects if dropped.
    func reconnectIfNeeded() async {
        guard let host = activeHost, !isConnecting else { return }
        let client = self.client
        if case let .connected(_, route) = connectionState {
            // If we were on LAN but are no longer on Wi-Fi, skip probing the dead LAN socket!
            if route.isLAN && !isOnWiFi {
                await connect(to: host, preferLAN: false, preserveSessionState: true, force: true)
                return
            }
            do {
                let latency = try await client.pingLatencyMs(timeoutSeconds: 3.0)
                guard self.client === client, !Task.isCancelled else { return }
                connectionState = .connected(latencyMs: latency, route: route)
                // Always silently catch up sessions and the open conversation on foreground return!
                await refreshSessionsSilently()
                await resumeConversation(on: client)
                return
            } catch {
                // Socket went stale while backgrounded or after network switch; fall through to reconnect cleanly.
            }
        }
        guard self.client === client, !Task.isCancelled else { return }
        await connect(to: host, preferLAN: isOnWiFi, preserveSessionState: true, force: true)
    }

    func disconnect() {
        invalidateConnection()
        lastListSync = nil
        connectionState = .disconnected
        activeHost = nil
        hostOverview = nil
        workspaces = []
        sessions = []
        archivedSessions = []
        resetConversation()
    }

    func refreshSessions(agent: AgentKind? = nil) async {
        if !connectionState.isConnected {
            if let host = activeHost {
                await connect(to: host, preferLAN: isOnWiFi, preserveSessionState: true, force: true)
            }
            return
        }
        if case let .connected(_, route) = connectionState, route.isLAN && !isOnWiFi, let host = activeHost {
            await connect(to: host, preferLAN: false, preserveSessionState: true, force: true)
            return
        }
        guard let currentRoute = connectionState.activeRoute else { return }
        let client = self.client
        let maxAge = effectiveMaxAgeDays
        listRevision += 1
        let revision = listRevision
        isLoadingSessions = true
        defer { if self.client === client { isLoadingSessions = false } }
        do {
            async let pingTask = client.pingLatencyMs(timeoutSeconds: 3.5)
            async let infoTask = client.hostInfo(refresh: false)
            async let listTask = client.listSessions(
                agent: agent,
                limit: 80,
                includeArchived: false,
                maxAgeDays: maxAge
            )
            let (latency, info, list) = try await (pingTask, infoTask, listTask)
            guard self.client === client, revision == listRevision, !Task.isCancelled else { return }
            connectionState = .connected(latencyMs: latency, route: currentRoute)
            hostOverview = info
            if let hid = activeHost?.id {
                cachedOverviewByHost[hid] = info
                recordList(list, hostID: hid)
            }
        } catch {
            guard self.client === client, !Task.isCancelled else { return }
            if let host = activeHost {
                await connect(to: host, preferLAN: isOnWiFi, preserveSessionState: true, force: true)
            } else {
                alertMessage = "Failed to refresh sessions: \(error.localizedDescription)"
            }
        }
    }

    /// Lightweight background poll for SessionListView while any session is `.running`,
    /// so completed sessions immediately clear their Running badge and stop ticking.
    func refreshSessionsSilently() async {
        guard !isLoadingSessions, !polling, !isConnecting else { return }
        let current = client
        polling = true
        defer { if current === client { polling = false } }
        await updateSessionList(archived: false) { client in
            try await client.listSessions(limit: 80, maxAgeDays: effectiveMaxAgeDays)
        }
    }

    func loadArchivedSessions() async {
        await updateSessionList(archived: true) { client in
            try await client.listSessions(limit: 160, includeArchived: true, maxAgeDays: 0)
        }
    }

    func updateSessionList(archived: Bool, fetch: (AgentClient) async throws -> [AgentSession]) async {
        guard connectionState.isConnected, let hostID = activeHost?.id else { return }
        let client = self.client
        if archived { archiveRevision += 1 } else { listRevision += 1 }
        let revision = archived ? archiveRevision : listRevision
        func stillCurrent() -> Bool {
            self.client === client && activeHost?.id == hostID
                && revision == (archived ? archiveRevision : listRevision)
        }
        if archived { isLoadingArchived = true }
        defer { if archived, stillCurrent() { isLoadingArchived = false } }
        do {
            let list = try await fetch(client)
            guard stillCurrent(), !Task.isCancelled else { return }
            if archived {
                archivedSessions = list.filter(\.archived)
            } else {
                recordList(list, hostID: hostID)
            }
        } catch {
            guard stillCurrent(), !Task.isCancelled else { return }
            if !archived {
                if isMonitored { connectionState = .failed(error.localizedDescription) }
                return
            }
            alertMessage = "Failed to load archived sessions: \(error.localizedDescription)"
        }
    }

    /// Keep the old directory visible until the bound host confirms the exact move.
    func moveSession(_ session: AgentSession, to destination: String, on hostID: UUID) async throws {
        let client = self.client
        try await performMove(session, to: destination, on: hostID) {
            try await client.moveSession(session, to: destination)
        }
    }

    func performMove(_ original: AgentSession, to destination: String, on hostID: UUID,
                     request: () async throws -> AgentSession) async throws {
        let client = self.client
        guard hostID == hostBinding, activeHost?.id == hostID, !retired,
              connectionState.isConnected, isNetworkAvailable else { throw AgentClientError.notConnected }
        let key = original.sessionListID
        let source = activeSession?.sessionListID == key ? activeSession : sessions.first { $0.sessionListID == key }
        guard let source, source.cwd == original.cwd, source.moveRestriction == nil,
              !destination.isEmpty, destination != source.cwd else {
            throw AgentClientError.rpcError("会话状态或目录已变化，请刷新后再试。")
        }
        let result = try await request()
        guard self.client === client, activeHost?.id == hostID, !retired,
              result.sessionListID == key, result.cwd == destination else {
            throw AgentClientError.rpcError("无法确认目标目录，请重新连接原主机并刷新列表。")
        }
        listRevision += 1
        if let index = sessions.firstIndex(where: { $0.sessionListID == key }) {
            sessions[index].cwd = result.cwd
        }
        if activeSession?.sessionListID == key { activeSession?.cwd = result.cwd }
        cachedSessionsByHost[hostID] = sessions
        if !workspaces.contains(result.cwd) { workspaces.insert(result.cwd, at: 0) }
        onListSync?()
    }

    // MARK: - Workspace archive

    private func canArchiveWorkspace(on hostID: UUID) -> Bool {
        hostBinding == hostID && activeHost?.id == hostID && !retired
            && connectionState.isConnected && isNetworkAvailable
    }

    func previewWorkspaceArchive(cwd: String, on hostID: UUID) async throws -> WorkspaceArchivePreview {
        let client = self.client
        guard canArchiveWorkspace(on: hostID) else { throw TaskReviewError.offline }
        guard !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentClientError.rpcError("未指定工作目录，无法整组归档。")
        }
        let preview = try await client.previewWorkspaceArchive(cwd: cwd)
        try Task.checkCancellation()
        guard self.client === client, canArchiveWorkspace(on: hostID), preview.matches(cwd) else {
            throw AgentClientError.rpcError("无法核对工作目录或会话，请刷新后重试。")
        }
        return preview
    }

    func applyWorkspaceArchive(cwd: String, targets: [WorkspaceArchiveTarget],
                               archived: Bool, on hostID: UUID) async -> WorkspaceArchiveResult {
        let client = self.client
        return await performWorkspaceArchive(cwd: cwd, targets: targets, archived: archived, on: hostID) { batch in
            try await client.applyWorkspaceArchive(cwd: cwd, targets: batch, archived: archived)
        }
    }

    /// Only server-confirmed changes can be undone. A lost response does not tell
    /// us whether the host wrote the current batch, so stop and never replay it.
    func performWorkspaceArchive(cwd: String, targets: [WorkspaceArchiveTarget], archived: Bool, on hostID: UUID,
                                 request: ([WorkspaceArchiveTarget]) async throws -> WorkspaceArchiveReceipt)
        async -> WorkspaceArchiveResult {
        guard !applyingWorkspaceArchive, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              WorkspaceArchiveTarget.valid(targets) else {
            return WorkspaceArchiveResult(changed: [], skipped: 0, failed: targets.count, uncertain: 0)
        }
        applyingWorkspaceArchive = true
        defer { applyingWorkspaceArchive = false }
        let client = self.client
        var confirmed = [WorkspaceArchiveTarget]()
        var skipped = 0, failed = 0
        var remaining = targets[...]
        while !remaining.isEmpty {
            guard !Task.isCancelled, self.client === client, canArchiveWorkspace(on: hostID) else { break }
            let batch = Array(remaining.prefix(16))
            guard let reply = try? await request(batch),
                  self.client === client, canArchiveWorkspace(on: hostID),
                  reply.matches(cwd: cwd, archived: archived, batch: batch) else { break }
            confirmed.append(contentsOf: reply.changed)
            skipped += reply.skipped
            failed += reply.failed
            remaining = remaining.dropFirst(batch.count)
            if !reply.changed.isEmpty { reconcileWorkspaceArchive(reply, hostID: hostID) }
        }
        return WorkspaceArchiveResult(changed: confirmed, skipped: skipped, failed: failed, uncertain: remaining.count)
    }

    private func reconcileWorkspaceArchive(_ reply: WorkspaceArchiveReceipt, hostID: UUID) {
        // Discard both kinds of in-flight list reads, without announcing a fresh
        // host snapshot or generating completion notifications for moved rows.
        listRevision += 1
        archiveRevision += 1
        isLoadingArchived = false
        let keys = Set(reply.changed)
        func matches(_ row: AgentSession) -> Bool {
            row.cwd.utf8.elementsEqual(reply.cwd.utf8)
                && keys.contains(WorkspaceArchiveTarget(agent: row.agent, sessionID: row.id))
        }
        let from = reply.archived ? sessions : archivedSessions
        let to = reply.archived ? archivedSessions : sessions
        var seen = Set(to.map(\.sessionListID))
        let moved = from.filter { matches($0) && seen.insert($0.sessionListID).inserted }.map { row in
            var updated = row
            updated.archived = reply.archived
            return updated
        }
        let destination = (to + moved).sorted { $0.updatedAtMs > $1.updatedAtMs }
        if reply.archived {
            sessions.removeAll { matches($0) }
            archivedSessions = destination
        } else {
            archivedSessions.removeAll { matches($0) }
            sessions = destination
        }
        if let current = activeSession, matches(current) { activeSession?.archived = reply.archived }
        if let recent = recentlyArchivedSession, matches(recent) { recentlyArchivedSession = nil }
        cachedSessionsByHost[hostID] = sessions
    }

    @discardableResult
    func setSessionArchived(_ session: AgentSession, archived: Bool) async -> Bool {
        let client = self.client
        var updated = session
        updated.archived = archived

        // Optimistic UI update so archive / restore feels instantaneous.
        if archived {
            updated.status = .idle
            updated.queuedCount = 0
            sessions.removeAll { $0.id == session.id && $0.agent == session.agent }
            archivedSessions.removeAll { $0.id == session.id && $0.agent == session.agent }
            archivedSessions.insert(updated, at: 0)
            recentlyArchivedSession = updated
            if activeSession?.id == session.id && activeSession?.agent == session.agent {
                queuedPrompts = []
                clearStreaming()
            }
        } else {
            archivedSessions.removeAll { $0.id == session.id && $0.agent == session.agent }
            if !sessions.contains(where: { $0.id == session.id && $0.agent == session.agent }) {
                sessions.append(updated)
                sessions.sort { $0.updatedAtMs > $1.updatedAtMs }
            } else {
                updateSessionInList(updated)
            }
            if recentlyArchivedSession?.id == session.id && recentlyArchivedSession?.agent == session.agent {
                recentlyArchivedSession = nil
            }
        }
        if activeSession?.id == session.id && activeSession?.agent == session.agent {
            activeSession = updated
        }

        do {
            _ = try await client.setSessionArchived(
                agent: session.agent,
                sessionId: session.id,
                archived: archived
            )
            guard self.client === client else { return false }
            if let hid = activeHost?.id {
                cachedSessionsByHost[hid] = sessions
            }
            Haptics.notify(.success)
            if archived {
                let capturedId = session.id
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 6_500_000_000)
                    if let self, self.client === client, self.recentlyArchivedSession?.id == capturedId,
                       self.recentlyArchivedSession?.agent == session.agent {
                        self.recentlyArchivedSession = nil
                    }
                }
            }
            return true
        } catch {
            guard self.client === client else { return false }
            // Revert optimistic state on failure.
            if archived {
                archivedSessions.removeAll { $0.id == session.id && $0.agent == session.agent }
                sessions.append(session)
                sessions.sort { $0.updatedAtMs > $1.updatedAtMs }
                if recentlyArchivedSession?.id == session.id {
                    recentlyArchivedSession = nil
                }
            } else {
                sessions.removeAll { $0.id == session.id && $0.agent == session.agent }
                archivedSessions.insert(session, at: 0)
            }
            if activeSession?.id == session.id && activeSession?.agent == session.agent {
                activeSession = session
            }
            alertMessage = "Failed to \(archived ? "archive" : "restore") session: \(error.localizedDescription)"
            Haptics.notify(.error)
            return false
        }
    }

    func readRemoteFile(
        path: String,
        startLine: Int? = nil,
        endLine: Int? = nil,
        maxBytes: Int = 512 * 1024,
        thumbnailMaxPx: Int? = nil
    ) async throws -> FileReadResult {
        try await client.readFile(
            path: path,
            startLine: startLine,
            endLine: endLine,
            maxBytes: maxBytes,
            thumbnailMaxPx: thumbnailMaxPx
        )
    }

    func readRemoteFileChunk(
        path: String,
        offset: UInt64,
        length: Int = 512 * 1024
    ) async throws -> FileChunkResult {
        try await client.readFileChunk(path: path, offset: offset, length: length)
    }

    func fetchGitStatus(cwd: String) async throws -> GitStatusResult {
        try await client.gitStatus(cwd: cwd)
    }

    func fetchGitDiff(
        cwd: String,
        path: String? = nil,
        staged: Bool = false,
        commit: String? = nil
    ) async throws -> GitDiffResult {
        try await client.gitDiff(cwd: cwd, path: path, staged: staged, commit: commit)
    }

    /// Loads & caches a remote host image. When `thumbnailMaxPx` is set, asks the host for a fast
    /// server-cached JPEG thumbnail (~30 KB instead of 3 MB PNGs) while keeping full-res cached separately.
    func fetchRemoteImage(path: String, thumbnailMaxPx: Int? = nil) async throws -> UIImage {
        let hostScope = activeHost?.id.uuidString ?? "host"
        // If full-resolution is already cached in memory, return it immediately even for thumbnails.
        if let fullCached = RemoteMediaCache.shared.image(hostScope: hostScope, path: path, variant: "full") {
            return fullCached
        }
        let variant = thumbnailMaxPx.map { "thumb-\($0)" } ?? "full"
        if let cached = RemoteMediaCache.shared.image(hostScope: hostScope, path: path, variant: variant) {
            return cached
        }
        let client = self.client
        let res = try await client.readFile(path: path, thumbnailMaxPx: thumbnailMaxPx)
        guard self.client === client else { throw CancellationError() }
        if let b64 = res.dataBase64, let img = await ImageDownsampler.decode(base64: b64) {
            guard self.client === client else { throw CancellationError() }
            RemoteMediaCache.shared.store(image: img, hostScope: hostScope, path: path, variant: variant)
            return img
        }
        let localURL = try await downloadRemoteBinaryFile(
            path: path,
            preferredFilename: res.filename,
            expectedSize: res.sizeBytes,
            onProgress: { _, _ in }
        )
        guard self.client === client else { throw CancellationError() }
        guard let img = await ImageDownsampler.decode(url: localURL) else {
            throw AgentClientError.rpcError("Unable to decode image (\(res.filename)).")
        }
        RemoteMediaCache.shared.store(image: img, hostScope: hostScope, path: path, variant: "full")
        return img
    }

    /// Streams arbitrary-size binary media (videos, recordings, large images) over E2E chunks into
    /// a cached local temp file preserving its extension (required by AVPlayer).
    /// Chunk decoding and file writes run off the main actor; `onProgress` is called on it.
    /// `expectedSize` (the size reported by `file.read`) is part of the cache key, so an edited
    /// remote file isn't served stale.
    func downloadRemoteBinaryFile(
        path: String,
        preferredFilename: String? = nil,
        expectedSize: UInt64? = nil,
        onProgress: @escaping @MainActor (Int64, Int64) -> Void
    ) async throws -> URL {
        let hostScope = activeHost?.id.uuidString ?? "host"
        let ext = ((preferredFilename ?? path) as NSString).pathExtension.lowercased()
        let safeExt = ext.isEmpty ? "bin" : ext
        let cachedURL = RemoteMediaCache.shared.diskURL(hostScope: hostScope, path: path, ext: safeExt,
                                                        size: expectedSize)
        if let size = RemoteMediaCache.shared.cachedFileSize(cachedURL), size > 0 {
            onProgress(Int64(size), Int64(size))
            return cachedURL
        }

        let background = BackgroundTaskToken("moonshot.download")
        defer { background.end() }
        let partURL = cachedURL.appendingPathExtension("part-\(UUID().uuidString)")
        var succeeded = false
        defer {
            if !succeeded {
                try? FileManager.default.removeItem(at: partURL)
            }
        }

        let rpcClient = client
        try await ChunkedDownload.download(
            to: partURL,
            fetch: { offset, length in
                try await rpcClient.readFileChunk(path: path, offset: offset, length: length)
            },
            onChunk: { [weak self] received, total in
                guard let self, self.client === rpcClient else { throw CancellationError() }
                onProgress(received, total)
            }
        )
        guard client === rpcClient else { throw CancellationError() }
        try? FileManager.default.removeItem(at: cachedURL)
        try FileManager.default.moveItem(at: partURL, to: cachedURL)
        succeeded = true
        RemoteMediaCache.shared.trimDiskCacheInBackground()
        return cachedURL
    }

    func resolveSession(conversationId: String) -> AgentSession {
        if let existing = sessions.first(where: { $0.id == conversationId })
            ?? archivedSessions.first(where: { $0.id == conversationId })
        {
            return existing
        }
        return AgentSession(
            id: conversationId,
            agent: .agv,
            title: conversationId,
            preview: "",
            cwd: "",
            status: .idle,
            model: nil,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            messageCount: 0,
            controllable: runtimeInfo(for: .agv)?.controllable ?? false,
            controlHint: nil
        )
    }

    func resolveSubagentSession(agent: AgentKind, threadId: String, title: String, cwd: String) -> AgentSession {
        if let existing = sessions.first(where: { $0.id == threadId && $0.agent == agent })
            ?? archivedSessions.first(where: { $0.id == threadId && $0.agent == agent })
        {
            return existing
        }
        return AgentSession(
            id: threadId,
            agent: agent,
            title: title.isEmpty ? "Subagent \(String(threadId.prefix(8)))" : title,
            preview: "",
            cwd: cwd,
            status: .idle,
            model: nil,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            messageCount: 0,
            controllable: false,
            controlHint: "Subagent thread (read-only view)"
        )
    }

    func effectiveEffort(for session: AgentSession) -> String? {
        selectedEffortOverrides[modelKey(for: session)]
    }

    func setEffortOverride(_ effort: String?, for session: AgentSession) {
        let key = modelKey(for: session)
        if let effort, !effort.isEmpty {
            selectedEffortOverrides[key] = effort
        } else {
            selectedEffortOverrides.removeValue(forKey: key)
        }
    }

    func effectivePermissionMode(for session: AgentSession) -> String? {
        selectedPermissionModeOverrides[modelKey(for: session)]
    }

    func setPermissionModeOverride(_ mode: String?, for session: AgentSession) {
        let key = modelKey(for: session)
        if let mode, !mode.isEmpty {
            selectedPermissionModeOverrides[key] = mode
        } else {
            selectedPermissionModeOverrides.removeValue(forKey: key)
        }
    }

    // MARK: - Runtime Models & Quota Helpers

    func runtimeInfo(for agent: AgentKind) -> AgentRuntimeInfo? {
        hostOverview?.agents.first(where: { $0.agent == agent })
    }

    func availableModels(for agent: AgentKind) -> [AgentModelOption] {
        runtimeInfo(for: agent)?.availableModels ?? []
    }

    func modelKey(for session: AgentSession) -> String {
        "\(activeHost?.id.uuidString ?? "offline"):\(session.agent.rawValue):\(session.id)"
    }

    func effectiveModel(for session: AgentSession) -> String? {
        if let override = selectedModelOverrides[modelKey(for: session)], !override.isEmpty {
            return override
        }
        if let sessModel = session.model, !sessModel.isEmpty {
            return sessModel
        }
        return runtimeInfo(for: session.agent)?.defaultModel
    }

    func setModelOverride(_ model: String?, for session: AgentSession) {
        let key = modelKey(for: session)
        if let model, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            selectedModelOverrides[key] = model
            if var active = activeSession, active.id == session.id, active.agent == session.agent {
                active.model = model
                activeSession = active
                updateSessionInList(active)
            }
        } else {
            selectedModelOverrides.removeValue(forKey: key)
        }
    }

    // MARK: - Conversation Control

    private func isViewing(_ session: AgentSession, on client: AgentClient) -> Bool {
        self.client === client && activeSession?.agent == session.agent && activeSession?.id == session.id
    }

    private func applyDetail(_ detail: SessionDetail, requested session: AgentSession) {
        // Preserve changes confirmed while the transcript was in flight.
        var updated = detail.session
        if let active = activeSession, active.sessionListID == updated.sessionListID {
            if active.cwd != session.cwd { updated.cwd = active.cwd }
            if active.archived != session.archived { updated.archived = active.archived }
        }
        activeSession = updated
        entries = detail.entries
        cachedEntriesBySession[modelKey(for: detail.session)] = detail.entries
        applyQueuedPrompts(detail.queuedPrompts)
        pendingInteraction = detail.pendingInteraction
        liveFocus = detail.liveFocus
        taskSteps = detail.taskSteps
        conversationError = nil
        let more = detail.hasMore ?? (detail.entries.count >= loadedEntryLimit)
        hasReachedHistoryStart = !more || loadedEntryLimit >= 2000
        updateSessionInList(activeSession ?? detail.session)
    }

    private func resumeConversation(on client: AgentClient) async {
        guard self.client === client, let session = activeSession, !Task.isCancelled else { return }
        let detail = try? await client.getSession(
            agent: session.agent, sessionId: session.id, limit: loadedEntryLimit, subscribe: true
        )
        guard isViewing(session, on: client) else { return }
        if let detail { applyDetail(detail, requested: session) }
        if detail?.subscribed != true {
            try? await client.subscribe(agent: session.agent, sessionId: session.id)
            guard isViewing(session, on: client) else { return }
        }
        activeSubscribedKey = (session.agent, session.id)
    }

    func inspectTask(_ key: HostTaskID) async throws -> SessionDetail {
        guard canAccess(key) else { throw TaskReviewError.offline }
        let client = self.client
        let detail = try await client.getSession(agent: key.agent, sessionId: key.sessionID, limit: 150)
        guard client === self.client, canAccess(key), key.matches(detail.session),
              !detail.session.archived, !Task.isCancelled else { throw TaskReviewError.stale }
        return detail
    }

    private func canAccess(_ key: HostTaskID) -> Bool {
        guard !retired, connectionState.isConnected, hostBinding == key.hostID,
              let host = activeHost, host.id == key.hostID else { return false }
        return catalog?.hosts.contains { $0.id == host.id && $0.mode == host.mode && $0.pin == host.pin } == true
    }

    private var repliesInFlight = Set<HostTaskID>()

    func answerTask(_ key: HostTaskID, detail: SessionDetail, reply: String,
                    answers: [QuestionAnswer]? = nil) async throws -> SessionRunResult {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canAccess(key), key.matches(detail.session), detail.allowsTaskReply,
              repliesInFlight.insert(key).inserted else { throw TaskReviewError.stale }
        defer { repliesInFlight.remove(key) }
        let background = BackgroundTaskToken("moonshot.answer")
        defer { background.end() }
        let client = self.client
        // The server rechecks the exact request token at dispatch. Never retry a write on reconnect.
        let result = try await client.reply(to: detail, prompt: text, answers: answers)
        guard client === self.client, canAccess(key), result.sessionId == key.sessionID else {
            throw TaskReviewError.uncertain
        }
        if isViewing(detail.session, on: client) { await refreshActiveSession() }
        await refreshSessionsSilently()
        return result
    }

    func openSession(_ session: AgentSession, entryLimit: Int = 150) async {
        createdRoute = nil
        let client = self.client
        activeSession = session
        entries = cachedEntriesBySession[modelKey(for: session)] ?? []
        pendingInteraction = nil
        liveFocus = session.liveFocus
        taskSteps = []
        queuedPrompts = []
        loadedEntryLimit = min(2000, max(150, entryLimit))
        isLoadingEarlierEntries = false
        hasReachedHistoryStart = false
        clearStreaming()
        conversationError = nil
        isLoadingConversation = entries.isEmpty

        await unsubscribeActive()
        guard isViewing(session, on: client) else { return }
        do {
            let detail = try await client.getSession(
                agent: session.agent,
                sessionId: session.id,
                limit: loadedEntryLimit,
                subscribe: true
            )
            guard isViewing(session, on: client) else { return }
            applyDetail(detail, requested: session)
            if !detail.subscribed {
                try? await client.subscribe(agent: session.agent, sessionId: session.id)
                guard isViewing(session, on: client) else { return }
            }
            activeSubscribedKey = (session.agent, session.id)
            isLoadingConversation = false
        } catch {
            guard isViewing(session, on: client) else { return }
            isLoadingConversation = false
            conversationError = error.localizedDescription
        }
    }

    /// Expands the loaded transcript window backwards (150 -> 400 -> 1000 -> 2000) without losing scroll position.
    func loadEarlierEntries() async {
        guard let session = activeSession, !isLoadingEarlierEntries, !hasReachedHistoryStart else { return }
        let client = self.client
        let nextLimit: Int = {
            if loadedEntryLimit < 400 { return 400 }
            if loadedEntryLimit < 1000 { return 1000 }
            return 2000
        }()
        isLoadingEarlierEntries = true
        defer { if isViewing(session, on: client) { isLoadingEarlierEntries = false } }

        let oldCount = entries.count
        do {
            let detail = try await client.getSession(
                agent: session.agent,
                sessionId: session.id,
                limit: nextLimit
            )
            // Guard against switching sessions while the request was in flight.
            guard isViewing(session, on: client) else { return }
            loadedEntryLimit = nextLimit
            applyDetail(detail, requested: session)
            if detail.entries.count <= oldCount { hasReachedHistoryStart = true }
            Haptics.selection()
        } catch {
            guard isViewing(session, on: client) else { return }
            conversationError = error.localizedDescription
        }
    }

    func closeActiveSession() async {
        resetConversation()
        await unsubscribeActive()
    }

    private func resetConversation() {
        createdRoute = nil
        activeSession = nil
        entries = []
        pendingInteraction = nil
        liveFocus = nil
        taskSteps = []
        queuedPrompts = []
        loadedEntryLimit = 150
        isLoadingConversation = false
        isLoadingEarlierEntries = false
        hasReachedHistoryStart = false
        clearStreaming()
        conversationError = nil
    }

    // MARK: - Streaming text coalescing

    /// Accumulates a delta and publishes at most every `streamFlushInterval`,
    /// so a fast token stream doesn't re-render the whole conversation per token.
    /// A trailing flush is always scheduled, so the latest text is never lost.
    func appendStreamDelta(_ delta: String) {
        liveStream += delta
        guard streamFlushTask == nil else { return }
        let wait = Self.streamFlushInterval - (ProcessInfo.processInfo.systemUptime - lastStreamFlush)
        if wait <= 0 {
            flushStream()
            return
        }
        streamFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.streamFlushTask = nil
            self.flushStream()
        }
    }

    private func flushStream() {
        streamFlushTask?.cancel()
        streamFlushTask = nil
        lastStreamFlush = ProcessInfo.processInfo.systemUptime
        if streamingBuffer != liveStream { streamingBuffer = liveStream }
    }

    private func clearStreaming() {
        streamFlushTask?.cancel()
        streamFlushTask = nil
        liveStream = ""
        if !streamingBuffer.isEmpty { streamingBuffer = "" }
    }

    /// The complete in-progress text, including deltas not yet published.
    var pendingStreamText: String { liveStream.isEmpty ? streamingBuffer : liveStream }

    // MARK: - Memory pressure

    /// Drops transcript caches for sessions that aren't on screen. Drafts with
    /// unsent text are kept; only empty ones are released.
    func purgeCachesForMemoryPressure() {
        let activeKey = activeSession.map { modelKey(for: $0) }
        cachedEntriesBySession.removeAll { key, _ in key != activeKey }
        drafts.removeAll { _, draft in draft.empty && !draft.submitting }
    }

    var cachedTranscriptCount: Int { cachedEntriesBySession.count }

    private func unsubscribeActive() async {
        guard let (agent, sid) = activeSubscribedKey else { return }
        activeSubscribedKey = nil
        try? await client.unsubscribe(agent: agent, sessionId: sid)
    }

    /// Lightweight in-place refresh of the active conversation without tearing down subscription or flashing loaders.
    func refreshActiveSession() async {
        guard let session = activeSession else { return }
        let client = self.client
        do {
            let detail = try await client.getSession(
                agent: session.agent,
                sessionId: session.id,
                limit: loadedEntryLimit,
                subscribe: false
            )
            guard isViewing(session, on: client) else { return }
            applyDetail(detail, requested: session)
            Haptics.selection()
        } catch {
            guard isViewing(session, on: client) else { return }
            conversationError = error.localizedDescription
        }
    }

    private var drafts = LRUCache<String, ConversationDraft>(capacity: AppStore.sessionCacheCapacity)

    func draft(for session: AgentSession) -> ConversationDraft {
        let key = modelKey(for: session)
        if let draft = drafts.value(forKey: key) { return draft }
        drafts.removeAll { _, draft in draft.empty && !draft.submitting }
        let draft = ConversationDraft()
        // Never evict a draft that is mid-send.
        drafts.insert(draft, forKey: key) { !$0.submitting }
        return draft
    }

    @discardableResult
    func sendPrompt(
        _ prompt: String,
        model: String? = nil,
        queueIfBusy: Bool = true,
        attachments: [PendingAttachment] = []
    ) async -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!trimmed.isEmpty || !attachments.isEmpty), var session = activeSession else { return false }
        if let tooLarge = AttachmentLoader.budgetError(for: attachments) {
            conversationError = tooLarge
            return false
        }
        let background = BackgroundTaskToken("moonshot.send")
        defer { background.end() }
        let client = self.client
        conversationError = nil
        let isWaitingDesktop = session.status == .waitingInput && pendingInteraction?.requiresDesktop == true
        let originalStatus = session.status
        if !isWaitingDesktop {
            pendingInteraction = nil
        }

        let payloads = attachments.map { $0.toPayload() }
        let displayText: String = {
            guard !attachments.isEmpty else { return trimmed }
            let badges = attachments.map { "📎 `\($0.filename)` (\($0.sizeLabel))" }.joined(separator: "  ")
            return trimmed.isEmpty ? badges : "\(trimmed)\n\n\(badges)"
        }()

        let chosenModel = model ?? selectedModelOverrides[modelKey(for: session)]
        let chosenEffort = selectedEffortOverrides[modelKey(for: session)]
        let chosenMode = selectedPermissionModeOverrides[modelKey(for: session)]
        let willLikelyQueue = (queueIfBusy && session.status == .running)
            || (session.agent == .agv && isWaitingDesktop)
        let optimisticId = "local-optimistic-\(UUID().uuidString)"
        let optimisticQueueId = "local-queued-\(UUID().uuidString)"
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        if !willLikelyQueue {
            entries.append(
                TranscriptEntry(
                    id: optimisticId,
                    kind: .user,
                    text: displayText,
                    toolName: nil,
                    toolArgs: nil,
                    toolOutput: nil,
                    status: "sending",
                    timestampMs: nowMs,
                    model: chosenModel
                )
            )
            session.status = .running
            activeSession = session
            updateSessionInList(session)
        } else {
            // Immediately render an inline queued chat bubble so follow-up messages
            // feel instantaneous in the conversation timeline with zero send lag.
            queuedPrompts.append(
                QueuedPrompt(
                    id: optimisticQueueId,
                    prompt: displayText,
                    model: chosenModel,
                    createdAtMs: nowMs,
                    attachments: payloads,
                    source: session.agent.rawValue,
                    removable: false,
                    canSendNow: false
                )
            )
            session.queuedCount = queuedPrompts.count
            activeSession = session
            updateSessionInList(session)
        }

        do {
            let res = try await client.sendMessage(
                agent: session.agent,
                sessionId: session.id,
                prompt: trimmed,
                cwd: session.cwd,
                model: chosenModel,
                effort: chosenEffort,
                permissionMode: chosenMode,
                queueIfBusy: queueIfBusy,
                attachments: payloads
            )
            // Delivery was acknowledged even if navigation changed during the RPC.
            guard isViewing(session, on: client) else { return true }
            if res.queued {
                entries.removeAll { $0.id == optimisticId }
                queuedPrompts.removeAll { $0.id == optimisticQueueId }
                if let qid = res.queueId, !queuedPrompts.contains(where: { $0.id == qid }) {
                    queuedPrompts.append(
                        QueuedPrompt(
                            id: qid,
                            prompt: displayText,
                            model: chosenModel,
                            createdAtMs: nowMs,
                            attachments: payloads,
                            source: session.agent.rawValue,
                            removable: session.agent == .codex,
                            canSendNow: false
                        )
                    )
                }
                if var latest = activeSession, latest.id == session.id, latest.agent == session.agent {
                    if originalStatus == .waitingInput {
                        latest.status = .waitingInput
                    }
                    activeSession = latest
                    updateSessionInList(latest)
                }
                applyQueuedPrompts(queuedPrompts)
                Haptics.impact(.light)
            } else {
                queuedPrompts.removeAll { $0.id == optimisticQueueId }
                if let idx = entries.firstIndex(where: { $0.id == optimisticId }) {
                    let old = entries[idx]
                    entries[idx] = TranscriptEntry(
                        id: old.id,
                        kind: old.kind,
                        text: old.text,
                        toolName: old.toolName,
                        toolArgs: old.toolArgs,
                        toolOutput: old.toolOutput,
                        status: "sent",
                        timestampMs: old.timestampMs,
                        model: old.model
                    )
                } else if willLikelyQueue {
                    let normDisplay = Self.normalizePromptForMatch(displayText)
                    let alreadyLanded = entries.suffix(4).contains { e in
                        e.kind == .user && Self.normalizePromptForMatch(e.text) == normDisplay
                    }
                    if !alreadyLanded {
                        entries.append(
                            TranscriptEntry(
                                id: optimisticId,
                                kind: .user,
                                text: displayText,
                                toolName: nil,
                                toolArgs: nil,
                                toolOutput: nil,
                                status: "sent",
                                timestampMs: nowMs,
                                model: chosenModel
                            )
                        )
                    }
                }
                if var latest = activeSession, latest.id == session.id, latest.agent == session.agent {
                    latest.status = .running
                    activeSession = latest
                    updateSessionInList(latest)
                }
                applyQueuedPrompts(queuedPrompts)
            }
            return true
        } catch {
            guard isViewing(session, on: client) else { return false }
            entries.removeAll { $0.id == optimisticId }
            queuedPrompts.removeAll { $0.id == optimisticQueueId }
            if var latest = activeSession, latest.id == session.id, latest.agent == session.agent {
                latest.queuedCount = queuedPrompts.count
                if !willLikelyQueue {
                    latest.status = .error
                }
                activeSession = latest
                updateSessionInList(latest)
            }
            conversationError = error.localizedDescription
            return false
        }
    }

    func removeQueuedPrompt(_ item: QueuedPrompt) async {
        guard var session = activeSession else { return }
        let client = self.client
        queuedPrompts.removeAll { $0.id == item.id }
        session.queuedCount = queuedPrompts.count
        activeSession = session
        updateSessionInList(session)
        do {
            let updated = try await client.removeQueuedPrompt(
                agent: session.agent,
                sessionId: session.id,
                queueId: item.id
            )
            guard isViewing(session, on: client) else { return }
            queuedPrompts = updated
            session.queuedCount = updated.count
            activeSession = session
            updateSessionInList(session)
        } catch {
            guard isViewing(session, on: client) else { return }
            conversationError = error.localizedDescription
        }
    }

    func clearQueuedPrompts() async {
        guard var session = activeSession else { return }
        let client = self.client
        queuedPrompts = []
        session.queuedCount = 0
        activeSession = session
        updateSessionInList(session)
        do {
            try await client.clearQueue(agent: session.agent, sessionId: session.id)
        } catch {
            guard isViewing(session, on: client) else { return }
            conversationError = error.localizedDescription
        }
    }

    func sendQueuedPromptNow(_ item: QueuedPrompt) async {
        guard var session = activeSession else { return }
        let client = self.client
        queuedPrompts.removeAll { $0.id == item.id }
        session.queuedCount = queuedPrompts.count
        activeSession = session
        updateSessionInList(session)
        do {
            _ = try await client.sendQueuedNow(
                agent: session.agent,
                sessionId: session.id,
                queueId: item.id
            )
            guard isViewing(session, on: client) else { return }
            Haptics.impact(.medium)
        } catch {
            guard isViewing(session, on: client) else { return }
            conversationError = error.localizedDescription
        }
    }

    func createNewSession(
        agent: AgentKind,
        cwd: String,
        prompt: String,
        model: String? = nil,
        attachments: [PendingAttachment] = []
    ) async throws -> AgentSession {
        if let tooLarge = AttachmentLoader.budgetError(for: attachments) {
            throw AgentClientError.rpcError(tooLarge)
        }
        let client = self.client
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let payloads = attachments.map { $0.toPayload() }
        let displayText: String = {
            guard !attachments.isEmpty else { return trimmed }
            let badges = attachments.map { "📎 `\($0.filename)` (\($0.sizeLabel))" }.joined(separator: "  ")
            return trimmed.isEmpty ? badges : "\(trimmed)\n\n\(badges)"
        }()
        return try await performCreate(agent: agent, cwd: cwd, model: model,
                                       prompt: trimmed, displayText: displayText,
                                       filename: attachments.first?.filename) {
            try await client.createSession(agent: agent, cwd: cwd, prompt: trimmed,
                                           model: model, attachments: payloads)
        }
    }

    func performCreate(agent: AgentKind, cwd: String, model: String?, prompt trimmed: String,
                       displayText: String, filename: String? = nil,
                       request: () async throws -> SessionRunResult) async throws -> AgentSession {
        guard !creating, !retired, let hostID = hostBinding, activeHost?.id == hostID,
              connectionState.isConnected, isNetworkAvailable else { throw AgentClientError.notConnected }
        let client = self.client
        creating = true
        let background = BackgroundTaskToken("moonshot.create")
        defer { creating = false; earlyBindings.removeAll(); background.end() }
        let res: SessionRunResult
        do {
            res = try await request()
        } catch let AgentClientError.rpcError(message) {
            throw AgentClientError.rpcError(message)
        } catch {
            throw AgentClientError.rpcError("未能确认创建结果，请先刷新原主机的会话列表，避免重复发送。")
        }
        guard self.client === client, activeHost?.id == hostID, !retired, !res.sessionId.isEmpty else {
            throw AgentClientError.rpcError("主机连接已变化，请返回原主机查看新会话。")
        }
        let titleBase = trimmed.isEmpty ? (filename ?? "文件任务") : trimmed
        let placeholder = AgentSession(
            id: res.sessionId,
            agent: agent,
            title: String(titleBase.prefix(64)),
            preview: displayText,
            cwd: cwd,
            status: .running,
            model: model,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            messageCount: 1,
            controllable: true,
            controlHint: nil
        )
        listRevision += 1
        let key = placeholder.sessionListID
        if let (oldAgent, oldID) = activeSubscribedKey, oldAgent != agent || oldID != res.sessionId {
            Task { try? await client.unsubscribe(agent: oldAgent, sessionId: oldID) }
        }
        // The previous view may disappear after the new view has been pushed.
        // It must not close the just-created subscription.
        conversationOwner = nil
        resetConversation()
        createdRoute = key
        waitingForIndex[key] = Date().addingTimeInterval(60)
        sessions = [placeholder] + sessions.filter { $0.sessionListID != key }
        activeSession = placeholder
        if !cwd.isEmpty { WorkspaceDisclosure.expand(hostID: hostID, cwd: cwd) }
        if let model, !model.isEmpty {
            selectedModelOverrides[modelKey(for: placeholder)] = model
        }
        entries = [
            TranscriptEntry(
                id: "local-optimistic-\(res.runId)",
                kind: .user,
                text: displayText,
                toolName: nil,
                toolArgs: nil,
                toolOutput: nil,
                status: "sent",
                timestampMs: placeholder.updatedAtMs,
                model: model
            )
        ]
        clearStreaming()
        conversationError = nil
        activeSubscribedKey = (agent, res.sessionId)
        if placeholder.id == "pending-" + res.runId, let event = earlyBindings[res.runId], event.agent == agent {
            handleStreamEvent(event)
        }
        let created = activeSession ?? placeholder
        createdRoute = created.sessionListID
        cachedEntriesBySession[modelKey(for: created)] = entries
        cachedSessionsByHost[hostID] = sessions
        return created
    }

    func takeCreatedSession(for route: AgentSession) -> AgentSession? {
        guard createdRoute == route.sessionListID, let current = activeSession,
              current.agent == route.agent, activeHost?.id == hostBinding,
              (route.id == current.id || route.id.hasPrefix("pending-")) else { return nil }
        createdRoute = nil
        return current
    }

    func cancelActiveRun() async {
        guard let session = activeSession else { return }
        await cancelRun(for: session)
    }

    func cancelRun(for target: AgentSession) async {
        var session = target
        let client = self.client
        do {
            try await client.cancelRun(agent: session.agent, sessionId: session.id)
            guard self.client === client else { return }
            session.status = .idle
            if activeSession?.id == session.id && activeSession?.agent == session.agent {
                activeSession = session
                pendingInteraction = nil
                clearStreaming()
                conversationError = nil
            }
            updateSessionInList(session)
            Haptics.notify(.success)
        } catch {
            guard self.client === client else { return }
            Haptics.notify(.error)
            if activeSession?.id == session.id && activeSession?.agent == session.agent {
                conversationError = error.localizedDescription
            }
        }
    }

    // MARK: - Live Streaming Events

    private func handleStreamEvent(_ event: SessionStreamEvent) {
        if event.eventType == "session.bound" {
            let pendingId = event.runId.map { "pending-\($0)" }
            if let current = activeSession,
               current.agent == event.agent,
               current.id == pendingId
            {
                let rebound = AgentSession(
                    id: event.sessionId,
                    agent: current.agent,
                    title: current.title,
                    preview: current.preview,
                    cwd: current.cwd,
                    status: event.status ?? .running,
                    model: current.model,
                    updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                    messageCount: entries.count,
                    controllable: current.controllable,
                    controlHint: current.controlHint
                )
                listRevision += 1
                if let expiry = waitingForIndex.removeValue(forKey: current.sessionListID) {
                    waitingForIndex[rebound.sessionListID] = expiry
                }
                let old = modelKey(for: current), new = modelKey(for: rebound)
                if let model = selectedModelOverrides.removeValue(forKey: old) { selectedModelOverrides[new] = model }
                if let draft = drafts.removeValue(forKey: old) { drafts[new] = draft }
                cachedEntriesBySession[old] = nil
                cachedEntriesBySession[new] = entries
                sessions = [rebound] + sessions.filter {
                    $0.sessionListID != current.sessionListID && $0.sessionListID != rebound.sessionListID
                }
                activeSession = rebound
                activeSubscribedKey = (event.agent, event.sessionId)
                return
            }
            if creating, let run = event.runId, earlyBindings.count < 16 {
                earlyBindings[run] = event
            }
            if let pendingId,
               let idx = sessions.firstIndex(where: { $0.id == pendingId && $0.agent == event.agent })
            {
                let existing = sessions[idx]
                sessions[idx] = AgentSession(
                    id: event.sessionId,
                    agent: existing.agent,
                    title: existing.title,
                    preview: existing.preview,
                    cwd: existing.cwd,
                    status: event.status ?? existing.status,
                    model: existing.model,
                    updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                    messageCount: existing.messageCount,
                    controllable: existing.controllable,
                    controlHint: existing.controlHint
                )
                return
            }
        }

        if let status = event.status {
            if var sess = sessions.first(where: { $0.id == event.sessionId && $0.agent == event.agent }) {
                sess.status = status
                if let ctx = event.contextUsage {
                    sess.contextUsage = ctx
                }
                if let qp = event.queuedPrompts {
                    sess.queuedCount = qp.count
                }
                sess.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
                updateSessionInList(sess)
            } else if var archived = archivedSessions.first(where: { $0.id == event.sessionId && $0.agent == event.agent }) {
                archived.status = status
                if let qp = event.queuedPrompts {
                    archived.queuedCount = qp.count
                }
                updateSessionInList(archived)
            }
        }

        guard var current = activeSession,
              current.agent == event.agent,
              current.id == event.sessionId
        else {
            return
        }

        if let ctx = event.contextUsage {
            current.contextUsage = ctx
            activeSession = current
            updateSessionInList(current)
        }

        if event.eventType == "interaction.updated" {
            pendingInteraction = event.pendingInteraction
            if let st = event.status {
                current.status = st
                activeSession = current
                updateSessionInList(current)
            }
            return
        }

        if event.eventType == "progress.updated" {
            liveFocus = event.liveFocus
            if let steps = event.taskSteps {
                taskSteps = steps
            }
            current.liveFocus = event.liveFocus
            if let st = event.status {
                current.status = st
            }
            activeSession = current
            updateSessionInList(current)
            return
        }

        if event.eventType == "queue.updated", let qp = event.queuedPrompts {
            let incomingNorms = Set(qp.map { Self.normalizePromptForMatch($0.prompt) })
            let inFlightLocal = queuedPrompts.filter {
                $0.id.hasPrefix("local-queued-") && !incomingNorms.contains(Self.normalizePromptForMatch($0.prompt))
            }
            if let st = event.status {
                current.status = st
                activeSession = current
            }
            applyQueuedPrompts(qp + inFlightLocal)
            return
        }

        if let status = event.status {
            let prevStatus = current.status
            current.status = status
            activeSession = current
            if status == .waitingInput && pendingInteraction == nil && prevStatus != .waitingInput {
                let targetAgent = current.agent
                let targetId = current.id
                let limit = loadedEntryLimit
                Task { @MainActor [weak self, client] in
                    guard let self, self.client === client,
                          let detail = try? await client.getSession(agent: targetAgent, sessionId: targetId, limit: limit),
                          self.client === client,
                          self.activeSession?.id == targetId,
                          self.activeSession?.agent == targetAgent
                    else { return }
                    self.activeSession = detail.session
                    self.pendingInteraction = detail.pendingInteraction
                    self.updateSessionInList(detail.session)
                }
            } else if status != .waitingInput && pendingInteraction?.requiresDesktop == true {
                pendingInteraction = nil
            }
        }

        if let delta = event.deltaText, !delta.isEmpty {
            appendStreamDelta(delta)
        }

        if let entry = event.entry {
            if let inter = entry.interaction {
                pendingInteraction = inter
            } else if entry.kind == .user {
                pendingInteraction = nil
            }
            if entry.kind == .assistant {
                clearStreaming()
                conversationError = nil
            }
            let incomingTrim = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Replace matching optimistic or just-echoed user bubble instead of duplicating it.
            if entry.kind == .user,
               let dupIdx = entries.lastIndex(where: { existing in
                   guard existing.kind == .user else { return false }
                   let sameText = existing.text.trimmingCharacters(in: .whitespacesAndNewlines) == incomingTrim
                   guard sameText else { return false }
                   if existing.id.hasPrefix("local-optimistic-") {
                       return true
                   }
                   // Deduplicate `dispatch_send_now` synthetic UUID user bubble vs adapter transcript step.
                   if let t1 = existing.timestampMs, let t2 = entry.timestampMs {
                       return abs(t2 - t1) < 45_000
                   }
                   return false
               })
            {
                entries[dupIdx] = entry
            } else if let existingIdx = entries.firstIndex(where: { $0.id == entry.id }) {
                entries[existingIdx] = entry
            } else {
                entries.append(entry)
            }
            cachedEntriesBySession[modelKey(for: current)] = entries
            current.preview = String(entry.text.prefix(120))
            current.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            activeSession = current
            updateSessionInList(current)
            if entry.kind == .user {
                applyQueuedPrompts(queuedPrompts)
            }
        }

        if event.eventType == "completed" {
            Haptics.notify(.success)
            conversationError = nil
            let tail = pendingStreamText
            if !tail.isEmpty {
                entries.append(
                    TranscriptEntry(
                        id: UUID().uuidString,
                        kind: .assistant,
                        text: tail.trimmingCharacters(in: .whitespacesAndNewlines),
                        toolName: nil,
                        toolArgs: nil,
                        toolOutput: nil,
                        status: "completed",
                        timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
                        model: nil
                    )
                )
            }
            clearStreaming()
            current.status = .idle
            if pendingInteraction?.requiresDesktop == true {
                pendingInteraction = nil
            }
            activeSession = current
            updateSessionInList(current)
            applyQueuedPrompts(queuedPrompts)
        }

        if event.eventType == "error", let err = event.error {
            Haptics.notify(.error)
            conversationError = err
            current.status = .error
            activeSession = current
            updateSessionInList(current)
        }
    }

    private static func normalizePromptForMatch(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: "\n\n[Attached files saved on host:") {
            s = String(s[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let range = s.range(of: "\n\n📎 ") {
            s = String(s[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Reconciles server/local queue items against already-delivered user turns in `entries`
    /// so an already-sent message never lingers as a ghost queued bubble (even against older host agents).
    private static func reconcileQueuedPrompts(
        _ candidates: [QueuedPrompt],
        against entries: [TranscriptEntry]
    ) -> [QueuedPrompt] {
        guard !candidates.isEmpty else { return [] }
        let deliveredUsers: [(norm: String, ts: Int64?)] = entries
            .reversed()
            .filter { $0.kind == .user }
            .prefix(8)
            .compactMap { entry in
                let norm = normalizePromptForMatch(entry.text)
                return norm.isEmpty ? nil : (norm, entry.timestampMs)
            }

        var seenIds = Set<String>()
        var out: [QueuedPrompt] = []
        for item in candidates {
            guard seenIds.insert(item.id).inserted else { continue }
            let norm = normalizePromptForMatch(item.prompt)
            if !norm.isEmpty {
                let toleranceMs: Int64 = item.id.hasPrefix("local-queued-") ? 2_000 : 5_000
                let alreadyDelivered = deliveredUsers.contains { user in
                    guard user.norm == norm else { return false }
                    if let uts = user.ts {
                        return uts >= item.createdAtMs - toleranceMs
                    }
                    return !item.id.hasPrefix("local-queued-")
                }
                if alreadyDelivered { continue }
            }
            out.append(item)
        }
        return out
    }

    private func applyQueuedPrompts(_ candidates: [QueuedPrompt]) {
        let reconciled = Self.reconcileQueuedPrompts(candidates, against: entries)
        if queuedPrompts != reconciled {
            queuedPrompts = reconciled
        }
        if var current = activeSession, current.queuedCount != reconciled.count {
            current.queuedCount = reconciled.count
            activeSession = current
            updateSessionInList(current)
        }
    }

    private func updateSessionInList(_ updated: AgentSession) {
        if let idx = sessions.firstIndex(where: { $0.id == updated.id && $0.agent == updated.agent }) {
            sessions[idx] = updated
        }
        if let idx = archivedSessions.firstIndex(where: { $0.id == updated.id && $0.agent == updated.agent }) {
            archivedSessions[idx] = updated
        }
    }
}
