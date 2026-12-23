import Foundation

enum MagpieClientError: LocalizedError, Equatable {
    case invalidEndpoint
    case missingAPIKey
    case mtlsCertificateMissing(String)
    case unauthorized
    case forbidden(String)
    case httpError(Int, String)
    case decodingFailed(String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Magpie 网关地址无效，请检查配置。"
        case .missingAPIKey:
            return "缺少网关密钥，请重新导入 Magpie 配置链接。"
        case let .mtlsCertificateMissing(host):
            return "尚未在设备中登记 \(host) 的 mTLS 证书，请先在「设备与身份」检查证书状态。"
        case .unauthorized:
            return "网关密钥无效或已停用（401），请核对或重新导入。"
        case let .forbidden(detail):
            return detail.isEmpty ? "访问被拒绝（403）：请确认设备 mTLS 证书已授权且密钥具备管理权限。" : detail
        case let .httpError(code, detail):
            return detail.isEmpty ? "网关返回错误（HTTP \(code)）。" : "HTTP \(code)：\(detail)"
        case let .decodingFailed(detail):
            return "解析网关数据失败：\(detail)"
        case let .transport(detail):
            return "无法连接到 Magpie 网关：\(detail)"
        }
    }
}

/// Presents the enrolled Moonshot mTLS client certificate (`RelayClientCertificateStore`)
/// on both session-level and task-level TLS challenges.
private final class MagpieMTLSDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    private let targetHost: String
    private let useMTLS: Bool

    init(targetHost: String, useMTLS: Bool) {
        self.targetHost = targetHost
        self.useMTLS = useMTLS
        super.init()
    }

    private func handleChallenge(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if useMTLS,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate,
           let cred = RelayClientCertificateStore.shared.urlCredential(for: targetHost)
        {
            completionHandler(.useCredential, cred)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }
}

/// HTTP client for Magpie's official observability (`/v1/magpie/quotas`, `/usage`, `/accounts`)
/// and management (`/v1/magpie/admin/*`) APIs over mTLS + Bearer gateway key.
actor MagpieClient {
    private struct ErrorEnvelope: Decodable {
        let error: ErrorBody?
        let message: String?

        enum ErrorBody: Decodable {
            case text(String)
            case object(String)

            init(from decoder: Decoder) throws {
                if let str = try? decoder.singleValueContainer().decode(String.self) {
                    self = .text(str)
                    return
                }
                struct Inner: Decodable { let message: String? }
                let inner = try decoder.singleValueContainer().decode(Inner.self)
                self = .object(inner.message ?? "")
            }

            var text: String {
                switch self {
                case let .text(s), let .object(s): return s
                }
            }
        }

        var displayMessage: String {
            if let e = error?.text, !e.isEmpty { return e }
            if let m = message, !m.isEmpty { return m }
            return ""
        }
    }

    // MARK: - Dashboard Reads

    func fetchQuotas(
        profile: MagpieGatewayProfile,
        apiKey: String,
        keptOnly: Bool = false
    ) async throws -> [MagpieQuotaEntry] {
        let path = keptOnly ? "/v1/magpie/quotas?kept=1" : "/v1/magpie/quotas"
        let res: MagpieQuotaListResponse = try await request(profile: profile, apiKey: apiKey, method: "GET", path: path)
        return res.data
    }

    func refreshProviderQuota(
        profile: MagpieGatewayProfile,
        apiKey: String,
        provider: String
    ) async throws -> [MagpieQuotaEntry] {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=?+#")
        let encoded = provider.addingPercentEncoding(withAllowedCharacters: allowed) ?? provider
        let res: MagpieQuotaListResponse = try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/quotas/refresh?provider=\(encoded)",
            body: EmptyBody(),
            timeout: 30
        )
        return res.data
    }

    func refreshQuotas(
        profile: MagpieGatewayProfile,
        apiKey: String,
        deferredProviders: [String] = []
    ) async throws -> [MagpieQuotaEntry] {
        let initial: MagpieQuotaListResponse = try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/quotas/refresh",
            body: EmptyBody(),
            timeout: 30
        )
        // Magpie's global `/quotas/refresh` skips `readWhenAsked`/`readDeferred`
        // providers (such as Antigravity `sg/agy-tui`); probe them explicitly by
        // `?provider=` so their snapshots never stay days out of date.
        let targets = Array(
            Set(
                deferredProviders + initial.data
                    .filter(\.needsTargetedRefresh)
                    .map(\.provider)
            )
        ).filter { !$0.isEmpty }
        if !targets.isEmpty {
            await withTaskGroup(of: Void.self) { group in
                for provider in targets {
                    group.addTask { [self] in
                        _ = try? await self.refreshProviderQuota(
                            profile: profile,
                            apiKey: apiKey,
                            provider: provider
                        )
                    }
                }
            }
        }
        return try await fetchQuotas(profile: profile, apiKey: apiKey, keptOnly: false)
    }

    func fetchAccounts(profile: MagpieGatewayProfile, apiKey: String) async throws -> [MagpieAccountEntry] {
        let res: MagpieAccountsResponse = try await request(profile: profile, apiKey: apiKey, method: "GET", path: "/v1/magpie/accounts")
        return res.data
    }

    func fetchUsage(
        profile: MagpieGatewayProfile,
        apiKey: String,
        period: MagpieUsagePeriod
    ) async throws -> MagpieUsageSummary {
        try await request(profile: profile, apiKey: apiKey, method: "GET", path: "/v1/magpie/usage?period=\(period.rawValue)")
    }

    func fetchRequests(
        profile: MagpieGatewayProfile,
        apiKey: String,
        period: MagpieUsagePeriod,
        limit: Int = 50
    ) async throws -> MagpieRequestsResponse {
        try await request(
            profile: profile,
            apiKey: apiKey,
            method: "GET",
            path: "/v1/magpie/usage/requests?period=\(period.rawValue)&limit=\(limit)"
        )
    }

    // MARK: - Admin Control Plane

    func fetchProviders(profile: MagpieGatewayProfile, apiKey: String) async throws -> MagpieProvidersResponse {
        try await request(profile: profile, apiKey: apiKey, method: "GET", path: "/v1/magpie/admin/providers")
    }

    func setProviderEnabled(
        profile: MagpieGatewayProfile,
        apiKey: String,
        providerID: String,
        enabled: Bool
    ) async throws -> MagpieProvidersResponse {
        let action = enabled ? "on" : "off"
        return try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/provider/\(action)",
            body: IDBody(id: providerID)
        )
    }

    func testProvider(
        profile: MagpieGatewayProfile,
        apiKey: String,
        providerID: String
    ) async throws -> [MagpieProtocolTestResult] {
        let res: MagpieProviderTestResponse = try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/provider/test",
            body: IDBody(id: providerID),
            timeout: 35
        )
        return res.results
    }

    func refreshProviderModels(
        profile: MagpieGatewayProfile,
        apiKey: String,
        providerID: String
    ) async throws -> MagpieProvidersResponse {
        try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/provider/models",
            body: IDBody(id: providerID),
            timeout: 30
        )
    }

    func setProviderRouting(
        profile: MagpieGatewayProfile,
        apiKey: String,
        providerID: String,
        routing: String
    ) async throws -> MagpieProvidersResponse {
        struct Body: Encodable {
            let id: String
            let routing: String
        }
        return try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/provider/route",
            body: Body(id: providerID, routing: routing)
        )
    }

    func fetchRoutingGroups(profile: MagpieGatewayProfile, apiKey: String) async throws -> [MagpieRoutingGroup] {
        let res: MagpieRoutingGroupsResponse = try await request(profile: profile, apiKey: apiKey, method: "GET", path: "/v1/magpie/admin/routing-groups")
        return res.groups
    }

    func setRoutingGroupEnabled(
        profile: MagpieGatewayProfile,
        apiKey: String,
        groupID: String,
        enabled: Bool
    ) async throws -> [MagpieRoutingGroup] {
        struct Body: Encodable {
            let id: String
            let on: Bool
        }
        let res: MagpieRoutingGroupsResponse = try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/routing-groups/switch",
            body: Body(id: groupID, on: enabled)
        )
        return res.groups
    }

    func fetchGatewayKeys(profile: MagpieGatewayProfile, apiKey: String) async throws -> [MagpieGatewayKeyItem] {
        let res: MagpieGatewayKeysResponse = try await request(profile: profile, apiKey: apiKey, method: "GET", path: "/v1/magpie/admin/gateway-keys")
        return res.keys
    }

    func addGatewayKey(
        profile: MagpieGatewayProfile,
        apiKey: String,
        name: String
    ) async throws -> MagpieGatewayKeysResponse {
        struct Body: Encodable { let name: String }
        return try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/gateway-keys/add-key",
            body: Body(name: name)
        )
    }

    func setGatewayKeyEnabled(
        profile: MagpieGatewayProfile,
        apiKey: String,
        keyID: String,
        enabled: Bool
    ) async throws -> [MagpieGatewayKeyItem] {
        struct Body: Encodable { let key: String }
        let action = enabled ? "on-key" : "off-key"
        let res: MagpieGatewayKeysResponse = try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/gateway-keys/\(action)",
            body: Body(key: keyID)
        )
        return res.keys
    }

    func removeGatewayKey(
        profile: MagpieGatewayProfile,
        apiKey: String,
        keyID: String
    ) async throws -> [MagpieGatewayKeyItem] {
        struct Body: Encodable { let key: String }
        let res: MagpieGatewayKeysResponse = try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/gateway-keys/remove-key",
            body: Body(key: keyID)
        )
        return res.keys
    }

    // MARK: - Remote OAuth Sign-In

    func startSignIn(
        profile: MagpieGatewayProfile,
        apiKey: String,
        agent: String
    ) async throws -> MagpieSignInSession {
        struct Body: Encodable { let agent: String }
        return try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/signin",
            body: Body(agent: agent)
        )
    }

    func pollSignIn(
        profile: MagpieGatewayProfile,
        apiKey: String,
        sessionID: String
    ) async throws -> MagpieSignInSession {
        let segment = try Self.pathSegment(sessionID)
        return try await request(
            profile: profile,
            apiKey: apiKey,
            method: "GET",
            path: "/v1/magpie/admin/signin/\(segment)"
        )
    }

    func submitSignInCallback(
        profile: MagpieGatewayProfile,
        apiKey: String,
        sessionID: String,
        callbackURL: String
    ) async throws -> MagpieSignInSession {
        struct Body: Encodable { let url: String }
        let segment = try Self.pathSegment(sessionID)
        return try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/signin/\(segment)/callback",
            body: Body(url: callbackURL)
        )
    }

    func cancelSignIn(
        profile: MagpieGatewayProfile,
        apiKey: String,
        sessionID: String
    ) async throws {
        let segment = try Self.pathSegment(sessionID)
        let _: EmptyResponse = try await request(
            profile: profile,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/magpie/admin/signin/\(segment)/cancel",
            body: EmptyBody()
        )
    }

    private static let pathSegmentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// Percent-encodes a server-supplied id for use as one URL path segment, so
    /// it can't add `/`, `?`, `#` or `..` to the request path.
    static func pathSegment(_ raw: String) throws -> String {
        guard !raw.isEmpty, raw.count <= 256, raw != ".", raw != "..",
              let encoded = raw.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed)
        else { throw MagpieClientError.invalidEndpoint }
        return encoded
    }

    // MARK: - Core HTTP Engine

    private struct EmptyBody: Encodable {}
    private struct EmptyResponse: Decodable {}
    private struct IDBody: Encodable { let id: String }

    static func candidateURLs(for profile: MagpieGatewayProfile, path: String) -> [URL] {
        let cleanBase = MagpieGatewayProfile.normalizeBaseURL(profile.baseURL)
        let suffix = path.hasPrefix("/") ? path : "/\(path)"
        guard let primary = URL(string: cleanBase + suffix) else { return [] }
        var urls = [primary]

        if profile.isHTTPS,
           let fallbackPort = profile.fallbackPort,
           let parts = URLComponents(url: primary, resolvingAgainstBaseURL: false),
           (parts.port == nil || parts.port == 443),
           fallbackPort != 443
        {
            var alt = parts
            alt.port = fallbackPort
            if let altURL = alt.url {
                urls.append(altURL)
            }
        }
        return urls
    }

    private func request<T: Decodable>(
        profile: MagpieGatewayProfile,
        apiKey: String,
        method: String,
        path: String,
        timeout: TimeInterval = 18
    ) async throws -> T {
        try await send(profile: profile, apiKey: apiKey, method: method, path: path, bodyData: nil, timeout: timeout)
    }

    private func request<T: Decodable, B: Encodable>(
        profile: MagpieGatewayProfile,
        apiKey: String,
        method: String,
        path: String,
        body: B,
        timeout: TimeInterval = 18
    ) async throws -> T {
        let data = try JSONEncoder().encode(body)
        return try await send(profile: profile, apiKey: apiKey, method: method, path: path, bodyData: data, timeout: timeout)
    }

    private func send<T: Decodable>(
        profile: MagpieGatewayProfile,
        apiKey: String,
        method: String,
        path: String,
        bodyData: Data?,
        timeout: TimeInterval
    ) async throws -> T {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw MagpieClientError.missingAPIKey }

        let urls = Self.candidateURLs(for: profile, path: path)
        guard !urls.isEmpty else { throw MagpieClientError.invalidEndpoint }

        var lastTransportError: Error?

        for (index, url) in urls.enumerated() {
            let delegate = MagpieMTLSDelegate(targetHost: url.host ?? profile.host, useMTLS: profile.useMTLS)
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout + 5
            config.allowsCellularAccess = true
            config.allowsExpensiveNetworkAccess = true
            config.allowsConstrainedNetworkAccess = true
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }

            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("Moonshot-iOS/1.0", forHTTPHeaderField: "User-Agent")
            if let bodyData {
                req.httpBody = bodyData
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }

            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw MagpieClientError.transport("无效的 HTTP 响应")
                }
                if http.statusCode == 401 {
                    throw MagpieClientError.unauthorized
                }
                if http.statusCode == 403 {
                    let detail = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.displayMessage ?? ""
                    if detail.isEmpty, profile.useMTLS,
                       RelayClientCertificateStore.shared.urlCredential(for: profile.host) == nil
                    {
                        throw MagpieClientError.mtlsCertificateMissing(profile.host)
                    }
                    throw MagpieClientError.forbidden(detail)
                }
                guard (200...299).contains(http.statusCode) else {
                    let detail = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.displayMessage
                        ?? String(data: data.prefix(200), encoding: .utf8) ?? ""
                    throw MagpieClientError.httpError(http.statusCode, detail)
                }

                if T.self == EmptyResponse.self {
                    return EmptyResponse() as! T
                }
                do {
                    return try JSONDecoder().decode(T.self, from: data)
                } catch {
                    throw MagpieClientError.decodingFailed(error.localizedDescription)
                }
            } catch let clientError as MagpieClientError {
                throw clientError
            } catch {
                lastTransportError = error
                if index + 1 < urls.count {
                    continue
                }
            }
        }

        throw MagpieClientError.transport(lastTransportError?.localizedDescription ?? "网络请求失败")
    }
}
