import Foundation
import SwiftUI
import UserNotifications

@MainActor
final class RadarStore: ObservableObject {
    static let notificationCategory = "moonshot.radar.briefing"

    private let lastReadKey = "moonshot.radar.lastReadEditionID.v1"
    private let lastNotifiedKey = "moonshot.radar.lastNotifiedEditionID.v1"
    private let remindersEnabledKey = "moonshot.radar.remindersEnabled.v1"

    @Published var status: RadarStatusResponse?
    @Published var editions: [RadarEditionSummary] = []
    @Published var selectedEdition: RadarEdition?
    @Published var config: RadarConfig = RadarConfig() {
        didSet {
            if config.customFocus != oldValue.customFocus {
                deepDives.removeAll()
                deepDiveErrors.removeAll()
            }
        }
    }
    @Published var availableModels: [RadarAvailableModel] = []
    @Published var nextRunAt: String?
    @Published var feishuConfigured = false

    @Published var isLoading = false
    @Published var isTriggering = false
    @Published var isSavingConfig = false
    @Published var isPushing = false
    // The same headline and URL can recur with a different lesson context in a later edition.
    @Published var deepDives: [RadarItem: RadarDeepDive] = [:]
    @Published var loadingDeepDives: Set<RadarItem> = []
    @Published var deepDiveErrors: [RadarItem: String] = [:]
    @Published var errorMessage: String?
    @Published var actionNotice: String?

    @Published var lastReadEditionID: String? {
        didSet {
            if let lastReadEditionID {
                UserDefaults.standard.set(lastReadEditionID, forKey: lastReadKey)
            }
        }
    }

    @Published var remindersEnabled: Bool {
        didSet {
            UserDefaults.standard.set(remindersEnabled, forKey: remindersEnabledKey)
        }
    }

    private let client = RadarClient()
    private var pollTask: Task<Void, Never>?

    var latestEditionID: String? {
        status?.latestEdition?.id ?? editions.first?.id ?? selectedEdition?.id
    }

    var hasUnreadEdition: Bool {
        guard let latest = latestEditionID, !latest.isEmpty else { return false }
        return latest != lastReadEditionID
    }

    var workbenchHeadline: String {
        if let latest = status?.latestEdition ?? editions.first {
            return latest.headline
        }
        if let ed = selectedEdition {
            return ed.headline
        }
        return "每日 08:30 / 20:30 自动聚合 AIHOT、HN、GitHub 与论文"
    }

    var workbenchMeta: String {
        if let st = status, st.running {
            return st.stageLabel
        }
        if let latest = status?.latestEdition ?? editions.first {
            let modelShort = latest.modelUsed.split(separator: "/").last.map(String.init) ?? latest.modelUsed
            let timeStr = MagpieFormat.shortTime(latest.createdAt)
            return "\(latest.slotLabel) · \(latest.itemCount) 条精选 · \(modelShort) · \(timeStr)"
        }
        return "默认 workbuddy/hy4flash-free · 支持自动降级"
    }

    init() {
        lastReadEditionID = UserDefaults.standard.string(forKey: lastReadKey)
        remindersEnabled = UserDefaults.standard.bool(forKey: remindersEnabledKey)
    }

    private func resolveCredentials(from magpie: MagpieStore) -> (RadarEndpoint, String)? {
        guard let profile = magpie.activeProfile,
              let endpoint = RadarEndpoint.derive(from: profile),
              let key = MagpieKeychain.shared.loadKey(for: profile.id),
              !key.isEmpty
        else { return nil }
        return (endpoint, key)
    }

    // MARK: - Sync & Fetch

    func refreshAll(using magpie: MagpieStore, silent: Bool = false) async {
        guard let (endpoint, key) = resolveCredentials(from: magpie) else {
            if !silent { errorMessage = "请先在 Magpie 页面连接主控网关。" }
            return
        }
        if !silent { isLoading = true }
        defer { if !silent { isLoading = false } }

        do {
            async let statusTask = client.fetchStatus(endpoint: endpoint, apiKey: key)
            async let listTask = client.fetchEditions(endpoint: endpoint, apiKey: key, limit: 24)
            async let latestTask = client.fetchLatestEdition(endpoint: endpoint, apiKey: key)
            async let configTask = client.fetchConfig(endpoint: endpoint, apiKey: key)

            let st = try await statusTask
            let list = (try? await listTask) ?? editions
            let latest = try? await latestTask
            let cfgResp = try? await configTask

            status = st
            feishuConfigured = st.feishuConfigured
            editions = list
            if let latest {
                if selectedEdition == nil || selectedEdition?.id == latest.id || !list.contains(where: { $0.id == selectedEdition?.id }) {
                    selectedEdition = latest
                }
            }
            if let cfgResp {
                config = cfgResp.config
                availableModels = cfgResp.availableModels
                nextRunAt = cfgResp.nextRunAt
                feishuConfigured = cfgResp.feishuConfigured
                if remindersEnabled {
                    await rescheduleDailyReminders()
                }
            }
            errorMessage = nil

            if st.running {
                startPollingStatus(endpoint: endpoint, apiKey: key)
            }
        } catch {
            if !silent {
                errorMessage = error.localizedDescription
            }
        }
    }

    func selectEdition(id: String, using magpie: MagpieStore) async {
        guard selectedEdition?.id != id, let (endpoint, key) = resolveCredentials(from: magpie) else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            if let ed = try await client.fetchEdition(endpoint: endpoint, apiKey: key, id: id) {
                selectedEdition = ed
                errorMessage = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func markLatestRead() {
        if let latest = latestEditionID {
            lastReadEditionID = latest
        }
    }

    // MARK: - Manual Run & Live Status Polling

    func triggerManualRun(using magpie: MagpieStore, push: Bool = false) async {
        guard let (endpoint, key) = resolveCredentials(from: magpie) else {
            errorMessage = "请先在 Magpie 页面连接主控网关。"
            return
        }
        isTriggering = true
        defer { isTriggering = false }
        do {
            let resp = try await client.triggerRun(endpoint: endpoint, apiKey: key, slot: "manual", push: push)
            if let st = resp.status {
                status = st
            }
            if resp.started {
                Haptics.notify(.success)
                startPollingStatus(endpoint: endpoint, apiKey: key)
            } else {
                actionNotice = resp.message
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    func pushEdition(id: String? = nil, using magpie: MagpieStore) async {
        guard let (endpoint, key) = resolveCredentials(from: magpie) else {
            errorMessage = "请先在 Magpie 页面连接主控网关。"
            return
        }
        isPushing = true
        defer { isPushing = false }
        do {
            let resp = try await client.pushEdition(endpoint: endpoint, apiKey: key, editionID: id ?? selectedEdition?.id)
            let summary = resp.results.map { r in
                r.ok ? "\(r.channelLabel) 已送达" : "\(r.channelLabel) 失败：\(r.error)"
            }.joined(separator: "；")
            actionNotice = summary.isEmpty ? (resp.error ?? "推送完成") : summary
            Haptics.notify(resp.ok ? .success : .warning)
            if resp.ok, let currentID = id ?? selectedEdition?.id,
               let refreshed = try? await client.fetchEdition(endpoint: endpoint, apiKey: key, id: currentID)
            {
                selectedEdition = refreshed
            }
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    func loadDeepDive(for item: RadarItem, using magpie: MagpieStore, force: Bool = false) async {
        guard let (endpoint, key) = resolveCredentials(from: magpie) else {
            deepDiveErrors[item] = "请先在 Magpie 页面连接主控网关。"
            return
        }
        if !force, deepDives[item] != nil { return }
        guard loadingDeepDives.insert(item).inserted else { return }
        let focus = config.customFocus
        deepDiveErrors[item] = nil
        defer { loadingDeepDives.remove(item) }
        do {
            let result = try await client.fetchDeepDive(endpoint: endpoint, apiKey: key, item: item, force: force)
            guard focus == config.customFocus else { return }
            deepDives[item] = result
            Haptics.notify(.success)
        } catch {
            guard focus == config.customFocus else { return }
            deepDiveErrors[item] = error.localizedDescription
            Haptics.notify(.error)
        }
    }

    private func startPollingStatus(endpoint: RadarEndpoint, apiKey: String) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<48 {
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                guard let st = try? await self.client.fetchStatus(endpoint: endpoint, apiKey: apiKey) else {
                    continue
                }
                self.status = st
                if !st.running {
                    let list = (try? await self.client.fetchEditions(endpoint: endpoint, apiKey: apiKey, limit: 24)) ?? self.editions
                    let latest = try? await self.client.fetchLatestEdition(endpoint: endpoint, apiKey: apiKey)
                    self.editions = list
                    if let latest {
                        self.selectedEdition = latest
                    }
                    Haptics.notify(.success)
                    return
                }
            }
        }
    }

    // MARK: - Config Persistence

    func loadConfig(using magpie: MagpieStore) async {
        guard let (endpoint, key) = resolveCredentials(from: magpie) else { return }
        do {
            let resp = try await client.fetchConfig(endpoint: endpoint, apiKey: key)
            config = resp.config
            availableModels = resp.availableModels
            nextRunAt = resp.nextRunAt
            feishuConfigured = resp.feishuConfigured
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveConfig(_ updated: RadarConfig, using magpie: MagpieStore) async -> Bool {
        guard let (endpoint, key) = resolveCredentials(from: magpie) else {
            errorMessage = "请先在 Magpie 页面连接主控网关。"
            return false
        }
        isSavingConfig = true
        defer { isSavingConfig = false }
        do {
            let resp = try await client.updateConfig(endpoint: endpoint, apiKey: key, config: updated)
            config = resp.config
            availableModels = resp.availableModels
            nextRunAt = resp.nextRunAt
            feishuConfigured = resp.feishuConfigured
            if remindersEnabled {
                await rescheduleDailyReminders()
            }
            actionNotice = "AI 视野配置已保存"
            Haptics.notify(.success)
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            Haptics.notify(.error)
            return false
        }
    }

    // MARK: - iOS Notifications (Background Check + Daily Schedule Reminders)

    func setRemindersEnabled(_ enabled: Bool) async {
        guard enabled else {
            remindersEnabled = false
            clearDailyReminders()
            return
        }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            remindersEnabled = granted
            if granted {
                await rescheduleDailyReminders()
                Haptics.notify(.success)
            } else {
                actionNotice = "请在系统设置中允许 Moonshot 发送通知。"
            }
        } catch {
            remindersEnabled = false
            errorMessage = "开启推送提醒失败：\(error.localizedDescription)"
        }
    }

    func rescheduleDailyReminders() async {
        clearDailyReminders()
        guard remindersEnabled, config.enabled else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }

        for (index, hhmm) in config.schedule.enumerated() {
            let parts = hhmm.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { continue }
            // Fire 4 minutes after BJ starts generating so the fresh edition is ready to read immediately
            let totalMinutes = (parts[0] * 60 + parts[1] + 4) % (24 * 60)
            var dateComponents = DateComponents()
            dateComponents.hour = totalMinutes / 60
            dateComponents.minute = totalMinutes % 60
            dateComponents.timeZone = TimeZone(identifier: config.timezone) ?? TimeZone(identifier: "Asia/Shanghai")

            let isMorning = parts[0] < 14
            let content = UNMutableNotificationContent()
            content.title = isMorning ? "AI 视野 · 晨报已生成" : "AI 视野 · 晚报已生成"
            content.body = "AIHOT、Hacker News、GitHub 热榜与前沿论文已完成分析，点此阅读。"
            content.sound = .default
            content.categoryIdentifier = Self.notificationCategory

            let trigger = UNCalendarNotificationTrigger(dateMatching: dateComponents, repeats: true)
            let req = UNNotificationRequest(
                identifier: "moonshot.radar.schedule.\(index)",
                content: content,
                trigger: trigger
            )
            try? await center.add(req)
        }
    }

    private func clearDailyReminders() {
        let ids = (0..<6).map { "moonshot.radar.schedule.\($0)" }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    /// Called during iOS Background App Refresh to deliver a live-headline notification when a new edition arrives.
    func checkForNewEditionInBackground(using magpie: MagpieStore) async -> Bool {
        guard remindersEnabled, let (endpoint, key) = resolveCredentials(from: magpie) else { return false }
        guard let st = try? await client.fetchStatus(endpoint: endpoint, apiKey: key),
              let latest = st.latestEdition,
              !latest.id.isEmpty
        else { return false }

        status = st
        let lastNotified = UserDefaults.standard.string(forKey: lastNotifiedKey)
        guard latest.id != lastNotified && latest.id != lastReadEditionID else { return true }

        UserDefaults.standard.set(latest.id, forKey: lastNotifiedKey)
        let content = UNMutableNotificationContent()
        content.title = "AI 视野 · \(latest.slotLabel)已送达"
        content.body = latest.headline
        content.sound = .default
        content.categoryIdentifier = Self.notificationCategory
        let req = UNNotificationRequest(
            identifier: "moonshot.radar.live.\(latest.id)",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(req)
        return true
    }
}
