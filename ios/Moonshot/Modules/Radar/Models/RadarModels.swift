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

        if parts.path.lowercased().hasSuffix("/magpie-api") {
            let prefix = String(parts.path.dropLast("/magpie-api".count))
            parts.path = prefix + "/radar-api"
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
    let situation: RadarSituation?
    let status: String
    let primaryModel: String
    let modelUsed: String
    let fallbackUsed: Bool
    let attempts: [RadarModelAttempt]
    let usage: RadarTokenUsage
    let sourceStats: [String: RadarSourceStat]
    let sections: [RadarSection]
    let pushResults: [RadarPushResult]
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
        case id, date, slot, title, headline, situation, status, attempts, usage, sections
        case executiveSummary = "executive_summary"
        case primaryModel = "primary_model"
        case modelUsed = "model_used"
        case fallbackUsed = "fallback_used"
        case sourceStats = "source_stats"
        case pushResults = "push_results"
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
        situation = try? c.decode(RadarSituation.self, forKey: .situation)
        status = (try? c.decode(String.self, forKey: .status)) ?? "ok"
        primaryModel = (try? c.decode(String.self, forKey: .primaryModel)) ?? ""
        modelUsed = (try? c.decode(String.self, forKey: .modelUsed)) ?? ""
        fallbackUsed = (try? c.decode(Bool.self, forKey: .fallbackUsed)) ?? false
        attempts = (try? c.decode([RadarModelAttempt].self, forKey: .attempts)) ?? []
        usage = (try? c.decode(RadarTokenUsage.self, forKey: .usage)) ?? RadarTokenUsage()
        sourceStats = (try? c.decode([String: RadarSourceStat].self, forKey: .sourceStats)) ?? [:]
        sections = (try? c.decode([RadarSection].self, forKey: .sections)) ?? []
        pushResults = (try? c.decode([RadarPushResult].self, forKey: .pushResults)) ?? []
        itemCount = (try? c.decode(Int.self, forKey: .itemCount)) ?? sections.reduce(0) { $0 + $1.items.count }
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
    }
}

// MARK: - AI Situation Intelligence Models (Word Cloud, Sector Heat, Convergence, Debates, Action Radar)

struct RadarSituation: Decodable, Equatable {
    let mood: String
    let moodTone: String
    let strategicVerdict: String
    let wordCloud: [RadarWordCloudTerm]
    let sectorHeat: [RadarSectorHeat]
    let crossSourceSignals: [RadarCrossSourceSignal]
    let debates: [RadarDebate]
    let actionRadar: RadarActionRadar
    let lessons: [RadarLesson]
    let lessonModel: String

    private enum CodingKeys: String, CodingKey {
        case mood, debates, lessons
        case lessonModel = "lesson_model"
        case moodTone = "mood_tone"
        case strategicVerdict = "strategic_verdict"
        case wordCloud = "word_cloud"
        case sectorHeat = "sector_heat"
        case crossSourceSignals = "cross_source_signals"
        case actionRadar = "action_radar"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mood = (try? c.decode(String.self, forKey: .mood)) ?? "高度活跃"
        moodTone = (try? c.decode(String.self, forKey: .moodTone)) ?? "rising"
        strategicVerdict = (try? c.decode(String.self, forKey: .strategicVerdict)) ?? ""
        wordCloud = (try? c.decode([RadarWordCloudTerm].self, forKey: .wordCloud)) ?? []
        sectorHeat = (try? c.decode([RadarSectorHeat].self, forKey: .sectorHeat)) ?? []
        crossSourceSignals = (try? c.decode([RadarCrossSourceSignal].self, forKey: .crossSourceSignals)) ?? []
        debates = (try? c.decode([RadarDebate].self, forKey: .debates)) ?? []
        actionRadar = (try? c.decode(RadarActionRadar.self, forKey: .actionRadar)) ?? RadarActionRadar()
        lessonModel = (try? c.decode(String.self, forKey: .lessonModel)) ?? ""
        lessons = (try? c.decode([RadarLesson].self, forKey: .lessons)) ?? []
    }
}

// Lessons reference this edition's articles by one-based position, never by a model-generated URL.
struct RadarLesson: Decodable, Identifiable, Equatable {
    struct Perspective: Decodable, Equatable {
        let angle: String
        let insight: String
    }

    struct Reading: Identifiable {
        let id: String
        let section: RadarSection
        let index: Int
        var item: RadarItem { section.items[index] }
    }

    let concept: String
    let intuition: String
    let mechanism: String
    let perspectives: [Perspective]
    let example: String
    let counterexample: String
    let experiment: String
    let question: String
    let answer: String
    let sources: [String]

    var id: String { concept.lowercased() }
    var isReadable: Bool { !concept.isEmpty && !intuition.isEmpty && !mechanism.isEmpty }
    var hasQuiz: Bool { !question.isEmpty && !answer.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case concept, intuition, mechanism, perspectives, example, counterexample, experiment, question, answer, sources
    }

    init(from decoder: Decoder) throws {
        // A malformed lesson must not take the rest of a day's lessons down with it.
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String {
            (try? c?.decode(String.self, forKey: key))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        concept = text(.concept)
        intuition = text(.intuition)
        mechanism = text(.mechanism)
        example = text(.example)
        counterexample = text(.counterexample)
        experiment = text(.experiment)
        question = text(.question)
        answer = text(.answer)
        sources = (try? c?.decode([String].self, forKey: .sources)) ?? []
        perspectives = ((try? c?.decode([Perspective].self, forKey: .perspectives)) ?? [])
            .filter { !$0.angle.isEmpty && !$0.insight.isEmpty }
    }

    func readings(in sections: [RadarSection]) -> [Reading] {
        var seen = Set<String>()
        return sources.compactMap { ref in
            let parts = ref.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let n = Int(parts[1]), n > 0, String(n) == parts[1],
                  let section = sections.first(where: { $0.id == parts[0] }),
                  n <= section.items.count, seen.insert(ref).inserted else { return nil }
            return Reading(id: ref, section: section, index: n - 1)
        }
    }
}

extension RadarEdition {
    var lessons: [RadarLesson] {
        var seen = Set<String>()
        return (situation?.lessons ?? []).filter {
            $0.isReadable && !$0.readings(in: sections).isEmpty && seen.insert($0.id).inserted
        }
    }
}

struct RadarWordCloudTerm: Identifiable, Decodable, Equatable {
    let term: String
    let weight: Int
    let count: Int
    let sentiment: String
    let category: String

    var id: String { term.lowercased() }

    private enum CodingKeys: String, CodingKey { case term, weight, count, sentiment, category }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        term = (try? c.decode(String.self, forKey: .term)) ?? ""
        weight = (try? c.decode(Int.self, forKey: .weight)) ?? 5
        count = (try? c.decode(Int.self, forKey: .count)) ?? 0
        sentiment = (try? c.decode(String.self, forKey: .sentiment)) ?? "neutral"
        category = (try? c.decode(String.self, forKey: .category)) ?? ""
    }
}

struct RadarSectorHeat: Identifiable, Decodable, Equatable {
    let name: String
    let count: Int
    let heat: Int
    let trend: String
    let note: String

    var id: String { name }

    private enum CodingKeys: String, CodingKey { case name, count, heat, trend, note }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        count = (try? c.decode(Int.self, forKey: .count)) ?? 0
        heat = (try? c.decode(Int.self, forKey: .heat)) ?? 50
        trend = (try? c.decode(String.self, forKey: .trend)) ?? "steady"
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
    }
}

struct RadarCrossSourceSignal: Identifiable, Decodable, Equatable {
    let topic: String
    let sources: [String]
    let strength: String
    let summary: String

    var id: String { topic }

    private enum CodingKeys: String, CodingKey { case topic, sources, strength, summary }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        topic = (try? c.decode(String.self, forKey: .topic)) ?? ""
        sources = (try? c.decode([String].self, forKey: .sources)) ?? []
        strength = (try? c.decode(String.self, forKey: .strength)) ?? "跨源共振"
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
    }
}

struct RadarDebate: Identifiable, Decodable, Equatable {
    let topic: String
    let proLabel: String
    let proView: String
    let conLabel: String
    let conView: String
    let takeaway: String

    var id: String { topic }

    private enum CodingKeys: String, CodingKey {
        case topic, takeaway
        case proLabel = "pro_label"
        case proView = "pro_view"
        case conLabel = "con_label"
        case conView = "con_view"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        topic = (try? c.decode(String.self, forKey: .topic)) ?? ""
        proLabel = (try? c.decode(String.self, forKey: .proLabel)) ?? "支持派"
        proView = (try? c.decode(String.self, forKey: .proView)) ?? ""
        conLabel = (try? c.decode(String.self, forKey: .conLabel)) ?? "质疑派"
        conView = (try? c.decode(String.self, forKey: .conView)) ?? ""
        takeaway = (try? c.decode(String.self, forKey: .takeaway)) ?? ""
    }
}

struct RadarActionRadar: Decodable, Equatable {
    let opportunities: [String]
    let watchClosely: [String]
    let risks: [String]

    var isEmpty: Bool {
        opportunities.isEmpty && watchClosely.isEmpty && risks.isEmpty
    }

    init(opportunities: [String] = [], watchClosely: [String] = [], risks: [String] = []) {
        self.opportunities = opportunities
        self.watchClosely = watchClosely
        self.risks = risks
    }

    private enum CodingKeys: String, CodingKey {
        case opportunities, risks
        case watchClosely = "watch_closely"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        opportunities = (try? c.decode([String].self, forKey: .opportunities)) ?? []
        watchClosely = (try? c.decode([String].self, forKey: .watchClosely)) ?? []
        risks = (try? c.decode([String].self, forKey: .risks)) ?? []
    }
}

struct RadarSection: Identifiable, Decodable, Equatable {
    let id: String
    let title: String
    let summary: String
    let highlights: [String]
    let items: [RadarItem]

    private enum CodingKeys: String, CodingKey { case id, title, summary, highlights, items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        title = (try? c.decode(String.self, forKey: .title)) ?? id
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        highlights = (try? c.decode([String].self, forKey: .highlights)) ?? []
        items = (try? c.decode([RadarItem].self, forKey: .items)) ?? []
    }
}

struct RadarItem: Identifiable, Decodable, Equatable, Hashable {
    let title: String
    let subtitle: String
    let tag: String
    let score: Int
    let takeaway: String
    let keyPoints: [String]
    let analysis: String
    let whyItMatters: String
    let discussion: String
    let entities: [String]
    let meta: String
    let url: String
    let secondaryURL: String

    var id: String { "\(title)|\(url)" }

    var validURL: URL? { Self.parseHTTPURL(url) }
    var validSecondaryURL: URL? { Self.parseHTTPURL(secondaryURL) }

    var secondaryLinkLabel: String {
        if secondaryURL.contains("news.ycombinator.com") { return "HN 讨论区" }
        if secondaryURL.contains("github.com") { return "GitHub 仓库" }
        return "延伸链接"
    }

    var primaryLinkLabel: String {
        if url.contains("github.com") { return "打开 GitHub" }
        if url.contains("huggingface.co") || url.contains("arxiv.org") { return "查看论文" }
        if url.contains("producthunt.com") { return "访问 Product Hunt" }
        if url.contains("news.ycombinator.com") { return "查看 HN 讨论" }
        return "阅读原文"
    }

    var hasRichDetail: Bool {
        !keyPoints.isEmpty || !analysis.isEmpty || !whyItMatters.isEmpty || !discussion.isEmpty
    }

    func matches(keyword raw: String) -> Bool {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        let blob = [title, subtitle, tag, takeaway, analysis, whyItMatters, discussion, entities.joined(separator: " ")]
            .joined(separator: " ")
            .lowercased()
        return blob.contains(q)
    }

    private static func parseHTTPURL(_ raw: String) -> URL? {
        guard !raw.isEmpty, let u = URL(string: raw),
              let scheme = u.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else { return nil }
        return u
    }

    private enum CodingKeys: String, CodingKey {
        case title, subtitle, tag, score, takeaway, analysis, discussion, entities, meta, url
        case keyPoints = "key_points"
        case whyItMatters = "why_it_matters"
        case secondaryURL = "secondary_url"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        subtitle = (try? c.decode(String.self, forKey: .subtitle)) ?? ""
        tag = (try? c.decode(String.self, forKey: .tag)) ?? ""
        score = (try? c.decode(Int.self, forKey: .score)) ?? 4
        takeaway = (try? c.decode(String.self, forKey: .takeaway)) ?? ""
        keyPoints = (try? c.decode([String].self, forKey: .keyPoints)) ?? []
        analysis = (try? c.decode(String.self, forKey: .analysis)) ?? ""
        whyItMatters = (try? c.decode(String.self, forKey: .whyItMatters)) ?? ""
        discussion = (try? c.decode(String.self, forKey: .discussion)) ?? ""
        entities = (try? c.decode([String].self, forKey: .entities)) ?? []
        meta = (try? c.decode(String.self, forKey: .meta)) ?? ""
        url = (try? c.decode(String.self, forKey: .url)) ?? ""
        secondaryURL = (try? c.decode(String.self, forKey: .secondaryURL)) ?? ""
    }
}

// MARK: - On-Demand Article Deep-Dive

struct RadarDeepDive: Decodable, Equatable {
    let cacheKey: String
    let title: String
    let fetchedSource: Bool
    let fetchedURL: String
    let modelUsed: String
    let fallbackUsed: Bool
    let tldr: String
    let mechanism: String
    let strengths: [String]
    let risksAndLimits: [String]
    let actionableTakeaways: [String]
    let followUpQuestions: [String]
    let lesson: RadarLesson?
    let createdAt: String
    let cached: Bool

    var shortModelName: String {
        if let slash = modelUsed.lastIndex(of: "/") {
            return String(modelUsed[modelUsed.index(after: slash)...])
        }
        return modelUsed
    }

    private enum CodingKeys: String, CodingKey {
        case title, tldr, mechanism, strengths, cached, lesson
        case cacheKey = "cache_key"
        case fetchedSource = "fetched_source"
        case fetchedURL = "fetched_url"
        case modelUsed = "model_used"
        case fallbackUsed = "fallback_used"
        case risksAndLimits = "risks_and_limits"
        case actionableTakeaways = "actionable_takeaways"
        case followUpQuestions = "follow_up_questions"
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cacheKey = (try? c.decode(String.self, forKey: .cacheKey)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        fetchedSource = (try? c.decode(Bool.self, forKey: .fetchedSource)) ?? false
        fetchedURL = (try? c.decode(String.self, forKey: .fetchedURL)) ?? ""
        modelUsed = (try? c.decode(String.self, forKey: .modelUsed)) ?? ""
        fallbackUsed = (try? c.decode(Bool.self, forKey: .fallbackUsed)) ?? false
        tldr = (try? c.decode(String.self, forKey: .tldr)) ?? ""
        mechanism = (try? c.decode(String.self, forKey: .mechanism)) ?? ""
        strengths = (try? c.decode([String].self, forKey: .strengths)) ?? []
        risksAndLimits = (try? c.decode([String].self, forKey: .risksAndLimits)) ?? []
        actionableTakeaways = (try? c.decode([String].self, forKey: .actionableTakeaways)) ?? []
        followUpQuestions = (try? c.decode([String].self, forKey: .followUpQuestions)) ?? []
        let decoded = try? c.decode(RadarLesson.self, forKey: .lesson)
        lesson = decoded?.isReadable == true ? decoded : nil
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        cached = (try? c.decode(Bool.self, forKey: .cached)) ?? false
    }
}

struct RadarDeepDiveResponse: Decodable, Equatable {
    let deepDive: RadarDeepDive

    private enum CodingKeys: String, CodingKey {
        case deepDive = "deep_dive"
    }
}

// MARK: - Diagnostics & Push Results

struct RadarPushResult: Identifiable, Decodable, Equatable {
    let channel: String
    let ok: Bool
    let ms: Int
    let error: String

    var id: String { "\(channel)-\(ok)-\(ms)" }

    var channelLabel: String {
        switch channel {
        case "feishu": return "飞书机器人"
        case "bark": return "Bark (iOS)"
        case "webhook": return "Webhook"
        default: return channel
        }
    }

    private enum CodingKeys: String, CodingKey { case channel, ok, ms, error }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        channel = (try? c.decode(String.self, forKey: .channel)) ?? ""
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        ms = (try? c.decode(Int.self, forKey: .ms)) ?? 0
        error = (try? c.decode(String.self, forKey: .error)) ?? ""
    }
}

struct RadarPushResponse: Decodable, Equatable {
    let ok: Bool
    let results: [RadarPushResult]
    let error: String?

    private enum CodingKeys: String, CodingKey { case ok, results, error }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        results = (try? c.decode([RadarPushResult].self, forKey: .results)) ?? []
        error = try? c.decode(String.self, forKey: .error)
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

struct RadarPushConfig: Codable, Equatable {
    var feishuEnabled: Bool = true
    var pushOnManual: Bool = false
    var barkURL: String = ""
    var webhookURL: String = ""

    private enum CodingKeys: String, CodingKey {
        case feishuEnabled = "feishu_enabled"
        case pushOnManual = "push_on_manual"
        case barkURL = "bark_url"
        case webhookURL = "webhook_url"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        feishuEnabled = (try? c.decode(Bool.self, forKey: .feishuEnabled)) ?? true
        pushOnManual = (try? c.decode(Bool.self, forKey: .pushOnManual)) ?? false
        barkURL = (try? c.decode(String.self, forKey: .barkURL)) ?? ""
        webhookURL = (try? c.decode(String.self, forKey: .webhookURL)) ?? ""
    }
}

struct RadarConfig: Codable, Equatable {
    var enabled: Bool = true
    var schedule: [String] = ["08:30", "20:30"]
    var timezone: String = "Asia/Shanghai"
    var itemsPerSection: Int = 10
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
    var push: RadarPushConfig = RadarPushConfig()
    var customFocus: String = ""

    private enum CodingKeys: String, CodingKey {
        case enabled, schedule, timezone, temperature, sources, push
        case itemsPerSection = "items_per_section"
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
        itemsPerSection = (try? c.decode(Int.self, forKey: .itemsPerSection)) ?? 10
        primaryModel = (try? c.decode(String.self, forKey: .primaryModel)) ?? "workbuddy/hy4flash-free"
        fallbackModels = (try? c.decode([String].self, forKey: .fallbackModels)) ?? []
        maxTokens = (try? c.decode(Int.self, forKey: .maxTokens)) ?? 16384
        temperature = (try? c.decode(Double.self, forKey: .temperature)) ?? 0.3
        sources = (try? c.decode(RadarSourcesConfig.self, forKey: .sources)) ?? RadarSourcesConfig()
        push = (try? c.decode(RadarPushConfig.self, forKey: .push)) ?? RadarPushConfig()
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
    let feishuConfigured: Bool

    var stageLabel: String {
        if stage.hasPrefix("analyzing_with_ai:") {
            let prog = stage.replacingOccurrences(of: "analyzing_with_ai:", with: "")
            return "正在并行 AI 深度分析（\(prog) 栏目）…"
        }
        switch stage {
        case "fetching_sources": return "正在抓取 4 大信源…"
        case "analyzing_with_ai": return "正在并行 AI 深度分析…"
        case "synthesizing_headline": return "正在整理局势、课堂和自测题…"
        case "delivering_push": return "正在发送推送通知…"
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
        case feishuConfigured = "feishu_configured"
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
        feishuConfigured = (try? c.decode(Bool.self, forKey: .feishuConfigured)) ?? false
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
    let feishuConfigured: Bool

    private enum CodingKeys: String, CodingKey {
        case config
        case availableModels = "available_models"
        case nextRunAt = "next_run_at"
        case feishuConfigured = "feishu_configured"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        config = (try? c.decode(RadarConfig.self, forKey: .config)) ?? RadarConfig()
        availableModels = (try? c.decode([RadarAvailableModel].self, forKey: .availableModels)) ?? []
        nextRunAt = try? c.decode(String.self, forKey: .nextRunAt)
        feishuConfigured = (try? c.decode(Bool.self, forKey: .feishuConfigured)) ?? false
    }
}

struct RadarRunResponse: Decodable, Equatable {
    let started: Bool
    let message: String
    let status: RadarStatusResponse?
}
