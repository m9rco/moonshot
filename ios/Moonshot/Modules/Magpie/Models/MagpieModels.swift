import Foundation
import Security

// MARK: - Gateway Profile & Pairing Invite

struct MagpieGatewayProfile: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    /// Normalized base URL without trailing slash, e.g. `https://center.example.com/magpie-api` or `http://192.168.1.20:3425`.
    var baseURL: String
    /// Whether to present the enrolled Moonshot mTLS device certificate for this host.
    var useMTLS: Bool
    /// Optional alternate HTTPS port fallback (default 8443 for port-443 HTTPS endpoints).
    var fallbackPort: Int?
    var createdAt: Date
    var lastConnectedAt: Date?

    init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        useMTLS: Bool = true,
        fallbackPort: Int? = 8443,
        createdAt: Date = Date(),
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.baseURL = Self.normalizeBaseURL(baseURL)
        self.useMTLS = useMTLS
        self.fallbackPort = fallbackPort
        self.createdAt = createdAt
        self.lastConnectedAt = lastConnectedAt
    }

    var host: String {
        URL(string: baseURL)?.host ?? baseURL
    }

    var isHTTPS: Bool {
        URL(string: baseURL)?.scheme?.lowercased() == "https"
    }

    var endpointSummary: String {
        guard let url = URL(string: baseURL), let host = url.host else { return baseURL }
        let path = url.path == "/" ? "" : url.path
        if let port = url.port {
            return "\(host):\(port)\(path)"
        }
        return "\(host)\(path)"
    }

    static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}

struct MagpieConnectInvite: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let baseURL: String
    let apiKey: String
    let useMTLS: Bool
    let fallbackPort: Int?

    var host: String {
        URL(string: baseURL)?.host ?? baseURL
    }

    var maskedKey: String {
        guard apiKey.count > 12 else { return String(repeating: "•", count: max(4, apiKey.count)) }
        let prefix = apiKey.prefix(10)
        let suffix = apiKey.suffix(4)
        return "\(prefix)…\(suffix)"
    }

    /// Parses `moonshot://magpie/connect?url=<https://...>&key=<sk-...>&name=<BJ>&mtls=1&alt_port=8443`
    /// or `moonshot://magpie?url=...&key=...` into a validated invite.
    static func parse(_ raw: String) -> MagpieConnectInvite? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 8192,
              let url = URL(string: trimmed),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil
        else { return nil }

        let scheme = parts.scheme?.lowercased()
        let host = parts.host?.lowercased() ?? ""
        let path = parts.percentEncodedPath.lowercased()
        let validSchemeHost: Bool
        switch scheme {
        case "moonshot":
            validSchemeHost = host == "magpie" && (path.isEmpty || path == "/" || path == "/connect" || path == "/pair")
        case "magpie":
            validSchemeHost = (host == "connect" || host == "pair") && (path.isEmpty || path == "/")
        default:
            validSchemeHost = false
        }
        guard validSchemeHost else { return nil }

        let items = parts.queryItems ?? []
        let keys = items.map(\.name)
        guard Set(keys).count == keys.count else { return nil }
        let map = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (String, String)? in
            guard let v = item.value else { return nil }
            return (item.name, v)
        })

        guard let rawURL = map["url"], !rawURL.isEmpty else { return nil }
        let normalizedURL = MagpieGatewayProfile.normalizeBaseURL(rawURL)
        guard let target = URL(string: normalizedURL),
              let targetScheme = target.scheme?.lowercased(),
              (targetScheme == "https" || targetScheme == "http"),
              let targetHost = target.host, !targetHost.isEmpty,
              let targetParts = URLComponents(url: target, resolvingAgainstBaseURL: false),
              targetParts.user == nil, targetParts.password == nil,
              targetParts.query == nil, targetParts.fragment == nil
        else { return nil }

        guard let apiKey = map["key"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              apiKey.count >= 8, apiKey.count <= 256,
              !apiKey.contains(where: \.isWhitespace)
        else { return nil }

        let name = (map["name"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? targetHost

        let useMTLS: Bool
        if let mtlsRaw = map["mtls"]?.lowercased() {
            switch mtlsRaw {
            case "1", "true", "yes", "on": useMTLS = true
            case "0", "false", "no", "off": useMTLS = false
            default: return nil
            }
        } else {
            useMTLS = targetScheme == "https"
        }

        let fallbackPort: Int?
        if let altRaw = map["alt_port"] ?? map["fallback_port"], !altRaw.isEmpty {
            guard let p = Int(altRaw), (1...65535).contains(p) else { return nil }
            fallbackPort = p
        } else if targetScheme == "https", target.port == nil || target.port == 443 {
            fallbackPort = 8443
        } else {
            fallbackPort = nil
        }

        return MagpieConnectInvite(
            name: name,
            baseURL: normalizedURL,
            apiKey: apiKey,
            useMTLS: useMTLS,
            fallbackPort: fallbackPort
        )
    }
}

// MARK: - Keychain Secret Storage

final class MagpieKeychain {
    static let shared = MagpieKeychain()
    private let service = "dev.moonshot.magpie.gateway-keys.v1"

    private init() {}

    func saveKey(_ secret: String, for profileID: UUID) throws {
        let account = profileID.uuidString
        let data = Data(secret.utf8)
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let filter: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            let update: [String: Any] = [kSecValueData as String: data]
            let up = SecItemUpdate(filter as CFDictionary, update as CFDictionary)
            guard up == errSecSuccess else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(up))
            }
            return
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    func loadKey(for profileID: UUID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func deleteKey(for profileID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Period & Section Enums

enum MagpieUsagePeriod: String, CaseIterable, Identifiable, Hashable {
    case today = "today"
    case week = "7d"
    case month = "30d"
    case all = "all"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .today: return "今日"
        case .week: return "7 天"
        case .month: return "30 天"
        case .all: return "全部"
        }
    }
}

enum MagpieControlSection: String, CaseIterable, Identifiable, Hashable {
    case dashboard
    case providers
    case routing
    case keys
    case requests

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "总览"
        case .providers: return "渠道"
        case .routing: return "路由"
        case .keys: return "密钥"
        case .requests: return "日志"
        }
    }
}

// MARK: - Quotas & Accounts

struct MagpieQuotaListResponse: Decodable, Equatable {
    let data: [MagpieQuotaEntry]

    private enum CodingKeys: String, CodingKey { case data }
    init(data: [MagpieQuotaEntry] = []) { self.data = data }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        data = (try? c.decode([MagpieQuotaEntry].self, forKey: .data)) ?? []
    }
}

struct MagpieQuotaEntry: Identifiable, Decodable, Equatable {
    let provider: String
    let name: String
    let kind: String
    let user: String?
    let label: String?
    let plan: String?
    let pin: String?
    let from: String?
    let asOf: String?
    let readAt: String?
    let balance: Double?
    let currency: String?
    let windows: [MagpieQuotaWindow]
    let error: String?
    let lastServedAt: String?
    let last: Bool?
    let readDeferred: Bool?
    let readWhenAsked: Bool?

    var id: String {
        pin ?? "\(provider)/\(user ?? label ?? name)"
    }

    var needsTargetedRefresh: Bool {
        readDeferred == true || readWhenAsked == true
    }

    func isStaleReading(referenceDate: Date = Date(), maxAge: TimeInterval = 6 * 3600) -> Bool {
        if readDeferred == true { return true }
        guard let ts = freshnessTimestamp, let date = MagpieISOParser.parse(ts) else { return false }
        return referenceDate.timeIntervalSince(date) > maxAge
    }

    var hasLiveQuota: Bool {
        balance != nil || !windows.isEmpty
    }

    var displayTitle: String {
        if let label, !label.isEmpty { return label }
        if let user, !user.isEmpty { return "\(name) · \(user)" }
        return name.isEmpty ? provider : name
    }

    /// Concise service title suitable for narrow mobile card headers.
    var serviceDisplayName: String {
        var base = name.isEmpty ? provider : name
        if let from, !from.isEmpty {
            base = base.replacingOccurrences(of: " · \(from)", with: "")
            base = base.replacingOccurrences(of: " - \(from)", with: "")
        }
        base = base.replacingOccurrences(of: " (agy TUI)", with: "")
        base = base.replacingOccurrences(of: " (agy CLI)", with: "")
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider : trimmed
    }

    /// Short federated node badge (e.g. "SG Magpie" -> "SG").
    var nodeBadge: String? {
        guard let from, !from.isEmpty else { return nil }
        let cleaned = from
            .replacingOccurrences(of: " Magpie", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? from : cleaned
    }

    /// Short plan badge (e.g. "Google AI Ultra" -> "Ultra", "Pro" -> "Pro").
    var shortPlanBadge: String? {
        guard let plan, !plan.isEmpty else { return nil }
        let cleaned = plan
            .replacingOccurrences(of: "Google AI ", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? plan : cleaned
    }

    var accountSubtitle: String? {
        if let user, !user.isEmpty { return user }
        if let label, !label.isEmpty, label != serviceDisplayName { return label }
        return nil
    }

    var freshnessTimestamp: String? {
        if let asOf, !asOf.isEmpty { return asOf }
        if let readAt, !readAt.isEmpty { return readAt }
        return nil
    }

    var lowestRemainingPct: Double? {
        windows.compactMap(\.effectiveRemainingPct).min()
    }

    /// Structured summary distilled for compact mobile display.
    var summaryLayout: MagpieQuotaSummaryLayout {
        let pooledWindows = windows.filter { !($0.pool ?? "").isEmpty }
        if !pooledWindows.isEmpty {
            var poolOrder: [String] = []
            var byPool: [String: [MagpieQuotaWindow]] = [:]
            // Prefer aside order first (e.g., Gemini before Claude & GPT) so primary pools stay natural.
            for win in pooledWindows where win.aside == true {
                let pool = win.pool ?? ""
                if !poolOrder.contains(pool) { poolOrder.append(pool) }
            }
            for win in pooledWindows {
                let pool = win.pool ?? ""
                if !poolOrder.contains(pool) { poolOrder.append(pool) }
                byPool[pool, default: []].append(win)
            }

            let pools: [MagpieQuotaPoolSummary] = poolOrder.compactMap { pool in
                guard let items = byPool[pool], !items.isEmpty else { return nil }
                let asideItems = items.filter { $0.aside == true }.sorted { lhs, rhs in
                    lhs.windowSortRank < rhs.windowSortRank
                }
                let modelItems = items.filter { $0.aside != true }
                let meters = asideItems.isEmpty ? Array(modelItems.prefix(2)) : asideItems
                return MagpieQuotaPoolSummary(
                    poolName: pool,
                    meters: meters,
                    detailWindows: modelItems
                )
            }
            return .pooled(pools)
        }

        let primary = windows.filter { $0.aside != true }
        let aside = windows.filter { $0.aside == true }
        if primary.count == 1, !aside.isEmpty {
            return .creditPool(primary: primary[0], breakdown: aside)
        }

        let flat = primary.isEmpty ? windows : primary
        let extra = primary.isEmpty ? [] : aside
        return .flat(primary: flat, extra: extra)
    }

    /// Headline remaining percentage for compact Workbench pills (avoids showing 0% when another active pool has ample quota).
    var workbenchHeadlinePct: Int? {
        switch summaryLayout {
        case let .creditPool(primary, _):
            return primary.effectiveRemainingPct.map { Int($0.rounded()) }
        case let .pooled(pools):
            // Each pool's usable headroom is capped by its tightest active window (e.g. min(5h, 7d)),
            // then pick the highest usable pool across the account.
            let poolPcts = pools.compactMap { pool -> Double? in
                let active = pool.meters.filter { !$0.isUnactivated }
                let source = active.isEmpty ? pool.meters : active
                return source.compactMap(\.effectiveRemainingPct).min()
            }
            guard let best = poolPcts.max() else { return nil }
            return Int(best.rounded())
        case let .flat(primary, _):
            guard let minPct = primary.compactMap(\.effectiveRemainingPct).min() else { return nil }
            return Int(minPct.rounded())
        }
    }

    /// Earliest upcoming reset date among this entry's primary/pool meters that still have remaining quota.
    func soonestActiveResetDate(referenceDate: Date = Date()) -> Date? {
        let candidates: [MagpieQuotaWindow]
        switch summaryLayout {
        case let .pooled(pools):
            candidates = pools.flatMap(\.meters)
        case let .creditPool(primary, _):
            candidates = [primary]
        case let .flat(primary, _):
            candidates = primary
        }
        return candidates
            .compactMap { win -> Date? in
                guard let pace = win.resetPace(referenceDate: referenceDate) else { return nil }
                return pace.resetDate
            }
            .min()
    }

    /// Best (highest) burn urgency across this entry's active windows.
    func topResetUrgency(referenceDate: Date = Date()) -> MagpieResetUrgency? {
        MagpieResetQueueItem.buildQueue(from: [self], sort: .burnPriority, referenceDate: referenceDate).first?.pace.urgency
    }

    /// Whether any pool or primary window on this card is exhausted (<= 5% remaining).
    var hasExhaustedWindow: Bool {
        switch summaryLayout {
        case let .pooled(pools):
            return pools.contains { pool in
                pool.meters.contains { ($0.effectiveRemainingPct ?? 100) <= 5 }
            }
        case let .creditPool(primary, _):
            return (primary.effectiveRemainingPct ?? 100) <= 5
        case let .flat(primary, _):
            return primary.contains { ($0.effectiveRemainingPct ?? 100) <= 5 }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case provider, name, kind, user, label, plan, pin, from, asOf, readAt, balance, currency, windows, error, lastServedAt, last, readDeferred, readWhenAsked
    }

    init(
        provider: String,
        name: String,
        kind: String,
        user: String? = nil,
        label: String? = nil,
        plan: String? = nil,
        pin: String? = nil,
        from: String? = nil,
        asOf: String? = nil,
        readAt: String? = nil,
        balance: Double? = nil,
        currency: String? = nil,
        windows: [MagpieQuotaWindow] = [],
        error: String? = nil,
        lastServedAt: String? = nil,
        last: Bool? = nil,
        readDeferred: Bool? = nil,
        readWhenAsked: Bool? = nil
    ) {
        self.provider = provider
        self.name = name
        self.kind = kind
        self.user = user
        self.label = label
        self.plan = plan
        self.pin = pin
        self.from = from
        self.asOf = asOf
        self.readAt = readAt
        self.balance = balance
        self.currency = currency
        self.windows = windows
        self.error = error
        self.lastServedAt = lastServedAt
        self.last = last
        self.readDeferred = readDeferred
        self.readWhenAsked = readWhenAsked
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = (try? c.decode(String.self, forKey: .provider)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? provider
        kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
        user = try? c.decode(String.self, forKey: .user)
        label = try? c.decode(String.self, forKey: .label)
        plan = try? c.decode(String.self, forKey: .plan)
        pin = try? c.decode(String.self, forKey: .pin)
        from = try? c.decode(String.self, forKey: .from)
        asOf = try? c.decode(String.self, forKey: .asOf)
        readAt = try? c.decode(String.self, forKey: .readAt)
        balance = try? c.decode(Double.self, forKey: .balance)
        currency = try? c.decode(String.self, forKey: .currency)
        windows = (try? c.decode([MagpieQuotaWindow].self, forKey: .windows)) ?? []
        error = try? c.decode(String.self, forKey: .error)
        lastServedAt = try? c.decode(String.self, forKey: .lastServedAt)
        last = try? c.decode(Bool.self, forKey: .last)
        readDeferred = try? c.decode(Bool.self, forKey: .readDeferred)
        readWhenAsked = try? c.decode(Bool.self, forKey: .readWhenAsked)
    }
}

struct MagpieQuotaPoolSummary: Identifiable, Equatable {
    let poolName: String
    let meters: [MagpieQuotaWindow]
    let detailWindows: [MagpieQuotaWindow]

    var id: String { poolName }
}

enum MagpieQuotaSummaryLayout: Equatable {
    case pooled([MagpieQuotaPoolSummary])
    case creditPool(primary: MagpieQuotaWindow, breakdown: [MagpieQuotaWindow])
    case flat(primary: [MagpieQuotaWindow], extra: [MagpieQuotaWindow])
}

struct MagpieQuotaWindow: Identifiable, Decodable, Equatable {
    let name: String
    let used: Double?
    let remaining: Double?
    let resetsAt: String?
    let limit: Double?
    let amount: Double?
    let display: String?
    let unit: String?
    let pool: String?
    let aside: Bool?
    let notReadSince: String?
    let runsOutAt: String?
    let runsOut: Double?
    let outlasts: Double?

    var id: String { "\(name)-\(resetsAt ?? "")-\(aside == true ? "a" : "m")" }

    /// True when the gateway reports this rolling window has not been triggered or read since last reset.
    var isUnactivated: Bool {
        notReadSince != nil && (resetsAt ?? "").isEmpty && (used ?? 0) <= 0.01
    }

    /// Credits that will actually expire at `resetsAt`, excluding `outlasts` non-expiring bonus credits.
    var expiringCreditsRemaining: Double? {
        guard let limit, limit > 0, let usedAmount = amount,
              (unit ?? "").lowercased().contains("credit")
        else { return nil }
        let totalRem = max(0, limit - usedAmount)
        if let outlasts, outlasts > 0 {
            return max(0, totalRem - outlasts)
        }
        return totalRem
    }

    var effectiveRemainingPct: Double? {
        if let remaining { return min(max(remaining, 0), 100) }
        if let used { return min(max(100.0 - used, 0), 100) }
        return nil
    }

    var usedFraction: Double {
        if let used { return min(max(used / 100.0, 0), 1) }
        if let remaining { return min(max((100.0 - remaining) / 100.0, 0), 1) }
        return 0
    }

    var remainingFraction: Double {
        min(max(1.0 - usedFraction, 0), 1)
    }

    /// Inferred rolling cycle length in seconds for pace & time-remaining marker calculations.
    var inferredWindowSeconds: TimeInterval? {
        let lower = shortLabel.lowercased()
        if lower.contains("5 小时") || lower.contains("5h") || lower.contains("5 hour") { return 5 * 3600 }
        if lower.contains("24 小时") || lower.contains("24h") || lower.contains("1 day") || lower.contains("daily") { return 24 * 3600 }
        if lower.contains("7 天") || lower.contains("7d") || lower.contains("week") { return 7 * 86400 }
        if lower.contains("30") || lower.contains("month") || lower.contains("积分") || lower.contains("credit") {
            return 30 * 86400
        }
        return nil
    }

    /// Structured reset & burn-down pace calculation for upcoming windows.
    /// Pass `cappedRemainingPct` when a shorter window (e.g. 5h) is constrained by a tighter longer window (e.g. 7d).
    func resetPace(referenceDate: Date = Date(), cappedRemainingPct: Double? = nil) -> MagpieResetPace? {
        guard let rawReset = resetsAt, !rawReset.isEmpty,
              let resetDate = MagpieISOParser.parse(rawReset)
        else { return nil }

        let secondsLeft = resetDate.timeIntervalSince(referenceDate)
        guard secondsLeft > 0 else { return nil }

        let rawRemPct: Double
        if let expRem = expiringCreditsRemaining, let limit, limit > 0, let outlasts, outlasts > 0 {
            let expLimit = max(1, limit - outlasts)
            rawRemPct = min(max((expRem / expLimit) * 100.0, 0), 100)
        } else {
            rawRemPct = effectiveRemainingPct ?? (remainingFraction * 100.0)
        }
        let remPct = cappedRemainingPct.map { min(rawRemPct, max(0, $0)) } ?? rawRemPct
        let remFrac = min(max(remPct / 100.0, 0), 1)
        let cycleSeconds = inferredWindowSeconds
        let timeRemFrac: Double? = cycleSeconds.map { min(max(secondsLeft / $0, 0), 1) }
        let surplus: Double? = timeRemFrac.map { remFrac - $0 }

        let isShortWindow = (cycleSeconds ?? 7 * 86400) <= 24 * 3600
        let urgency: MagpieResetUrgency
        if remPct <= 5.0 {
            urgency = .depleted
        } else {
            let nearReset = isShortWindow ? (secondsLeft <= 2.5 * 3600) : (secondsLeft <= 48 * 3600)
            let highSurplus = (surplus ?? 0) >= 0.22
            let moderateSurplus = (surplus ?? 0) >= 0.10
            let tightPace = (surplus ?? 0) <= -0.15

            if remPct >= 15.0 && (nearReset || highSurplus) {
                urgency = .sprint
            } else if remPct >= 20.0 && (moderateSurplus || secondsLeft <= 72 * 3600) {
                urgency = .useFirst
            } else if tightPace {
                urgency = .tight
            } else {
                urgency = .steady
            }
        }

        // Actionable burn target (per hour for <= 24h left, per day otherwise).
        // For credit pools with `outlasts`, count ONLY credits that actually expire at `resetsAt`.
        let burnHint: String
        if remPct <= 5.0 {
            burnHint = "已清完"
        } else if let expRem = expiringCreditsRemaining {
            let daysLeft = max(1.0, secondsLeft / 86400.0)
            let perDay = expRem / daysLeft
            let prefix = urgency == .tight ? "建议日均 ≤" : "日均可用"
            if perDay >= 1000 {
                burnHint = String(format: "\(prefix) %.1fK 积分", perDay / 1000.0)
            } else {
                burnHint = "\(prefix) \(Int(perDay.rounded())) 积分"
            }
        } else if secondsLeft <= 24 * 3600 {
            let hoursLeft = max(0.5, secondsLeft / 3600.0)
            let perHour = min(100, Int((remPct / hoursLeft).rounded()))
            burnHint = urgency == .tight ? "建议时均 ≤ \(max(1, perHour))%" : "时均可用 \(max(1, perHour))%"
        } else {
            let daysLeft = secondsLeft / 86400.0
            let perDay = min(100, Int((remPct / daysLeft).rounded()))
            burnHint = urgency == .tight ? "建议日均 ≤ \(max(1, perDay))%" : "日均可用 \(max(1, perDay))%"
        }

        // Normalized priority score so fresh 5h windows (0% surplus) never drown out
        // multi-day surplus windows, and tight/conserving windows always sink to the bottom.
        let rateBonus: Double = isShortWindow
            ? min(25.0, (remPct / max(1.0, secondsLeft / 3600.0)) * 0.4)
            : min(25.0, remPct / max(0.5, secondsLeft / 86400.0))
        let surplusPts = max(-20.0, min(40.0, (surplus ?? 0) * 100.0))
        let priorityScore: Double
        switch urgency {
        case .depleted:
            priorityScore = -1.0
        case .tight:
            priorityScore = max(0.0, 5.0 + surplusPts * 0.25)
        case .steady:
            priorityScore = 25.0 + surplusPts + min(15.0, rateBonus)
        case .useFirst:
            priorityScore = 60.0 + surplusPts + min(20.0, rateBonus)
        case .sprint:
            priorityScore = 100.0 + surplusPts + rateBonus
        }

        return MagpieResetPace(
            resetDate: resetDate,
            secondsRemaining: secondsLeft,
            remainingPct: remPct,
            timeRemainingFraction: timeRemFrac,
            surplusFraction: surplus,
            urgency: urgency,
            burnHint: burnHint,
            priorityScore: priorityScore
        )
    }

    /// Clean label with redundant pool prefix removed and standard time/credit labels localized.
    var shortLabel: String {
        var raw = name
        if let pool, !pool.isEmpty {
            let prefix = "\(pool) · "
            if raw.hasPrefix(prefix) {
                raw = String(raw.dropFirst(prefix.count))
            }
        }
        switch raw.lowercased() {
        case "5 hours", "5h": return "5 小时"
        case "7 days", "7d", "weekly": return "7 天"
        case "24 hours", "1 day", "daily": return "24 小时"
        case "total credits": return "总积分"
        case "credits": return "基础积分"
        case "extra credits": return "附加积分"
        default: return raw
        }
    }

    /// Sort priority so shorter rolling windows (5h) appear before longer ones (7d).
    var windowSortRank: Int {
        let lower = shortLabel.lowercased()
        if lower.contains("5 小时") || lower.contains("5h") || lower.contains("hour") { return 0 }
        if lower.contains("24") || lower.contains("day") && !lower.contains("7") { return 1 }
        if lower.contains("7 天") || lower.contains("7d") || lower.contains("week") { return 2 }
        return 3
    }

    private enum CodingKeys: String, CodingKey {
        case name, used, remaining, resetsAt, limit, amount, display, unit, pool, aside, notReadSince, runsOutAt, runsOut, outlasts
    }

    init(
        name: String,
        used: Double? = nil,
        remaining: Double? = nil,
        resetsAt: String? = nil,
        limit: Double? = nil,
        amount: Double? = nil,
        display: String? = nil,
        unit: String? = nil,
        pool: String? = nil,
        aside: Bool? = nil,
        notReadSince: String? = nil,
        runsOutAt: String? = nil,
        runsOut: Double? = nil,
        outlasts: Double? = nil
    ) {
        self.name = name
        self.used = used
        self.remaining = remaining
        self.resetsAt = resetsAt
        self.limit = limit
        self.amount = amount
        self.display = display
        self.unit = unit
        self.pool = pool
        self.aside = aside
        self.notReadSince = notReadSince
        self.runsOutAt = runsOutAt
        self.runsOut = runsOut
        self.outlasts = outlasts
    }
}

// MARK: - Reset Burn-Down & Pace Models

enum MagpieISOParser {
    private static let lock = NSLock()
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func parse(_ iso: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if let d = withFraction.date(from: iso) { return d }
        return plain.date(from: iso)
    }
}

enum MagpieResetUrgency: String, Equatable {
    case sprint
    case useFirst
    case steady
    case tight
    case depleted

    var badgeText: String {
        switch self {
        case .sprint: return "优先清仓"
        case .useFirst: return "富余可冲"
        case .steady: return "节奏均衡"
        case .tight: return "消耗偏快"
        case .depleted: return "已清完"
        }
    }
}

struct MagpieResetPace: Equatable {
    let resetDate: Date
    let secondsRemaining: TimeInterval
    let remainingPct: Double
    let timeRemainingFraction: Double?
    let surplusFraction: Double?
    let urgency: MagpieResetUrgency
    let burnHint: String
    let priorityScore: Double

    /// Positive percentage points of surplus quota relative to remaining time in the cycle.
    var surplusPctPoints: Int? {
        surplusFraction.map { Int(($0 * 100.0).rounded()) }
    }

    /// Recommended notification lead time before reset (12h for multi-day cycles, 1h for short cycles).
    var reminderLeadSeconds: TimeInterval {
        if secondsRemaining > 24 * 3600 {
            return 12 * 3600
        }
        if secondsRemaining > 2 * 3600 {
            return 3600
        }
        return max(60, min(900, secondsRemaining * 0.25))
    }

    var reminderLeadLabel: String {
        let mins = Int((reminderLeadSeconds / 60.0).rounded())
        if mins >= 60 {
            return "重置前 \(mins / 60) 小时"
        }
        return "重置前 \(max(1, mins)) 分钟"
    }
}

enum MagpieResetQueueSort: String, CaseIterable, Identifiable {
    case burnPriority = "优先清仓"
    case soonestReset = "最早重置"

    var id: String { rawValue }
}

struct MagpieResetQueueItem: Identifiable, Equatable {
    let id: String
    let provider: String
    let serviceName: String
    let planBadge: String?
    let poolName: String?
    let windowLabel: String
    let remainingFraction: Double
    let remainingPct: Int
    let pace: MagpieResetPace
    let entryName: String

    var displayTitle: String {
        let compactService = serviceName.lowercased() == "antigravity" ? "AGY" : serviceName
        var head = compactService
        if let planBadge, !planBadge.isEmpty,
           !compactService.lowercased().contains(planBadge.lowercased())
        {
            let prettyPlan = planBadge.count <= 4
                ? planBadge.prefix(1).uppercased() + planBadge.dropFirst().lowercased()
                : planBadge
            head = "\(compactService) \(prettyPlan)"
        }
        if let poolName, !poolName.isEmpty {
            return "\(head) · \(poolName)"
        }
        return head
    }

    var notificationIdentifier: String {
        let safe = id.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return "magpie.reset.\(safe.prefix(80))"
    }

    static func buildQueue(
        from entries: [MagpieQuotaEntry],
        sort: MagpieResetQueueSort = .burnPriority,
        referenceDate: Date = Date()
    ) -> [MagpieResetQueueItem] {
        var items: [MagpieResetQueueItem] = []
        var seen: Set<String> = []

        for entry in entries where entry.hasLiveQuota && entry.readDeferred != true {
            switch entry.summaryLayout {
            case let .pooled(pools):
                for pool in pools {
                    // A short (5h) window cannot exceed its pool's longer (7d) bottleneck.
                    let longBottleneck = pool.meters
                        .filter { ($0.inferredWindowSeconds ?? 7 * 86400) > 24 * 3600 }
                        .compactMap(\.effectiveRemainingPct)
                        .min()
                    for meter in pool.meters {
                        let isShort = (meter.inferredWindowSeconds ?? 7 * 86400) <= 24 * 3600
                        let cap = isShort ? longBottleneck : nil
                        appendIfEligible(entry: entry, poolName: pool.poolName, window: meter, cappedRemainingPct: cap, referenceDate: referenceDate, seen: &seen, out: &items)
                    }
                }
            case let .creditPool(primary, breakdown):
                // When the aggregate credit pool includes non-expiring bonus credits (`outlasts`),
                // prefer the matching expiring subscription pool (e.g. WorkBuddy "Credits") for burn advice.
                if (primary.outlasts ?? 0) > 0,
                   let expiringSub = breakdown.first(where: {
                       !($0.resetsAt ?? "").isEmpty && $0.resetsAt == primary.resetsAt && ($0.limit ?? 0) > 0
                   })
                {
                    appendIfEligible(entry: entry, poolName: nil, window: expiringSub, cappedRemainingPct: nil, referenceDate: referenceDate, seen: &seen, out: &items)
                } else {
                    appendIfEligible(entry: entry, poolName: nil, window: primary, cappedRemainingPct: nil, referenceDate: referenceDate, seen: &seen, out: &items)
                }
            case let .flat(primary, _):
                let longBottleneck = primary
                    .filter { ($0.inferredWindowSeconds ?? 7 * 86400) > 24 * 3600 }
                    .compactMap(\.effectiveRemainingPct)
                    .min()
                for win in primary {
                    let isShort = (win.inferredWindowSeconds ?? 7 * 86400) <= 24 * 3600
                    let cap = isShort ? longBottleneck : nil
                    appendIfEligible(entry: entry, poolName: nil, window: win, cappedRemainingPct: cap, referenceDate: referenceDate, seen: &seen, out: &items)
                }
            }
        }

        switch sort {
        case .burnPriority:
            items.sort { lhs, rhs in
                if abs(lhs.pace.priorityScore - rhs.pace.priorityScore) > 0.25 {
                    return lhs.pace.priorityScore > rhs.pace.priorityScore
                }
                return lhs.pace.resetDate < rhs.pace.resetDate
            }
        case .soonestReset:
            items.sort { lhs, rhs in
                if lhs.pace.resetDate != rhs.pace.resetDate {
                    return lhs.pace.resetDate < rhs.pace.resetDate
                }
                return lhs.remainingPct > rhs.remainingPct
            }
        }
        return items
    }

    private static func appendIfEligible(
        entry: MagpieQuotaEntry,
        poolName: String?,
        window: MagpieQuotaWindow,
        cappedRemainingPct: Double? = nil,
        referenceDate: Date,
        seen: inout Set<String>,
        out: inout [MagpieResetQueueItem]
    ) {
        guard let pace = window.resetPace(referenceDate: referenceDate, cappedRemainingPct: cappedRemainingPct) else { return }
        let remPct = Int(pace.remainingPct.rounded())
        guard remPct > 5 else { return }
        let uid = "\(entry.id)|\(poolName ?? "")|\(window.shortLabel)|\(window.resetsAt ?? "")"
        guard seen.insert(uid).inserted else { return }
        out.append(
            MagpieResetQueueItem(
                id: uid,
                provider: entry.provider,
                serviceName: entry.serviceDisplayName,
                planBadge: entry.shortPlanBadge,
                poolName: poolName,
                windowLabel: window.shortLabel,
                remainingFraction: min(max(pace.remainingPct / 100.0, 0), 1),
                remainingPct: remPct,
                pace: pace,
                entryName: entry.name
            )
        )
    }
}

struct MagpieAccountsResponse: Decodable, Equatable {
    let data: [MagpieAccountEntry]
    private enum CodingKeys: String, CodingKey { case data }
    init(data: [MagpieAccountEntry] = []) { self.data = data }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        data = (try? c.decode([MagpieAccountEntry].self, forKey: .data)) ?? []
    }
}

struct MagpieAccountEntry: Identifiable, Decodable, Equatable {
    let provider: String
    let providerName: String
    let accountID: String
    let pin: String
    let kind: String
    let label: String?
    let user: String?
    let plan: String?
    let on: Bool

    var id: String { pin.isEmpty ? "\(provider)/\(accountID)" : pin }

    var displayName: String {
        if let user, !user.isEmpty { return user }
        if let label, !label.isEmpty { return label }
        return accountID
    }

    private enum CodingKeys: String, CodingKey {
        case provider, providerName, accountID = "id", pin, kind, label, user, plan, on
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = (try? c.decode(String.self, forKey: .provider)) ?? ""
        providerName = (try? c.decode(String.self, forKey: .providerName)) ?? provider
        accountID = (try? c.decode(String.self, forKey: .accountID)) ?? ""
        pin = (try? c.decode(String.self, forKey: .pin)) ?? "\(provider)/\(accountID)"
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "key"
        label = try? c.decode(String.self, forKey: .label)
        user = try? c.decode(String.self, forKey: .user)
        plan = try? c.decode(String.self, forKey: .plan)
        on = (try? c.decode(Bool.self, forKey: .on)) ?? true
    }
}

// MARK: - Usage & Request Ledger

struct MagpieUsageSummary: Decodable, Equatable {
    let period: String
    let since: String
    let calls: Int
    let errors: Int
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let reasoning: Int
    let cost: Double
    let unpriced: Int
    let cacheHitRate: Double?
    let bucket: String
    let series: [MagpieUsageBucket]
    let providers: [MagpieUsageBreakdown]
    let models: [MagpieUsageBreakdown]
    let agents: [MagpieUsageBreakdown]
    let accounts: [MagpieUsageBreakdown]

    var totalTokens: Int {
        input + output + cacheRead + cacheWrite + reasoning
    }

    private enum CodingKeys: String, CodingKey {
        case period, since, calls, errors, input, output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case reasoning, cost, unpriced
        case cacheHitRate = "cache_hit_rate"
        case bucket, series, providers, models, agents, accounts
    }

    init(
        period: String = "today",
        since: String = "",
        calls: Int = 0,
        errors: Int = 0,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        cost: Double = 0,
        unpriced: Int = 0,
        cacheHitRate: Double? = nil,
        bucket: String = "hour",
        series: [MagpieUsageBucket] = [],
        providers: [MagpieUsageBreakdown] = [],
        models: [MagpieUsageBreakdown] = [],
        agents: [MagpieUsageBreakdown] = [],
        accounts: [MagpieUsageBreakdown] = []
    ) {
        self.period = period
        self.since = since
        self.calls = calls
        self.errors = errors
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.cost = cost
        self.unpriced = unpriced
        self.cacheHitRate = cacheHitRate
        self.bucket = bucket
        self.series = series
        self.providers = providers
        self.models = models
        self.agents = agents
        self.accounts = accounts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        period = (try? c.decode(String.self, forKey: .period)) ?? "today"
        since = (try? c.decode(String.self, forKey: .since)) ?? ""
        calls = (try? c.decode(Int.self, forKey: .calls)) ?? 0
        errors = (try? c.decode(Int.self, forKey: .errors)) ?? 0
        input = (try? c.decode(Int.self, forKey: .input)) ?? 0
        output = (try? c.decode(Int.self, forKey: .output)) ?? 0
        cacheRead = (try? c.decode(Int.self, forKey: .cacheRead)) ?? 0
        cacheWrite = (try? c.decode(Int.self, forKey: .cacheWrite)) ?? 0
        reasoning = (try? c.decode(Int.self, forKey: .reasoning)) ?? 0
        cost = (try? c.decode(Double.self, forKey: .cost)) ?? 0
        unpriced = (try? c.decode(Int.self, forKey: .unpriced)) ?? 0
        cacheHitRate = try? c.decode(Double.self, forKey: .cacheHitRate)
        bucket = (try? c.decode(String.self, forKey: .bucket)) ?? "hour"
        series = (try? c.decode([MagpieUsageBucket].self, forKey: .series)) ?? []
        providers = (try? c.decode([MagpieUsageBreakdown].self, forKey: .providers)) ?? []
        models = (try? c.decode([MagpieUsageBreakdown].self, forKey: .models)) ?? []
        agents = (try? c.decode([MagpieUsageBreakdown].self, forKey: .agents)) ?? []
        accounts = (try? c.decode([MagpieUsageBreakdown].self, forKey: .accounts)) ?? []
    }
}

struct MagpieUsageBucket: Identifiable, Decodable, Equatable {
    let label: String
    let time: String
    let calls: Int
    let errors: Int
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let reasoning: Int
    let cost: Double

    var id: String { "\(time)-\(label)" }
    var totalTokens: Int { input + output + cacheRead + cacheWrite + reasoning }

    private enum CodingKeys: String, CodingKey {
        case label, time, calls, errors, input, output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case reasoning, cost
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = (try? c.decode(String.self, forKey: .label)) ?? ""
        time = (try? c.decode(String.self, forKey: .time)) ?? label
        calls = (try? c.decode(Int.self, forKey: .calls)) ?? 0
        errors = (try? c.decode(Int.self, forKey: .errors)) ?? 0
        input = (try? c.decode(Int.self, forKey: .input)) ?? 0
        output = (try? c.decode(Int.self, forKey: .output)) ?? 0
        cacheRead = (try? c.decode(Int.self, forKey: .cacheRead)) ?? 0
        cacheWrite = (try? c.decode(Int.self, forKey: .cacheWrite)) ?? 0
        reasoning = (try? c.decode(Int.self, forKey: .reasoning)) ?? 0
        cost = (try? c.decode(Double.self, forKey: .cost)) ?? 0
    }
}

struct MagpieUsageBreakdown: Identifiable, Decodable, Equatable {
    let rawID: String?
    let name: String
    let calls: Int
    let errors: Int
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let cost: Double

    var id: String { rawID ?? name }
    var totalTokens: Int { input + output + cacheRead + cacheWrite }

    private enum CodingKeys: String, CodingKey {
        case rawID = "id", name, label, calls, errors, input, output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case cost
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rawID = try? c.decode(String.self, forKey: .rawID)
        name = (try? c.decode(String.self, forKey: .name))
            ?? (try? c.decode(String.self, forKey: .label))
            ?? rawID ?? "—"
        calls = (try? c.decode(Int.self, forKey: .calls)) ?? 0
        errors = (try? c.decode(Int.self, forKey: .errors)) ?? 0
        input = (try? c.decode(Int.self, forKey: .input)) ?? 0
        output = (try? c.decode(Int.self, forKey: .output)) ?? 0
        cacheRead = (try? c.decode(Int.self, forKey: .cacheRead)) ?? 0
        cacheWrite = (try? c.decode(Int.self, forKey: .cacheWrite)) ?? 0
        cost = (try? c.decode(Double.self, forKey: .cost)) ?? 0
    }
}

struct MagpieRequestsResponse: Decodable, Equatable {
    let total: Int
    let rows: [MagpieRequestRow]

    private enum CodingKeys: String, CodingKey { case total, rows }
    init(total: Int = 0, rows: [MagpieRequestRow] = []) {
        self.total = total
        self.rows = rows
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = (try? c.decode(Int.self, forKey: .total)) ?? 0
        rows = (try? c.decode([MagpieRequestRow].self, forKey: .rows)) ?? []
    }
}

struct MagpieRequestRow: Identifiable, Decodable, Equatable {
    let rowID: String?
    let timestamp: String
    let agent: String
    let agentName: String?
    let provider: String
    let providerName: String?
    let model: String
    let modelName: String?
    let inputTokens: Int
    let outputTokens: Int
    let cacheRead: Int
    let cacheWrite: Int
    let latencyMs: Int
    let status: Int
    let error: String?
    let endpoint: String
    let kind: String?
    let cost: Double

    var id: String {
        rowID ?? "\(timestamp)-\(provider)-\(model)-\(status)-\(latencyMs)"
    }

    var isError: Bool {
        status == 0 || status >= 400 || (error != nil && !(error?.isEmpty ?? true))
    }

    var displayModel: String {
        if let modelName, !modelName.isEmpty { return modelName }
        if !model.isEmpty { return model }
        return endpoint.isEmpty ? "—" : endpoint
    }

    var displayProvider: String {
        if let providerName, !providerName.isEmpty { return providerName }
        return provider.isEmpty ? "—" : provider
    }

    private enum CodingKeys: String, CodingKey {
        case rowID = "id"
        case timestamp = "t"
        case agent, agentName, provider, providerName, model
        case modelName = "model_name"
        case inputTokens = "in"
        case outputTokens = "out"
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case latencyMs = "ms"
        case status
        case error = "err"
        case endpoint = "ep"
        case kind, cost
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rowID = try? c.decode(String.self, forKey: .rowID)
        timestamp = (try? c.decode(String.self, forKey: .timestamp)) ?? ""
        agent = (try? c.decode(String.self, forKey: .agent)) ?? ""
        agentName = try? c.decode(String.self, forKey: .agentName)
        provider = (try? c.decode(String.self, forKey: .provider)) ?? ""
        providerName = try? c.decode(String.self, forKey: .providerName)
        model = (try? c.decode(String.self, forKey: .model)) ?? ""
        modelName = try? c.decode(String.self, forKey: .modelName)
        inputTokens = (try? c.decode(Int.self, forKey: .inputTokens)) ?? 0
        outputTokens = (try? c.decode(Int.self, forKey: .outputTokens)) ?? 0
        cacheRead = (try? c.decode(Int.self, forKey: .cacheRead)) ?? 0
        cacheWrite = (try? c.decode(Int.self, forKey: .cacheWrite)) ?? 0
        latencyMs = (try? c.decode(Int.self, forKey: .latencyMs)) ?? 0
        status = (try? c.decode(Int.self, forKey: .status)) ?? 0
        error = try? c.decode(String.self, forKey: .error)
        endpoint = (try? c.decode(String.self, forKey: .endpoint)) ?? ""
        kind = try? c.decode(String.self, forKey: .kind)
        cost = (try? c.decode(Double.self, forKey: .cost)) ?? 0
    }
}

// MARK: - Admin: Providers, Plugins, Routing Groups, Gateway Keys, Sign-In

struct MagpieProvidersResponse: Decodable, Equatable {
    let providers: [MagpieProviderItem]
    let plugins: [MagpiePluginItem]
    let gateway: MagpieGatewayInfo?

    private enum CodingKeys: String, CodingKey { case providers, plugins, gateway }
    init(providers: [MagpieProviderItem] = [], plugins: [MagpiePluginItem] = [], gateway: MagpieGatewayInfo? = nil) {
        self.providers = providers
        self.plugins = plugins
        self.gateway = gateway
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providers = (try? c.decode([MagpieProviderItem].self, forKey: .providers)) ?? []
        plugins = (try? c.decode([MagpiePluginItem].self, forKey: .plugins)) ?? []
        gateway = try? c.decode(MagpieGatewayInfo.self, forKey: .gateway)
    }
}

struct MagpieGatewayInfo: Decodable, Equatable {
    let url: String
    let lan: Bool
    let running: Bool
    let models: Int

    private enum CodingKeys: String, CodingKey { case url, lan, running, models }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = (try? c.decode(String.self, forKey: .url)) ?? ""
        lan = (try? c.decode(Bool.self, forKey: .lan)) ?? false
        running = (try? c.decode(Bool.self, forKey: .running)) ?? false
        models = (try? c.decode(Int.self, forKey: .models)) ?? 0
    }
}

struct MagpieProviderKeyBadge: Identifiable, Decodable, Equatable {
    let id: String
    let masked: String
    let active: Bool
    let on: Bool

    private enum CodingKeys: String, CodingKey { case id, masked, active, on }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        masked = (try? c.decode(String.self, forKey: .masked)) ?? ""
        active = (try? c.decode(Bool.self, forKey: .active)) ?? true
        on = (try? c.decode(Bool.self, forKey: .on)) ?? true
    }
}

struct MagpieProviderModelBrief: Identifiable, Decodable, Equatable {
    let id: String
    let name: String
    let on: Bool

    private enum CodingKeys: String, CodingKey { case id, name, on }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? id
        on = (try? c.decode(Bool.self, forKey: .on)) ?? true
    }
}

struct MagpieProviderItem: Identifiable, Decodable, Equatable {
    let id: String
    let name: String
    let host: String
    let chat: String
    let anthropic: String
    let responses: String
    let ready: Bool
    let off: Bool
    let routing: String
    let speaks: [String]
    let exposed: Int
    let totalModels: Int
    let maskedKey: String?
    let keyList: [MagpieProviderKeyBadge]
    let fetched: String?

    var isEnabled: Bool { !off }

    private enum CodingKeys: String, CodingKey {
        case id, name, host, chat, anthropic, responses, ready, off, routing, speaks, exposed, models, key, keyList, fetched
    }

    private struct KeySummary: Decodable {
        let set: Bool?
        let masked: String?
    }

    init(
        id: String,
        name: String,
        host: String,
        chat: String = "",
        anthropic: String = "",
        responses: String = "",
        ready: Bool = true,
        off: Bool = false,
        routing: String = "",
        speaks: [String] = [],
        exposed: Int = 0,
        totalModels: Int = 0,
        maskedKey: String? = nil,
        keyList: [MagpieProviderKeyBadge] = [],
        fetched: String? = nil
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.chat = chat
        self.anthropic = anthropic
        self.responses = responses
        self.ready = ready
        self.off = off
        self.routing = routing
        self.speaks = speaks
        self.exposed = exposed
        self.totalModels = totalModels
        self.maskedKey = maskedKey
        self.keyList = keyList
        self.fetched = fetched
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? id
        host = (try? c.decode(String.self, forKey: .host)) ?? ""
        chat = (try? c.decode(String.self, forKey: .chat)) ?? ""
        anthropic = (try? c.decode(String.self, forKey: .anthropic)) ?? ""
        responses = (try? c.decode(String.self, forKey: .responses)) ?? ""
        ready = (try? c.decode(Bool.self, forKey: .ready)) ?? false
        off = (try? c.decode(Bool.self, forKey: .off)) ?? false
        routing = (try? c.decode(String.self, forKey: .routing)) ?? ""
        speaks = (try? c.decode([String].self, forKey: .speaks)) ?? []
        exposed = (try? c.decode(Int.self, forKey: .exposed)) ?? 0
        let modelsArr = (try? c.decode([MagpieProviderModelBrief].self, forKey: .models)) ?? []
        totalModels = modelsArr.count
        maskedKey = (try? c.decode(KeySummary.self, forKey: .key))?.masked
        keyList = (try? c.decode([MagpieProviderKeyBadge].self, forKey: .keyList)) ?? []
        fetched = try? c.decode(String.self, forKey: .fetched)
    }
}

struct MagpiePluginItem: Identifiable, Decodable, Equatable {
    let id: String
    let name: String
    let spec: String
    let signedIn: Bool
    let models: Int

    private enum CodingKeys: String, CodingKey { case id, name, spec, signedIn, models }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? id
        spec = (try? c.decode(String.self, forKey: .spec)) ?? ""
        signedIn = (try? c.decode(Bool.self, forKey: .signedIn)) ?? false
        models = (try? c.decode(Int.self, forKey: .models)) ?? 0
    }
}

struct MagpieProviderTestResponse: Decodable, Equatable {
    let results: [MagpieProtocolTestResult]
    private enum CodingKeys: String, CodingKey { case results }
    init(results: [MagpieProtocolTestResult] = []) { self.results = results }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = (try? c.decode([MagpieProtocolTestResult].self, forKey: .results)) ?? []
    }
}

struct MagpieProtocolTestResult: Identifiable, Decodable, Equatable {
    let protocolName: String
    let ok: Bool
    let status: Int
    let ms: Int
    let model: String
    let error: String?

    var id: String { "\(protocolName)-\(model)" }

    private enum CodingKeys: String, CodingKey {
        case protocolName = "protocol", ok, status, ms, model, error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolName = (try? c.decode(String.self, forKey: .protocolName)) ?? ""
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        status = (try? c.decode(Int.self, forKey: .status)) ?? 0
        ms = (try? c.decode(Int.self, forKey: .ms)) ?? 0
        model = (try? c.decode(String.self, forKey: .model)) ?? ""
        error = try? c.decode(String.self, forKey: .error)
    }
}

struct MagpieRoutingGroupsResponse: Decodable, Equatable {
    let groups: [MagpieRoutingGroup]
    private enum CodingKeys: String, CodingKey { case groups }
    init(groups: [MagpieRoutingGroup] = []) { self.groups = groups }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = (try? c.decode([MagpieRoutingGroup].self, forKey: .groups)) ?? []
    }
}

struct MagpieRoutingGroup: Identifiable, Decodable, Equatable {
    struct MemberBrief: Decodable, Equatable {
        let id: String
        let provider: String
        let name: String
        let model: String
        let ready: Bool

        private enum CodingKeys: String, CodingKey {
            case id, provider, name, model, ready
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decode(String.self, forKey: .id)) ?? ""
            provider = (try? c.decode(String.self, forKey: .provider)) ?? ""
            name = (try? c.decode(String.self, forKey: .name)) ?? provider
            model = (try? c.decode(String.self, forKey: .model)) ?? id
            ready = (try? c.decode(Bool.self, forKey: .ready)) ?? true
        }
    }

    struct DisplayMember: Identifiable, Equatable {
        let id: String
        let providerLabel: String
        let modelLabel: String
        let ready: Bool
    }

    let id: String
    let name: String
    let ref: String
    let members: [String]
    let memberInfo: [MemberBrief]
    let auto: Bool
    let ready: Bool
    let off: Bool
    let routing: String
    let pick: String?

    var isEnabled: Bool { !off }

    var displayMembers: [DisplayMember] {
        if !memberInfo.isEmpty {
            return memberInfo.map {
                DisplayMember(
                    id: $0.id.isEmpty ? "\($0.provider)/\($0.model)" : $0.id,
                    providerLabel: $0.name.isEmpty ? $0.provider : $0.name,
                    modelLabel: $0.model,
                    ready: $0.ready
                )
            }
        }
        return members.map { raw in
            let parts = raw.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                return DisplayMember(id: raw, providerLabel: parts[0], modelLabel: parts[1], ready: ready)
            }
            return DisplayMember(id: raw, providerLabel: raw, modelLabel: "", ready: ready)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, ref, members, memberInfo, auto, ready, off, routing, pick
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? id
        ref = (try? c.decode(String.self, forKey: .ref)) ?? "group/\(id)"
        members = (try? c.decode([String].self, forKey: .members)) ?? []
        memberInfo = (try? c.decode([MemberBrief].self, forKey: .memberInfo)) ?? []
        auto = (try? c.decode(Bool.self, forKey: .auto)) ?? false
        ready = (try? c.decode(Bool.self, forKey: .ready)) ?? true
        off = (try? c.decode(Bool.self, forKey: .off)) ?? false
        routing = (try? c.decode(String.self, forKey: .routing)) ?? ""
        pick = try? c.decode(String.self, forKey: .pick)
    }
}

struct MagpieGatewayKeysResponse: Decodable, Equatable {
    let keys: [MagpieGatewayKeyItem]
    let secret: String?

    private enum CodingKeys: String, CodingKey { case keys, secret }
    init(keys: [MagpieGatewayKeyItem] = [], secret: String? = nil) {
        self.keys = keys
        self.secret = secret
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keys = (try? c.decode([MagpieGatewayKeyItem].self, forKey: .keys)) ?? []
        secret = try? c.decode(String.self, forKey: .secret)
    }
}

struct MagpieGatewayKeyItem: Identifiable, Decodable, Equatable {
    let id: String
    let name: String
    let masked: String
    let disabled: Bool
    let readOnly: Bool
    let quotas: Bool
    let admin: String
    let spendTodayCalls: Int
    let spendTodayCost: Double
    let spendMonthCalls: Int
    let spendMonthCost: Double
    let spendTotalCalls: Int
    let spendTotalCost: Double

    var isEnabled: Bool { !disabled }
    var isAdmin: Bool { !admin.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case id, name, masked, disabled, readOnly, quotas, admin, spend
    }

    private struct SpendBlock: Decodable {
        struct Entry: Decodable {
            let calls: Int?
            let tokens: Int?
            let cost: Double?
        }
        let today: Entry?
        let month: Entry?
        let total: Entry?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? id
        masked = (try? c.decode(String.self, forKey: .masked)) ?? ""
        disabled = (try? c.decode(Bool.self, forKey: .disabled)) ?? false
        readOnly = (try? c.decode(Bool.self, forKey: .readOnly)) ?? false
        quotas = (try? c.decode(Bool.self, forKey: .quotas)) ?? false
        admin = (try? c.decode(String.self, forKey: .admin)) ?? ""
        let sp = try? c.decode(SpendBlock.self, forKey: .spend)
        spendTodayCalls = sp?.today?.calls ?? 0
        spendTodayCost = sp?.today?.cost ?? 0
        spendMonthCalls = sp?.month?.calls ?? 0
        spendMonthCost = sp?.month?.cost ?? 0
        spendTotalCalls = sp?.total?.calls ?? 0
        spendTotalCost = sp?.total?.cost ?? 0
    }
}

struct MagpieSignInSession: Identifiable, Decodable, Equatable {
    let id: String
    let agent: String
    let url: String?
    let code: String?
    let state: String
    let error: String?
    let pasteCallback: Bool

    private enum CodingKeys: String, CodingKey {
        case id, agent, url, code, state, error, pasteCallback
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        agent = (try? c.decode(String.self, forKey: .agent)) ?? ""
        url = try? c.decode(String.self, forKey: .url)
        code = try? c.decode(String.self, forKey: .code)
        state = (try? c.decode(String.self, forKey: .state)) ?? "waiting"
        error = try? c.decode(String.self, forKey: .error)
        pasteCallback = (try? c.decode(Bool.self, forKey: .pasteCallback)) ?? false
    }
}

// MARK: - Dashboard Snapshot

struct MagpieDashboardSnapshot: Equatable {
    var quotas: [MagpieQuotaEntry] = []
    var accounts: [MagpieAccountEntry] = []
    var usage: MagpieUsageSummary = MagpieUsageSummary()
    var requests: [MagpieRequestRow] = []
    var totalRequests: Int = 0
    var providers: [MagpieProviderItem] = []
    var plugins: [MagpiePluginItem] = []
    var gateway: MagpieGatewayInfo?
    var routingGroups: [MagpieRoutingGroup] = []
    var gatewayKeys: [MagpieGatewayKeyItem] = []
    var latencyMs: Int?
    var updatedAt: Date?

    /// Unsigned plugins whose package (`spec`) does not already have another signed-in sibling edition
    /// (e.g. hides unsigned international `workbuddy-ai` once CN `workbuddy` from the same package is signed in).
    var actionableUnsignedPlugins: [MagpiePluginItem] {
        let signedSpecs = Set(plugins.filter { $0.signedIn && !$0.spec.isEmpty }.map(\.spec))
        return plugins.filter { plugin in
            !plugin.signedIn && !signedSpecs.contains(plugin.spec)
        }
    }

    /// Unsigned regional/sibling editions whose parent plugin package is already signed in under another ID.
    var optionalSiblingPlugins: [MagpiePluginItem] {
        let signedSpecs = Set(plugins.filter { $0.signedIn && !$0.spec.isEmpty }.map(\.spec))
        return plugins.filter { plugin in
            !plugin.signedIn && signedSpecs.contains(plugin.spec)
        }
    }
}
