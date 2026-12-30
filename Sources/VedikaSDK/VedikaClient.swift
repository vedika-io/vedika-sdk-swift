import Foundation

/// Main client for the Vedika Intelligence API.
///
/// Instantiate with your API key and call into `vastu`:
///
/// ```swift
/// let client = try VedikaClient(apiKey: "vk_live_...")
/// let score = try await client.vastu.vastuScore("overall", params: ["rooms": rooms])
/// ```
///
/// `palmistry` reads a palm photo, and `ask` answers a question. A new domain
/// gets its own `*Service` class, exposed as a property here.
public final class VedikaClient {
    private static let sdkVersion = "vedika-swift/1.9.0"

    /// Two extra attempts for network failures and 5xx responses. Either
    /// can follow a completed charge, so billed requests must retain their
    /// idempotency key. A rejected 4xx request is never retried.
    private static let maxRetries = 2

    /// Calls that must carry a caller-retained key: a batch and an async job charge per item, a report made from a plan charges twice.
    private static let retainedKeyPaths: Set<String> = [
        "/v2/vastu/assessments/batch", "/v2/astrology/vastu/assessments/batch",
        "/v2/vastu/jobs", "/v2/astrology/vastu/jobs",
        "/v2/vastu/plan/instant-report", "/v2/astrology/vastu/plan/instant-report",
    ]

    /// Linear backoff base; attempt 0 waits this long, attempt 1 waits 2x, etc.
    private static let retryBackoffBaseSeconds: UInt64 = 250_000_000 // 250ms, in nanoseconds

    /// SDK configuration (API key, base URL, timeout).
    public let config: VedikaConfig

    /// Vastu Shastra: plot geometry, mandala projection, entrance/room/
    /// placement rules, compliance audits, scoring, and floor-plan
    /// generation.
    /// Stateless façade over this client; cheap to create on each access.
    public var vastu: VastuService { VastuService(client: self) }

    /// Palm reading from a photo: a reading, questions about it, and its PDF report.
    public var palmistry: PalmistryService { PalmistryService(client: self) }

    /// The underlying `URLSession`. Redirect-following is refused via
    /// `RedirectRefusingDelegate` on purpose (credential-routing
    /// hardening): the platform default would re-send `Authorization` to
    /// whatever origin a 3xx response names, leaking the API key to a
    /// different host. With redirects refused, a 3xx comes back from
    /// `session.data(for:)` as an ordinary `HTTPURLResponse` (`300..399`)
    /// instead of being chased — `handleResponse` below turns that into a
    /// thrown `VedikaApiError` rather than a second request ever being
    /// sent. The key is provably never forwarded because there is no
    /// second request.
    private let session: URLSession
    let redirectDelegate = RedirectRefusingDelegate()

    /// Creates a `VedikaClient`.
    ///
    /// - Throws: `VedikaConfigurationError` if `baseURL` fails the
    ///   credential-routing policy: official HTTPS or literal loopback HTTP only.
    ///   The legacy `allowInsecureHttp` flag cannot bypass this policy.
    ///   This check runs BEFORE the
    ///   `URLSession` is even built, so a rejected `baseURL` never gets the
    ///   chance to send a single request.
    public init(
        apiKey: String,
        baseURL: String = VedikaConfig.defaultBaseURL,
        timeout: TimeInterval = VedikaConfig.defaultTimeout,
        allowInsecureHttp: Bool = false
    ) throws {
        var trimmedBase = baseURL
        while trimmedBase.hasSuffix("/") {
            trimmedBase.removeLast()
        }
        try OriginPolicy.assertSafeBaseURL(trimmedBase, allowInsecureHttp: allowInsecureHttp)

        self.config = VedikaConfig(
            apiKey: apiKey,
            baseURL: trimmedBase,
            timeout: timeout,
            allowInsecureHttp: allowInsecureHttp
        )

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = timeout
        sessionConfig.timeoutIntervalForResource = timeout
        self.session = URLSession(
            configuration: sessionConfig,
            delegate: redirectDelegate,
            delegateQueue: nil
        )
    }

    deinit {
        // A `URLSession` created with an explicit delegate (rather than
        // `.shared`) retains that delegate and is never torn down on its
        // own — Apple's documented behavior. Invalidate it here so
        // `redirectDelegate` (and the session's internal state) don't leak
        // past this client's lifetime. Mirrors `VedikaClient.dispose()` in
        // the Flutter `client.dart`, which exists for the same
        // reason; OkHttp (Android) doesn't need an equivalent because its
        // client owns no such retained delegate reference.
        session.finishTasksAndInvalidate()
    }

    /// The headers of one request. It carries one `Idempotency-Key` (the
    /// caller's, else a new one), so every retry of it is charged once; the
    /// scan operations send none.
    func headers(idempotencyKey: String? = nil, path: String = "") -> [String: String] {
        var result = [
            "Authorization": "Bearer \(config.apiKey)",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "X-SDK": Self.sdkVersion,
        ]
        if !usesBodyIdentity(path) {
            result["Idempotency-Key"] = idempotencyKey ?? UUID().uuidString
        }
        return result
    }

    /// Sends GET with one key per call, shared by its retries.
    @discardableResult
    func get(_ path: String, queryParams: [String: String] = [:], idempotencyKey: String? = nil) async throws -> [String: Any] {
        guard var components = URLComponents(string: config.baseURL + path) else {
            throw VedikaApiError("Invalid path: \(path)")
        }
        if !queryParams.isEmpty {
            components.queryItems = queryParams.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else {
            throw VedikaApiError("Invalid path: \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (name, value) in headers(idempotencyKey: idempotencyKey, path: path) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return try await execute(request)
    }

    /// Sends a POST request to the Vedika API.
    ///
    /// Every call carries an `Idempotency-Key`, so a resend of a billed call
    /// is charged once: the caller's `idempotencyKey` (or the one named in the
    /// body), else a new one per call. Assessment batches and jobs require a
    /// retained caller key; scan operations send none. Pass your own key to
    /// make a resend from your code (e.g. after a process restart) a retry of
    /// the same call.
    @discardableResult
    func post(_ path: String, body: [String: Any], idempotencyKey: String? = nil) async throws -> [String: Any] {
        if Self.retainedKeyPaths.contains(String(path.split(separator: "?", maxSplits: 1).first ?? "")) {
            guard let idempotencyKey, !idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw VedikaApiError("A nonblank caller-retained Idempotency-Key is required")
            }
        }
        guard let url = URL(string: config.baseURL + path) else {
            throw VedikaApiError("Invalid path: \(path)")
        }
        // Scan save/retrieve/list/timelapse identify a retry by scanId or the
        // body's requestId and answer 422 to any retry header, so none is sent.
        let bodyIdentity = usesBodyIdentity(path)
        if bodyIdentity && idempotencyKey != nil {
            throw VedikaApiError("Scan operations use scanId or requestId in the body; do not pass an Idempotency-Key")
        }
        let key = idempotencyKey ?? (body["idempotencyKey"] ?? body["idempotency_key"]) as? String
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (name, value) in headers(idempotencyKey: key, path: path) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        return try await execute(request)
    }

    /// Sends one PDF as `multipart/form-data` with the caller's retained key.
    /// Retries reuse the same request, so the same key, and cannot double-bill.
    func postPDFUpload(_ path: String, pdf: Data, filename: String, idempotencyKey: String) async throws -> [String: Any] {
        guard let url = URL(string: config.baseURL + path) else {
            throw VedikaApiError("Invalid path: \(path)")
        }
        let boundary = "vedika-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (name, value) in headers(idempotencyKey: idempotencyKey, path: path) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = VastuReportChat.multipartBody(pdf: pdf, filename: filename, boundary: boundary)
        return try await execute(request)
    }

    /// Sends a PUT or a DELETE.
    func send(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let url = URL(string: config.baseURL + path) else {
            throw VedikaApiError("Invalid path: \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in headers(path: path) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        return try await execute(request)
    }

    /// Runs `request`, retrying network errors and 5xx (see `maxRetries`).
    /// Every request may be sent again: it carries an `Idempotency-Key`, or is a
    /// scan operation whose identity is in the body.
    private func execute(_ request: URLRequest) async throws -> [String: Any] {
        let (response, data) = try await perform(request)
        return try handleResponse(response, data: data)
    }

    /// The bytes of a file an answer made, by its `VedikaAnswerFile.id`.
    public func downloadFile(_ fileId: String) async throws -> Data {
        let path = try "/v1/files/" + pathSegment(fileId) + "/content"
        guard let url = URL(string: config.baseURL + path) else {
            throw VedikaApiError("Invalid path: \(path)")
        }
        var request = URLRequest(url: url)
        for (name, value) in headers(path: path) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (response, data) = try await perform(request)
        // Every other status is thrown as the kit's error.
        if !(200..<300).contains(response.statusCode) { _ = try handleResponse(response, data: data) }
        return data
    }

    private func perform(_ request: URLRequest, attempt: Int = 0) async throws -> (HTTPURLResponse, Data) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if attempt < Self.maxRetries {
                try? await Task.sleep(nanoseconds: Self.retryBackoffBaseSeconds * UInt64(attempt + 1))
                return try await perform(request, attempt: attempt + 1)
            }
            throw VedikaApiError("Network error: \(error.localizedDescription)")
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw VedikaApiError("Invalid response (not HTTP)")
        }
        if httpResponse.statusCode >= 500 && attempt < Self.maxRetries {
            try? await Task.sleep(nanoseconds: Self.retryBackoffBaseSeconds * UInt64(attempt + 1))
            return try await perform(request, attempt: attempt + 1)
        }
        return (httpResponse, data)
    }

    private func extractErrorMessage(_ body: [String: Any], fallback: String) -> String {
        if let message = body["message"] as? String,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return message
        }
        if let error = body["error"] as? String,
           !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return error
        }
        if let nested = body["error"] as? [String: Any],
           let nestedMessage = nested["message"] as? String,
           !nestedMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return nestedMessage
        }
        return fallback
    }

    private func extractRetryAfterSeconds(_ body: [String: Any], response: HTTPURLResponse) -> Int? {
        let nested = body["error"] as? [String: Any]
        let candidates: [Any?] = [
            body["retryAfter"],
            nested?["retryAfter"],
            body["retryAfterSeconds"],
            response.value(forHTTPHeaderField: "Retry-After"),
        ]
        let boolType = type(of: NSNumber(value: true))
        for raw in candidates {
            if let text = raw as? String,
               let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
            {
                return parsed
            }
            if let number = raw as? NSNumber, type(of: number) != boolType {
                return number.intValue
            }
        }
        return nil
    }

    func handleResponse(_ response: HTTPURLResponse, data: Data) throws -> [String: Any] {
        let body: [String: Any]
        if let jsonAny = try? JSONSerialization.jsonObject(with: data, options: []),
            let parsed = jsonAny as? [String: Any]
        {
            body = parsed
        } else {
            body = ["error": String(data: data, encoding: .utf8) ?? ""]
        }

        switch response.statusCode {
        case 200..<300:  // job submit answers 202
            return body
        case 401:
            throw VedikaAuthError(extractErrorMessage(body, fallback: "Invalid API key"), body: body)
        case 402:
            throw VedikaInsufficientCredits(
                extractErrorMessage(body, fallback: "Insufficient wallet balance"), body: body)
        case 429:
            // The body `code` names the limiter that refused the call; the
            // rate-limit headers describe the per-minute limiter only, so
            // nothing is decided from them. This client never retries a 429.
            throw VedikaRateLimitError(
                extractErrorMessage(body, fallback: "Rate limit exceeded"),
                body: body,
                retryAfterSeconds: extractRetryAfterSeconds(body, response: response)
            )
        case 300..<400:
            // Credential-routing: redirects are refused (see
            // `RedirectRefusingDelegate`), so the API key is never forwarded
            // to the redirect destination. A 3xx from the API is unexpected
            // and surfaced as an error rather than chased.
            throw VedikaApiError(
                "Unexpected redirect (HTTP \(response.statusCode)) not followed; credentials "
                    + "were not forwarded. Check baseURL.",
                statusCode: response.statusCode,
                body: body
            )
        case 500...:
            throw VedikaServerError(
                extractErrorMessage(body, fallback: "Server error: \(response.statusCode)"),
                statusCode: response.statusCode,
                body: body
            )
        default:
            throw VedikaApiError(
                extractErrorMessage(body, fallback: "API error: \(response.statusCode)"),
                statusCode: response.statusCode,
                body: body
            )
        }
    }
}

private let scanPrefixes = ["/v2/vastu/scans/", "/v2/astrology/vastu/scans/"]
private let bodyIdentityScanOps: Set<String> = ["save", "retrieve", "list", "delete", "timelapse"]

/// True for the scan operations whose retry identity lives in the JSON body.
func usesBodyIdentity(_ path: String) -> Bool {
    let bare = String(path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    return scanPrefixes.contains { bare.hasPrefix($0) && bodyIdentityScanOps.contains(String(bare.dropFirst($0.count))) }
}
