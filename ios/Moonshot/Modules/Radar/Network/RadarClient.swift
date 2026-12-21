import Foundation

private final class RadarMTLSDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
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

actor RadarClient {
    private struct ErrorEnvelope: Decodable {
        let error: String?
        let message: String?
    }

    static func candidateURLs(for endpoint: RadarEndpoint, path: String) -> [URL] {
        let cleanBase = MagpieGatewayProfile.normalizeBaseURL(endpoint.baseURL)
        let suffix = path.hasPrefix("/") ? path : "/\(path)"
        guard let primary = URL(string: cleanBase + suffix) else { return [] }
        var urls = [primary]

        if endpoint.isHTTPS,
           let fallbackPort = endpoint.fallbackPort,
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

    func fetchStatus(endpoint: RadarEndpoint, apiKey: String) async throws -> RadarStatusResponse {
        try await send(endpoint: endpoint, apiKey: apiKey, method: "GET", path: "/v1/status", bodyData: nil, timeout: 12)
    }

    func fetchEditions(endpoint: RadarEndpoint, apiKey: String, limit: Int = 20) async throws -> [RadarEditionSummary] {
        let resp: RadarEditionsListResponse = try await send(
            endpoint: endpoint,
            apiKey: apiKey,
            method: "GET",
            path: "/v1/editions?limit=\(limit)",
            bodyData: nil,
            timeout: 15
        )
        return resp.editions
    }

    func fetchLatestEdition(endpoint: RadarEndpoint, apiKey: String) async throws -> RadarEdition? {
        let resp: RadarEditionResponse = try await send(
            endpoint: endpoint,
            apiKey: apiKey,
            method: "GET",
            path: "/v1/editions/latest",
            bodyData: nil,
            timeout: 18
        )
        return resp.edition
    }

    func fetchEdition(endpoint: RadarEndpoint, apiKey: String, id: String) async throws -> RadarEdition? {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let resp: RadarEditionResponse = try await send(
            endpoint: endpoint,
            apiKey: apiKey,
            method: "GET",
            path: "/v1/editions/\(encoded)",
            bodyData: nil,
            timeout: 18
        )
        return resp.edition
    }

    func fetchConfig(endpoint: RadarEndpoint, apiKey: String) async throws -> RadarConfigResponse {
        try await send(endpoint: endpoint, apiKey: apiKey, method: "GET", path: "/v1/config", bodyData: nil, timeout: 15)
    }

    func updateConfig(endpoint: RadarEndpoint, apiKey: String, config: RadarConfig) async throws -> RadarConfigResponse {
        let data = try JSONEncoder().encode(config)
        return try await send(endpoint: endpoint, apiKey: apiKey, method: "PUT", path: "/v1/config", bodyData: data, timeout: 15)
    }

    func triggerRun(endpoint: RadarEndpoint, apiKey: String, slot: String = "manual", push: Bool = false) async throws -> RadarRunResponse {
        struct Body: Encodable {
            let slot: String
            let push: Bool
        }
        let data = try JSONEncoder().encode(Body(slot: slot, push: push))
        return try await send(endpoint: endpoint, apiKey: apiKey, method: "POST", path: "/v1/run", bodyData: data, timeout: 15)
    }

    func pushEdition(endpoint: RadarEndpoint, apiKey: String, editionID: String? = nil) async throws -> RadarPushResponse {
        struct Body: Encodable { let edition_id: String? }
        let data = try JSONEncoder().encode(Body(edition_id: editionID))
        return try await send(endpoint: endpoint, apiKey: apiKey, method: "POST", path: "/v1/push/test", bodyData: data, timeout: 25)
    }

    func fetchDeepDive(
        endpoint: RadarEndpoint,
        apiKey: String,
        item: RadarItem,
        force: Bool = false
    ) async throws -> RadarDeepDive {
        struct Body: Encodable {
            let title: String
            let url: String
            let secondary_url: String
            let context: String
            let force: Bool
        }
        let ctxParts = [
            item.subtitle.isEmpty ? nil : "原题/项目：\(item.subtitle)",
            item.takeaway.isEmpty ? nil : "核心结论：\(item.takeaway)",
            item.keyPoints.isEmpty ? nil : "要点：\n" + item.keyPoints.map { "- \($0)" }.joined(separator: "\n"),
            item.analysis.isEmpty ? nil : "已有分析：\(item.analysis)",
            item.discussion.isEmpty ? nil : "讨论与争议：\(item.discussion)",
        ].compactMap { $0 }
        let data = try JSONEncoder().encode(
            Body(
                title: item.title,
                url: item.url,
                secondary_url: item.secondaryURL,
                context: ctxParts.joined(separator: "\n"),
                force: force
            )
        )
        let resp: RadarDeepDiveResponse = try await send(
            endpoint: endpoint,
            apiKey: apiKey,
            method: "POST",
            path: "/v1/deep-dive",
            bodyData: data,
            timeout: 115
        )
        return resp.deepDive
    }

    private func send<T: Decodable>(
        endpoint: RadarEndpoint,
        apiKey: String,
        method: String,
        path: String,
        bodyData: Data?,
        timeout: TimeInterval
    ) async throws -> T {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw MagpieClientError.missingAPIKey }

        let urls = Self.candidateURLs(for: endpoint, path: path)
        guard !urls.isEmpty else { throw MagpieClientError.invalidEndpoint }

        var lastError: Error?
        for (idx, url) in urls.enumerated() {
            let delegate = RadarMTLSDelegate(targetHost: url.host ?? endpoint.host, useMTLS: endpoint.useMTLS)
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
                if http.statusCode == 401 { throw MagpieClientError.unauthorized }
                if http.statusCode == 403 {
                    let detail = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error ?? ""
                    throw MagpieClientError.forbidden(detail)
                }
                // 409 on POST /v1/run still carries valid RadarRunResponse JSON
                guard (200...299).contains(http.statusCode) || (http.statusCode == 409 && path == "/v1/run") else {
                    let env = try? JSONDecoder().decode(ErrorEnvelope.self, from: data)
                    let msg = env?.error ?? env?.message ?? String(data: data.prefix(200), encoding: .utf8) ?? ""
                    throw MagpieClientError.httpError(http.statusCode, msg)
                }
                do {
                    return try JSONDecoder().decode(T.self, from: data)
                } catch {
                    throw MagpieClientError.decodingFailed(error.localizedDescription)
                }
            } catch let clientError as MagpieClientError {
                throw clientError
            } catch {
                lastError = error
                if idx + 1 < urls.count { continue }
            }
        }
        throw MagpieClientError.transport(lastError?.localizedDescription ?? "网络请求失败")
    }
}
