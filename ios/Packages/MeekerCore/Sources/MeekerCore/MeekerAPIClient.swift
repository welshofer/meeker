import Foundation

public enum MeekerAPIError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case httpError(Int, String)
    case rateLimited(retryAfterSeconds: Int, message: String)
    case decodingError(String)
    case offline

    public var isUnauthorized: Bool {
        if case .httpError(let code, _) = self { return code == 401 }
        return false
    }

    public var isRateLimited: Bool {
        if case .rateLimited = self { return true }
        return false
    }

    public var isTransient: Bool {
        switch self {
        case .rateLimited, .offline:
            return true
        case .httpError(let code, _):
            return code == 408 || code == 429 || (500...599).contains(code)
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let s): return "Invalid Cloud URL: \(s)"
        case .httpError(let code, let msg): return "Cloud API error (\(code)): \(msg)"
        case .rateLimited(let secs, let msg): return msg.isEmpty ? "Rate limited — retry in \(secs)s" : msg
        case .decodingError(let msg): return "Response decode failed: \(msg)"
        case .offline: return "Cloud server unreachable"
        }
    }
}

public struct ActionItemPatch: Encodable, Sendable {
    public var title: String?
    public var notes: String?
    public var start: String?
    public var end: String?
    public var allDay: Bool?
    public var timeZone: String?
    public var dueDate: String?
    public var pinned: Bool?
    public var status: ActionItemStatus?
    public var conflictWarning: String?
    public var priority: ActionPriority?
    public var tags: [String]?
    public var collectionName: String?
    public var targetDate: String?
    public var targetDateLabel: String?
    public var requestedArtifact: RequestedArtifactKind?

    public init(
        title: String? = nil,
        notes: String? = nil,
        start: String? = nil,
        end: String? = nil,
        allDay: Bool? = nil,
        timeZone: String? = nil,
        dueDate: String? = nil,
        pinned: Bool? = nil,
        status: ActionItemStatus? = nil,
        conflictWarning: String? = nil,
        priority: ActionPriority? = nil,
        tags: [String]? = nil,
        collectionName: String? = nil,
        targetDate: String? = nil,
        targetDateLabel: String? = nil,
        requestedArtifact: RequestedArtifactKind? = nil
    ) {
        self.title = title
        self.notes = notes
        self.start = start
        self.end = end
        self.allDay = allDay
        self.timeZone = timeZone
        self.dueDate = dueDate
        self.pinned = pinned
        self.status = status
        self.conflictWarning = conflictWarning
        self.priority = priority
        self.tags = tags
        self.collectionName = collectionName
        self.targetDate = targetDate
        self.targetDateLabel = targetDateLabel
        self.requestedArtifact = requestedArtifact
    }
}

public struct SessionPatch: Encodable, Sendable {
    public var title: String?
    public var ideasSummary: String?
    public var liveSummary: String?
    public var rawText: String?
    public var correctedText: String?
    public var expectedTranscript: String?

    public init(
        title: String? = nil,
        ideasSummary: String? = nil,
        liveSummary: String? = nil,
        rawText: String? = nil,
        correctedText: String? = nil,
        expectedTranscript: String? = nil
    ) {
        self.title = title
        self.ideasSummary = ideasSummary
        self.liveSummary = liveSummary
        self.rawText = rawText
        self.correctedText = correctedText
        self.expectedTranscript = expectedTranscript
    }
}

public struct ConditionalActionsResponse: Equatable, Sendable {
    public let items: [ActionItem]? // nil when server responded 304 Not Modified
    public let etag: String?
    public let notModified: Bool

    public init(items: [ActionItem]?, etag: String?, notModified: Bool) {
        self.items = items
        self.etag = etag
        self.notModified = notModified
    }
}

public struct ConditionalWhitePaperReportResponse: Equatable, Sendable {
    public let report: WhitePaperReport? // nil when server responded 304 Not Modified
    public let etag: String?
    public let notModified: Bool

    public init(report: WhitePaperReport?, etag: String?, notModified: Bool) {
        self.report = report
        self.etag = etag
        self.notModified = notModified
    }
}

public struct ConditionalWhitePaperReportsResponse: Equatable, Sendable {
    public let reports: [WhitePaperReport]? // nil when server responded 304 Not Modified
    public let etag: String?
    public let notModified: Bool

    public init(reports: [WhitePaperReport]?, etag: String?, notModified: Bool) {
        self.reports = reports
        self.etag = etag
        self.notModified = notModified
    }
}

public struct ConditionalSessionsResponse: Equatable, Sendable {
    public let sessions: [MeekerSession]? // nil when server responded 304 Not Modified
    public let etag: String?
    public let notModified: Bool

    public init(sessions: [MeekerSession]?, etag: String?, notModified: Bool) {
        self.sessions = sessions
        self.etag = etag
        self.notModified = notModified
    }
}

public struct ConditionalPreferencesResponse: Equatable, Sendable {
    public let preferences: UserPreferences? // nil when server responded 304 Not Modified
    public let etag: String?
    public let notModified: Bool

    public init(preferences: UserPreferences?, etag: String?, notModified: Bool) {
        self.preferences = preferences
        self.etag = etag
        self.notModified = notModified
    }
}

public struct CancelStudioJobResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let cancelled: Bool
    public let report: WhitePaperReport?
}

public struct RefreshedFirebaseToken: Equatable, Sendable {
    public let idToken: String
    public let refreshToken: String
    public let expiresAtISO: String

    public init(idToken: String, refreshToken: String, expiresAtISO: String) {
        self.idToken = idToken
        self.refreshToken = refreshToken
        self.expiresAtISO = expiresAtISO
    }
}

/// Zero-dependency async/await client for Meeker Cloud Run + Firebase + Vertex AI backend.
public struct MeekerAPIClient: Sendable {
    public let settings: CloudSettings
    private let session: URLSession
    private let maxGetRetries: Int
    private var widgetRequest: (store: SharedStore, snapshot: SharedStore.PersistedState)?
    private let baseRetryDelayNanos: UInt64

    public init(
        settings: CloudSettings,
        session: URLSession = .shared,
        maxGetRetries: Int = 2,
        baseRetryDelayNanos: UInt64 = 350_000_000
    ) {
        self.settings = settings
        self.session = session
        self.maxGetRetries = max(0, maxGetRetries)
        self.baseRetryDelayNanos = baseRetryDelayNanos
    }

    /// Widget action replay and the subsequent list request each belong to
    /// one saved revision. Foreground clients keep the regular URLSession path.
    public init(widgetStore: SharedStore, matching snapshot: SharedStore.PersistedState, session: URLSession) {
        self.init(settings: snapshot.cloudSettings, session: session, maxGetRetries: 0)
        widgetRequest = (widgetStore, snapshot)
    }

    private func requestData(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let widgetRequest else { return try await session.data(for: request) }
        let (replies, continuation) = AsyncThrowingStream<(Data, URLResponse), Error>.makeStream()
        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                continuation.finish(throwing: error)
            } else if let data, let response {
                continuation.yield((data, response))
                continuation.finish()
            } else {
                continuation.finish(throwing: MeekerAPIError.offline)
            }
        }
        // The task starts suspended. Never wait for transport under the store
        // lock. A cancelled consumer also cancels a task already in flight.
        defer { task.cancel() }
        guard widgetRequest.store.startWidgetTask(task, matching: widgetRequest.snapshot) else {
            throw CancellationError()
        }
        for try await reply in replies { return reply }
        throw CancellationError()
    }

    private func encodePathSegment(_ raw: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private func encodeQueryValue(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private func cleanOptionalString(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// Returns a usable Google Workspace OAuth access token when present (omits empty or `"sandbox"` placeholders).
    private var sanitizedGoogleAccessToken: String? {
        guard let raw = settings.googleAccessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count >= 10,
              raw != "sandbox" else {
            return nil
        }
        return raw
    }

    private static let allowedCleartextLoopbackHosts: Set<String> = [
        "localhost",
        "127.0.0.1",
        "::1",
        "[::1]",
    ]

    /// Permits `https://` for any non-empty host, and cleartext `http://` ONLY for explicit
    /// loopback hosts (`localhost`, `127.0.0.1`, `::1`, `[::1]`). Rejects remote cleartext
    /// `http://` and non-HTTP schemes to prevent credential leakage over unencrypted links.
    private static func validateBaseURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            throw MeekerAPIError.invalidURL(raw)
        }
        switch scheme {
        case "https":
            return url
        case "http":
            guard allowedCleartextLoopbackHosts.contains(host) else {
                throw MeekerAPIError.invalidURL(raw)
            }
            return url
        default:
            throw MeekerAPIError.invalidURL(raw)
        }
    }

    private func makeRequest(path: String, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 45) throws -> URLRequest {
        let baseURL = try Self.validateBaseURL(settings.serverURL)
        let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)\(path)") else {
            throw MeekerAPIError.invalidURL("\(base)\(path)")
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        if let token = settings.firebaseIdToken, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let gToken = sanitizedGoogleAccessToken {
            // Google Frontend (Cloud Run edge) strips `X-Google-*` headers, so use `X-Meeker-Workspace-Token`.
            req.setValue(gToken, forHTTPHeaderField: "X-Meeker-Workspace-Token")
        }
        req.setValue(settings.userId, forHTTPHeaderField: "X-Meeker-User-Id")
        req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "X-Request-Id")
        return req
    }

    private struct APIErrorBody: Decodable {
        private struct NestedError: Decodable {
            let message: String?
        }

        let error: String?
        let retryAfterSeconds: Int?

        private enum CodingKeys: String, CodingKey {
            case error
            case retryAfterSeconds
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let flat = (try? c.decodeIfPresent(String.self, forKey: .error)) ?? nil {
                self.error = flat
            } else if let nested = (try? c.decodeIfPresent(NestedError.self, forKey: .error)) ?? nil {
                self.error = nested.message
            } else {
                self.error = nil
            }
            if let intVal = (try? c.decodeIfPresent(Int.self, forKey: .retryAfterSeconds)) ?? nil {
                self.retryAfterSeconds = intVal
            } else if let doubleVal = (try? c.decodeIfPresent(Double.self, forKey: .retryAfterSeconds)) ?? nil,
                      doubleVal.isFinite {
                self.retryAfterSeconds = MeekerAPIClient.clampRetrySeconds(doubleVal)
            } else {
                self.retryAfterSeconds = nil
            }
        }
    }

    static let maxStreamErrorBodyBytes = 64 * 1024

    private static let retryAfterHTTPDateFormats: [String] = [
        "EEE, dd MMM yyyy HH:mm:ss 'GMT'", // IMF-fixdate (RFC 9110)
        "EEEE, dd-MMM-yy HH:mm:ss 'GMT'",  // obsolete RFC 850
        "EEE MMM  d HH:mm:ss yyyy",        // ANSI C asctime() padded single-digit day
        "EEE MMM d HH:mm:ss yyyy",         // ANSI C asctime() two-digit / unpadded day
    ]

    private static func clampRetrySeconds(_ seconds: Double) -> Int {
        guard seconds.isFinite else { return 1 }
        if seconds <= 0 { return 1 }
        let ceiled = ceil(seconds)
        let maxRepresentable = Double(Int.max).nextDown
        if ceiled >= maxRepresentable {
            return Int.max
        }
        return max(1, Int(ceiled))
    }

    private static func parseDecimalDeltaSeconds(_ trimmed: String) -> Double? {
        var idx = trimmed.startIndex
        if idx < trimmed.endIndex, trimmed[idx] == "+" || trimmed[idx] == "-" {
            idx = trimmed.index(after: idx)
        }
        var sawDigit = false
        var sawDot = false
        while idx < trimmed.endIndex {
            let ch = trimmed[idx]
            if ch >= "0" && ch <= "9" {
                sawDigit = true
            } else if ch == "." && !sawDot {
                sawDot = true
            } else {
                return nil
            }
            idx = trimmed.index(after: idx)
        }
        guard sawDigit, let value = Double(trimmed), value.isFinite else {
            return nil
        }
        return value
    }

    static func parseRetryAfterSeconds(_ rawValue: String?, now: Date = Date()) -> Int? {
        guard let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if let intSeconds = Int(trimmed) {
            return max(1, intSeconds)
        }
        if let fractionalSeconds = parseDecimalDeltaSeconds(trimmed) {
            return clampRetrySeconds(fractionalSeconds)
        }

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .gmt
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.calendar = gregorian
        formatter.isLenient = false
        if let twoDigitStart = gregorian.date(byAdding: .year, value: -50, to: now) {
            formatter.twoDigitStartDate = twoDigitStart
        }

        for format in retryAfterHTTPDateFormats {
            formatter.dateFormat = format
            if let parsedDate = formatter.date(from: trimmed) {
                return clampRetrySeconds(parsedDate.timeIntervalSince(now))
            }
        }
        return nil
    }

    private static func decodeNonEmptyErrorMessage(from data: Data) -> String? {
        guard !data.isEmpty,
              let raw = try? JSONDecoder().decode(APIErrorBody.self, from: data).error else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func rateLimitError(
        _ http: HTTPURLResponse,
        data: Data,
        fallbackMessage: String? = nil,
        now: Date = Date()
    ) -> MeekerAPIError {
        let body = data.isEmpty ? nil : (try? JSONDecoder().decode(APIErrorBody.self, from: data))
        let headerRetry = parseRetryAfterSeconds(headerValue("Retry-After", in: http), now: now)
        let retrySecs = max(1, headerRetry ?? body?.retryAfterSeconds ?? 30)
        let bodyMessage = body?.error?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyBodyMessage = (bodyMessage?.isEmpty == false) ? bodyMessage : nil
        let cleanedFallback = fallbackMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyFallback = (cleanedFallback?.isEmpty == false) ? cleanedFallback : nil
        let msg = nonEmptyBodyMessage ?? nonEmptyFallback ?? "Rate limit exceeded. Retry in \(retrySecs)s."
        return .rateLimited(retryAfterSeconds: retrySecs, message: msg)
    }

    static func readBoundedErrorBody<S: AsyncSequence>(
        _ bytes: S,
        maxBytes: Int = maxStreamErrorBodyBytes
    ) async throws -> Data where S.Element == UInt8 {
        let limit = max(0, maxBytes)
        guard limit > 0 else { return Data() }
        var data = Data()
        data.reserveCapacity(min(limit, 4096))
        do {
            for try await byte in bytes {
                if data.count >= limit {
                    break
                }
                data.append(byte)
                if data.count >= limit {
                    break
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled && Task.isCancelled {
            throw CancellationError()
        } catch {
            // Return whatever error payload bytes were collected before stream failure.
        }
        return data
    }

    static func readBoundedErrorBody(
        from bytes: URLSession.AsyncBytes,
        maxBytes: Int = maxStreamErrorBodyBytes
    ) async throws -> Data {
        let limit = max(0, maxBytes)
        let data = try await readBoundedErrorBody(bytes, maxBytes: limit)
        if data.count >= limit {
            bytes.task.cancel()
        }
        return data
    }

    private static let retryableStatusCodes: Set<Int> = [502, 503, 504]

    private func shouldRetry(urlError: URLError) -> Bool {
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    private func sleepRetryBackoff(attempt: Int) async throws {
        try Task.checkCancellation()
        guard baseRetryDelayNanos > 0 else { return }
        let clampedShift = UInt64(min(max(attempt, 0), 6))
        let (scaled, overflow) = baseRetryDelayNanos.multipliedReportingOverflow(by: 1 << clampedShift)
        let baseNanos = overflow ? UInt64.max : scaled
        let jitterFactor = Double.random(in: 0.8...1.2)
        let jittered = UInt64(min(Double(UInt64.max), max(1.0, Double(baseNanos) * jitterFactor)))
        try await Task.sleep(nanoseconds: jittered)
        try Task.checkCancellation()
    }

    private func perform<T: Decodable>(_ req: URLRequest, as type: T.Type) async throws -> T {
        let isIdempotentGet = (req.httpMethod?.uppercased() ?? "GET") == "GET"
        let attemptsAllowed = isIdempotentGet ? (1 + maxGetRetries) : 1

        var lastError: Error = MeekerAPIError.offline
        for attempt in 0..<attemptsAllowed {
            try Task.checkCancellation()
            do {
                let (data, response) = try await requestData(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw MeekerAPIError.offline
                }
                if http.statusCode == 429 {
                    throw Self.rateLimitError(http, data: data)
                }
                if !(200..<300).contains(http.statusCode) {
                    let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                        ?? String(data: data, encoding: .utf8)
                        ?? "Unknown error"
                    let apiErr = MeekerAPIError.httpError(http.statusCode, msg)
                    if isIdempotentGet && Self.retryableStatusCodes.contains(http.statusCode) && attempt + 1 < attemptsAllowed {
                        lastError = apiErr
                        try await sleepRetryBackoff(attempt: attempt)
                        continue
                    }
                    throw apiErr
                }
                do {
                    return try JSONDecoder().decode(T.self, from: data)
                } catch {
                    throw MeekerAPIError.decodingError(error.localizedDescription)
                }
            } catch let urlErr as URLError {
                if urlErr.code == .cancelled && Task.isCancelled {
                    throw CancellationError()
                }
                if isIdempotentGet && shouldRetry(urlError: urlErr) && attempt + 1 < attemptsAllowed {
                    lastError = urlErr
                    try await sleepRetryBackoff(attempt: attempt)
                    continue
                }
                throw urlErr
            }
        }
        throw lastError
    }

    // MARK: - Health & Config

    public func fetchConfig() async throws -> CloudConfigResponse {
        let req = try makeRequest(path: "/api/config", timeout: 10)
        return try await perform(req, as: CloudConfigResponse.self)
    }

    // MARK: - Streaming NDJSON Live Pipeline (/api/live)

    public func streamLivePipeline(
        text: String,
        liveSummary: String,
        withPlan: Bool,
        withProof: Bool = false,
        sessionId: String,
        reconcileEdits: Bool = false,
        reminderLists: [ReminderListDescriptor] = []
    ) -> AsyncThrowingStream<LiveStreamFrame, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    struct Payload: Encodable {
                        let text: String
                        let currentLocalTime: String
                        let liveSummary: String
                        let withPlan: Bool
                        let withProof: Bool
                        let sessionId: String
                        let conversation = true
                        let reconcileEdits: Bool
                        let reminderLists: [ReminderListDescriptor]?
                    }
                    let body = try JSONEncoder().encode(Payload(
                        text: text,
                        currentLocalTime: DateFormatting.localISOString(),
                        liveSummary: liveSummary,
                        withPlan: withPlan,
                        withProof: withProof,
                        sessionId: sessionId,
                        reconcileEdits: reconcileEdits,
                        reminderLists: reminderLists.isEmpty ? nil : reminderLists
                    ))
                    let req = try makeRequest(path: "/api/live", method: "POST", body: body, timeout: 90)
                    let (bytes, response) = try await session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        bytes.task.cancel()
                        throw MeekerAPIError.httpError(0, "Live stream rejected")
                    }
                    if !(200..<300).contains(http.statusCode) {
                        let errorData = try await Self.readBoundedErrorBody(from: bytes)
                        if http.statusCode == 429 {
                            throw Self.rateLimitError(http, data: errorData)
                        }
                        let msg = Self.decodeNonEmptyErrorMessage(from: errorData) ?? "Live stream rejected"
                        throw MeekerAPIError.httpError(http.statusCode, msg)
                    }
                    let decoder = JSONDecoder()
                    for try await line in bytes.lines {
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
                        if let frame = try? decoder.decode(LiveStreamFrame.self, from: data) {
                            continuation.yield(frame)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Proofread, Analyze, Audio STT, Search

    public func proofread(text: String) async throws -> ProofResult {
        let body = try JSONEncoder().encode(["text": text])
        let req = try makeRequest(path: "/api/transcribe-correct", method: "POST", body: body)
        return try await perform(req, as: ProofResult.self)
    }

    public func transcribeAudio(audioData: Data, mimeType: String = "audio/wav", enableDiarization: Bool = false, maxSpeakers: Int = 2) async throws -> String {
        struct Req: Encodable {
            let audio: String
            let mimeType: String
            let enableDiarization: Bool
            let maxSpeakers: Int
        }
        struct Res: Decodable { let text: String }
        let body = try JSONEncoder().encode(Req(
            audio: audioData.base64EncodedString(),
            mimeType: mimeType,
            enableDiarization: enableDiarization,
            maxSpeakers: maxSpeakers
        ))
        let req = try makeRequest(path: "/api/transcribe-audio", method: "POST", body: body, timeout: 60)
        return try await perform(req, as: Res.self).text
    }

    public func searchGrounded(query: String, depth: ResearchDepth = .brief) async throws -> SearchResponse {
        struct Req: Encodable { let query: String; let depth: String }
        let body = try JSONEncoder().encode(Req(query: query, depth: depth.rawValue))
        let req = try makeRequest(path: "/api/search", method: "POST", body: body, timeout: depth == .deep ? 180 : 90)
        return try await perform(req, as: SearchResponse.self)
    }

    // MARK: - White Paper Studio

    public func startWhitePaper(
        itemId: String,
        style: ReportStyle,
        query: String? = nil,
        editorialVoice: EditorialVoice? = nil,
        instructions: String? = nil
    ) async throws -> WhitePaperStartResponse {
        struct Req: Encodable {
            let style: String
            let query: String?
            let editorialVoice: String?
            let instructions: String?
        }
        let cleanedInstructions = instructions?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONEncoder().encode(
            Req(
                style: style.rawValue,
                query: query,
                editorialVoice: editorialVoice?.rawValue,
                instructions: cleanedInstructions?.isEmpty == false ? cleanedInstructions : nil
            )
        )
        let req = try makeRequest(
            path: "/api/research/\(encodePathSegment(itemId))/whitepaper",
            method: "POST",
            body: body,
            timeout: 30
        )
        return try await perform(req, as: WhitePaperStartResponse.self)
    }

    private struct LossyDecodableElement<Element: Decodable>: Decodable {
        let value: Element?

        init(from decoder: Decoder) {
            self.value = try? Element(from: decoder)
        }
    }

    private func performConditionalGet<Wire: Decodable>(
        path: String,
        timeout: TimeInterval = 25,
        ifNoneMatch: String?
    ) async throws -> (value: Wire?, etag: String?, notModified: Bool) {
        var req = try makeRequest(path: path, timeout: timeout)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let cleanIfNoneMatch = cleanOptionalString(ifNoneMatch)
        if let cleanIfNoneMatch {
            req.setValue(cleanIfNoneMatch, forHTTPHeaderField: "If-None-Match")
        }

        let attemptsAllowed = 1 + maxGetRetries
        var lastError: Error = MeekerAPIError.offline
        for attempt in 0..<attemptsAllowed {
            try Task.checkCancellation()
            do {
                let (data, response) = try await requestData(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw MeekerAPIError.offline
                }
                if http.statusCode == 304 {
                    let respETag = cleanOptionalString(Self.headerValue("ETag", in: http))
                    return (nil, respETag ?? cleanIfNoneMatch, true)
                }
                if http.statusCode == 429 {
                    throw Self.rateLimitError(http, data: data)
                }
                if !(200..<300).contains(http.statusCode) {
                    let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                        ?? String(data: data, encoding: .utf8)
                        ?? "Unknown error"
                    let apiErr = MeekerAPIError.httpError(http.statusCode, msg)
                    if Self.retryableStatusCodes.contains(http.statusCode) && attempt + 1 < attemptsAllowed {
                        lastError = apiErr
                        try await sleepRetryBackoff(attempt: attempt)
                        continue
                    }
                    throw apiErr
                }
                let respETag = cleanOptionalString(Self.headerValue("ETag", in: http))
                do {
                    let decoded = try JSONDecoder().decode(Wire.self, from: data)
                    return (decoded, respETag, false)
                } catch {
                    throw MeekerAPIError.decodingError(error.localizedDescription)
                }
            } catch let urlErr as URLError {
                if shouldRetry(urlError: urlErr) && attempt + 1 < attemptsAllowed {
                    lastError = urlErr
                    try await sleepRetryBackoff(attempt: attempt)
                    continue
                }
                throw urlErr
            }
        }
        throw lastError
    }

    public func fetchWhitePaperReports(limit: Int = 50) async throws -> [WhitePaperReport] {
        let result = try await fetchWhitePaperReportsConditional(limit: limit, ifNoneMatch: nil)
        return result.reports ?? []
    }

    public func fetchWhitePaperReportsConditional(
        limit: Int = 50,
        ifNoneMatch: String? = nil
    ) async throws -> ConditionalWhitePaperReportsResponse {
        struct Res: Decodable { let reports: [LossyDecodableElement<WhitePaperReport>] }
        let clamped = max(1, min(100, limit))
        let raw: (value: Res?, etag: String?, notModified: Bool) = try await performConditionalGet(
            path: "/api/research/reports?limit=\(clamped)",
            timeout: 25,
            ifNoneMatch: ifNoneMatch
        )
        return ConditionalWhitePaperReportsResponse(
            reports: raw.value?.reports.compactMap(\.value),
            etag: raw.etag,
            notModified: raw.notModified
        )
    }

    public func fetchWhitePaperReport(reportId: String) async throws -> WhitePaperReport {
        let result = try await fetchWhitePaperReportConditional(reportId: reportId, ifNoneMatch: nil)
        guard let report = result.report else {
            throw MeekerAPIError.decodingError("Empty white paper report response")
        }
        return report
    }

    public func fetchWhitePaperReportConditional(
        reportId: String,
        ifNoneMatch: String? = nil
    ) async throws -> ConditionalWhitePaperReportResponse {
        struct Res: Decodable { let report: WhitePaperReport }
        let raw: (value: Res?, etag: String?, notModified: Bool) = try await performConditionalGet(
            path: "/api/research/reports/\(encodePathSegment(reportId))",
            timeout: 25,
            ifNoneMatch: ifNoneMatch
        )
        return ConditionalWhitePaperReportResponse(
            report: raw.value?.report,
            etag: raw.etag,
            notModified: raw.notModified
        )
    }

    public func cancelStudioJob(
        reportId: String,
        kind: String,
        actionItemId: String? = nil
    ) async throws -> CancelStudioJobResponse {
        struct Req: Encodable {
            let kind: String
            let actionItemId: String?
        }
        let body = try JSONEncoder().encode(Req(kind: kind, actionItemId: actionItemId))
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/cancel",
            method: "POST",
            body: body,
            timeout: 20
        )
        return try await perform(req, as: CancelStudioJobResponse.self)
    }

    public func fetchWhitePaperAssetData(reportId: String, assetId: String) async throws -> (data: Data, contentType: String) {
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/assets/\(encodePathSegment(assetId))",
            timeout: 45
        )
        let (data, http) = try await performDataGetWithResponse(req, defaultErrorMessage: "Could not load visual asset")
        let mime = Self.headerValue("Content-Type", in: http) ?? "application/octet-stream"
        return (data, mime)
    }

    public func fetchSessionAssetData(sessionId: String, assetId: String) async throws -> (data: Data, contentType: String) {
        let req = try makeRequest(
            path: "/api/sessions/\(encodePathSegment(sessionId))/assets/\(encodePathSegment(assetId))",
            timeout: 45
        )
        let (data, http) = try await performDataGetWithResponse(req, defaultErrorMessage: "Could not load session visual")
        let mime = Self.headerValue("Content-Type", in: http) ?? "image/jpeg"
        return (data, mime)
    }

    public func respondToCapture(_ payload: CaptureAssistantRequest) async throws -> CaptureAssistantResponse {
        let body = try JSONEncoder().encode(payload)
        let req = try makeRequest(
            path: "/api/capture/respond",
            method: "POST",
            body: body,
            timeout: 75
        )
        return try await perform(req, as: CaptureAssistantResponse.self)
    }

    public func regenerateWhitePaperAsset(
        reportId: String,
        assetId: String,
        direction: String? = nil
    ) async throws -> WhitePaperAssetMutationResponse {
        struct Req: Encodable { let direction: String? }
        let body = try JSONEncoder().encode(Req(direction: direction))
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/assets/\(encodePathSegment(assetId))/regenerate",
            method: "POST",
            body: body,
            timeout: 90
        )
        return try await perform(req, as: WhitePaperAssetMutationResponse.self)
    }

    public func downloadWhitePaperBundleZip(reportId: String, style: ReportStyle) async throws -> Data {
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/bundle.zip?style=\(style.rawValue)",
            timeout: 90
        )
        return try await performDataGet(req, defaultErrorMessage: "Could not download white paper bundle")
    }

    /// Generates a purpose-built native Document (.docx, Markdown, HTML) with zero Google OAuth
    /// required, or exports directly to Google Docs when Google Drive is connected.
    public func exportWhitePaperToGoogleDocs(
        reportId: String,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        templateKind: DocumentTemplateKind? = nil,
        instructions: String? = nil
    ) async throws -> WhitePaperGoogleDocExportResponse {
        struct Req: Encodable {
            let style: String?
            let visualTheme: String?
            let templateKind: String?
            let instructions: String?
            let accessToken: String?
        }
        let body = try JSONEncoder().encode(
            Req(
                style: style?.rawValue,
                visualTheme: cleanOptionalString(visualTheme),
                templateKind: templateKind?.rawValue,
                instructions: cleanOptionalString(instructions),
                accessToken: sanitizedGoogleAccessToken
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/google-doc",
            method: "POST",
            body: body,
            timeout: 120
        )
        return try await perform(req, as: WhitePaperGoogleDocExportResponse.self)
    }

    public func fetchDocumentContent(
        reportId: String,
        variantId: String? = nil
    ) async throws -> DocumentContentResponse {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/google-doc/content"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        let req = try makeRequest(path: path, method: "GET", timeout: 30)
        return try await perform(req, as: DocumentContentResponse.self)
    }

    public func downloadDocumentExport(
        reportId: String,
        format: String = "docx",
        variantId: String? = nil
    ) async throws -> Data {
        var query = ["format=\(encodeQueryValue(format))"]
        if let cleanVariant = cleanOptionalString(variantId) {
            query.append("variantId=\(encodeQueryValue(cleanVariant))")
        }
        let path = "/api/research/reports/\(encodePathSegment(reportId))/google-doc/export?\(query.joined(separator: "&"))"
        var req = try makeRequest(path: path, method: "GET", timeout: 45)
        req.setValue("application/vnd.openxmlformats-officedocument.wordprocessingml.document, text/markdown, text/html, application/octet-stream, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not export document")
    }

    public func syncDocumentToGoogleDocs(
        reportId: String,
        variantId: String? = nil
    ) async throws -> DocumentSyncResponse {
        struct Req: Encodable {
            let variantId: String?
            let accessToken: String?
        }
        let body = try JSONEncoder().encode(
            Req(variantId: variantId, accessToken: sanitizedGoogleAccessToken)
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/google-doc/sync",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: DocumentSyncResponse.self)
    }

    private struct FallbackWhitePaperPayload: Encodable {
        let actionItemId: String
        let query: String
        let title: String
        let subtitle: String?
        let abstract: String
        let keyMetrics: [WhitePaperMetric]?
        let markdown: String
        let sources: [GroundingSource]
        let style: ReportStyle
        let wordCount: Int
        let estimatedReadMinutes: Int

        init?(from report: WhitePaperReport?, allowEmptyMarkdown: Bool = false) {
            guard let wp = report else { return nil }
            let hasMarkdown = !wp.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasMarkdown || allowEmptyMarkdown else {
                return nil
            }
            self.actionItemId = wp.actionItemId
            self.query = wp.query
            self.title = wp.title
            self.subtitle = wp.subtitle
            self.abstract = wp.abstract
            self.keyMetrics = wp.keyMetrics
            self.markdown = wp.markdown
            self.sources = wp.sources
            self.style = wp.style
            self.wordCount = max(1, wp.wordCount)
            self.estimatedReadMinutes = max(1, wp.estimatedReadMinutes)
        }
    }

    /// Starts an executive Google Slides Studio v2 deck build (15 curated 16:9 layouts, 2-pass SCQA critic,
    /// Visual Art Bible + Nano Banana artwork, on-demand 2400px charts, Vision QA, and speaker notes).
    public func startWhitePaperGoogleSlides(
        reportId: String,
        style: ReportStyle? = nil,
        deckMode: SlideDeckMode? = nil,
        targetSlideCount: Int? = nil,
        audience: String? = nil,
        instructions: String? = nil,
        freshTopicQuery: String? = nil,
        force: Bool = false,
        fallbackReport: WhitePaperReport? = nil,
        visualTheme: String? = nil,
        createNewVariant: Bool? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let style: String?
            let visualTheme: String?
            let createNewVariant: Bool?
            let deckMode: String?
            let targetSlideCount: Int?
            let audience: String?
            let instructions: String?
            let freshTopicQuery: String?
            let accessToken: String?
            let force: Bool
            let fallbackReport: FallbackWhitePaperPayload?
        }
        struct Res: Decodable { let report: WhitePaperReport }
        let body = try JSONEncoder().encode(
            Req(
                style: style?.rawValue,
                visualTheme: cleanOptionalString(visualTheme),
                createNewVariant: createNewVariant,
                deckMode: deckMode?.rawValue,
                targetSlideCount: targetSlideCount,
                audience: audience,
                instructions: instructions,
                freshTopicQuery: freshTopicQuery,
                accessToken: sanitizedGoogleAccessToken,
                force: force,
                fallbackReport: FallbackWhitePaperPayload(from: fallbackReport)
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/google-slides",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: Res.self).report
    }

    /// Starts (or fetches existing) async Executive Google Sheets Studio job turning a White Paper
    /// or Research Brief into a structured multi-tab Google Sheet with live formulas.
    public func startWhitePaperGoogleSheet(
        reportId: String,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        freshDataQuery: String? = nil,
        force: Bool = false,
        fallbackReport: WhitePaperReport? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let style: String?
            let visualTheme: String?
            let freshDataQuery: String?
            let accessToken: String?
            let force: Bool
            let fallbackReport: FallbackWhitePaperPayload?
        }
        struct Res: Decodable { let report: WhitePaperReport }
        let trimmedFreshQuery = freshDataQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFreshQuery = (trimmedFreshQuery?.isEmpty == false) ? trimmedFreshQuery : nil
        let body = try JSONEncoder().encode(
            Req(
                style: style?.rawValue,
                visualTheme: visualTheme,
                freshDataQuery: cleanFreshQuery,
                accessToken: sanitizedGoogleAccessToken,
                force: force,
                fallbackReport: FallbackWhitePaperPayload(
                    from: fallbackReport,
                    allowEmptyMarkdown: cleanFreshQuery != nil
                )
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/google-sheet",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: Res.self).report
    }

    public func fetchWorkbookSpec(
        reportId: String,
        variantId: String? = nil
    ) async throws -> WorkbookSpecResponse {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/google-sheet/spec"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        let req = try makeRequest(
            path: path,
            method: "GET",
            timeout: 30
        )
        return try await perform(req, as: WorkbookSpecResponse.self)
    }

    public func downloadWorkbookExport(
        reportId: String,
        format: String = "xlsx",
        variantId: String? = nil,
        tabIndex: Int = 0
    ) async throws -> Data {
        var query = [
            "format=\(encodeQueryValue(format))",
            "tab=\(max(0, tabIndex))",
        ]
        if let cleanVariant = cleanOptionalString(variantId) {
            query.append("variantId=\(encodeQueryValue(cleanVariant))")
        }
        let path = "/api/research/reports/\(encodePathSegment(reportId))/google-sheet/export?\(query.joined(separator: "&"))"
        var req = try makeRequest(
            path: path,
            method: "GET",
            timeout: 45
        )
        req.setValue("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet, text/csv, application/octet-stream, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not export data workbook")
    }

    public func syncWorkbookToGoogleSheets(
        reportId: String,
        variantId: String? = nil
    ) async throws -> WorkbookSyncResponse {
        struct Req: Encodable {
            let variantId: String?
            let accessToken: String?
        }
        let body = try JSONEncoder().encode(
            Req(variantId: variantId, accessToken: sanitizedGoogleAccessToken)
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/google-sheet/sync",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: WorkbookSyncResponse.self)
    }

    /// Starts a standalone grounded data-research + multi-tab Google Sheet job ("find me this data & make a sheet").
    public func startStandaloneGoogleSheet(
        query: String,
        style: ReportStyle? = nil,
        actionItemId: String? = nil
    ) async throws -> (item: ActionItem, report: WhitePaperReport) {
        struct Req: Encodable {
            let query: String
            let style: String?
            let actionItemId: String?
            let accessToken: String?
        }
        struct Res: Decodable {
            let item: ActionItem
            let report: WhitePaperReport
        }
        let trimmedActionItemId = actionItemId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanActionItemId = (trimmedActionItemId?.isEmpty == false) ? trimmedActionItemId : nil
        let body = try JSONEncoder().encode(
            Req(
                query: query,
                style: style?.rawValue,
                actionItemId: cleanActionItemId,
                accessToken: sanitizedGoogleAccessToken
            )
        )
        let req = try makeRequest(
            path: "/api/research/google-sheet",
            method: "POST",
            body: body,
            timeout: 45
        )
        let res = try await perform(req, as: Res.self)
        return (res.item, res.report)
    }

    /// Surgically refines an existing Google Slides presentation in-place from voice/text instructions.
    public func refineWhitePaperGoogleSlides(
        reportId: String,
        instructions: String,
        style: ReportStyle? = nil,
        deckMode: SlideDeckMode? = nil,
        targetSlideCount: Int? = nil,
        visualTheme: String? = nil,
        createNewVariant: Bool? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let instructions: String
            let style: String?
            let visualTheme: String?
            let createNewVariant: Bool?
            let deckMode: String?
            let targetSlideCount: Int?
            let accessToken: String?
        }
        struct Res: Decodable { let report: WhitePaperReport }
        let body = try JSONEncoder().encode(
            Req(
                instructions: instructions,
                style: style?.rawValue,
                visualTheme: cleanOptionalString(visualTheme),
                createNewVariant: createNewVariant,
                deckMode: deckMode?.rawValue,
                targetSlideCount: targetSlideCount,
                accessToken: sanitizedGoogleAccessToken
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/google-slides/refine",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: Res.self).report
    }

    /// Runs an on-demand Narrative Critique against a generated Google Slides deck using a targeted preset.
    public func critiqueWhitePaperSlides(
        reportId: String,
        preset: SlideCritiquePreset,
        fallbackReport: WhitePaperReport? = nil
    ) async throws -> SlideCritiqueResponse {
        struct Req: Encodable {
            let preset: String
            let fallbackReport: FallbackWhitePaperPayload?
        }
        struct CritiqueEnvelope: Decodable {
            let value: SlideCritiqueResponse

            private enum CodingKeys: String, CodingKey {
                case critique
            }

            init(from decoder: Decoder) throws {
                if let container = try? decoder.container(keyedBy: CodingKeys.self),
                   container.contains(.critique) {
                    self.value = try container.decode(SlideCritiqueResponse.self, forKey: .critique)
                } else {
                    self.value = try SlideCritiqueResponse(from: decoder)
                }
            }
        }
        let body = try JSONEncoder().encode(
            Req(
                preset: preset.rawValue,
                fallbackReport: FallbackWhitePaperPayload(from: fallbackReport)
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/google-slides/critique",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: CritiqueEnvelope.self).value
    }

    /// Downloads the standalone offline-capable 16:9 HTML5 native slide deck.
    public func downloadNativeSlidesHTML(reportId: String, variantId: String? = nil) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/google-slides/html"
        if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
            path += "?variantId=\(encodePathSegment(vid))"
        }
        let req = try makeRequest(path: path, timeout: 60)
        return try await performDataGet(req, defaultErrorMessage: "Could not download native slide deck")
    }

    /// Downloads the printable 2-up speaker-notes handout HTML for PDF export or printing.
    public func downloadNativeSlidesHandoutHTML(reportId: String, variantId: String? = nil) async throws -> String {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/google-slides/handout"
        if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
            path += "?variantId=\(encodePathSegment(vid))"
        }
        let req = try makeRequest(path: path, timeout: 60)
        let data = try await performDataGet(req, defaultErrorMessage: "Could not download slide handout")
        guard let html = String(data: data, encoding: .utf8), !html.isEmpty else {
            throw MeekerAPIError.decodingError("Handout HTML was empty.")
        }
        return html
    }

    /// Downloads the pure-Node editable PowerPoint (.pptx) archive for a slide variant.
    public func downloadNativeSlidesPPTX(
        reportId: String,
        variantId: String? = nil
    ) async throws -> (data: Data, fileName: String) {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/google-slides/export.pptx"
        if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
            path += "?variantId=\(encodePathSegment(vid))"
        }
        let req = try makeRequest(path: path, timeout: 90)
        let (data, http) = try await performDataGetWithResponse(req, defaultErrorMessage: "Could not export PowerPoint deck")
        let fileName = Self.parseContentDispositionFilename(
            Self.headerValue("Content-Disposition", in: http),
            defaultName: "meeker-presentation.pptx"
        )
        return (data, fileName)
    }

    /// 1-tap sync of an existing standalone native slide variant to Google Slides in Google Drive.
    public func syncSlidesVariantToGoogleSlides(
        reportId: String,
        variantId: String? = nil
    ) async throws -> (report: WhitePaperReport, slidesUrl: String) {
        struct Req: Encodable {
            let variantId: String?
            let accessToken: String?
        }
        struct Res: Decodable {
            let report: WhitePaperReport
            let slidesUrl: String
        }
        let body = try JSONEncoder().encode(Req(variantId: variantId, accessToken: sanitizedGoogleAccessToken))
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/google-slides/sync",
            method: "POST",
            body: body,
            timeout: 120
        )
        let res = try await perform(req, as: Res.self)
        return (res.report, res.slidesUrl)
    }

    // MARK: - Infographic Studio

    /// Starts (or fetches existing) async Infographic Studio job turning a White Paper or Research Brief
    /// into a publication-grade portrait (3:4) or landscape (16:9) visual infographic.
    public func startWhitePaperInfographic(
        reportId: String,
        orientation: InfographicOrientation = .portrait,
        format: InfographicFormat? = nil,
        renderMode: InfographicRenderMode? = nil,
        style: ReportStyle? = nil,
        instructions: String? = nil,
        force: Bool = false,
        fallbackReport: WhitePaperReport? = nil,
        visualTheme: String? = nil,
        createNewVariant: Bool? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let orientation: String
            let format: String?
            let renderMode: String?
            let style: String?
            let visualTheme: String?
            let createNewVariant: Bool?
            let instructions: String?
            let accessToken: String?
            let force: Bool
            let fallbackReport: FallbackWhitePaperPayload?
        }
        struct Res: Decodable { let report: WhitePaperReport }
        let body = try JSONEncoder().encode(
            Req(
                orientation: orientation.rawValue,
                format: format?.rawValue,
                renderMode: renderMode?.rawValue,
                style: style?.rawValue,
                visualTheme: cleanOptionalString(visualTheme),
                createNewVariant: createNewVariant,
                instructions: cleanOptionalString(instructions),
                accessToken: sanitizedGoogleAccessToken,
                force: force,
                fallbackReport: FallbackWhitePaperPayload(from: fallbackReport)
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/infographic",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: Res.self).report
    }

    /// Starts a standalone grounded research + Infographic Studio job for any topic or research action item.
    public func startStandaloneInfographic(
        query: String,
        orientation: InfographicOrientation = .portrait,
        format: InfographicFormat? = nil,
        renderMode: InfographicRenderMode? = nil,
        style: ReportStyle? = nil,
        actionItemId: String? = nil,
        instructions: String? = nil,
        visualTheme: String? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let query: String
            let orientation: String
            let format: String?
            let renderMode: String?
            let style: String?
            let visualTheme: String?
            let actionItemId: String?
            let instructions: String?
            let accessToken: String?
        }
        struct Res: Decodable { let report: WhitePaperReport }
        let body = try JSONEncoder().encode(
            Req(
                query: query,
                orientation: orientation.rawValue,
                format: format?.rawValue,
                renderMode: renderMode?.rawValue,
                style: style?.rawValue,
                visualTheme: cleanOptionalString(visualTheme),
                actionItemId: actionItemId,
                instructions: cleanOptionalString(instructions),
                accessToken: sanitizedGoogleAccessToken
            )
        )
        let req = try makeRequest(
            path: "/api/research/infographic",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: Res.self).report
    }

    /// Fetches selectable-text vector SVG markup for a hybrid-vector infographic variant.
    public func fetchInfographicSVG(reportId: String, variantId: String? = nil) async throws -> String {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/infographic/svg"
        if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
            path += "?variantId=\(encodePathSegment(vid))"
        }
        let req = try makeRequest(path: path, timeout: 45)
        let data = try await performDataGet(req, defaultErrorMessage: "Could not download vector infographic SVG")
        guard let svg = String(data: data, encoding: .utf8), !svg.isEmpty else {
            throw MeekerAPIError.decodingError("Empty SVG payload.")
        }
        return svg
    }

    /// Fetches the structured section plan for inline copy editing of an infographic variant.
    public func fetchInfographicPlan(reportId: String, variantId: String? = nil) async throws -> InfographicPlanPayload {
        struct Res: Decodable { let plan: InfographicPlanPayload }
        var path = "/api/research/reports/\(encodePathSegment(reportId))/infographic/plan"
        if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
            path += "?variantId=\(encodePathSegment(vid))"
        }
        let req = try makeRequest(path: path, timeout: 30)
        return try await perform(req, as: Res.self).plan
    }

    /// Applies instant inline copy edits to a hybrid-vector infographic or carousel without AI regeneration.
    public func patchInfographicVariantText(
        reportId: String,
        variantId: String,
        title: String? = nil,
        subtitle: String? = nil,
        footerSourceLine: String? = nil,
        sections: [InfographicSectionPlan]? = nil
    ) async throws -> (report: WhitePaperReport, plan: InfographicPlanPayload) {
        struct SectionPatch: Encodable {
            let heading: String
            let stat: String?
            let statLabel: String?
            let bullets: [String]
        }
        struct Req: Encodable {
            let title: String?
            let subtitle: String?
            let footerSourceLine: String?
            let sections: [SectionPatch]?
        }
        struct Res: Decodable {
            let report: WhitePaperReport
            let plan: InfographicPlanPayload
        }
        let body = try JSONEncoder().encode(
            Req(
                title: title,
                subtitle: subtitle,
                footerSourceLine: footerSourceLine,
                sections: sections?.map { SectionPatch(heading: $0.heading, stat: $0.stat, statLabel: $0.statLabel, bullets: $0.bullets) }
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/infographic/variants/\(encodePathSegment(variantId))",
            method: "PATCH",
            body: body,
            timeout: 45
        )
        let res = try await perform(req, as: Res.self)
        return (res.report, res.plan)
    }

    /// Surgically refines an existing Infographic in-place (or into a new gallery variant) from voice/text instructions.
    public func refineWhitePaperInfographic(
        reportId: String,
        instructions: String,
        orientation: InfographicOrientation? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        sourceVariantId: String? = nil,
        createNewVariant: Bool? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let instructions: String
            let orientation: String?
            let style: String?
            let visualTheme: String?
            let sourceVariantId: String?
            let createNewVariant: Bool?
            let accessToken: String?
        }
        struct Res: Decodable { let report: WhitePaperReport }
        let body = try JSONEncoder().encode(
            Req(
                instructions: instructions,
                orientation: orientation?.rawValue,
                style: style?.rawValue,
                visualTheme: cleanOptionalString(visualTheme),
                sourceVariantId: cleanOptionalString(sourceVariantId),
                createNewVariant: createNewVariant,
                accessToken: sanitizedGoogleAccessToken
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/infographic/refine",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: Res.self).report
    }

    /// Deletes a specific infographic gallery variant from a report and returns the updated `WhitePaperReport`.
    public func deleteInfographicVariant(
        reportId: String,
        variantId: String
    ) async throws -> WhitePaperReport {
        struct Res: Decodable {
            let ok: Bool?
            let report: WhitePaperReport
        }
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/infographic/variants/\(encodePathSegment(variantId))",
            method: "DELETE",
            timeout: 30
        )
        return try await perform(req, as: Res.self).report
    }

    /// Fetches the rendered infographic image binary (PNG/JPEG/WebP) with standard authenticated headers.
    /// Pass `assetId` to retrieve a specific multi-variant infographic image from the gallery.
    public func fetchWhitePaperInfographicImage(
        reportId: String,
        assetId: String? = nil
    ) async throws -> (data: Data, mimeType: String) {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/infographic/image"
        if let cleanAssetId = cleanOptionalString(assetId) {
            path += "?assetId=\(encodeQueryValue(cleanAssetId))"
        }
        var req = try makeRequest(
            path: path,
            timeout: 60
        )
        req.setValue("image/*, application/json", forHTTPHeaderField: "Accept")
        let (data, http) = try await performDataGetWithResponse(req, defaultErrorMessage: "Could not load infographic image")
        let rawMime = Self.headerValue("Content-Type", in: http) ?? "image/png"
        let mime = rawMime
            .split(separator: ";")
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "image/png"
        return (data: data, mimeType: mime.isEmpty ? "image/png" : mime)
    }

    /// Convenience alias for `fetchWhitePaperInfographicImage(reportId:assetId:)`.
    public func fetchInfographicImageData(
        reportId: String,
        assetId: String? = nil
    ) async throws -> (data: Data, mimeType: String) {
        try await fetchWhitePaperInfographicImage(reportId: reportId, assetId: assetId)
    }

    // MARK: - Video Studio

    /// Starts (or fetches existing) async Video Studio job turning a White Paper or Research Brief
    /// into a narrated 16:9 or 9:16 explainer or Veo cinematic MP4 video overview.
    public func startWhitePaperVideo(
        reportId: String,
        mode: VideoProductionMode? = nil,
        aspectRatio: VideoAspectRatio? = nil,
        narrationFormat: VideoNarrationFormat? = nil,
        burnCaptions: Bool? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        createNewVariant: Bool? = nil,
        instructions: String? = nil,
        force: Bool = false,
        fallbackReport: WhitePaperReport? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let mode: String?
            let aspectRatio: String?
            let narrationFormat: String?
            let burnCaptions: Bool?
            let style: String?
            let visualTheme: String?
            let createNewVariant: Bool?
            let instructions: String?
            let accessToken: String?
            let force: Bool
            let fallbackReport: FallbackWhitePaperPayload?
        }
        struct Res: Decodable { let report: WhitePaperReport }
        let body = try JSONEncoder().encode(
            Req(
                mode: mode?.rawValue,
                aspectRatio: aspectRatio?.rawValue,
                narrationFormat: narrationFormat?.rawValue,
                burnCaptions: burnCaptions,
                style: style?.rawValue,
                visualTheme: cleanOptionalString(visualTheme),
                createNewVariant: createNewVariant,
                instructions: cleanOptionalString(instructions),
                accessToken: sanitizedGoogleAccessToken,
                force: force,
                fallbackReport: FallbackWhitePaperPayload(from: fallbackReport)
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/video",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: Res.self).report
    }

    /// Starts a standalone grounded research + Video Studio job for any topic or research action item.
    public func startStandaloneVideo(
        query: String,
        mode: VideoProductionMode? = nil,
        aspectRatio: VideoAspectRatio? = nil,
        narrationFormat: VideoNarrationFormat? = nil,
        burnCaptions: Bool? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        actionItemId: String? = nil,
        instructions: String? = nil
    ) async throws -> StandaloneVideoResponse {
        struct Req: Encodable {
            let query: String
            let mode: String?
            let aspectRatio: String?
            let narrationFormat: String?
            let burnCaptions: Bool?
            let style: String?
            let visualTheme: String?
            let actionItemId: String?
            let instructions: String?
            let accessToken: String?
        }
        let body = try JSONEncoder().encode(
            Req(
                query: query,
                mode: mode?.rawValue,
                aspectRatio: aspectRatio?.rawValue,
                narrationFormat: narrationFormat?.rawValue,
                burnCaptions: burnCaptions,
                style: style?.rawValue,
                visualTheme: cleanOptionalString(visualTheme),
                actionItemId: cleanOptionalString(actionItemId),
                instructions: cleanOptionalString(instructions),
                accessToken: sanitizedGoogleAccessToken
            )
        )
        let req = try makeRequest(
            path: "/api/research/video",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: StandaloneVideoResponse.self)
    }

    /// Fetches the rendered video poster thumbnail image (PNG/JPEG/WebP) with standard authenticated headers.
    public func fetchWhitePaperVideoThumbnail(
        reportId: String,
        assetId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/video/thumbnail"
        if let cleanAssetId = cleanOptionalString(assetId) {
            path += "?assetId=\(encodeQueryValue(cleanAssetId))"
        }
        var req = try makeRequest(
            path: path,
            timeout: 45
        )
        req.setValue("image/*, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not load video thumbnail")
    }

    /// Streams the rendered MP4 video directly to `destinationURL` using 8 MiB HTTP `206 Partial Content`
    /// Range chunks (with per-chunk transient retries, `If-Range` validator checks, and exact byte-count
    /// verification) so large Cinematic Veo renders never buffer 256+ MiB in RAM or truncate silently.
    public func downloadWhitePaperVideoToFile(
        reportId: String,
        assetId: String? = nil,
        destinationURL: URL
    ) async throws -> (fileURL: URL, fileName: String) {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/video/media"
        if let cleanAssetId = cleanOptionalString(assetId) {
            path += "?assetId=\(encodeQueryValue(cleanAssetId))"
        }

        let chunkSize = 8 * 1024 * 1024 // 8 MiB
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).tmp-\(UUID().uuidString)")
        var movedToDestination = false
        defer {
            if !movedToDestination {
                try? fm.removeItem(at: tempURL)
            }
        }

        func fetchRange(start: Int, end: Int, ifRange: String?) async throws -> (Data, HTTPURLResponse) {
            var req = try makeRequest(
                path: path,
                timeout: 180
            )
            req.setValue("video/mp4, application/octet-stream, application/json", forHTTPHeaderField: "Accept")
            req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            if let ifRange {
                req.setValue(ifRange, forHTTPHeaderField: "If-Range")
            }
            return try await performDataGetWithResponse(req, defaultErrorMessage: "Could not download video")
        }

        let (firstData, firstHTTP) = try await fetchRange(start: 0, end: chunkSize - 1, ifRange: nil)
        let fileName = Self.parseContentDispositionFilename(
            Self.headerValue("Content-Disposition", in: firstHTTP),
            defaultName: "meeker-video-overview.mp4"
        )

        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            throw MeekerAPIError.httpError(500, "Could not create temporary video file")
        }
        AppleDataProtection.applyProtection(to: tempURL, excludeFromBackup: true)
        let handle = try FileHandle(forWritingTo: tempURL)
        var handleClosed = false
        defer {
            if !handleClosed {
                try? handle.close()
            }
        }

        if firstHTTP.statusCode != 206 {
            try handle.write(contentsOf: firstData)
            try handle.close()
            handleClosed = true
            try Self.replaceFileAtomically(tempURL: tempURL, destinationURL: destinationURL)
            movedToDestination = true
            return (fileURL: destinationURL, fileName: fileName)
        }

        guard let firstRange = Self.headerValue("Content-Range", in: firstHTTP).flatMap(Self.parseContentRange) else {
            throw MeekerAPIError.httpError(firstHTTP.statusCode, "Invalid Content-Range header on partial video response")
        }
        let expectedFirstLen = firstRange.end - firstRange.start + 1
        guard firstRange.start == 0, firstData.count == expectedFirstLen else {
            throw MeekerAPIError.httpError(firstHTTP.statusCode, "Mismatched or truncated initial video chunk")
        }

        let firstETag = cleanOptionalString(Self.headerValue("ETag", in: firstHTTP))
        let firstLastModified = cleanOptionalString(Self.headerValue("Last-Modified", in: firstHTTP))
        let ifRangeValidator = firstETag ?? firstLastModified

        let totalBytes = firstRange.total
        try handle.write(contentsOf: firstData)
        var totalWritten = firstData.count
        var nextStart = firstRange.end + 1

        while nextStart < totalBytes {
            try Task.checkCancellation()
            let rangeEnd = min(nextStart + chunkSize - 1, totalBytes - 1)
            let (chunkData, chunkHTTP) = try await fetchRange(start: nextStart, end: rangeEnd, ifRange: ifRangeValidator)

            if chunkHTTP.statusCode == 200 {
                // Server restarted with a full representation (e.g. validator changed on If-Range).
                try handle.truncate(atOffset: 0)
                try handle.seek(toOffset: 0)
                try handle.write(contentsOf: chunkData)
                try handle.close()
                handleClosed = true
                try Self.replaceFileAtomically(tempURL: tempURL, destinationURL: destinationURL)
                movedToDestination = true
                return (fileURL: destinationURL, fileName: fileName)
            }

            guard chunkHTTP.statusCode == 206 else {
                throw MeekerAPIError.httpError(chunkHTTP.statusCode, "Unexpected status during chunked video download")
            }

            if let firstETag,
               let chunkETag = cleanOptionalString(Self.headerValue("ETag", in: chunkHTTP)),
               chunkETag != firstETag {
                throw MeekerAPIError.httpError(412, "Video asset changed during chunked download")
            }

            if let chunkRange = Self.headerValue("Content-Range", in: chunkHTTP).flatMap(Self.parseContentRange) {
                let nextCursor = chunkRange.end + 1
                let expectedLen = chunkRange.end - chunkRange.start + 1
                guard chunkRange.total == totalBytes,
                      chunkRange.start == nextStart,
                      chunkData.count == expectedLen,
                      nextCursor > nextStart else {
                    throw MeekerAPIError.httpError(chunkHTTP.statusCode, "Stalled or mismatched video Content-Range chunk")
                }
                try handle.write(contentsOf: chunkData)
                totalWritten += chunkData.count
                nextStart = nextCursor
            } else {
                guard !chunkData.isEmpty else {
                    throw MeekerAPIError.httpError(chunkHTTP.statusCode, "Empty video chunk received")
                }
                try handle.write(contentsOf: chunkData)
                totalWritten += chunkData.count
                nextStart += chunkData.count
            }
        }

        guard totalWritten == totalBytes else {
            throw MeekerAPIError.httpError(206, "Incomplete video download (\(totalWritten) of \(totalBytes) bytes)")
        }

        try handle.close()
        handleClosed = true
        try Self.replaceFileAtomically(tempURL: tempURL, destinationURL: destinationURL)
        movedToDestination = true
        return (fileURL: destinationURL, fileName: fileName)
    }

    /// Downloads the rendered MP4 video binary for local AVPlayer playback, Photos save, or sharing.
    /// Streams chunks to a temporary file via `downloadWhitePaperVideoToFile` and maps it into `Data`
    /// to remain source-compatible while avoiding a large in-memory accumulation buffer.
    public func downloadWhitePaperVideo(
        reportId: String,
        assetId: String? = nil
    ) async throws -> (data: Data, fileName: String) {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-video-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let result = try await downloadWhitePaperVideoToFile(
            reportId: reportId,
            assetId: assetId,
            destinationURL: tempURL
        )
        let data = try Data(contentsOf: result.fileURL, options: .mappedIfSafe)
        return (data: data, fileName: result.fileName)
    }

    private static func replaceFileAtomically(tempURL: URL, destinationURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destinationURL)
        }
        AppleDataProtection.applyProtection(to: destinationURL, excludeFromBackup: true)
    }

    private static func headerValue(_ name: String, in response: HTTPURLResponse) -> String? {
        if let direct = response.value(forHTTPHeaderField: name) {
            return direct
        }
        let target = name.lowercased()
        for (key, value) in response.allHeaderFields {
            if String(describing: key).lowercased() == target {
                return String(describing: value)
            }
        }
        return nil
    }

    private static func parseContentRange(_ header: String) -> (start: Int, end: Int, total: Int)? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes") else { return nil }
        let rest = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        let slashParts = rest.split(separator: "/", maxSplits: 1)
        guard slashParts.count == 2,
              let total = Int(slashParts[1].trimmingCharacters(in: .whitespaces)),
              total > 0 else {
            return nil
        }
        let rangeParts = slashParts[0].split(separator: "-", maxSplits: 1)
        guard rangeParts.count == 2,
              let start = Int(rangeParts[0].trimmingCharacters(in: .whitespaces)),
              let end = Int(rangeParts[1].trimmingCharacters(in: .whitespaces)),
              start >= 0,
              end >= start else {
            return nil
        }
        return (start, end, total)
    }

    static func parseContentDispositionFilename(_ disposition: String?, defaultName: String) -> String {
        guard let disposition, !disposition.isEmpty else { return defaultName }
        let extracted: String?
        if let range = disposition.range(of: #"filename="([^"]+)""#, options: .regularExpression) {
            let matched = String(disposition[range])
            extracted = matched
                .replacingOccurrences(of: "filename=\"", with: "")
                .replacingOccurrences(of: "\"", with: "")
        } else if let range = disposition.range(of: #"filename=([^\s;]+)"#, options: .regularExpression) {
            let matched = String(disposition[range])
            extracted = matched.replacingOccurrences(of: "filename=", with: "")
        } else {
            extracted = nil
        }
        guard let extracted else { return defaultName }
        return sanitizeDownloadFilename(extracted, fallback: defaultName)
    }

    static func sanitizeDownloadFilename(_ raw: String, fallback: String) -> String {
        let noControls = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !noControls.isEmpty else { return fallback }
        let slashNormalized = noControls.replacingOccurrences(of: "\\", with: "/")
        let basename = (slashNormalized as NSString).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !basename.isEmpty,
              basename != ".",
              basename != "..",
              !basename.contains(".."),
              !basename.contains("/"),
              !basename.contains("\\"),
              !basename.hasPrefix(".") else {
            return fallback
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._- "))
        let cleaned = String(basename.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              cleaned != ".",
              cleaned != "..",
              !cleaned.contains(".."),
              !cleaned.hasPrefix(".") else {
            return fallback
        }
        return String(cleaned.prefix(180))
    }

    /// Surgically refines an existing Video Overview in-place (or into a new gallery variant) from voice/text instructions.
    public func refineWhitePaperVideo(
        reportId: String,
        instructions: String,
        mode: VideoProductionMode? = nil,
        aspectRatio: VideoAspectRatio? = nil,
        narrationFormat: VideoNarrationFormat? = nil,
        burnCaptions: Bool? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        sourceVariantId: String? = nil,
        createNewVariant: Bool? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let instructions: String
            let mode: String?
            let aspectRatio: String?
            let narrationFormat: String?
            let burnCaptions: Bool?
            let style: String?
            let visualTheme: String?
            let sourceVariantId: String?
            let createNewVariant: Bool?
            let accessToken: String?
        }
        struct Res: Decodable { let report: WhitePaperReport }
        let body = try JSONEncoder().encode(
            Req(
                instructions: instructions,
                mode: mode?.rawValue,
                aspectRatio: aspectRatio?.rawValue,
                narrationFormat: narrationFormat?.rawValue,
                burnCaptions: burnCaptions,
                style: style?.rawValue,
                visualTheme: cleanOptionalString(visualTheme),
                sourceVariantId: cleanOptionalString(sourceVariantId),
                createNewVariant: createNewVariant,
                accessToken: sanitizedGoogleAccessToken
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/video/refine",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: Res.self).report
    }

    /// Deletes a specific video gallery variant from a report and returns the updated `WhitePaperReport`.
    public func deleteVideoVariant(
        reportId: String,
        variantId: String
    ) async throws -> WhitePaperReport {
        struct Res: Decodable {
            let ok: Bool?
            let report: WhitePaperReport
        }
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/video/variants/\(encodePathSegment(variantId))",
            method: "DELETE",
            timeout: 30
        )
        return try await perform(req, as: Res.self).report
    }

    /// Deletes any peer artifact variant (tutorial, study deck, white paper, parallax story, slides,
    /// Google Doc, Google Sheet, audio, video, or infographic) and returns the updated `WhitePaperReport`.
    public func deleteArtifact(
        reportId: String,
        kind: PeerArtifactKind,
        variantId: String
    ) async throws -> WhitePaperReport {
        struct Res: Decodable {
            let ok: Bool?
            let report: WhitePaperReport
        }
        let cleanVariant = variantId.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedVariant = cleanVariant.isEmpty ? "primary" : cleanVariant
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/artifacts/\(encodePathSegment(kind.rawValue))/\(encodePathSegment(resolvedVariant))",
            method: "DELETE",
            timeout: 30
        )
        return try await perform(req, as: Res.self).report
    }

    private func performDataGetWithResponse(
        _ req: URLRequest,
        defaultErrorMessage: String
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let attemptsAllowed = 1 + maxGetRetries
        var lastError: Error = MeekerAPIError.offline
        for attempt in 0..<attemptsAllowed {
            try Task.checkCancellation()
            do {
                let (data, response) = try await requestData(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw MeekerAPIError.offline
                }
                if http.statusCode == 429 {
                    throw Self.rateLimitError(http, data: data)
                }
                if !(200..<300).contains(http.statusCode) {
                    let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                        ?? defaultErrorMessage
                    let apiErr = MeekerAPIError.httpError(http.statusCode, msg)
                    if Self.retryableStatusCodes.contains(http.statusCode) && attempt + 1 < attemptsAllowed {
                        lastError = apiErr
                        try await sleepRetryBackoff(attempt: attempt)
                        continue
                    }
                    throw apiErr
                }
                guard !data.isEmpty else {
                    throw MeekerAPIError.httpError(http.statusCode, defaultErrorMessage)
                }
                return (data, http)
            } catch let urlErr as URLError {
                if shouldRetry(urlError: urlErr) && attempt + 1 < attemptsAllowed {
                    lastError = urlErr
                    try await sleepRetryBackoff(attempt: attempt)
                    continue
                }
                throw urlErr
            }
        }
        throw lastError
    }

    private func performDataGet(_ req: URLRequest, defaultErrorMessage: String) async throws -> Data {
        try await performDataGetWithResponse(req, defaultErrorMessage: defaultErrorMessage).data
    }

    // MARK: - 2.5D Parallax Story Studio (v2.7.0)

    /// Starts (or retrieves a cached) 2.5D Parallax Story generation job for a White Paper / Research Brief.
    public func generateParallaxStory(
        reportId: String,
        style: String? = nil,
        visualThemeId: String? = nil,
        forceRegenerate: Bool = false,
        sceneCount: Int? = nil
    ) async throws -> ParallaxStoryGenerateResponse {
        struct Req: Encodable {
            let style: String?
            let visualThemeId: String?
            let forceRegenerate: Bool
            let sceneCount: Int?
        }
        let body = try JSONEncoder().encode(
            Req(
                style: cleanOptionalString(style),
                visualThemeId: cleanOptionalString(visualThemeId),
                forceRegenerate: forceRegenerate,
                sceneCount: sceneCount
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/story",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: ParallaxStoryGenerateResponse.self)
    }

    /// Downloads the interactive 2.5D Parallax Story HTML document (configured for local `layers/` relative URLs when `localAssets` is `true`).
    public func downloadParallaxStoryHTML(
        reportId: String,
        variantId: String? = nil,
        localAssets: Bool = true
    ) async throws -> Data {
        var queryItems: [String] = ["localAssets=\(localAssets ? "1" : "0")"]
        if let cleanVariant = cleanOptionalString(variantId) {
            queryItems.append("variantId=\(encodeQueryValue(cleanVariant))")
        }
        let path = "/api/research/reports/\(encodePathSegment(reportId))/story/html?\(queryItems.joined(separator: "&"))"
        var req = try makeRequest(path: path, timeout: 60)
        req.setValue("text/html, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download parallax story HTML")
    }

    /// Downloads an individual 2.5D Parallax Story plane asset (`scene`, `mid`, or `near` native-alpha PNG/WebP).
    public func downloadParallaxStoryLayer(
        reportId: String,
        assetId: String
    ) async throws -> Data {
        let path = "/api/research/reports/\(encodePathSegment(reportId))/story/layer/\(encodePathSegment(assetId))"
        var req = try makeRequest(path: path, timeout: 60)
        req.setValue("image/*, application/octet-stream, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download parallax story layer")
    }

    // MARK: - Tutorial Studio (AlexTutor-Grade Multimodal Step-by-Step Guides)

    /// Starts (or retrieves a cached) step-by-step Tutorial generation job for a project.
    public func generateTutorial(
        reportId: String,
        style: String? = nil,
        visualThemeId: String? = nil,
        learnerName: String? = nil,
        subject: TutorialSubject? = nil,
        coachingMode: TutorialCoachingMode? = nil,
        instructions: String? = nil,
        forceRegenerate: Bool = false
    ) async throws -> TutorialGenerateResponse {
        struct Req: Encodable {
            let style: String?
            let visualThemeId: String?
            let learnerName: String?
            let subject: String?
            let coachingMode: String?
            let instructions: String?
            let forceRegenerate: Bool
        }
        let body = try JSONEncoder().encode(
            Req(
                style: cleanOptionalString(style),
                visualThemeId: cleanOptionalString(visualThemeId),
                learnerName: cleanOptionalString(learnerName),
                subject: subject?.rawValue,
                coachingMode: coachingMode?.rawValue,
                instructions: cleanOptionalString(instructions),
                forceRegenerate: forceRegenerate
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: TutorialGenerateResponse.self)
    }

    /// Downloads the interactive MathML + SVG Tutorial HTML document for native WKWebView rendering.
    public func downloadTutorialHTML(
        reportId: String,
        variantId: String? = nil,
        embedded: Bool = true
    ) async throws -> Data {
        var queryItems: [String] = ["embedded=\(embedded ? "1" : "0")"]
        if let cleanVariant = cleanOptionalString(variantId) {
            queryItems.append("variantId=\(encodeQueryValue(cleanVariant))")
        }
        let path = "/api/research/reports/\(encodePathSegment(reportId))/tutorial/html?\(queryItems.joined(separator: "&"))"
        var req = try makeRequest(path: path, timeout: 60)
        req.setValue("text/html, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download tutorial HTML")
    }

    /// Downloads the publication-grade Cloud-compiled XeLaTeX PDF for a Tutorial variant.
    public func downloadTutorialPDF(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/tutorial/pdf"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 90)
        req.setValue("application/pdf, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download tutorial PDF")
    }

    /// Downloads a Tutorial cover thumbnail asset (PNG/SVG) for workspace shelf previews.
    public func downloadTutorialThumbnail(
        reportId: String,
        assetId: String
    ) async throws -> Data {
        let path = "/api/research/reports/\(encodePathSegment(reportId))/tutorial/thumb/\(encodePathSegment(assetId))"
        var req = try makeRequest(path: path, timeout: 45)
        req.setValue("image/*, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download tutorial thumbnail")
    }

    /// Downloads the paired spoiler-free Student Worksheet PDF (compiled on-demand in ~2-3s if needed).
    public func downloadTutorialWorksheetPDF(
        reportId: String,
        variantId: String? = nil,
        refresh: Bool = false
    ) async throws -> Data {
        var queryItems: [String] = []
        if let cleanVariant = cleanOptionalString(variantId) {
            queryItems.append("variantId=\(encodeQueryValue(cleanVariant))")
        }
        if refresh {
            queryItems.append("refresh=1")
        }
        let suffix = queryItems.isEmpty ? "" : "?\(queryItems.joined(separator: "&"))"
        var req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial/worksheet/pdf\(suffix)",
            timeout: 120
        )
        req.setValue("application/pdf, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not compile Student Worksheet PDF")
    }

    /// Fetches structured problem list, step outlines, and saved mastery progress for the in-reader Navigator & Coach.
    public func fetchTutorialGuideOutline(
        reportId: String,
        variantId: String? = nil
    ) async throws -> TutorialGuideOutline {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/tutorial/guide"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        let req = try makeRequest(path: path, timeout: 45)
        let response = try await perform(req, as: TutorialGuideOutlineResponse.self)
        return response.outline
    }

    /// Persists a problem's tutoring mastery status (Got It / Revisit / Stuck) and optional note across devices.
    public func updateTutorialProblemProgress(
        reportId: String,
        variantId: String? = nil,
        problemId: String,
        status: TutorialProblemMasteryStatus,
        note: String? = nil
    ) async throws -> TutorialProgressUpdateResponse {
        struct Req: Encodable {
            let variantId: String?
            let problemId: String
            let status: String
            let note: String?
        }
        let body = try JSONEncoder().encode(
            Req(
                variantId: cleanOptionalString(variantId),
                problemId: problemId,
                status: status.rawValue,
                note: note
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial/progress",
            method: "PATCH",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: TutorialProgressUpdateResponse.self)
    }

    /// Launches a verified isomorphic "Practice Twin" problem set targeting flagged weak spots or the full exam.
    public func generateTutorialPracticeSet(
        reportId: String,
        variantId: String? = nil,
        problemIds: [String]? = nil,
        difficulty: TutorialPracticeDifficulty = .same,
        learnerName: String? = nil,
        coachingMode: TutorialCoachingMode? = nil
    ) async throws -> TutorialGenerateResponse {
        struct Req: Encodable {
            let variantId: String?
            let problemIds: [String]?
            let difficulty: String
            let learnerName: String?
            let coachingMode: String?
        }
        let body = try JSONEncoder().encode(
            Req(
                variantId: cleanOptionalString(variantId),
                problemIds: problemIds,
                difficulty: difficulty.rawValue,
                learnerName: cleanOptionalString(learnerName),
                coachingMode: coachingMode?.rawValue
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial/practice",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: TutorialGenerateResponse.self)
    }

    /// Generates a spaced-repetition Weak-Spot Drill mini-exam prioritized from Stuck & Revisit markers.
    public func generateTutorialWeakSpotsDrill(
        reportId: String,
        variantId: String? = nil,
        scope: TutorialWeakSpotDrillScope = .project,
        maxProblems: Int = 6,
        difficulty: TutorialPracticeDifficulty = .same,
        learnerName: String? = nil,
        coachingMode: TutorialCoachingMode? = nil
    ) async throws -> TutorialWeakSpotDrillResponse {
        struct Req: Encodable {
            let variantId: String?
            let scope: String
            let maxProblems: Int
            let difficulty: String
            let learnerName: String?
            let coachingMode: String?
        }
        let body = try JSONEncoder().encode(
            Req(
                variantId: cleanOptionalString(variantId),
                scope: scope.rawValue,
                maxProblems: max(2, min(12, maxProblems)),
                difficulty: difficulty.rawValue,
                learnerName: cleanOptionalString(learnerName),
                coachingMode: coachingMode?.rawValue
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial/drill-weak-spots",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: TutorialWeakSpotDrillResponse.self)
    }

    /// Re-rolls a single conceptual textbook diagram via PaperViz Stylist + Vision Critic and re-typesets the tutorial.
    public func regenerateTutorialDiagram(
        reportId: String,
        variantId: String? = nil,
        diagramId: String,
        direction: String? = nil
    ) async throws -> TutorialDiagramRegenerateResponse {
        struct Req: Encodable {
            let variantId: String?
            let direction: String?
        }
        let body = try JSONEncoder().encode(
            Req(
                variantId: cleanOptionalString(variantId),
                direction: cleanOptionalString(direction)
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial/diagrams/\(encodePathSegment(diagramId))/regenerate",
            method: "POST",
            body: body,
            timeout: 180
        )
        return try await perform(req, as: TutorialDiagramRegenerateResponse.self)
    }

    /// Generates a condensed 2-column US Letter Exam Cram Sheet PDF across tutorials in a project, subject, or course collection.
    public func generateTutorialExamCramSheet(
        reportId: String,
        scope: String = "project",
        extraReportIds: [String]? = nil,
        collectionName: String? = nil,
        learnerName: String? = nil,
        visualThemeId: String? = nil
    ) async throws -> TutorialGenerateResponse {
        struct Req: Encodable {
            let scope: String
            let extraReportIds: [String]?
            let collectionName: String?
            let learnerName: String?
            let visualThemeId: String?
        }
        let cleanExtras = extraReportIds?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let body = try JSONEncoder().encode(
            Req(
                scope: scope,
                extraReportIds: (cleanExtras?.isEmpty == false) ? cleanExtras : nil,
                collectionName: cleanOptionalString(collectionName),
                learnerName: cleanOptionalString(learnerName),
                visualThemeId: cleanOptionalString(visualThemeId)
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial/cram-sheet",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: TutorialGenerateResponse.self)
    }

    /// Generates or fetches metadata for a Tutorial Commute Audio Review walkthrough.
    public func generateTutorialAudioWalkthrough(
        reportId: String,
        variantId: String? = nil,
        focusWeakSpots: Bool = true,
        voiceName: String? = nil,
        forceRegenerate: Bool = false
    ) async throws -> TutorialAudioWalkthroughResponse {
        struct Req: Encodable {
            let variantId: String?
            let focusWeakSpots: Bool
            let voiceName: String?
            let forceRegenerate: Bool
        }
        let body = try JSONEncoder().encode(
            Req(
                variantId: cleanOptionalString(variantId),
                focusWeakSpots: focusWeakSpots,
                voiceName: cleanOptionalString(voiceName),
                forceRegenerate: forceRegenerate
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial/audio",
            method: "POST",
            body: body,
            timeout: 180
        )
        return try await perform(req, as: TutorialAudioWalkthroughResponse.self)
    }

    /// Downloads the cached Commute Audio Review file (.m4a/.wav) for a Tutorial variant.
    public func downloadTutorialAudioWalkthrough(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/tutorial/audio"
        if let vid = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(vid))"
        }
        let req = try makeRequest(path: path, method: "GET", timeout: 120)
        return try await performDataGet(req, defaultErrorMessage: "Could not download Tutorial Commute Audio")
    }

    /// Runs live grounded step coaching or handwritten scratch-work photo diagnosis against the verified solution.
    public func coachTutorialProblem(
        reportId: String,
        variantId: String? = nil,
        problemId: String,
        stepNumber: Int? = nil,
        mode: TutorialCoachMode = .deeper,
        question: String? = nil,
        imageBase64: String? = nil,
        imageMimeType: String? = nil
    ) async throws -> TutorialCoachResult {
        struct Req: Encodable {
            let variantId: String?
            let problemId: String
            let stepNumber: Int?
            let mode: String
            let question: String?
            let imageBase64: String?
            let imageMimeType: String?
        }
        let body = try JSONEncoder().encode(
            Req(
                variantId: cleanOptionalString(variantId),
                problemId: problemId,
                stepNumber: stepNumber,
                mode: mode.rawValue,
                question: cleanOptionalString(question),
                imageBase64: imageBase64,
                imageMimeType: cleanOptionalString(imageMimeType)
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial/coach",
            method: "POST",
            body: body,
            timeout: 120
        )
        let res = try await perform(req, as: TutorialCoachResponse.self)
        return res.result
    }

    /// Uploads a Tutorial PDF, Student Worksheet PDF, or Apple Pencil annotated PDF directly into "Meeker Tutorials" on Google Drive.
    public func exportTutorialToGoogleDrive(
        reportId: String,
        variantId: String? = nil,
        documentKind: TutorialDocumentKind = .tutor,
        annotatedPdfBase64: String? = nil
    ) async throws -> TutorialDriveExportResponse {
        struct Req: Encodable {
            let variantId: String?
            let documentKind: String
            let annotatedPdfBase64: String?
        }
        let body = try JSONEncoder().encode(
            Req(
                variantId: cleanOptionalString(variantId),
                documentKind: documentKind.rawValue,
                annotatedPdfBase64: annotatedPdfBase64
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial/drive",
            method: "POST",
            body: body,
            timeout: 120
        )
        return try await perform(req, as: TutorialDriveExportResponse.self)
    }

    /// Re-compiles XeLaTeX PDF, interactive HTML, and thumbnail from an existing Tutorial's stored verified JSON
    /// (~2–4s, zero AI regeneration) — useful for picking up layout updates or switching Tutor/Self-Study mode & learner name.
    public func retypesetTutorial(
        reportId: String,
        variantId: String? = nil,
        learnerName: String? = nil,
        coachingMode: TutorialCoachingMode? = nil,
        style: String? = nil,
        visualThemeId: String? = nil
    ) async throws -> TutorialRetypesetResponse {
        struct Req: Encodable {
            let variantId: String?
            let learnerName: String?
            let coachingMode: String?
            let style: String?
            let visualThemeId: String?
        }
        let trimmedLearner = learnerName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONEncoder().encode(
            Req(
                variantId: cleanOptionalString(variantId),
                learnerName: trimmedLearner,
                coachingMode: coachingMode?.rawValue,
                style: cleanOptionalString(style),
                visualThemeId: cleanOptionalString(visualThemeId)
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/tutorial/retypeset",
            method: "POST",
            body: body,
            timeout: 90
        )
        return try await perform(req, as: TutorialRetypesetResponse.self)
    }

    // MARK: - Study Deck Studio (Spaced-Repetition Flashcards & Active Recall)

    /// Starts (or retrieves a cached) SM-2 spaced-repetition Study Deck generation job for a project.
    public func generateStudyDeck(
        reportId: String,
        subject: TutorialSubject = .auto,
        cardCount: Int = 18,
        visualThemeId: String? = nil,
        instructions: String? = nil,
        protocolStandard: String? = nil,
        force: Bool = false
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let subject: String
            let cardCount: Int
            let visualThemeId: String?
            let instructions: String?
            let protocolStandard: String?
            let force: Bool
        }
        struct ReportEnvelope: Decodable {
            let report: WhitePaperReport

            private enum CodingKeys: String, CodingKey {
                case report
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                if container.contains(.report) {
                    self.report = try container.decode(WhitePaperReport.self, forKey: .report)
                } else {
                    self.report = try WhitePaperReport(from: decoder)
                }
            }
        }
        let body = try JSONEncoder().encode(
            Req(
                subject: subject.rawValue,
                cardCount: cardCount,
                visualThemeId: cleanOptionalString(visualThemeId),
                instructions: cleanOptionalString(instructions),
                protocolStandard: cleanOptionalString(protocolStandard),
                force: force
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/study-deck",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: ReportEnvelope.self).report
    }

    /// Fetches all flashcards and SM-2 progress for a project's Study Deck variant.
    public func fetchStudyDeckCards(
        reportId: String,
        variantId: String? = nil
    ) async throws -> StudyDeckCardsResponse {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/study-deck/cards"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        let req = try makeRequest(path: path, timeout: 45)
        return try await perform(req, as: StudyDeckCardsResponse.self)
    }

    // MARK: - Interactive Explainer Studio (Rich HTML Simulation Workbench)

    /// Starts (or refines) an Interactive Explainer generation job for a project.
    public func generateInteractiveExplainer(
        reportId: String,
        domain: ExplainerDomainKind = .auto,
        visualThemeId: String? = nil,
        style: String? = nil,
        instructions: String? = nil,
        sourceVariantId: String? = nil,
        force: Bool = false
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let domain: String
            let visualThemeId: String?
            let style: String?
            let instructions: String?
            let sourceVariantId: String?
            let force: Bool
        }
        struct ReportEnvelope: Decodable {
            let report: WhitePaperReport

            private enum CodingKeys: String, CodingKey { case report }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                if container.contains(.report) {
                    self.report = try container.decode(WhitePaperReport.self, forKey: .report)
                } else {
                    self.report = try WhitePaperReport(from: decoder)
                }
            }
        }
        let body = try JSONEncoder().encode(
            Req(
                domain: domain.rawValue,
                visualThemeId: cleanOptionalString(visualThemeId),
                style: cleanOptionalString(style),
                instructions: cleanOptionalString(instructions),
                sourceVariantId: cleanOptionalString(sourceVariantId),
                force: force
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/explainer",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: ReportEnvelope.self).report
    }

    /// Downloads the self-contained interactive HTML document for an Interactive Explainer variant.
    public func downloadInteractiveExplainerHTML(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/explainer/html"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 60)
        req.setValue("text/html, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download interactive explainer HTML")
    }

    /// Downloads the SVG preview thumbnail for an Interactive Explainer variant.
    public func downloadInteractiveExplainerThumbnail(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/explainer/thumbnail"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 30)
        req.setValue("image/svg+xml, image/*, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download interactive explainer thumbnail")
    }

    // MARK: - Interactive Knowledge Map & Prerequisite Graph Studio

    public func generateKnowledgeMap(
        reportId: String,
        mode: KnowledgeMapMode? = nil,
        visualThemeId: String? = nil,
        style: String? = nil,
        instructions: String? = nil,
        force: Bool = false
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let mode: String?
            let visualThemeId: String?
            let style: String?
            let instructions: String?
            let force: Bool
        }
        struct ReportEnvelope: Decodable {
            let report: WhitePaperReport

            private enum CodingKeys: String, CodingKey { case report }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                if container.contains(.report) {
                    self.report = try container.decode(WhitePaperReport.self, forKey: .report)
                } else {
                    self.report = try WhitePaperReport(from: decoder)
                }
            }
        }
        let body = try JSONEncoder().encode(
            Req(
                mode: mode?.rawValue,
                visualThemeId: cleanOptionalString(visualThemeId),
                style: cleanOptionalString(style),
                instructions: cleanOptionalString(instructions),
                force: force
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/knowledge-map",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: ReportEnvelope.self).report
    }

    public func downloadKnowledgeMapHTML(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/knowledge-map/html"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 60)
        req.setValue("text/html, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download knowledge map HTML")
    }

    public func downloadKnowledgeMapSVG(
        reportId: String,
        variantId: String? = nil,
        includeMastery: Bool = false
    ) async throws -> Data {
        var query: [String] = []
        if let cleanVariant = cleanOptionalString(variantId) {
            query.append("variantId=\(encodeQueryValue(cleanVariant))")
        }
        if includeMastery {
            query.append("mastery=1")
        }
        let qs = query.isEmpty ? "" : "?\(query.joined(separator: "&"))"
        var req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/knowledge-map/svg\(qs)",
            timeout: 60
        )
        req.setValue("image/svg+xml, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download knowledge map SVG")
    }

    public func fetchKnowledgeMapMastery(
        reportId: String,
        variantId: String? = nil
    ) async throws -> KnowledgeMapMasteryResponse {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/knowledge-map/mastery"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        let req = try makeRequest(path: path, timeout: 30)
        return try await perform(req, as: KnowledgeMapMasteryResponse.self)
    }

    public func downloadKnowledgeMapThumbnail(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/knowledge-map/thumbnail"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 30)
        req.setValue("image/svg+xml, image/*, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download knowledge map thumbnail")
    }

    // MARK: - Timed Practice Exam & Auto-Graded Diagnostics Studio

    public func generatePracticeExam(
        reportId: String,
        mode: PracticeExamMode = .midterm,
        subject: TutorialSubject = .auto,
        questionCount: Int? = nil,
        timeLimitMinutes: Int? = nil,
        visualThemeId: String? = nil,
        style: String? = nil,
        instructions: String? = nil,
        force: Bool = false
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let mode: String
            let subject: String
            let questionCount: Int?
            let timeLimitMinutes: Int?
            let visualThemeId: String?
            let style: String?
            let instructions: String?
            let force: Bool
        }
        struct ReportEnvelope: Decodable {
            let report: WhitePaperReport

            private enum CodingKeys: String, CodingKey { case report }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                if container.contains(.report) {
                    self.report = try container.decode(WhitePaperReport.self, forKey: .report)
                } else {
                    self.report = try WhitePaperReport(from: decoder)
                }
            }
        }
        let body = try JSONEncoder().encode(
            Req(
                mode: mode.rawValue,
                subject: subject.rawValue,
                questionCount: questionCount,
                timeLimitMinutes: timeLimitMinutes,
                visualThemeId: cleanOptionalString(visualThemeId),
                style: cleanOptionalString(style),
                instructions: cleanOptionalString(instructions),
                force: force
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/practice-exam",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: ReportEnvelope.self).report
    }

    public func fetchPracticeExamPayload(
        reportId: String,
        variantId: String? = nil
    ) async throws -> PracticeExamPayloadResponse {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/practice-exam/spec"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        let req = try makeRequest(path: path, timeout: 45)
        return try await perform(req, as: PracticeExamPayloadResponse.self)
    }

    public func submitPracticeExamAttempt(
        reportId: String,
        variantId: String,
        answers: [PracticeExamAttemptAnswer],
        elapsedSeconds: Int
    ) async throws -> PracticeExamSubmitResponse {
        struct Req: Encodable {
            let elapsedSeconds: Int
            let answers: [PracticeExamAttemptAnswer]
        }
        let body = try JSONEncoder().encode(Req(elapsedSeconds: elapsedSeconds, answers: answers))
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/practice-exam/\(encodePathSegment(variantId))/submit",
            method: "POST",
            body: body,
            timeout: 90
        )
        return try await perform(req, as: PracticeExamSubmitResponse.self)
    }

    public func remediatePracticeExam(
        reportId: String,
        variantId: String,
        target: String
    ) async throws -> PracticeExamRemediateResponse {
        struct Req: Encodable { let target: String }
        let body = try JSONEncoder().encode(Req(target: target))
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/practice-exam/\(encodePathSegment(variantId))/remediate",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: PracticeExamRemediateResponse.self)
    }

    public func downloadPracticeExamPacketHTML(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/practice-exam/packet"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 45)
        req.setValue("text/html, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download practice exam packet")
    }

    public func downloadPracticeExamAnswerKeyHTML(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/practice-exam/answer-key"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 45)
        req.setValue("text/html, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download practice exam answer key")
    }

    public func downloadPracticeExamThumbnail(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/practice-exam/thumbnail"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 30)
        req.setValue("image/svg+xml, image/*, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download practice exam thumbnail")
    }

    // MARK: - Weighted Decision Matrix & Trade-Off Workbench Studio

    public func generateDecisionMatrix(
        reportId: String,
        visualThemeId: String? = nil,
        style: String? = nil,
        instructions: String? = nil,
        force: Bool = false
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let visualThemeId: String?
            let style: String?
            let instructions: String?
            let force: Bool
        }
        struct ReportEnvelope: Decodable {
            let report: WhitePaperReport

            private enum CodingKeys: String, CodingKey { case report }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                if container.contains(.report) {
                    self.report = try container.decode(WhitePaperReport.self, forKey: .report)
                } else {
                    self.report = try WhitePaperReport(from: decoder)
                }
            }
        }
        let body = try JSONEncoder().encode(
            Req(
                visualThemeId: cleanOptionalString(visualThemeId),
                style: cleanOptionalString(style),
                instructions: cleanOptionalString(instructions),
                force: force
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/decision-matrix",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: ReportEnvelope.self).report
    }

    public func fetchDecisionMatrixPayload(
        reportId: String,
        variantId: String? = nil
    ) async throws -> DecisionMatrixPayloadResponse {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/decision-matrix/spec"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        let req = try makeRequest(path: path, timeout: 45)
        return try await perform(req, as: DecisionMatrixPayloadResponse.self)
    }

    public func downloadDecisionMatrixMemoHTML(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/decision-matrix/memo"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 45)
        req.setValue("text/html, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download decision memo")
    }

    public func commitDecisionMatrixActions(
        reportId: String,
        variantId: String,
        selectedActions: [String]? = nil
    ) async throws -> DecisionMatrixCommitResponse {
        struct Req: Encodable { let selectedActions: [String]? }
        let body = try JSONEncoder().encode(Req(selectedActions: selectedActions))
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/decision-matrix/\(encodePathSegment(variantId))/commit-actions",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: DecisionMatrixCommitResponse.self)
    }

    public func downloadDecisionMatrixThumbnail(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/decision-matrix/thumbnail"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 30)
        req.setValue("image/svg+xml, image/*, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download decision matrix thumbnail")
    }

    /// Records an SM-2 flashcard review (`again` / `hard` / `good` / `easy`) and returns the updated card and deck variant stats.
    public func recordStudyCardReview(
        reportId: String,
        variantId: String? = nil,
        cardId: String,
        rating: StudyCardRating
    ) async throws -> StudyCardReviewResponse {
        struct Req: Encodable {
            let variantId: String?
            let cardId: String
            let rating: String
        }
        let body = try JSONEncoder().encode(
            Req(
                variantId: cleanOptionalString(variantId),
                cardId: cardId,
                rating: rating.rawValue
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/study-deck/review",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: StudyCardReviewResponse.self)
    }

    /// Downloads a Study Deck cover thumbnail asset (PNG/SVG) for workspace shelf previews.
    public func downloadStudyDeckThumbnail(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/study-deck/thumbnail"
        if let cleanVariant = cleanOptionalString(variantId) {
            path += "?variantId=\(encodeQueryValue(cleanVariant))"
        }
        var req = try makeRequest(path: path, timeout: 45)
        req.setValue("image/*, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not download study deck thumbnail")
    }

    public func fetchCourseStudyQueue(
        collectionName: String,
        limit: Int = 60
    ) async throws -> CourseStudyQueueResponse {
        let encoded = encodePathSegment(collectionName)
        let req = try makeRequest(path: "/api/courses/\(encoded)/study-deck/queue?limit=\(limit)", timeout: 45)
        return try await perform(req, as: CourseStudyQueueResponse.self)
    }

    public func downloadStudyDeckExport(
        reportId: String,
        variantId: String? = nil,
        format: String = "csv"
    ) async throws -> Data {
        var query = ["format=\(encodeQueryValue(format))"]
        if let cleanVariant = cleanOptionalString(variantId) {
            query.append("variantId=\(encodeQueryValue(cleanVariant))")
        }
        let path = "/api/research/reports/\(encodePathSegment(reportId))/study-deck/export?\(query.joined(separator: "&"))"
        var req = try makeRequest(path: path, timeout: 45)
        req.setValue("text/csv, application/octet-stream, application/json", forHTTPHeaderField: "Accept")
        return try await performDataGet(req, defaultErrorMessage: "Could not export study deck")
    }

    /// Fetches the user's course-wide due flashcards summary across all active Study Decks.
    public func fetchDueStudyDecksSummary() async throws -> DueStudyDecksSummary {
        struct SummaryEnvelope: Decodable {
            let value: DueStudyDecksSummary

            private enum CodingKeys: String, CodingKey {
                case summary
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                if container.contains(.summary) {
                    self.value = try container.decode(DueStudyDecksSummary.self, forKey: .summary)
                } else {
                    self.value = try DueStudyDecksSummary(from: decoder)
                }
            }
        }
        let req = try makeRequest(path: "/api/study-decks/due-summary", timeout: 30)
        return try await perform(req, as: SummaryEnvelope.self).value
    }

    // MARK: - Course Syllabus Importer

    /// Imports a course syllabus (PDF, DOCX, PPTX, image, URL, text, or Markdown), extracting exam milestones,
    /// course topics, grading rules, and optional starter Study Deck generation.
    public func importCourseSyllabus(
        kind: UserSourceKind,
        url: String? = nil,
        fileName: String? = nil,
        mimeType: String? = nil,
        dataBase64: String? = nil,
        text: String? = nil,
        title: String? = nil,
        courseNameOverride: String? = nil,
        timeZone: String? = nil,
        createStudyDeck: Bool = false,
        previewOnly: Bool = false
    ) async throws -> SyllabusImportResult {
        struct Req: Encodable {
            let kind: String
            let url: String?
            let fileName: String?
            let mimeType: String?
            let dataBase64: String?
            let text: String?
            let title: String?
            let courseNameOverride: String?
            let timeZone: String?
            let createStudyDeck: Bool
            let previewOnly: Bool
        }
        struct SyllabusEnvelope: Decodable {
            let value: SyllabusImportResult

            private enum CodingKeys: String, CodingKey {
                case result
                case syllabus
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                if container.contains(.result) {
                    self.value = try container.decode(SyllabusImportResult.self, forKey: .result)
                } else if container.contains(.syllabus) {
                    self.value = try container.decode(SyllabusImportResult.self, forKey: .syllabus)
                } else {
                    self.value = try SyllabusImportResult(from: decoder)
                }
            }
        }
        let nonEmptyText: String? = {
            guard let raw = text, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return raw
        }()
        let body = try JSONEncoder().encode(
            Req(
                kind: kind.rawValue,
                url: cleanOptionalString(url),
                fileName: cleanOptionalString(fileName),
                mimeType: cleanOptionalString(mimeType),
                dataBase64: cleanOptionalString(dataBase64),
                text: nonEmptyText,
                title: cleanOptionalString(title),
                courseNameOverride: cleanOptionalString(courseNameOverride),
                timeZone: cleanOptionalString(timeZone),
                createStudyDeck: createStudyDeck,
                previewOnly: previewOnly
            )
        )
        let req = try makeRequest(
            path: "/api/courses/import-syllabus",
            method: "POST",
            body: body,
            timeout: 120
        )
        return try await perform(req, as: SyllabusEnvelope.self).value
    }

    // MARK: - Unified White Paper Variants & Project Enrichment (v2.8.0)

    /// Authors (or retrieves a cached) White Paper variant from a project's unified knowledge base.
    public func generateWhitePaperVariant(
        reportId: String,
        style: String? = nil,
        editorialVoice: String? = nil,
        visualThemeId: String? = nil,
        lengthPreset: String? = nil,
        instructions: String? = nil,
        forceRegenerate: Bool = false
    ) async throws -> WhitePaperVariantGenerateResponse {
        struct Req: Encodable {
            let style: String?
            let editorialVoice: String?
            let visualThemeId: String?
            let lengthPreset: String?
            let instructions: String?
            let forceRegenerate: Bool
        }
        let body = try JSONEncoder().encode(
            Req(
                style: cleanOptionalString(style),
                editorialVoice: cleanOptionalString(editorialVoice),
                visualThemeId: cleanOptionalString(visualThemeId),
                lengthPreset: cleanOptionalString(lengthPreset),
                instructions: cleanOptionalString(instructions),
                forceRegenerate: forceRegenerate
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/whitepaper-variant",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: WhitePaperVariantGenerateResponse.self)
    }

    /// Fetches the rendered Markdown (and optional HTML) content for a specific White Paper variant.
    public func fetchWhitePaperVariantContent(
        reportId: String,
        variantId: String
    ) async throws -> WhitePaperVariantContentResponse {
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/whitepaper-variant/\(encodePathSegment(variantId))",
            timeout: 45
        )
        return try await perform(req, as: WhitePaperVariantContentResponse.self)
    }

    /// Enriches an existing project (e.g. a BYOS user-sources project) with grounded web research.
    public func enrichProjectWithWebResearch(
        reportId: String,
        instructions: String? = nil
    ) async throws -> EnrichProjectResponse {
        struct Req: Encodable {
            let instructions: String?
        }
        let body = try JSONEncoder().encode(
            Req(instructions: cleanOptionalString(instructions))
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/enrich-research",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: EnrichProjectResponse.self)
    }

    // MARK: - Bring Your Own Sources (BYOS)

    /// Ingests an external source (URL, YouTube video, PDF, image, PowerPoint `.pptx`, Word `.docx`,
    /// lecture `.audio`, pasted text, or Markdown) into a new Meeker Research ActionItem + grounded
    /// WhitePaperReport. Supports `autoLaunchArtifact` values including `"study_deck"`.
    public func ingestSource(
        kind: UserSourceKind? = nil,
        url: String? = nil,
        fileName: String? = nil,
        mimeType: String? = nil,
        dataBase64: String? = nil,
        text: String? = nil,
        title: String? = nil,
        instructions: String? = nil,
        autoLaunchArtifact: String? = nil,
        tutorialLearnerName: String? = nil,
        tutorialSubject: TutorialSubject? = nil,
        tutorialCoachingMode: TutorialCoachingMode? = nil
    ) async throws -> IngestSourceResponse {
        struct Req: Encodable {
            let kind: String?
            let url: String?
            let fileName: String?
            let mimeType: String?
            let dataBase64: String?
            let text: String?
            let title: String?
            let instructions: String?
            let autoLaunchArtifact: String?
            let tutorialLearnerName: String?
            let tutorialSubject: String?
            let tutorialCoachingMode: String?
        }
        let nonEmptyText: String? = {
            guard let raw = text, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return raw
        }()
        let body = try JSONEncoder().encode(
            Req(
                kind: kind?.rawValue,
                url: cleanOptionalString(url),
                fileName: cleanOptionalString(fileName),
                mimeType: cleanOptionalString(mimeType),
                dataBase64: cleanOptionalString(dataBase64),
                text: nonEmptyText,
                title: cleanOptionalString(title),
                instructions: cleanOptionalString(instructions),
                autoLaunchArtifact: cleanOptionalString(autoLaunchArtifact),
                tutorialLearnerName: cleanOptionalString(tutorialLearnerName),
                tutorialSubject: tutorialSubject?.rawValue,
                tutorialCoachingMode: tutorialCoachingMode?.rawValue
            )
        )
        let req = try makeRequest(
            path: "/api/sources/ingest",
            method: "POST",
            body: body,
            timeout: kind == .audio ? 180 : 120
        )
        return try await perform(req, as: IngestSourceResponse.self)
    }

    /// Attaches an external source (URL, YouTube, PDF, image, PowerPoint `.pptx`, Word `.docx`,
    /// lecture `.audio`, text, or Markdown) to an existing WhitePaperReport.
    public func attachSourceToReport(
        reportId: String,
        kind: UserSourceKind? = nil,
        url: String? = nil,
        fileName: String? = nil,
        mimeType: String? = nil,
        dataBase64: String? = nil,
        text: String? = nil,
        title: String? = nil
    ) async throws -> AttachSourceResponse {
        struct Req: Encodable {
            let kind: String?
            let url: String?
            let fileName: String?
            let mimeType: String?
            let dataBase64: String?
            let text: String?
            let title: String?
        }
        let nonEmptyText: String? = {
            guard let raw = text, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return raw
        }()
        let body = try JSONEncoder().encode(
            Req(
                kind: kind?.rawValue,
                url: cleanOptionalString(url),
                fileName: cleanOptionalString(fileName),
                mimeType: cleanOptionalString(mimeType),
                dataBase64: cleanOptionalString(dataBase64),
                text: nonEmptyText,
                title: cleanOptionalString(title)
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/sources",
            method: "POST",
            body: body,
            timeout: kind == .audio ? 180 : 120
        )
        return try await perform(req, as: AttachSourceResponse.self)
    }

    /// Deletes a user-attached source from a WhitePaperReport and returns the updated report.
    public func deleteSourceFromReport(
        reportId: String,
        sourceId: String
    ) async throws -> WhitePaperReport {
        struct Res: Decodable {
            let ok: Bool?
            let report: WhitePaperReport
        }
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/sources/\(encodePathSegment(sourceId))",
            method: "DELETE",
            timeout: 30
        )
        return try await perform(req, as: Res.self).report
    }

    /// Surgically refines an existing Google Sheet in-place from voice/text instructions.
    public func refineWhitePaperGoogleSheet(
        reportId: String,
        instructions: String,
        style: ReportStyle? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let instructions: String
            let style: String?
            let accessToken: String?
        }
        struct Res: Decodable { let report: WhitePaperReport }
        let body = try JSONEncoder().encode(
            Req(
                instructions: instructions,
                style: style?.rawValue,
                accessToken: sanitizedGoogleAccessToken
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/google-sheet/refine",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: Res.self).report
    }

    /// Surgically refines an existing completed White Paper from voice/text instructions.
    public func refineWhitePaper(
        reportId: String,
        instructions: String,
        style: ReportStyle? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let instructions: String
            let style: String?
        }
        struct Res: Decodable { let report: WhitePaperReport }
        let body = try JSONEncoder().encode(
            Req(instructions: instructions, style: style?.rawValue)
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/refine",
            method: "POST",
            body: body,
            timeout: 45
        )
        return try await perform(req, as: Res.self).report
    }

    /// Opens an authenticated real-time per-user SSE stream (`GET /api/events/stream`) for <200ms multi-device sync.
    public func streamUserSyncEvents() -> AsyncThrowingStream<LiveSyncEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = try makeRequest(path: "/api/events/stream", method: "GET", timeout: 300)
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                    let (bytes, response) = try await session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        bytes.task.cancel()
                        throw MeekerAPIError.httpError(0, "Sync event stream rejected")
                    }
                    if !(200..<300).contains(http.statusCode) {
                        let errorData = try await Self.readBoundedErrorBody(from: bytes)
                        if http.statusCode == 429 {
                            throw Self.rateLimitError(http, data: errorData)
                        }
                        let msg = Self.decodeNonEmptyErrorMessage(from: errorData) ?? "Sync event stream rejected"
                        throw MeekerAPIError.httpError(http.statusCode, msg)
                    }
                    struct Envelope: Decodable {
                        let type: String
                        let userId: String?
                        let item: ActionItem?
                        let itemId: String?
                        let report: WhitePaperReport?
                        let session: MeekerSession?
                        let sessionId: String?
                        let preferences: UserPreferences?
                    }
                    let decoder = JSONDecoder()
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let jsonText = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !jsonText.isEmpty, let data = jsonText.data(using: .utf8) else { continue }
                        guard let env = try? decoder.decode(Envelope.self, from: data) else { continue }
                        switch env.type {
                        case "connected":
                            continuation.yield(.connected(userId: env.userId ?? ""))
                        case "action_upsert":
                            if let item = env.item { continuation.yield(.actionUpsert(item)) }
                        case "action_delete":
                            if let id = env.itemId { continuation.yield(.actionDelete(itemId: id)) }
                        case "report_update":
                            if let report = env.report { continuation.yield(.reportUpdate(report)) }
                        case "session_upsert":
                            if let session = env.session { continuation.yield(.sessionUpsert(session)) }
                        case "session_delete":
                            if let id = env.sessionId { continuation.yield(.sessionDelete(sessionId: id)) }
                        case "preferences_update":
                            if let prefs = env.preferences { continuation.yield(.preferencesUpdate(prefs)) }
                        default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // Keep previews and full renders on the same settings contract. A preview is a
    // transient binary response and never queues a replacement or updates the report.
    private func audioRequest(
        reportId: String,
        voiceName: String? = nil,
        format: AudioProductionFormat,
        podcastStyle: PodcastStyle?,
        cohostVoiceName: String? = nil,
        immersive: ImmersivePodcastSettings?,
        force: Bool = false,
        fallbackReport: WhitePaperReport?,
        preview: Bool = false
    ) throws -> URLRequest {
        struct Req: Encodable {
            let voiceName: String?
            let format: AudioProductionFormat
            let podcastStyle: PodcastStyle?
            let cohostVoiceName: String?
            let immersive: ImmersivePodcastSettings?
            let force: Bool
            let fallbackReport: FallbackWhitePaperPayload?
        }
        let settings = format == .immersive ? try (immersive ?? ImmersivePodcastSettings()).validated() : nil
        // Larger reports can still be read directly from the server.
        let fallback = fallbackReport.flatMap { report in
            report.markdown.utf16.count <= 200_000 ? FallbackWhitePaperPayload(from: report) : nil
        }
        let body = try JSONEncoder().encode(Req(
            voiceName: settings?.cast.first?.voiceName ?? voiceName,
            format: format,
            podcastStyle: podcastStyle,
            cohostVoiceName: settings?.cast.dropFirst().first?.voiceName ?? cleanOptionalString(cohostVoiceName),
            immersive: settings,
            force: force,
            fallbackReport: fallback
        ))
        let path = "/api/research/reports/\(encodePathSegment(reportId))/audio"
        return try makeRequest(
            path: preview ? path + "/preview" : path,
            method: "POST",
            body: body,
            timeout: preview ? 180 : 45
        )
    }

    public func startWhitePaperFullAudio(
        reportId: String,
        voiceName: String? = nil,
        format: AudioProductionFormat = .audiobook,
        podcastStyle: PodcastStyle? = nil,
        cohostVoiceName: String? = nil,
        immersive: ImmersivePodcastSettings? = nil,
        force: Bool = false,
        fallbackReport: WhitePaperReport? = nil
    ) async throws -> WhitePaperReport {
        struct Res: Decodable { let report: WhitePaperReport }
        let req = try audioRequest(
            reportId: reportId, voiceName: voiceName, format: format, podcastStyle: podcastStyle,
            cohostVoiceName: cohostVoiceName, immersive: immersive, force: force, fallbackReport: fallbackReport
        )
        return try await perform(req, as: Res.self).report
    }

    public func previewImmersivePodcast(
        reportId: String,
        podcastStyle: PodcastStyle,
        immersive: ImmersivePodcastSettings,
        fallbackReport: WhitePaperReport? = nil
    ) async throws -> Data {
        var req = try audioRequest(
            reportId: reportId, format: .immersive, podcastStyle: podcastStyle,
            immersive: immersive, fallbackReport: fallbackReport, preview: true
        )
        req.setValue("audio/mp4, audio/wav", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw MeekerAPIError.offline }
        if http.statusCode == 429 { throw Self.rateLimitError(http, data: data) }
        guard (200..<300).contains(http.statusCode) else {
            let message = try? JSONDecoder().decode(APIErrorBody.self, from: data).error
            throw MeekerAPIError.httpError(http.statusCode, message ?? "Could not generate the podcast preview.")
        }
        guard !data.isEmpty, http.mimeType?.hasPrefix("audio/") == true else {
            throw MeekerAPIError.decodingError("The podcast preview did not contain audio.")
        }
        return data
    }

    /// Migrates sessions, actions, memories, and white papers (plus visual assets) from a prior
    /// anonymous Firebase session into the currently signed-in Google account.
    public func mergeAnonymousAccount(previousFirebaseIdToken: String) async throws {
        struct Req: Encodable { let previousFirebaseIdToken: String }
        struct Res: Decodable { let ok: Bool }
        let body = try JSONEncoder().encode(Req(previousFirebaseIdToken: previousFirebaseIdToken))
        let req = try makeRequest(
            path: "/api/account/merge-anonymous",
            method: "POST",
            body: body,
            timeout: 60
        )
        _ = try await perform(req, as: Res.self)
    }

    /// Downloads the rendered full-length white paper audiobook or podcast edition (M4A/WAV) binary.
    public func downloadWhitePaperFullAudio(
        reportId: String,
        variantId: String? = nil
    ) async throws -> (data: Data, contentType: String, fileName: String) {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/audio/download"
        if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
            path += "?variantId=\(encodePathSegment(vid))"
        }
        var req = try makeRequest(path: path, timeout: 120)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, http) = try await performDataGetWithResponse(req, defaultErrorMessage: "Could not download white paper audio")
        let mime = Self.headerValue("Content-Type", in: http) ?? "audio/mp4"
        let ext = mime.lowercased().contains("wav") ? "wav" : "m4a"
        let fileName = Self.parseContentDispositionFilename(
            Self.headerValue("Content-Disposition", in: http),
            defaultName: "meeker-whitepaper-audiobook.\(ext)"
        )
        return (data, mime, fileName)
    }

    /// Fetches millisecond-aligned interactive chapters and speaker transcript for an audio edition.
    public func fetchWhitePaperAudioTranscript(
        reportId: String,
        variantId: String? = nil
    ) async throws -> AudioTranscriptPayload {
        struct Res: Decodable { let transcript: AudioTranscriptPayload }
        var path = "/api/research/reports/\(encodePathSegment(reportId))/audio/transcript"
        if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
            path += "?variantId=\(encodePathSegment(vid))"
        }
        let req = try makeRequest(path: path, timeout: 30)
        return try await perform(req, as: Res.self).transcript
    }

    // MARK: - Memory Bank

    public func retrieveMemory(query: String) async throws -> MemoryRetrieveResponse {
        let body = try JSONEncoder().encode(["query": query])
        let req = try makeRequest(path: "/api/memory/retrieve", method: "POST", body: body)
        return try await perform(req, as: MemoryRetrieveResponse.self)
    }

    public func fetchMemoryStats() async throws -> MemoryStatsResponse {
        let req = try makeRequest(path: "/api/memory/stats", timeout: 15)
        return try await perform(req, as: MemoryStatsResponse.self)
    }

    // MARK: - Widget, Siri, Actions & Daily Briefing

    public func fetchWidgetSnapshot() async throws -> WidgetSnapshot {
        let req = try makeRequest(path: "/api/widget/snapshot", timeout: 12)
        return try await perform(req, as: WidgetSnapshot.self)
    }

    public func quickCapture(text: String, source: String = "siri") async throws -> QuickCaptureResponse {
        struct Req: Encodable { let text: String; let currentLocalTime: String; let source: String }
        let body = try JSONEncoder().encode(Req(text: text, currentLocalTime: DateFormatting.localISOString(), source: source))
        let req = try makeRequest(path: "/api/widget/quick-capture", method: "POST", body: body, timeout: 45)
        return try await perform(req, as: QuickCaptureResponse.self)
    }

    public func createAction(_ item: ActionItem) async throws -> ActionItem {
        struct Req: Encodable {
            let id: String
            let kind: ActionItemKind
            let title: String
            let notes: String
            let start: String?
            let end: String?
            let allDay: Bool?
            let timeZone: String?
            let dueDate: String?
            let sessionId: String
            let priority: ActionPriority?
            let tags: [String]?
            let requestedArtifact: RequestedArtifactKind?
            let status: ActionItemStatus
        }
        struct Res: Decodable { let item: ActionItem }
        let body = try JSONEncoder().encode(Req(
            id: item.id,
            kind: item.kind,
            title: item.title,
            notes: item.notes,
            start: item.start,
            end: item.end,
            allDay: item.allDay,
            timeZone: item.timeZone,
            dueDate: item.dueDate,
            sessionId: item.sessionId,
            priority: item.priority,
            tags: item.tags,
            requestedArtifact: item.requestedArtifact,
            status: item.status
        ))
        let req = try makeRequest(path: "/api/actions", method: "POST", body: body)
        return try await perform(req, as: Res.self).item
    }

    public func approveAction(id: String) async throws -> ActionMutationResponse {
        let req = try makeRequest(path: "/api/actions/\(encodePathSegment(id))/approve", method: "POST", body: Data("{}".utf8), timeout: 90)
        return try await perform(req, as: ActionMutationResponse.self)
    }

    public func completeAction(id: String, completed: Bool) async throws -> ActionMutationResponse {
        let body = try JSONEncoder().encode(["completed": completed])
        let req = try makeRequest(path: "/api/actions/\(encodePathSegment(id))/complete", method: "POST", body: body)
        return try await perform(req, as: ActionMutationResponse.self)
    }

    public func undoAction(id: String) async throws -> ActionMutationResponse {
        let req = try makeRequest(path: "/api/actions/\(encodePathSegment(id))/undo", method: "POST", body: Data("{}".utf8))
        return try await perform(req, as: ActionMutationResponse.self)
    }

    public func patchAction(id: String, patch: ActionItemPatch) async throws -> ActionMutationResponse {
        let body = try JSONEncoder().encode(patch)
        let req = try makeRequest(path: "/api/actions/\(encodePathSegment(id))", method: "PATCH", body: body)
        return try await perform(req, as: ActionMutationResponse.self)
    }

    public func deleteAction(id: String) async throws {
        struct Res: Decodable { let ok: Bool }
        let req = try makeRequest(path: "/api/actions/\(encodePathSegment(id))", method: "DELETE")
        _ = try await perform(req, as: Res.self)
    }

    public func fetchSession(id: String) async throws -> MeekerSession {
        struct Res: Decodable { let session: MeekerSession }
        let req = try makeRequest(path: "/api/sessions/\(encodePathSegment(id))")
        return try await perform(req, as: Res.self).session
    }

    /// Send only the committed input. In particular, never encode the session's
    /// local composer draft, cached answers, or suggested actions.
    public func archiveCapture(_ session: MeekerSession) async throws -> MeekerSession {
        struct Req: Encodable {
            let sessionId: String
            let title: String
            let text: String
            let timestamp: String
            let offlineCapture = true
            let edited: Bool
            let ideasSummary: String?
            let liveSummary: String?
        }
        struct Res: Decodable { let session: MeekerSession }
        let body = try JSONEncoder().encode(Req(
            sessionId: session.id, title: String(session.title.prefix(120)),
            text: session.memoryTranscript, timestamp: session.createdAt,
            edited: session.memoryEditedAt != nil,
            ideasSummary: session.memoryEditedAt != nil ? session.ideasSummary : nil,
            liveSummary: session.memoryEditedAt != nil && session.captureAnswers == nil ? session.liveSummary : nil
        ))
        let req = try makeRequest(path: "/api/memory/ingest", method: "POST", body: body)
        return try await perform(req, as: Res.self).session
    }

    public func patchSession(id: String, patch: SessionPatch) async throws -> MeekerSession {
        struct Res: Decodable { let session: MeekerSession }
        let body = try JSONEncoder().encode(patch)
        let req = try makeRequest(path: "/api/sessions/\(encodePathSegment(id))", method: "PATCH", body: body)
        return try await perform(req, as: Res.self).session
    }

    public func deleteSession(id: String, cascadeActions: Bool = false) async throws {
        struct Res: Decodable { let ok: Bool }
        let query = cascadeActions ? "?cascadeActions=true" : ""
        let req = try makeRequest(path: "/api/sessions/\(encodePathSegment(id))\(query)", method: "DELETE")
        _ = try await perform(req, as: Res.self)
    }

    public func fetchDailyBriefing(useAI: Bool = true) async throws -> DailyBriefing {
        let req = try makeRequest(path: "/api/daily-briefing?ai=\(useAI ? "true" : "false")")
        return try await perform(req, as: DailyBriefing.self)
    }

    public func fetchSessions(limit: Int = 100) async throws -> [MeekerSession] {
        let result = try await fetchSessionsConditional(limit: limit, ifNoneMatch: nil)
        return result.sessions ?? []
    }

    public func fetchSessionsConditional(
        limit: Int = 100,
        ifNoneMatch: String? = nil
    ) async throws -> ConditionalSessionsResponse {
        struct Res: Decodable { let sessions: [MeekerSession] }
        let clamped = max(1, min(100, limit))
        let raw: (value: Res?, etag: String?, notModified: Bool) = try await performConditionalGet(
            path: "/api/sessions?limit=\(clamped)",
            timeout: 25,
            ifNoneMatch: ifNoneMatch
        )
        return ConditionalSessionsResponse(
            sessions: raw.value?.sessions,
            etag: raw.etag,
            notModified: raw.notModified
        )
    }

    public func fetchActions(
        status: ActionItemStatus? = nil,
        kind: ActionItemKind? = nil
    ) async throws -> [ActionItem] {
        let result = try await fetchActionsConditional(status: status, kind: kind, ifNoneMatch: nil)
        return result.items ?? []
    }

    public func fetchActionsConditional(
        status: ActionItemStatus? = nil,
        kind: ActionItemKind? = nil,
        ifNoneMatch: String? = nil
    ) async throws -> ConditionalActionsResponse {
        struct ActionItemsResponse: Decodable {
            let actionItems: [ActionItem]
        }

        var queryParts: [String] = []
        if let status {
            queryParts.append("status=\(encodeQueryValue(status.rawValue))")
        }
        if let kind {
            queryParts.append("kind=\(encodeQueryValue(kind.rawValue))")
        }
        let path = queryParts.isEmpty ? "/api/actions" : "/api/actions?\(queryParts.joined(separator: "&"))"

        var req = try makeRequest(path: path)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let cleanIfNoneMatch = cleanOptionalString(ifNoneMatch)
        if let cleanIfNoneMatch {
            req.setValue(cleanIfNoneMatch, forHTTPHeaderField: "If-None-Match")
        }

        let attemptsAllowed = 1 + maxGetRetries
        var lastError: Error = MeekerAPIError.offline
        for attempt in 0..<attemptsAllowed {
            try Task.checkCancellation()
            do {
                let (data, response) = try await requestData(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw MeekerAPIError.offline
                }
                if http.statusCode == 304 {
                    let respETag = cleanOptionalString(Self.headerValue("ETag", in: http))
                    return ConditionalActionsResponse(
                        items: nil,
                        etag: respETag ?? cleanIfNoneMatch,
                        notModified: true
                    )
                }
                if http.statusCode == 429 {
                    throw Self.rateLimitError(http, data: data)
                }
                if !(200..<300).contains(http.statusCode) {
                    let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                        ?? String(data: data, encoding: .utf8)
                        ?? "Unknown error"
                    let apiErr = MeekerAPIError.httpError(http.statusCode, msg)
                    if Self.retryableStatusCodes.contains(http.statusCode) && attempt + 1 < attemptsAllowed {
                        lastError = apiErr
                        try await sleepRetryBackoff(attempt: attempt)
                        continue
                    }
                    throw apiErr
                }
                let respETag = cleanOptionalString(Self.headerValue("ETag", in: http))
                do {
                    let decoded = try JSONDecoder().decode(ActionItemsResponse.self, from: data)
                    return ConditionalActionsResponse(
                        items: decoded.actionItems,
                        etag: respETag,
                        notModified: false
                    )
                } catch {
                    throw MeekerAPIError.decodingError(error.localizedDescription)
                }
            } catch let urlErr as URLError {
                if shouldRetry(urlError: urlErr) && attempt + 1 < attemptsAllowed {
                    lastError = urlErr
                    try await sleepRetryBackoff(attempt: attempt)
                    continue
                }
                throw urlErr
            }
        }
        throw lastError
    }

    public func fetchAction(id: String) async throws -> ActionItem {
        struct Res: Decodable { let item: ActionItem }
        let encodedId = encodePathSegment(id)
        let req = try makeRequest(path: "/api/actions/\(encodedId)")
        return try await perform(req, as: Res.self).item
    }

    public func fetchPreferences() async throws -> UserPreferences {
        let result = try await fetchPreferencesConditional(ifNoneMatch: nil)
        guard let prefs = result.preferences else {
            throw MeekerAPIError.decodingError("Empty preferences response")
        }
        return prefs
    }

    public func fetchPreferencesConditional(
        ifNoneMatch: String? = nil
    ) async throws -> ConditionalPreferencesResponse {
        let raw: (value: UserPreferences?, etag: String?, notModified: Bool) = try await performConditionalGet(
            path: "/api/preferences",
            timeout: 25,
            ifNoneMatch: ifNoneMatch
        )
        return ConditionalPreferencesResponse(
            preferences: raw.value,
            etag: raw.etag,
            notModified: raw.notModified
        )
    }

    struct PreferencesPatch: Encodable {
        let preferences: UserPreferences
        private enum CodingKeys: String, CodingKey { case appleRemindersDefaultListId }

        func encode(to encoder: Encoder) throws {
            try preferences.encode(to: encoder)
            // The server merges patches. Selecting Today must clear any stored list ID.
            if preferences.appleRemindersDefaultListId == nil {
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encodeNil(forKey: .appleRemindersDefaultListId)
            }
        }
    }

    public func updatePreferences(_ prefs: UserPreferences) async throws -> UserPreferences {
        struct Res: Decodable { let preferences: UserPreferences }
        let body = try JSONEncoder().encode(PreferencesPatch(preferences: prefs))
        let req = try makeRequest(path: "/api/preferences", method: "PUT", body: body)
        return try await perform(req, as: Res.self).preferences
    }

    public func saveNotesToGoogleDrive(folderName: String, fileName: String, markdown: String) async throws -> String {
        struct FolderReq: Encodable { let kind = "create_drive_folder"; let item: [String: String] }
        struct DocReq: Encodable { let kind = "create_drive_doc"; let item: [String: String] }
        struct IdRes: Decodable { let id: String }

        let folderBody = try JSONEncoder().encode(FolderReq(item: ["folderName": folderName]))
        let folderReq = try makeRequest(path: "/api/execute", method: "POST", body: folderBody)
        let folderId = try await perform(folderReq, as: IdRes.self).id

        let docBody = try JSONEncoder().encode(DocReq(item: ["fileName": fileName, "content": markdown, "folderId": folderId]))
        let docReq = try makeRequest(path: "/api/execute", method: "POST", body: docBody)
        return try await perform(docReq, as: IdRes.self).id
    }

    public func fetchAdkEvents() async throws -> [AdkEventSummary] {
        struct Res: Decodable { let events: [AdkEventSummary] }
        let req = try makeRequest(path: "/api/adk/events?limit=60")
        return try await perform(req, as: Res.self).events
    }

    public func clearAdkEvents() async throws {
        struct Res: Decodable { let ok: Bool }
        let req = try makeRequest(path: "/api/adk/events/clear", method: "POST", body: Data("{}".utf8))
        _ = try await perform(req, as: Res.self)
    }

    /// Synthesizes studio-grade WAV audio via Meeker Cloud's Gemini 3.8 Flash TTS endpoint.
    public func synthesizeSpeech(
        text: String,
        voiceName: String = "Aoede",
        style: String = "briefing"
    ) async throws -> Data {
        struct Req: Encodable {
            let text: String
            let voiceName: String
            let style: String
        }
        let body = try JSONEncoder().encode(Req(text: text, voiceName: voiceName, style: style))
        var req = try makeRequest(path: "/api/tts/speak", method: "POST", body: body, timeout: 45)
        req.setValue("audio/wav", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw MeekerAPIError.offline
        }
        if http.statusCode == 429 {
            throw Self.rateLimitError(http, data: data)
        }
        guard (200..<300).contains(http.statusCode), !data.isEmpty else {
            let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                ?? String(data: data, encoding: .utf8)
                ?? "Speech synthesis failed"
            throw MeekerAPIError.httpError(http.statusCode, msg)
        }
        return PCM16AudioCodec.ensureWAVContainer(data, sampleRate: 24_000, channels: 1)
    }

    /// Builds an authenticated wss:// (or loopback ws://) URLRequest targeting Meeker Cloud's Gemini 4 Live bridge.
    public func makeLiveWebSocketRequest(path: String = "/ws/live") throws -> URLRequest {
        let baseURL = try Self.validateBaseURL(settings.serverURL)
        let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let wsBase: String
        if baseURL.scheme?.lowercased() == "https" {
            wsBase = "wss://" + base.dropFirst("https://".count)
        } else {
            wsBase = "ws://" + base.dropFirst("http://".count)
        }
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: "\(wsBase)\(cleanPath)") else {
            throw MeekerAPIError.invalidURL("\(wsBase)\(cleanPath)")
        }
        var req = URLRequest(url: url, timeoutInterval: 30)
        if let token = settings.firebaseIdToken, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let gToken = sanitizedGoogleAccessToken {
            // Google Frontend (Cloud Run edge) strips `X-Google-*` headers, so use `X-Meeker-Workspace-Token`.
            req.setValue(gToken, forHTTPHeaderField: "X-Meeker-Workspace-Token")
        }
        req.setValue(settings.userId, forHTTPHeaderField: "X-Meeker-User-Id")
        req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "X-Request-Id")
        return req
    }

    // MARK: - Firebase ID Token Refresh (Shared by Widgets, AppIntents & App)

    private static func formEncode(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Exchanges a Firebase refresh token for a fresh Firebase ID token via `securetoken.googleapis.com`.
    public static func refreshFirebaseIdToken(
        refreshToken: String,
        webApiKey: String,
        session: URLSession = .shared
    ) async throws -> RefreshedFirebaseToken {
        let trimmedRefresh = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = webApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRefresh.isEmpty, !trimmedKey.isEmpty else {
            throw MeekerAPIError.httpError(401, "Missing Firebase API key or refresh token.")
        }

        var comps = URLComponents(string: "https://securetoken.googleapis.com/v1/token")
        comps?.queryItems = [URLQueryItem(name: "key", value: trimmedKey)]
        guard let url = comps?.url else {
            throw MeekerAPIError.invalidURL("https://securetoken.googleapis.com/v1/token")
        }

        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let bodyString = "grant_type=refresh_token&refresh_token=\(formEncode(trimmedRefresh))"
        req.httpBody = Data(bodyString.utf8)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw MeekerAPIError.offline
        }
        if http.statusCode == 429 {
            throw Self.rateLimitError(
                http,
                data: data,
                fallbackMessage: "Firebase token refresh rate limited."
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            struct FirebaseErrorEnvelope: Decodable {
                struct Nested: Decodable { let message: String? }
                let error: Nested?
            }
            let nestedMsg = try? JSONDecoder().decode(FirebaseErrorEnvelope.self, from: data).error?.message
            let flatMsg = try? JSONDecoder().decode(APIErrorBody.self, from: data).error
            let msg = nestedMsg ?? flatMsg ?? "Firebase token refresh failed."
            throw MeekerAPIError.httpError(http.statusCode, msg)
        }

        struct SecureTokenResponse: Decodable {
            let id_token: String?
            let refresh_token: String?
            let expires_in: String?

            private enum CodingKeys: String, CodingKey {
                case id_token, refresh_token, expires_in
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                self.id_token = try c.decodeIfPresent(String.self, forKey: .id_token)
                self.refresh_token = try c.decodeIfPresent(String.self, forKey: .refresh_token)
                if let str = try? c.decodeIfPresent(String.self, forKey: .expires_in) {
                    self.expires_in = str
                } else if let num = try? c.decodeIfPresent(Int.self, forKey: .expires_in) {
                    self.expires_in = String(num)
                } else {
                    self.expires_in = nil
                }
            }
        }

        let decoded: SecureTokenResponse
        do {
            decoded = try JSONDecoder().decode(SecureTokenResponse.self, from: data)
        } catch {
            throw MeekerAPIError.decodingError(error.localizedDescription)
        }
        guard let idToken = decoded.id_token?.trimmingCharacters(in: .whitespacesAndNewlines), !idToken.isEmpty else {
            throw MeekerAPIError.decodingError("Firebase token refresh response missing id_token.")
        }
        let nextRefreshRaw = decoded.refresh_token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextRefresh = (nextRefreshRaw?.isEmpty == false) ? nextRefreshRaw! : trimmedRefresh

        let expiresAtISO: String
        if let jwtExp = CloudSettings.decodeJWTExpiration(idToken) {
            expiresAtISO = DateFormatting.isoString(jwtExp)
        } else {
            let secs = decoded.expires_in.flatMap(Double.init) ?? 3600
            expiresAtISO = DateFormatting.isoString(Date().addingTimeInterval(max(60, secs)))
        }

        return RefreshedFirebaseToken(
            idToken: idToken,
            refreshToken: nextRefresh,
            expiresAtISO: expiresAtISO
        )
    }

    /// Single-flight coordinator that coalesces concurrent widget/background Firebase token refreshes
    /// for the same account + refresh token so simultaneous widget timelines never trigger duplicate
    /// refresh-token exchanges.
    private actor FirebaseTokenRefreshCoordinator {
        static let shared = FirebaseTokenRefreshCoordinator()
        private var inFlight: [String: Task<RefreshedFirebaseToken, Error>] = [:]

        func refresh(
            key: String,
            refreshToken: String,
            webApiKey: String,
            session: URLSession
        ) async throws -> RefreshedFirebaseToken {
            if let existing = inFlight[key] {
                return try await existing.value
            }
            let task = Task<RefreshedFirebaseToken, Error> {
                try await MeekerAPIClient.refreshFirebaseIdToken(
                    refreshToken: refreshToken,
                    webApiKey: webApiKey,
                    session: session
                )
            }
            inFlight[key] = task
            defer { inFlight[key] = nil }
            return try await task.value
        }
    }

    /// Loads `CloudSettings` for `expectedAccountKey`, proactively refreshes the Firebase ID token if missing,
    /// within 5 minutes of expiry, or `forceRefresh == true` (when `firebaseRefreshToken` + `firebaseWebApiKey`
    /// exist), persists the refreshed token under the matching account fence, and returns an updated client.
    /// Returns `nil` if the store is read-only or the active account no longer matches `expectedAccountKey`.
    public static func clientWithFreshFirebaseToken(
        store: SharedStore = .shared,
        expectedAccountKey: String,
        forceRefresh: Bool = false,
        session: URLSession = .shared
    ) async -> (client: MeekerAPIClient, refreshed: Bool)? {
        let state = store.load()
        guard !state.isReadOnlySnapshot,
              AccountSession.key(for: state.cloudSettings) == expectedAccountKey else {
            return nil
        }

        let settings = state.cloudSettings
        let shouldRefresh = forceRefresh || settings.needsFirebaseTokenRefresh()
        let refreshTok = settings.firebaseRefreshToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let apiKey = settings.firebaseWebApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let canRefresh = !refreshTok.isEmpty && !apiKey.isEmpty && !settings.explicitlySignedOut

        guard shouldRefresh && canRefresh else {
            return (client: MeekerAPIClient(settings: settings, session: session), refreshed: false)
        }

        let coalesceKey = "\(expectedAccountKey)|\(refreshTok)"
        do {
            let refreshed = try await FirebaseTokenRefreshCoordinator.shared.refresh(
                key: coalesceKey,
                refreshToken: refreshTok,
                webApiKey: apiKey,
                session: session
            )
            if let subject = CloudSettings.decodeJWTSubject(refreshed.idToken),
               !settings.userId.isEmpty,
               settings.userId != "sandbox_user",
               subject != settings.userId {
                return nil
            }
            var updatedSettings = settings
            let persisted = store.mutateIfAccountMatches(expectedAccountKey: expectedAccountKey) { current in
                current.cloudSettings.firebaseIdToken = refreshed.idToken
                current.cloudSettings.firebaseRefreshToken = refreshed.refreshToken
                current.cloudSettings.firebaseTokenExpiresAtISO = refreshed.expiresAtISO
                updatedSettings = current.cloudSettings
            }
            guard persisted else { return nil }
            return (client: MeekerAPIClient(settings: updatedSettings, session: session), refreshed: true)
        } catch {
            let after = store.load()
            guard !after.isReadOnlySnapshot,
                  AccountSession.key(for: after.cloudSettings) == expectedAccountKey else {
                return nil
            }
            return (client: MeekerAPIClient(settings: after.cloudSettings, session: session), refreshed: false)
        }
    }

    // MARK: - Opt-In Shareable Web Reader Links

    public func createReportShareLink(
        reportId: String,
        ttlDays: Int = 14,
        includeSlidesLink: Bool = true,
        includeAudio: Bool = true,
        includeVideo: Bool? = nil,
        includeParallaxStory: Bool? = true,
        includeStudyDeck: Bool = true,
        includeExplainer: Bool = true,
        includeKnowledgeMap: Bool = true,
        includePracticeExam: Bool = true,
        includeDecisionMatrix: Bool = true,
        allowStudentSync: Bool? = nil,
        regenerate: Bool = false
    ) async throws -> ReportShareLinkInfo {
        struct Req: Encodable {
            let ttlDays: Int
            let includeSlidesLink: Bool
            let includeAudio: Bool
            let includeVideo: Bool?
            let includeParallaxStory: Bool?
            let includeStudyDeck: Bool
            let includeExplainer: Bool
            let includeKnowledgeMap: Bool
            let includePracticeExam: Bool
            let includeDecisionMatrix: Bool
            let allowStudentSync: Bool?
            let regenerate: Bool
        }
        struct Res: Decodable { let shareLink: ReportShareLinkInfo }
        let body = try JSONEncoder().encode(
            Req(
                ttlDays: ttlDays,
                includeSlidesLink: includeSlidesLink,
                includeAudio: includeAudio,
                includeVideo: includeVideo,
                includeParallaxStory: includeParallaxStory,
                includeStudyDeck: includeStudyDeck,
                includeExplainer: includeExplainer,
                includeKnowledgeMap: includeKnowledgeMap,
                includePracticeExam: includePracticeExam,
                includeDecisionMatrix: includeDecisionMatrix,
                allowStudentSync: allowStudentSync,
                regenerate: regenerate
            )
        )
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/share",
            method: "POST",
            body: body,
            timeout: 30
        )
        return try await perform(req, as: Res.self).shareLink
    }

    public func revokeReportShareLink(reportId: String) async throws {
        struct Res: Decodable { let ok: Bool }
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/share",
            method: "DELETE",
            timeout: 20
        )
        _ = try await perform(req, as: Res.self)
    }

    // MARK: - Device Push Registration & Proactive Morning Briefings

    public func registerPushDevice(
        deviceId: String,
        apnsToken: String? = nil,
        environment: String = "production",
        timeZone: String = TimeZone.current.identifier,
        morningBriefingEnabled: Bool,
        morningBriefingHour: Int,
        morningBriefingMinute: Int
    ) async throws {
        struct Req: Encodable {
            let deviceId: String
            let apnsToken: String?
            let environment: String
            let timeZone: String
            let morningBriefingEnabled: Bool
            let morningBriefingHour: Int
            let morningBriefingMinute: Int
        }
        struct Res: Decodable { let ok: Bool }
        let body = try JSONEncoder().encode(
            Req(
                deviceId: deviceId,
                apnsToken: apnsToken,
                environment: environment,
                timeZone: timeZone,
                morningBriefingEnabled: morningBriefingEnabled,
                morningBriefingHour: morningBriefingHour,
                morningBriefingMinute: morningBriefingMinute
            )
        )
        let req = try makeRequest(path: "/api/devices/register", method: "POST", body: body, timeout: 20)
        _ = try await perform(req, as: Res.self)
    }

    public func sendTestBriefingPush() async throws -> TestBriefingPushResponse {
        let req = try makeRequest(path: "/api/briefing/test-push", method: "POST", body: Data("{}".utf8), timeout: 30)
        return try await perform(req, as: TestBriefingPushResponse.self)
    }

    // MARK: - Real-Time Live Meeting Mode Studio

    public func startMeetingSession(title: String? = nil) async throws -> MeetingSession {
        struct Req: Encodable { let title: String? }
        struct Res: Decodable { let meeting: MeetingSession }
        let body = try JSONEncoder().encode(Req(title: title))
        let req = try makeRequest(path: "/api/meetings", method: "POST", body: body, timeout: 30)
        return try await perform(req, as: Res.self).meeting
    }

    public func uploadMeetingChunk(
        meetingId: String,
        chunkIndex: Int,
        startSeconds: Int,
        durationSeconds: Int,
        audioData: Data? = nil,
        mimeType: String = "audio/wav",
        transcriptText: String? = nil,
        maxSpeakers: Int = 4
    ) async throws -> MeetingChunkResponse {
        struct Req: Encodable {
            let chunkIndex: Int
            let startSeconds: Int
            let durationSeconds: Int
            let audioBase64: String?
            let mimeType: String?
            let transcriptText: String?
            let maxSpeakers: Int
        }
        let body = try JSONEncoder().encode(
            Req(
                chunkIndex: chunkIndex,
                startSeconds: startSeconds,
                durationSeconds: durationSeconds,
                audioBase64: audioData?.base64EncodedString(),
                mimeType: audioData != nil ? mimeType : nil,
                transcriptText: transcriptText,
                maxSpeakers: maxSpeakers
            )
        )
        let req = try makeRequest(
            path: "/api/meetings/\(encodePathSegment(meetingId))/chunk",
            method: "POST",
            body: body,
            timeout: 60
        )
        return try await perform(req, as: MeetingChunkResponse.self)
    }

    public func renameMeetingSpeakers(
        meetingId: String,
        speakerNames: [String: String]
    ) async throws -> MeetingSession {
        struct Req: Encodable { let speakerNames: [String: String] }
        struct Res: Decodable { let meeting: MeetingSession }
        let body = try JSONEncoder().encode(Req(speakerNames: speakerNames))
        let req = try makeRequest(
            path: "/api/meetings/\(encodePathSegment(meetingId))/speakers",
            method: "PATCH",
            body: body,
            timeout: 20
        )
        return try await perform(req, as: Res.self).meeting
    }

    public func finalizeMeetingSession(
        meetingId: String,
        title: String? = nil
    ) async throws -> MeetingFinalizeResponse {
        struct Req: Encodable { let title: String? }
        let body = try JSONEncoder().encode(Req(title: title))
        let req = try makeRequest(
            path: "/api/meetings/\(encodePathSegment(meetingId))/finalize",
            method: "POST",
            body: body,
            timeout: 90
        )
        return try await perform(req, as: MeetingFinalizeResponse.self)
    }
}

public struct MeetingChunkResponse: Codable, Sendable {
    public var ok: Bool?
    public var meeting: MeetingSession
    public var newSegments: [MeetingSegment]
    public var newActionItems: [ActionItem]
}

public struct MeetingFinalizeResponse: Codable, Sendable {
    public var ok: Bool?
    public var meeting: MeetingSession
    public var session: MeekerSession
    public var report: WhitePaperReport
    public var actionItems: [ActionItem]
}

public struct ActionMutationResponse: Codable, Sendable {
    public var ok: Bool?
    public var item: ActionItem?
    public var snapshot: WidgetSnapshot?
}

public struct WhitePaperStartResponse: Codable, Sendable {
    public var ok: Bool?
    public var report: WhitePaperReport
    public var item: ActionItem?
}

public struct StandaloneVideoResponse: Codable, Sendable {
    public var ok: Bool?
    public var item: ActionItem
    public var report: WhitePaperReport

    public init(ok: Bool? = true, item: ActionItem, report: WhitePaperReport) {
        self.ok = ok
        self.item = item
        self.report = report
    }
}

public struct IngestSourceResponse: Codable, Sendable {
    public let ok: Bool?
    public let item: ActionItem
    public let report: WhitePaperReport
    public let source: UserSourceAttachment

    public init(
        ok: Bool? = true,
        item: ActionItem,
        report: WhitePaperReport,
        source: UserSourceAttachment
    ) {
        self.ok = ok
        self.item = item
        self.report = report
        self.source = source
    }
}

public struct AttachSourceResponse: Codable, Sendable {
    public let ok: Bool?
    public let report: WhitePaperReport
    public let source: UserSourceAttachment

    public init(
        ok: Bool? = true,
        report: WhitePaperReport,
        source: UserSourceAttachment
    ) {
        self.ok = ok
        self.report = report
        self.source = source
    }
}

public struct WhitePaperAssetMutationResponse: Codable, Sendable {
    public var ok: Bool?
    public var report: WhitePaperReport
    public var asset: WhitePaperAsset
}

public struct WhitePaperGoogleDocExportResponse: Codable, Sendable {
    public var ok: Bool?
    public var report: WhitePaperReport
    public var variant: GoogleDocVariant?
    public var googleDocId: String
    public var googleDocUrl: String
    public var googleDriveFolderUrl: String?
    public var uploadedAssetsCount: Int?
}

public struct SlideCritiqueFinding: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(slideNumber ?? 0)-\(dimension)-\(issue.prefix(24))" }
    public var slideNumber: Int?
    public var severity: String
    public var dimension: String
    public var issue: String
    public var suggestion: String

    public init(
        slideNumber: Int? = nil,
        severity: String,
        dimension: String,
        issue: String,
        suggestion: String
    ) {
        self.slideNumber = slideNumber
        self.severity = severity
        self.dimension = dimension
        self.issue = issue
        self.suggestion = suggestion
    }
}

public struct SlideCritiqueResponse: Codable, Hashable, Sendable {
    public var preset: SlideCritiquePreset
    public var headline: String
    public var summary: String
    public var estimatedMinutes: Double?
    public var narrativeArcName: String?
    public var findings: [SlideCritiqueFinding]
    public var suggestedRefinementPrompt: String

    public init(
        preset: SlideCritiquePreset,
        headline: String,
        summary: String,
        estimatedMinutes: Double? = nil,
        narrativeArcName: String? = nil,
        findings: [SlideCritiqueFinding] = [],
        suggestedRefinementPrompt: String
    ) {
        self.preset = preset
        self.headline = headline
        self.summary = summary
        self.estimatedMinutes = estimatedMinutes
        self.narrativeArcName = narrativeArcName
        self.findings = findings
        self.suggestedRefinementPrompt = suggestedRefinementPrompt
    }

    private enum CodingKeys: String, CodingKey {
        case preset, headline, summary, estimatedMinutes, narrativeArcName, findings, suggestedRefinementPrompt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPreset = try c.decode(SlideCritiquePreset.self, forKey: .preset)
        self.preset = decodedPreset
        self.headline = try c.decode(String.self, forKey: .headline)
        self.summary = try c.decode(String.self, forKey: .summary)
        self.estimatedMinutes = try c.decodeIfPresent(Double.self, forKey: .estimatedMinutes)
        self.narrativeArcName = try c.decodeIfPresent(String.self, forKey: .narrativeArcName)
        self.findings = try c.decodeIfPresent([SlideCritiqueFinding].self, forKey: .findings) ?? []
        self.suggestedRefinementPrompt = try c.decodeIfPresent(String.self, forKey: .suggestedRefinementPrompt)
            ?? decodedPreset.refinementPrompt
    }
}
