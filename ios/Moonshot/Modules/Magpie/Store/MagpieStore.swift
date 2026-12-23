import Foundation
import SwiftUI
import UserNotifications

@MainActor
final class MagpieStore: ObservableObject {
    static let resetNotificationCategory = "moonshot.magpie.reset"

    private let profilesKey = "moonshot.magpie.profiles.v1"
    private let activeIDKey = "moonshot.magpie.activeProfileID.v1"

    @Published var profiles: [MagpieGatewayProfile] = []
    @Published var activeProfileID: UUID?
    @Published var incomingInvite: MagpieConnectInvite?

    @Published var period: MagpieUsagePeriod = .today
    @Published var section: MagpieControlSection = .dashboard

    @Published var snapshot = MagpieDashboardSnapshot()
    @Published var isLoading = false
    @Published var isRefreshingQuotas = false
    @Published var errorMessage: String?
    @Published var actionNotice: String?

    @Published var testingProviders: Set<String> = []
    @Published var providerTests: [String: [MagpieProtocolTestResult]] = [:]
    @Published var busyProviderIDs: Set<String> = []
    @Published var busyKeyIDs: Set<String> = []

    @Published var newlyCreatedKeySecret: (name: String, secret: String)?
    @Published var activeSignIn: MagpieSignInSession?
    @Published var scheduledReminderIDs: Set<String> = []

    private let client = MagpieClient()

    var activeProfile: MagpieGatewayProfile? {
        if let id = activeProfileID, let found = profiles.first(where: { $0.id == id }) {
            return found
        }
        return profiles.first
    }

    var isConfigured: Bool {
        activeProfile != nil
    }

    struct WorkbenchQuotaChip: Identifiable, Equatable {
        let id: String
        let label: String
        let percent: Int
        let hasWarning: Bool
        let brand: AgentBrand?
    }

    var workbenchQuotaChips: [WorkbenchQuotaChip] {
        Array(
            snapshot.quotas.filter(\.hasLiveQuota).compactMap { entry -> WorkbenchQuotaChip? in
                guard let pct = entry.workbenchHeadlinePct else { return nil }
                let brand = MagpieQuotaStyle.agentBrand(for: entry)
                let base: String
                if brand == .antigravity {
                    base = "AGY \(entry.shortPlanBadge ?? "")".trimmingCharacters(in: .whitespaces)
                } else {
                    base = entry.serviceDisplayName
                }
                return WorkbenchQuotaChip(
                    id: entry.id,
                    label: base,
                    percent: pct,
                    hasWarning: entry.hasExhaustedWindow,
                    brand: brand
                )
            }
            .prefix(4)
        )
    }

    var workbenchSummary: String {
        guard let profile = activeProfile else {
            return "连接 Magpie 网关，实时监控额度与渠道"
        }
        if isLoading && snapshot.updatedAt == nil {
            return "\(profile.name) · 正在同步状态…"
        }
        if let err = errorMessage, snapshot.updatedAt == nil {
            return "\(profile.name) · \(err)"
        }
        let enabledProviders = snapshot.providers.filter(\.isEnabled).count
        let totalProviders = snapshot.providers.count
        let modelsCount = snapshot.gateway?.models ?? snapshot.providers.reduce(0) { $0 + $1.exposed }
        let calls = snapshot.usage.calls
        let liveQuotaCount = snapshot.quotas.filter(\.hasLiveQuota).count
        if totalProviders > 0 {
            if liveQuotaCount > 0 {
                return "\(enabledProviders)/\(totalProviders) 渠道 · \(modelsCount) 模型 · \(liveQuotaCount) 订阅额度 · 今日 \(calls) 次"
            }
            return "\(enabledProviders)/\(totalProviders) 渠道 · \(modelsCount) 模型 · 今日 \(calls) 次调用"
        }
        return "\(profile.name) · \(profile.endpointSummary)"
    }

    init(loadSaved: Bool = true) {
        guard loadSaved else { return }
        loadProfiles()
    }

    // MARK: - Profile Persistence

    private func loadProfiles() {
        if let data = UserDefaults.standard.data(forKey: profilesKey),
           let decoded = try? JSONDecoder().decode([MagpieGatewayProfile].self, from: data)
        {
            profiles = decoded
        }
        if let rawID = UserDefaults.standard.string(forKey: activeIDKey),
           let uuid = UUID(uuidString: rawID),
           profiles.contains(where: { $0.id == uuid })
        {
            activeProfileID = uuid
        } else {
            activeProfileID = profiles.first?.id
        }
    }

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: profilesKey)
        }
        if let activeProfileID {
            UserDefaults.standard.set(activeProfileID.uuidString, forKey: activeIDKey)
        } else {
            UserDefaults.standard.removeObject(forKey: activeIDKey)
        }
    }

    @discardableResult
    func saveProfile(
        name: String,
        baseURL: String,
        apiKey: String,
        useMTLS: Bool,
        fallbackPort: Int? = 8443
    ) throws -> MagpieGatewayProfile {
        let normalized = MagpieGatewayProfile.normalizeBaseURL(baseURL)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleanName.isEmpty ? (URL(string: normalized)?.host ?? "Magpie") : cleanName
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let profile: MagpieGatewayProfile
        if let idx = profiles.firstIndex(where: { $0.baseURL.caseInsensitiveCompare(normalized) == .orderedSame }) {
            var updated = profiles[idx]
            updated.name = finalName
            updated.useMTLS = useMTLS
            updated.fallbackPort = fallbackPort
            profiles[idx] = updated
            profile = updated
        } else {
            let created = MagpieGatewayProfile(
                name: finalName,
                baseURL: normalized,
                useMTLS: useMTLS,
                fallbackPort: fallbackPort
            )
            profiles.insert(created, at: 0)
            profile = created
        }

        try MagpieKeychain.shared.saveKey(cleanKey, for: profile.id)
        activeProfileID = profile.id
        persistProfiles()
        errorMessage = nil
        return profile
    }

    func acceptInvite(_ invite: MagpieConnectInvite) async {
        do {
            _ = try saveProfile(
                name: invite.name,
                baseURL: invite.baseURL,
                apiKey: invite.apiKey,
                useMTLS: invite.useMTLS,
                fallbackPort: invite.fallbackPort
            )
            incomingInvite = nil
            await refreshAll()
        } catch {
            errorMessage = "保存配置失败：\(error.localizedDescription)"
        }
    }

    func selectProfile(_ id: UUID) async {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
        persistProfiles()
        snapshot = MagpieDashboardSnapshot()
        providerTests = [:]
        errorMessage = nil
        await refreshAll()
    }

    func removeProfile(_ profile: MagpieGatewayProfile) {
        MagpieKeychain.shared.deleteKey(for: profile.id)
        profiles.removeAll { $0.id == profile.id }
        if activeProfileID == profile.id {
            activeProfileID = profiles.first?.id
            snapshot = MagpieDashboardSnapshot()
            providerTests = [:]
        }
        persistProfiles()
    }

    private func credentials() throws -> (MagpieGatewayProfile, String) {
        guard let profile = activeProfile else {
            throw MagpieClientError.invalidEndpoint
        }
        guard let key = MagpieKeychain.shared.loadKey(for: profile.id), !key.isEmpty else {
            throw MagpieClientError.missingAPIKey
        }
        return (profile, key)
    }

    // MARK: - Full Dashboard Sync

    func refreshAll(silent: Bool = false) async {
        guard let (profile, key) = try? credentials() else {
            if activeProfile != nil {
                errorMessage = MagpieClientError.missingAPIKey.errorDescription
            }
            return
        }
        if !silent { isLoading = true }
        defer { if !silent { isLoading = false } }

        let start = Date()
        let selectedPeriod = period

        do {
            async let providersTask = client.fetchProviders(profile: profile, apiKey: key)
            async let quotasTask = client.fetchQuotas(profile: profile, apiKey: key, keptOnly: true)
            async let accountsTask = client.fetchAccounts(profile: profile, apiKey: key)
            async let usageTask = client.fetchUsage(profile: profile, apiKey: key, period: selectedPeriod)
            async let requestsTask = client.fetchRequests(profile: profile, apiKey: key, period: selectedPeriod, limit: 50)
            async let groupsTask = client.fetchRoutingGroups(profile: profile, apiKey: key)
            async let keysTask = client.fetchGatewayKeys(profile: profile, apiKey: key)

            let providersResp = try await providersTask
            let quotas = (try? await quotasTask) ?? snapshot.quotas
            let accounts = (try? await accountsTask) ?? snapshot.accounts
            let usage = (try? await usageTask) ?? snapshot.usage
            let reqs = (try? await requestsTask) ?? MagpieRequestsResponse(total: snapshot.totalRequests, rows: snapshot.requests)
            let groups = (try? await groupsTask) ?? snapshot.routingGroups
            let keys = (try? await keysTask) ?? snapshot.gatewayKeys

            let elapsed = max(1, Int(Date().timeIntervalSince(start) * 1000))
            snapshot = MagpieDashboardSnapshot(
                quotas: quotas,
                accounts: accounts,
                usage: usage,
                requests: reqs.rows,
                totalRequests: reqs.total,
                providers: providersResp.providers,
                plugins: providersResp.plugins,
                gateway: providersResp.gateway,
                routingGroups: groups,
                gatewayKeys: keys,
                latencyMs: elapsed,
                updatedAt: Date()
            )
            errorMessage = nil

            if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
                profiles[idx].lastConnectedAt = Date()
                persistProfiles()
            }
            await syncScheduledResetReminders()
            refreshLiveQuotasIfStale(profile: profile, key: key, keptQuotas: quotas)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// `kept=1` only returns what the gateway still holds in memory, and `readWhenAsked`
    /// providers (such as Antigravity) stay `readDeferred` until queried by `?provider=`.
    /// Pull a live read in the background whenever the kept view shrank, is old, or holds stale/deferred cards.
    private var lastLiveQuotaFetch: [UUID: Date] = [:]
    private var liveQuotaTask: Task<Void, Never>?

    private func refreshLiveQuotasIfStale(profile: MagpieGatewayProfile, key: String, keptQuotas: [MagpieQuotaEntry]) {
        let keptCount = keptQuotas.count
        let last = lastLiveQuotaFetch[profile.id]
        let stale = last.map { Date().timeIntervalSince($0) > 10 * 60 } ?? true
        let shrank = keptCount < maxKnownQuotaCount[profile.id, default: 0]
        let deferredProviders = Array(
            Set(keptQuotas.filter { $0.needsTargetedRefresh || $0.isStaleReading() }.map(\.provider))
        )
        let hasStaleDeferred = keptQuotas.contains { $0.isStaleReading(maxAge: 20 * 60) }
        guard (stale || shrank || hasStaleDeferred), liveQuotaTask == nil else { return }
        liveQuotaTask = Task { [weak self] in
            defer { self?.liveQuotaTask = nil }
            guard let self else { return }
            guard let live = try? await self.client.refreshQuotas(
                profile: profile,
                apiKey: key,
                deferredProviders: deferredProviders
            ) else { return }
            guard self.activeProfileID == profile.id else { return }
            self.lastLiveQuotaFetch[profile.id] = Date()
            self.maxKnownQuotaCount[profile.id] = max(self.maxKnownQuotaCount[profile.id, default: 0], live.count)
            if !live.isEmpty {
                self.snapshot.quotas = live
                await self.syncScheduledResetReminders()
            }
        }
        maxKnownQuotaCount[profile.id] = max(maxKnownQuotaCount[profile.id, default: 0], keptCount)
    }

    private var maxKnownQuotaCount: [UUID: Int] = [:]

    func refreshQuotaProvider(_ provider: String) async {
        guard let (profile, key) = try? credentials() else { return }
        isRefreshingQuotas = true
        defer { isRefreshingQuotas = false }
        do {
            _ = try await client.refreshProviderQuota(profile: profile, apiKey: key, provider: provider)
            snapshot.quotas = try await client.fetchQuotas(profile: profile, apiKey: key, keptOnly: false)
            snapshot.updatedAt = Date()
            lastLiveQuotaFetch[profile.id] = Date()
            await syncScheduledResetReminders()
            actionNotice = "额度已实时刷新"
            Haptics.notify(.success)
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    func changePeriod(_ newPeriod: MagpieUsagePeriod) async {
        guard period != newPeriod else { return }
        period = newPeriod
        guard let (profile, key) = try? credentials() else { return }
        do {
            async let usageTask = client.fetchUsage(profile: profile, apiKey: key, period: newPeriod)
            async let requestsTask = client.fetchRequests(profile: profile, apiKey: key, period: newPeriod, limit: 50)
            let (usage, reqs) = try await (usageTask, requestsTask)
            snapshot.usage = usage
            snapshot.requests = reqs.rows
            snapshot.totalRequests = reqs.total
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func forceRefreshQuotas() async {
        guard let (profile, key) = try? credentials() else { return }
        isRefreshingQuotas = true
        defer { isRefreshingQuotas = false }
        let deferred = Array(
            Set(snapshot.quotas.filter { $0.needsTargetedRefresh || $0.isStaleReading() }.map(\.provider))
        )
        do {
            snapshot.quotas = try await client.refreshQuotas(
                profile: profile,
                apiKey: key,
                deferredProviders: deferred
            )
            snapshot.accounts = (try? await client.fetchAccounts(profile: profile, apiKey: key)) ?? snapshot.accounts
            snapshot.updatedAt = Date()
            lastLiveQuotaFetch[profile.id] = Date()
            await syncScheduledResetReminders()
            actionNotice = "额度已刷新"
            Haptics.notify(.success)
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    // MARK: - Provider Control Actions

    func toggleProvider(_ provider: MagpieProviderItem) async {
        guard let (profile, key) = try? credentials() else { return }
        busyProviderIDs.insert(provider.id)
        defer { busyProviderIDs.remove(provider.id) }
        do {
            let resp = try await client.setProviderEnabled(
                profile: profile,
                apiKey: key,
                providerID: provider.id,
                enabled: !provider.isEnabled
            )
            snapshot.providers = resp.providers
            snapshot.plugins = resp.plugins
            snapshot.gateway = resp.gateway ?? snapshot.gateway
            Haptics.selection()
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    func testProvider(_ provider: MagpieProviderItem) async {
        guard let (profile, key) = try? credentials() else { return }
        testingProviders.insert(provider.id)
        defer { testingProviders.remove(provider.id) }
        do {
            let results = try await client.testProvider(profile: profile, apiKey: key, providerID: provider.id)
            providerTests[provider.id] = results
            let okCount = results.filter(\.ok).count
            Haptics.notify(okCount > 0 ? .success : .warning)
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    func refreshProviderModels(_ provider: MagpieProviderItem) async {
        guard let (profile, key) = try? credentials() else { return }
        busyProviderIDs.insert(provider.id)
        defer { busyProviderIDs.remove(provider.id) }
        do {
            let resp = try await client.refreshProviderModels(profile: profile, apiKey: key, providerID: provider.id)
            snapshot.providers = resp.providers
            snapshot.gateway = resp.gateway ?? snapshot.gateway
            actionNotice = "已刷新 \(provider.name) 模型列表"
            Haptics.notify(.success)
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    func updateProviderRouting(_ provider: MagpieProviderItem, routing: String) async {
        guard let (profile, key) = try? credentials() else { return }
        busyProviderIDs.insert(provider.id)
        defer { busyProviderIDs.remove(provider.id) }
        do {
            let resp = try await client.setProviderRouting(
                profile: profile,
                apiKey: key,
                providerID: provider.id,
                routing: routing
            )
            snapshot.providers = resp.providers
            Haptics.selection()
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    // MARK: - Routing Groups Control Actions

    func toggleRoutingGroup(_ group: MagpieRoutingGroup) async {
        guard let (profile, key) = try? credentials() else { return }
        do {
            snapshot.routingGroups = try await client.setRoutingGroupEnabled(
                profile: profile,
                apiKey: key,
                groupID: group.id,
                enabled: !group.isEnabled
            )
            Haptics.selection()
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    // MARK: - Gateway Keys Control Actions

    func createGatewayKey(name: String) async {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let (profile, key) = try? credentials() else { return }
        do {
            let resp = try await client.addGatewayKey(profile: profile, apiKey: key, name: clean)
            snapshot.gatewayKeys = resp.keys
            if let secret = resp.secret, !secret.isEmpty {
                newlyCreatedKeySecret = (clean, secret)
            }
            Haptics.notify(.success)
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    func toggleGatewayKey(_ item: MagpieGatewayKeyItem) async {
        guard let (profile, key) = try? credentials() else { return }
        busyKeyIDs.insert(item.id)
        defer { busyKeyIDs.remove(item.id) }
        do {
            snapshot.gatewayKeys = try await client.setGatewayKeyEnabled(
                profile: profile,
                apiKey: key,
                keyID: item.id,
                enabled: !item.isEnabled
            )
            Haptics.selection()
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    func deleteGatewayKey(_ item: MagpieGatewayKeyItem) async {
        guard let (profile, key) = try? credentials() else { return }
        busyKeyIDs.insert(item.id)
        defer { busyKeyIDs.remove(item.id) }
        do {
            snapshot.gatewayKeys = try await client.removeGatewayKey(profile: profile, apiKey: key, keyID: item.id)
            Haptics.notify(.success)
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    // MARK: - Remote OAuth Sign-In

    func startSignIn(agent: String) async {
        guard let (profile, key) = try? credentials() else { return }
        do {
            activeSignIn = try await client.startSignIn(profile: profile, apiKey: key, agent: agent)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func pollActiveSignIn() async {
        guard let current = activeSignIn, let (profile, key) = try? credentials() else { return }
        do {
            let updated = try await client.pollSignIn(profile: profile, apiKey: key, sessionID: current.id)
            activeSignIn = updated
            if updated.state == "done" || updated.state == "ok" || updated.state == "signed_in" {
                await refreshAll(silent: true)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func submitSignInCallback(_ callbackURL: String) async {
        guard let current = activeSignIn, let (profile, key) = try? credentials() else { return }
        do {
            let updated = try await client.submitSignInCallback(
                profile: profile,
                apiKey: key,
                sessionID: current.id,
                callbackURL: callbackURL.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            activeSignIn = updated
            await refreshAll(silent: true)
            Haptics.notify(.success)
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    func cancelActiveSignIn() async {
        guard let current = activeSignIn, let (profile, key) = try? credentials() else {
            activeSignIn = nil
            return
        }
        try? await client.cancelSignIn(profile: profile, apiKey: key, sessionID: current.id)
        activeSignIn = nil
    }

    // MARK: - Reset-Before-Expiry Local Reminders

    func syncScheduledResetReminders() async {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        let ids = requests
            .filter { $0.content.categoryIdentifier == Self.resetNotificationCategory }
            .map(\.identifier)
        scheduledReminderIDs = Set(ids)
    }

    func toggleResetReminder(for item: MagpieResetQueueItem) async {
        let center = UNUserNotificationCenter.current()
        let notifID = item.notificationIdentifier

        if scheduledReminderIDs.contains(notifID) {
            center.removePendingNotificationRequests(withIdentifiers: [notifID])
            scheduledReminderIDs.remove(notifID)
            actionNotice = "已取消 \(item.displayTitle) 的重置前提醒。"
            Haptics.selection()
            return
        }

        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            guard granted else {
                errorMessage = "系统未开启 Moonshot 通知权限，请在系统设置中允许通知。"
                Haptics.notify(.warning)
                return
            }

            let fireDate = max(
                Date().addingTimeInterval(60),
                item.pace.resetDate.addingTimeInterval(-item.pace.reminderLeadSeconds)
            )
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)

            let content = UNMutableNotificationContent()
            content.title = "⏰ 额度即将重置 · \(item.displayTitle)"
            content.body = "\(item.windowLabel) 将于 \(MagpieFormat.exactResetClock(item.pace.resetDate)) 重置，当前还剩 \(item.remainingPct)%（\(item.pace.burnHint)），趁早用完别浪费！"
            content.sound = .default
            content.categoryIdentifier = Self.resetNotificationCategory

            let req = UNNotificationRequest(identifier: notifID, content: content, trigger: trigger)
            try await center.add(req)
            scheduledReminderIDs.insert(notifID)
            actionNotice = "已设置提醒：\(MagpieFormat.exactResetClock(fireDate)) 提醒你清仓 \(item.displayTitle)。"
            Haptics.notify(.success)
        } catch {
            errorMessage = "设置提醒失败：\(error.localizedDescription)"
            Haptics.notify(.error)
        }
    }
}
