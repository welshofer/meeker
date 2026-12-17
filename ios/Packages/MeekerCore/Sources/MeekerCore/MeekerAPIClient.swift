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

    private func makeRequest(path: String, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 45) throws -> URLRequest {
        let base = settings.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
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
        if let gToken = settings.googleAccessToken, !gToken.isEmpty {
            // Google Frontend (Cloud Run edge) strips `X-Google-*` headers, so use `X-Meeker-Workspace-Token`.
            req.setValue(gToken, forHTTPHeaderField: "X-Meeker-Workspace-Token")
        }
        req.setValue(settings.userId, forHTTPHeaderField: "X-Meeker-User-Id")
        req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "X-Request-Id")
        return req
    }

    private struct APIErrorBody: Decodable {
        let error: String?
        let retryAfterSeconds: Int?
    }

    private func rateLimitError(_ http: HTTPURLResponse, data: Data) -> MeekerAPIError {
        let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
        let headerRetry = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
        let retrySecs = max(1, headerRetry ?? body?.retryAfterSeconds ?? 30)
        let msg = body?.error ?? "Rate limit exceeded. Retry in \(retrySecs)s."
        return .rateLimited(retryAfterSeconds: retrySecs, message: msg)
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

    private func perform<T: Decodable>(_ req: URLRequest, as type: T.Type) async throws -> T {
        let isIdempotentGet = (req.httpMethod?.uppercased() ?? "GET") == "GET"
        let attemptsAllowed = isIdempotentGet ? (1 + maxGetRetries) : 1

        var lastError: Error = MeekerAPIError.offline
        for attempt in 0..<attemptsAllowed {
            do {
                let (data, response) = try await requestData(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw MeekerAPIError.offline
                }
                if http.statusCode == 429 {
                    throw rateLimitError(http, data: data)
                }
                if !(200..<300).contains(http.statusCode) {
                    let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                        ?? String(data: data, encoding: .utf8)
                        ?? "Unknown error"
                    let apiErr = MeekerAPIError.httpError(http.statusCode, msg)
                    if isIdempotentGet && Self.retryableStatusCodes.contains(http.statusCode) && attempt + 1 < attemptsAllowed {
                        lastError = apiErr
                        let backoff = baseRetryDelayNanos * UInt64(1 << attempt)
                        if backoff > 0 { try? await Task.sleep(nanoseconds: backoff) }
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
                if isIdempotentGet && shouldRetry(urlError: urlErr) && attempt + 1 < attemptsAllowed {
                    lastError = urlErr
                    let backoff = baseRetryDelayNanos * UInt64(1 << attempt)
                    if backoff > 0 { try? await Task.sleep(nanoseconds: backoff) }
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
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                        throw MeekerAPIError.httpError(code, "Live stream rejected")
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
        let req = try makeRequest(path: "/api/search", method: "POST", body: body, timeout: 90)
        return try await perform(req, as: SearchResponse.self)
    }

    // MARK: - White Paper Studio

    public func startWhitePaper(
        itemId: String,
        style: ReportStyle,
        query: String? = nil,
        editorialVoice: EditorialVoice? = nil
    ) async throws -> WhitePaperStartResponse {
        struct Req: Encodable {
            let style: String
            let query: String?
            let editorialVoice: String?
        }
        let body = try JSONEncoder().encode(
            Req(
                style: style.rawValue,
                query: query,
                editorialVoice: editorialVoice?.rawValue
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

    public func fetchWhitePaperReports(limit: Int = 50) async throws -> [WhitePaperReport] {
        struct Res: Decodable { let reports: [WhitePaperReport] }
        let clamped = max(1, min(100, limit))
        let req = try makeRequest(path: "/api/research/reports?limit=\(clamped)", timeout: 25)
        return try await perform(req, as: Res.self).reports
    }

    public func fetchWhitePaperReport(reportId: String) async throws -> WhitePaperReport {
        struct Res: Decodable { let report: WhitePaperReport }
        let req = try makeRequest(path: "/api/research/reports/\(encodePathSegment(reportId))", timeout: 25)
        return try await perform(req, as: Res.self).report
    }

    public func fetchWhitePaperAssetData(reportId: String, assetId: String) async throws -> (data: Data, contentType: String) {
        let req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/assets/\(encodePathSegment(assetId))",
            timeout: 45
        )
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw MeekerAPIError.offline }
        guard (200..<300).contains(http.statusCode), !data.isEmpty else {
            let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error) ?? "Could not load visual asset"
            throw MeekerAPIError.httpError(http.statusCode, msg)
        }
        let mime = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
        return (data, mime)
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
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw MeekerAPIError.offline }
        guard (200..<300).contains(http.statusCode), !data.isEmpty else {
            let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error) ?? "Could not download white paper bundle"
            throw MeekerAPIError.httpError(http.statusCode, msg)
        }
        return data
    }

    /// Exports a completed White Paper + ALL embedded visuals straight to the user's Google Drive
    /// as a native Google Doc (plus a Drive visual assets subfolder) and returns the live Google Docs URL.
    public func exportWhitePaperToGoogleDocs(
        reportId: String,
        style: ReportStyle? = nil,
        visualTheme: String? = nil
    ) async throws -> WhitePaperGoogleDocExportResponse {
        struct Req: Encodable {
            let style: String?
            let visualTheme: String?
            let accessToken: String?
        }
        let body = try JSONEncoder().encode(
            Req(
                style: style?.rawValue,
                visualTheme: cleanOptionalString(visualTheme),
                accessToken: settings.googleAccessToken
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
                accessToken: settings.googleAccessToken,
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
        freshDataQuery: String? = nil,
        force: Bool = false,
        fallbackReport: WhitePaperReport? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let style: String?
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
                freshDataQuery: cleanFreshQuery,
                accessToken: settings.googleAccessToken,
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
                accessToken: settings.googleAccessToken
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
                accessToken: settings.googleAccessToken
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

    // MARK: - Infographic Studio

    /// Starts (or fetches existing) async Infographic Studio job turning a White Paper or Research Brief
    /// into a publication-grade portrait (3:4) or landscape (16:9) visual infographic.
    public func startWhitePaperInfographic(
        reportId: String,
        orientation: InfographicOrientation = .portrait,
        style: ReportStyle? = nil,
        instructions: String? = nil,
        force: Bool = false,
        fallbackReport: WhitePaperReport? = nil,
        visualTheme: String? = nil,
        createNewVariant: Bool? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let orientation: String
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
        style: ReportStyle? = nil,
        actionItemId: String? = nil,
        instructions: String? = nil,
        visualTheme: String? = nil
    ) async throws -> WhitePaperReport {
        struct Req: Encodable {
            let query: String
            let orientation: String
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
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw MeekerAPIError.offline }
        if http.statusCode == 429 {
            let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
            let headerRetry = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            let retrySecs = max(1, headerRetry ?? body?.retryAfterSeconds ?? 30)
            let msg = body?.error ?? "Rate limit exceeded. Retry in \(retrySecs)s."
            throw MeekerAPIError.rateLimited(retryAfterSeconds: retrySecs, message: msg)
        }
        guard (200..<300).contains(http.statusCode), !data.isEmpty else {
            let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                ?? "Could not load infographic image"
            throw MeekerAPIError.httpError(http.statusCode, msg)
        }
        let rawMime = http.value(forHTTPHeaderField: "Content-Type") ?? "image/png"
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
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw MeekerAPIError.offline }
        if http.statusCode == 429 {
            let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
            let headerRetry = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            let retrySecs = max(1, headerRetry ?? body?.retryAfterSeconds ?? 30)
            let msg = body?.error ?? "Rate limit exceeded. Retry in \(retrySecs)s."
            throw MeekerAPIError.rateLimited(retryAfterSeconds: retrySecs, message: msg)
        }
        guard (200..<300).contains(http.statusCode), !data.isEmpty else {
            let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                ?? "Could not load video thumbnail"
            throw MeekerAPIError.httpError(http.statusCode, msg)
        }
        return data
    }

    /// Downloads the rendered MP4 video binary for local AVPlayer playback, Photos save, or sharing.
    /// Uses 8 MiB HTTP `206 Partial Content` Range chunks so large (>32 MiB) Cinematic Veo renders
    /// stay comfortably under Cloud Run's 32 MiB HTTP/1.1 non-chunked response ceiling while
    /// seamlessly returning full `200 OK` responses for small videos or non-range servers.
    public func downloadWhitePaperVideo(
        reportId: String,
        assetId: String? = nil
    ) async throws -> (data: Data, fileName: String) {
        var path = "/api/research/reports/\(encodePathSegment(reportId))/video/media"
        if let cleanAssetId = cleanOptionalString(assetId) {
            path += "?assetId=\(encodeQueryValue(cleanAssetId))"
        }

        let chunkSize = 8 * 1024 * 1024 // 8 MiB

        func fetchRange(start: Int, end: Int) async throws -> (Data, HTTPURLResponse) {
            var req = try makeRequest(
                path: path,
                timeout: 180
            )
            req.setValue("video/mp4, application/octet-stream, application/json", forHTTPHeaderField: "Accept")
            req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw MeekerAPIError.offline }
            if http.statusCode == 429 {
                let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
                let headerRetry = Self.headerValue("Retry-After", in: http).flatMap(Int.init)
                let retrySecs = max(1, headerRetry ?? body?.retryAfterSeconds ?? 30)
                let msg = body?.error ?? "Rate limit exceeded. Retry in \(retrySecs)s."
                throw MeekerAPIError.rateLimited(retryAfterSeconds: retrySecs, message: msg)
            }
            guard (200..<300).contains(http.statusCode), !data.isEmpty else {
                let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                    ?? "Could not download video"
                throw MeekerAPIError.httpError(http.statusCode, msg)
            }
            return (data, http)
        }

        let (firstData, firstHTTP) = try await fetchRange(start: 0, end: chunkSize - 1)
        let fileName = Self.parseContentDispositionFilename(
            Self.headerValue("Content-Disposition", in: firstHTTP),
            defaultName: "meeker-video-overview.mp4"
        )

        if firstHTTP.statusCode != 206 {
            return (data: firstData, fileName: fileName)
        }

        guard let firstRange = Self.headerValue("Content-Range", in: firstHTTP).flatMap(Self.parseContentRange) else {
            return (data: firstData, fileName: fileName)
        }

        let totalBytes = firstRange.total
        var combined = Data()
        combined.reserveCapacity(min(totalBytes, 256 * 1024 * 1024))
        combined.append(firstData)

        var nextStart = firstRange.end + 1
        while nextStart < totalBytes {
            let rangeEnd = min(nextStart + chunkSize - 1, totalBytes - 1)
            let (chunkData, chunkHTTP) = try await fetchRange(start: nextStart, end: rangeEnd)
            if chunkHTTP.statusCode == 200 {
                return (data: chunkData, fileName: fileName)
            }
            combined.append(chunkData)
            if let chunkRange = Self.headerValue("Content-Range", in: chunkHTTP).flatMap(Self.parseContentRange) {
                let nextCursor = chunkRange.end + 1
                guard nextCursor > nextStart else { break }
                nextStart = nextCursor
            } else {
                nextStart += chunkData.count
            }
        }

        return (data: combined, fileName: fileName)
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

    private static func parseContentDispositionFilename(_ disposition: String?, defaultName: String) -> String {
        guard let disposition, !disposition.isEmpty else { return defaultName }
        if let range = disposition.range(of: #"filename="([^"]+)""#, options: .regularExpression) {
            let matched = String(disposition[range])
            let stripped = matched
                .replacingOccurrences(of: "filename=\"", with: "")
                .replacingOccurrences(of: "\"", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { return stripped }
        }
        return defaultName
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

    private func performDataGet(_ req: URLRequest, defaultErrorMessage: String) async throws -> Data {
        let attemptsAllowed = 1 + maxGetRetries
        var lastError: Error = MeekerAPIError.offline
        for attempt in 0..<attemptsAllowed {
            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw MeekerAPIError.offline
                }
                if http.statusCode == 429 {
                    let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
                    let headerRetry = Self.headerValue("Retry-After", in: http).flatMap(Int.init)
                    let retrySecs = max(1, headerRetry ?? body?.retryAfterSeconds ?? 30)
                    let msg = body?.error ?? "Rate limit exceeded. Retry in \(retrySecs)s."
                    throw MeekerAPIError.rateLimited(retryAfterSeconds: retrySecs, message: msg)
                }
                if !(200..<300).contains(http.statusCode) {
                    let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                        ?? defaultErrorMessage
                    let apiErr = MeekerAPIError.httpError(http.statusCode, msg)
                    if Self.retryableStatusCodes.contains(http.statusCode) && attempt + 1 < attemptsAllowed {
                        lastError = apiErr
                        let backoff = baseRetryDelayNanos * UInt64(1 << attempt)
                        if backoff > 0 { try? await Task.sleep(nanoseconds: backoff) }
                        continue
                    }
                    throw apiErr
                }
                guard !data.isEmpty else {
                    throw MeekerAPIError.httpError(http.statusCode, defaultErrorMessage)
                }
                return data
            } catch let urlErr as URLError {
                if shouldRetry(urlError: urlErr) && attempt + 1 < attemptsAllowed {
                    lastError = urlErr
                    let backoff = baseRetryDelayNanos * UInt64(1 << attempt)
                    if backoff > 0 { try? await Task.sleep(nanoseconds: backoff) }
                    continue
                }
                throw urlErr
            }
        }
        throw lastError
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

    /// Ingests an external source (URL, YouTube video, PDF, image, pasted text, or Markdown)
    /// into a new Meeker Research ActionItem + grounded WhitePaperReport.
    public func ingestSource(
        kind: UserSourceKind? = nil,
        url: String? = nil,
        fileName: String? = nil,
        mimeType: String? = nil,
        dataBase64: String? = nil,
        text: String? = nil,
        title: String? = nil,
        instructions: String? = nil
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
                instructions: cleanOptionalString(instructions)
            )
        )
        let req = try makeRequest(
            path: "/api/sources/ingest",
            method: "POST",
            body: body,
            timeout: 120
        )
        return try await perform(req, as: IngestSourceResponse.self)
    }

    /// Attaches an external source (URL, YouTube, PDF, image, text, or Markdown) to an existing WhitePaperReport.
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
            timeout: 120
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
                accessToken: settings.googleAccessToken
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
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                        throw MeekerAPIError.httpError(code, "Sync event stream rejected")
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
        if http.statusCode == 429 { throw rateLimitError(http, data: data) }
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

    /// Downloads the rendered full-length white paper audiobook (M4A/WAV) binary to save or play offline.
    public func downloadWhitePaperFullAudio(
        reportId: String
    ) async throws -> (data: Data, contentType: String, fileName: String) {
        var req = try makeRequest(
            path: "/api/research/reports/\(encodePathSegment(reportId))/audio/download",
            timeout: 120
        )
        // Every render shares this URL. Only the explicit per-recording disk cache is revision-aware.
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw MeekerAPIError.offline }
        guard (200..<300).contains(http.statusCode), !data.isEmpty else {
            let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error) ?? "Could not download white paper audio"
            throw MeekerAPIError.httpError(http.statusCode, msg)
        }
        let mime = http.value(forHTTPHeaderField: "Content-Type") ?? "audio/mp4"
        let ext = mime.lowercased().contains("wav") ? "wav" : "m4a"
        let disposition = http.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        var fileName = "meeker-whitepaper-audiobook.\(ext)"
        if let range = disposition.range(of: #"filename="([^"]+)""#, options: .regularExpression) {
            let matched = String(disposition[range])
            let stripped = matched
                .replacingOccurrences(of: "filename=\"", with: "")
                .replacingOccurrences(of: "\"", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { fileName = stripped }
        }
        return (data, mime, fileName)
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
        struct Res: Decodable { let sessions: [MeekerSession] }
        let clamped = max(1, min(100, limit))
        let req = try makeRequest(path: "/api/sessions?limit=\(clamped)")
        return try await perform(req, as: Res.self).sessions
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
            do {
                let (data, response) = try await requestData(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw MeekerAPIError.offline
                }
                if http.statusCode == 304 {
                    let respETag = cleanOptionalString(http.value(forHTTPHeaderField: "ETag"))
                    return ConditionalActionsResponse(
                        items: nil,
                        etag: respETag ?? cleanIfNoneMatch,
                        notModified: true
                    )
                }
                if http.statusCode == 429 {
                    let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
                    let headerRetry = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
                    let retrySecs = max(1, headerRetry ?? body?.retryAfterSeconds ?? 30)
                    let msg = body?.error ?? "Rate limit exceeded. Retry in \(retrySecs)s."
                    throw MeekerAPIError.rateLimited(retryAfterSeconds: retrySecs, message: msg)
                }
                if !(200..<300).contains(http.statusCode) {
                    let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                        ?? String(data: data, encoding: .utf8)
                        ?? "Unknown error"
                    let apiErr = MeekerAPIError.httpError(http.statusCode, msg)
                    if Self.retryableStatusCodes.contains(http.statusCode) && attempt + 1 < attemptsAllowed {
                        lastError = apiErr
                        let backoff = baseRetryDelayNanos * UInt64(1 << attempt)
                        if backoff > 0 { try? await Task.sleep(nanoseconds: backoff) }
                        continue
                    }
                    throw apiErr
                }
                let respETag = cleanOptionalString(http.value(forHTTPHeaderField: "ETag"))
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
                    let backoff = baseRetryDelayNanos * UInt64(1 << attempt)
                    if backoff > 0 { try? await Task.sleep(nanoseconds: backoff) }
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
        let req = try makeRequest(path: "/api/preferences")
        return try await perform(req, as: UserPreferences.self)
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
            let retrySecs = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 30
            throw MeekerAPIError.rateLimited(retryAfterSeconds: retrySecs, message: "TTS rate limited — retry in \(retrySecs)s.")
        }
        guard (200..<300).contains(http.statusCode), !data.isEmpty else {
            let msg = (try? JSONDecoder().decode(APIErrorBody.self, from: data).error)
                ?? String(data: data, encoding: .utf8)
                ?? "Speech synthesis failed"
            throw MeekerAPIError.httpError(http.statusCode, msg)
        }
        return PCM16AudioCodec.ensureWAVContainer(data, sampleRate: 24_000, channels: 1)
    }

    /// Builds an authenticated wss:// (or ws://) URLRequest targeting Meeker Cloud's Gemini 4 Live bridge.
    public func makeLiveWebSocketRequest(path: String = "/ws/live") throws -> URLRequest {
        let base = settings.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let wsBase: String
        if base.lowercased().hasPrefix("https://") {
            wsBase = "wss://" + base.dropFirst("https://".count)
        } else if base.lowercased().hasPrefix("http://") {
            wsBase = "ws://" + base.dropFirst("http://".count)
        } else {
            throw MeekerAPIError.invalidURL(base)
        }
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: "\(wsBase)\(cleanPath)") else {
            throw MeekerAPIError.invalidURL("\(wsBase)\(cleanPath)")
        }
        var req = URLRequest(url: url, timeoutInterval: 30)
        if let token = settings.firebaseIdToken, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let gToken = settings.googleAccessToken, !gToken.isEmpty {
            // Google Frontend (Cloud Run edge) strips `X-Google-*` headers, so use `X-Meeker-Workspace-Token`.
            req.setValue(gToken, forHTTPHeaderField: "X-Meeker-Workspace-Token")
        }
        req.setValue(settings.userId, forHTTPHeaderField: "X-Meeker-User-Id")
        req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "X-Request-Id")
        return req
    }

    // MARK: - Opt-In Shareable Web Reader Links

    public func createReportShareLink(
        reportId: String,
        ttlDays: Int = 14,
        includeSlidesLink: Bool = true,
        includeAudio: Bool = true,
        includeVideo: Bool? = nil,
        includeParallaxStory: Bool? = true,
        regenerate: Bool = false
    ) async throws -> ReportShareLinkInfo {
        struct Req: Encodable {
            let ttlDays: Int
            let includeSlidesLink: Bool
            let includeAudio: Bool
            let includeVideo: Bool?
            let includeParallaxStory: Bool?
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
