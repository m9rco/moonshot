import Foundation

// MARK: - Endpoint Derivation (Reuses Magpie mTLS Profile & Keychain Key)

struct RadarEndpoint: Equatable {
    let baseURL: String
    let host: String
    let useMTLS: Bool
    let fallbackPort: Int?

    var isHTTPS: Bool {
        URL(string: baseURL)?.scheme?.lowercased() == "https"
    }

    static func derive(from profile: MagpieGatewayProfile) -> RadarEndpoint? {
        let clean = MagpieGatewayProfile.normalizeBaseURL(profile.baseURL)
        guard var parts = URLComponents(string: clean),
              let scheme = parts.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = parts.host, !host.isEmpty
        else { return nil }

        // Replace `/magpie-api` (or any Magpie subpath) with `/radar-api` on the same mTLS host.
        if parts.path.lowercased().hasSuffix("/magpie-api") {
            let prefix = String(parts.path.dropLast("/magpie-api".count))
            parts.path = prefix + "/radar-api"
        } else if parts.path.isEmpty || parts.path == "/" {
            parts.path = "/radar-api"
        } else {
            parts.path = "/radar-api"
        }
        parts.query = nil
        parts.fragment = nil
        guard let url = parts.url?.absoluteString else { return nil }
        return RadarEndpoint(
            baseURL: MagpieGatewayProfile.normalizeBaseURL(url),
            host: host,
            useMTLS: profile.useMTLS,
            fallbackPort: profile.fallbackPort
        )
    }
}

// MARK: - Briefing Edition Models

enum RadarCategoryFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case aihot
    case hackernews
    case github
    case papersProducts = "papers_products"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .aihot: return "AI热点"
        case .hackernews: return "HN深度"
        case .github: return "GitHub"
        case .papersProducts: return "论文产品"
        }
    }

    var iconName: String {
        switch self {
        case .all: return "sparkles"
        case .aihot: return "flame.fill"
        case .hackernews: return "bubble.left.and.bubble.right.fill"
        case .github: return "chevron.left.forwardslash.chevron.right"
        case .papersProducts: return "doc.text.magnifyingglass"
        }
    }
}

struct RadarEditionSummary: Identifiable, Decodable, Equatable {
    let id: String
    let date: String
    let slot: String
    let title: String
    let headline: String
    let status: String
    let modelUsed: String
    let fallbackUsed: Bool
    let itemCount: Int
    let createdAt: String

    var slotLabel: String {
        switch slot {
        case "morning": return "晨报"
        case "evening": return "晚报"
        default: return "快报"
        }
    }

    var shortChipTitle: String {
        let md = date.count >= 10 ? String(date.dropFirst(5)) : date
        return "\(md) \(slotLabel)"
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, slot, title, headline, status
        case modelUsed = "model_used"
        case fallbackUsed = "fallback_used"
        case itemCount = "item_count"
        case createdAt = "created_at"
    }

    init(
        id: String,
        date: String,
        slot: String,
        title: String,
        headline: String,
        status: String = "ok",
        modelUsed: String = "",
        fallbackUsed: Bool = false,
        itemCount: Int = 0,
        createdAt: String = ""
    ) {
        self.id = id
        self.date = date
        self.slot = slot
        self.title = title
        self.headline = headline
        self.status = status
        self.modelUsed = modelUsed
        self.fallbackUsed = fallbackUsed
        self.itemCount = itemCount
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        date = (try? c.decode(String.self, forKey: .date)) ?? ""
        slot = (try? c.decode(String.self, forKey: .slot)) ?? "manual"
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        headline = (try? c.decode(String.self, forKey: .headline)) ?? ""
        status = (try? c.decode(String.self, forKey: .status)) ?? "ok"
        modelUsed = (try? c.decode(String.self, forKey: .modelUsed)) ?? ""
        fallbackUsed = (try? c.decode(Bool.self, forKey: .fallbackUsed)) ?? false
        itemCount = (try? c.decode(Int.self, forKey: .itemCount)) ?? 0
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
    }
}

struct RadarEdition: Identifiable, Decodable, Equatable {
    let id: String
    let date: String
    let slot: String
    let title: String
    let headline: String
    let executiveSummary: [String]
    let status: String
    let primaryModel: String
    let modelUsed: String
    let fallbackUsed: Bool
    let attempts: [RadarModelAttempt]
    let usage: RadarTokenUsage
    let sourceStats: [String: RadarSourceStat]
    let sections: [RadarSection]
    let itemCount: Int
    let createdAt: String

    var slotLabel: String {
        switch slot {
        case "morning": return "晨报"
        case "evening": return "晚报"
        default: return "快报"
        }
    }

    var shortModelName: String {
        if let slash = modelUsed.lastIndex(of: "/") {
            return String(modelUsed[modelUsed.index(after: slash)...])
        }
        return modelUsed
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, slot, title, headline, status, attempts, usage, sections
        case executiveSummary = "executive_summary"
        case primaryModel = "primary_model"
        case modelUsed = "model_used"
        case fallbackUsed = "fallback_used"
        case sourceStats = "source_stats"
        case itemCount = "item_count"
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        date = (try? c.decode(String.self, forKey: .date)) ?? ""
        slot = (try? c.decode(String.self, forKey: .slot)) ?? "manual"
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        headline = (try? c.decode(String.self, forKey: .headline)) ?? ""
        executiveSummary = (try? c.decode([String].self, forKey: .executiveSummary)) ?? []
        status = (try? c.decode(String.self, forKey: .status)) ?? "ok"
        primaryModel = (try? c.decode(String.self, forKey: .primaryModel)) ?? ""
        modelUsed = (try? c.decode(String.self, forKey: .modelUsed)) ?? ""
        fallbackUsed = (try? c.decode(Bool.self, forKey: .fallbackUsed)) ?? false
        attempts = (try? c.decode([RadarModelAttempt].self, forKey: .attempts)) ?? []
        usage = (try? c.decode(RadarTokenUsage.self, forKey: .usage)) ?? RadarTokenUsage()
        sourceStats = (try? c.decode([String: RadarSourceStat].self, forKey: .sourceStats)) ?? [:]
        sections = (try? c.decode([RadarSection].self, forKey: .sections)) ?? []
        itemCount = (try? c.decode(Int.self, forKey: .itemCount)) ?? sections.reduce(0) { $0 + $1.items.count }
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
    }
}

struct RadarSection: Identifiable, Decodable, Equatable {
    let id: String
    let title: String
    let summary: String
    let items: [RadarItem]

    private enum CodingKeys: String, CodingKey { case id, title, summary, items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        title = (try? c.decode(String.self, forKey: .title)) ?? id
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        items = (try? c.decode([RadarItem].self, forKey: .items)) ?? []
    }
}

struct RadarItem: Identifiable, Decodable, Equatable {
    let title: String
    let tag: String
    let takeaway: String
    let analysis: String
    let discussion: String
    let meta: String
    let url: String

    var id: String { "\(title)-\(url)" }

    var validURL: URL? {
        guard !url.isEmpty, let u = URL(string: url),
              let scheme = u.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else { return nil }
        return u
    }

    private enum CodingKeys: String, CodingKey {
        case title, tag, takeaway, analysis, discussion, meta, url
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        tag = (try? c.decode(String.self, forKey: .tag)) ?? ""
        takeaway = (try? c.decode(String.self, forKey: .takeaway)) ?? ""
        analysis = (try? c.decode(String.self, forKey: .analysis)) ?? ""
        discussion = (try? c.decode(String.self, forKey: .discussion)) ?? ""
        meta = (try? c.decode(String.self, forKey: .meta)) ?? ""
        url = (try? c.decode(String.self, forKey: .url)) ?? ""
    }
}

struct RadarModelAttempt: Identifiable, Decodable, Equatable {
    let model: String
    let ok: Bool
    let ms: Int
    let error: String

    var id: String { "\(model)-\(ms)-\(ok)" }

    private enum CodingKeys: String, CodingKey { case model, ok, ms, error }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = (try? c.decode(String.self, forKey: .model)) ?? ""
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        ms = (try? c.decode(Int.self, forKey: .ms)) ?? 0
        error = (try? c.decode(String.self, forKey: .error)) ?? ""
    }
}

struct RadarTokenUsage: Decodable, Equatable {
    let promptTokens: Int
    let completionTokens: Int
    let totalTokens: Int

    init(promptTokens: Int = 0, completionTokens: Int = 0, totalTokens: Int = 0) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
    }

    private enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case totalTokens = "total_tokens"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        promptTokens = (try? c.decode(Int.self, forKey: .promptTokens)) ?? 0
        completionTokens = (try? c.decode(Int.self, forKey: .completionTokens)) ?? 0
        totalTokens = (try? c.decode(Int.self, forKey: .totalTokens)) ?? 0
    }
}

struct RadarSourceStat: Decodable, Equatable {
    let ok: Bool
    let ms: Int
    let rawCount: Int
    let error: String?

    private enum CodingKeys: String, CodingKey {
        case ok, ms, error
        case rawCount = "raw_count"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        ms = (try? c.decode(Int.self, forKey: .ms)) ?? 0
        rawCount = (try? c.decode(Int.self, forKey: .rawCount)) ?? 0
        error = try? c.decode(String.self, forKey: .error)
    }
}

// MARK: - Config & Status Models

struct RadarSourcesConfig: Codable, Equatable {
    var aihot: Bool = true
    var hackernews: Bool = true
    var github: Bool = true
    var papersProducts: Bool = true

    private enum CodingKeys: String, CodingKey {
        case aihot, hackernews, github
        case papersProducts = "papers_products"
    }
}

struct RadarConfig: Codable, Equatable {
    var enabled: Bool = true
    var schedule: [String] = ["08:30", "20:30"]
    var timezone: String = "Asia/Shanghai"
    var primaryModel: String = "workbuddy/hy4flash-free"
    var fallbackModels: [String] = [
        "tokenhub/hy4-flash",
        "workbuddy/deepseek-v4.1-flash",
        "workbuddy/hy4flash",
        "sg/agy-tui/gemini-helium",
    ]
    var maxTokens: Int = 16384
    var temperature: Double = 0.3
    var sources: RadarSourcesConfig = RadarSourcesConfig()
    var customFocus: String = ""

    private enum CodingKeys: String, CodingKey {
        case enabled, schedule, timezone, temperature, sources
        case primaryModel = "primary_model"
        case fallbackModels = "fallback_models"
        case maxTokens = "max_tokens"
        case customFocus = "custom_focus"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        schedule = (try? c.decode([String].self, forKey: .schedule)) ?? ["08:30", "20:30"]
        timezone = (try? c.decode(String.self, forKey: .timezone)) ?? "Asia/Shanghai"
        primaryModel = (try? c.decode(String.self, forKey: .primaryModel)) ?? "workbuddy/hy4flash-free"
        fallbackModels = (try? c.decode([String].self, forKey: .fallbackModels)) ?? []
        maxTokens = (try? c.decode(Int.self, forKey: .maxTokens)) ?? 16384
        temperature = (try? c.decode(Double.self, forKey: .temperature)) ?? 0.3
        sources = (try? c.decode(RadarSourcesConfig.self, forKey: .sources)) ?? RadarSourcesConfig()
        customFocus = (try? c.decode(String.self, forKey: .customFocus)) ?? ""
    }
}

struct RadarAvailableModel: Identifiable, Decodable, Equatable {
    let id: String
    let provider: String
    let free: Bool

    var shortName: String {
        if let slash = id.lastIndex(of: "/") {
            return String(id[id.index(after: slash)...])
        }
        return id
    }
}

struct RadarStatusResponse: Decodable, Equatable {
    let ok: Bool
    let running: Bool
    let stage: String
    let startedAt: String?
    let lastError: String?
    let lastRunMs: Int?
    let nextRunAt: String?
    let latestEdition: RadarEditionSummary?
    let primaryModel: String?
    let enabled: Bool

    var stageLabel: String {
        switch stage {
        case "fetching_sources": return "正在抓取 4 大信源…"
        case "analyzing_with_ai": return "正在调用 AI 深度分析…"
        case "error": return "上次运行异常"
        default: return "就绪"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case ok, running, stage, enabled
        case startedAt = "started_at"
        case lastError = "last_error"
        case lastRunMs = "last_run_ms"
        case nextRunAt = "next_run_at"
        case latestEdition = "latest_edition"
        case primaryModel = "primary_model"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        running = (try? c.decode(Bool.self, forKey: .running)) ?? false
        stage = (try? c.decode(String.self, forKey: .stage)) ?? "idle"
        startedAt = try? c.decode(String.self, forKey: .startedAt)
        lastError = try? c.decode(String.self, forKey: .lastError)
        lastRunMs = try? c.decode(Int.self, forKey: .lastRunMs)
        nextRunAt = try? c.decode(String.self, forKey: .nextRunAt)
        latestEdition = try? c.decode(RadarEditionSummary.self, forKey: .latestEdition)
        primaryModel = try? c.decode(String.self, forKey: .primaryModel)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
    }
}

struct RadarEditionsListResponse: Decodable, Equatable {
    let editions: [RadarEditionSummary]
}

struct RadarEditionResponse: Decodable, Equatable {
    let edition: RadarEdition?
}

struct RadarConfigResponse: Decodable, Equatable {
    let config: RadarConfig
    let availableModels: [RadarAvailableModel]
    let nextRunAt: String?

    private enum CodingKeys: String, CodingKey {
        case config
        case availableModels = "available_models"
        case nextRunAt = "next_run_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        config = (try? c.decode(RadarConfig.self, forKey: .config)) ?? RadarConfig()
        availableModels = (try? c.decode([RadarAvailableModel].self, forKey: .availableModels)) ?? []
        nextRunAt = try? c.decode(String.self, forKey: .nextRunAt)
    }
}

struct RadarRunResponse: Decodable, Equatable {
    let started: Bool
    let message: String
    let status: RadarStatusResponse?
}
