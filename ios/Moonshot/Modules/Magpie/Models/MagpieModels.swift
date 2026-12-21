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
    let balance: Double?
    let currency: String?
    let windows: [MagpieQuotaWindow]
    let error: String?
    let lastServedAt: String?
    let last: Bool?

    var id: String {
        pin ?? "\(provider)/\(user ?? label ?? name)"
    }

    var displayTitle: String {
        if let label, !label.isEmpty { return label }
        if let user, !user.isEmpty { return "\(name) · \(user)" }
        return name.isEmpty ? provider : name
    }

    var lowestRemainingPct: Double? {
        windows.compactMap(\.remaining).min()
    }

    private enum CodingKeys: String, CodingKey {
        case provider, name, kind, user, label, plan, pin, balance, currency, windows, error, lastServedAt, last
    }

    init(
        provider: String,
        name: String,
        kind: String,
        user: String? = nil,
        label: String? = nil,
        plan: String? = nil,
        pin: String? = nil,
        balance: Double? = nil,
        currency: String? = nil,
        windows: [MagpieQuotaWindow] = [],
        error: String? = nil,
        lastServedAt: String? = nil,
        last: Bool? = nil
    ) {
        self.provider = provider
        self.name = name
        self.kind = kind
        self.user = user
        self.label = label
        self.plan = plan
        self.pin = pin
        self.balance = balance
        self.currency = currency
        self.windows = windows
        self.error = error
        self.lastServedAt = lastServedAt
        self.last = last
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
        balance = try? c.decode(Double.self, forKey: .balance)
        currency = try? c.decode(String.self, forKey: .currency)
        windows = (try? c.decode([MagpieQuotaWindow].self, forKey: .windows)) ?? []
        error = try? c.decode(String.self, forKey: .error)
        lastServedAt = try? c.decode(String.self, forKey: .lastServedAt)
        last = try? c.decode(Bool.self, forKey: .last)
    }
}

struct MagpieQuotaWindow: Identifiable, Decodable, Equatable {
    let name: String
    let used: Double?
    let remaining: Double?
    let resetsAt: String?
    let limit: Double?
    let unit: String?

    var id: String { "\(name)-\(resetsAt ?? "")" }

    var usedFraction: Double {
        if let used { return min(max(used / 100.0, 0), 1) }
        if let remaining { return min(max((100.0 - remaining) / 100.0, 0), 1) }
        return 0
    }

    private enum CodingKeys: String, CodingKey {
        case name, used, remaining, resetsAt, limit, unit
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
    let id: String
    let name: String
    let ref: String
    let members: [String]
    let auto: Bool
    let ready: Bool
    let off: Bool
    let routing: String
    let pick: String?

    var isEnabled: Bool { !off }

    private enum CodingKeys: String, CodingKey {
        case id, name, ref, members, auto, ready, off, routing, pick
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? id
        ref = (try? c.decode(String.self, forKey: .ref)) ?? "group/\(id)"
        members = (try? c.decode([String].self, forKey: .members)) ?? []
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
}
