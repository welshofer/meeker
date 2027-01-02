import Foundation

/// Parsed intent for a Capture message submitted alongside one or more attached files (e.g. PDFs).
public struct CaptureAttachmentPlan: Equatable, Sendable {
    public static let maxArtifacts = 3

    /// All requested Studio artifacts in prompt mention order (up to `maxArtifacts`).
    public let artifacts: [PeerArtifactKind]
    /// Primary requested Studio artifact (convenience alias for `artifacts.first`).
    public var artifact: PeerArtifactKind? { artifacts.first }
    public let instructions: String?
    public let slideCount: Int?
    public let slideDeckMode: SlideDeckMode?
    public let audioFormat: AudioProductionFormat?
    public let infographicOrientation: InfographicOrientation?
    public let videoMode: VideoProductionMode?
    public let videoAspectRatio: VideoAspectRatio?
    public let documentTemplate: DocumentTemplateKind?

    public init(
        artifacts: [PeerArtifactKind],
        instructions: String?,
        slideCount: Int? = nil,
        slideDeckMode: SlideDeckMode? = nil,
        audioFormat: AudioProductionFormat? = nil,
        infographicOrientation: InfographicOrientation? = nil,
        videoMode: VideoProductionMode? = nil,
        videoAspectRatio: VideoAspectRatio? = nil,
        documentTemplate: DocumentTemplateKind? = nil
    ) {
        var seen = Set<PeerArtifactKind>()
        self.artifacts = Array(artifacts.filter { seen.insert($0).inserted }.prefix(Self.maxArtifacts))
        self.instructions = instructions
        self.slideCount = slideCount
        self.slideDeckMode = slideDeckMode
        self.audioFormat = audioFormat
        self.infographicOrientation = infographicOrientation
        self.videoMode = videoMode
        self.videoAspectRatio = videoAspectRatio
        self.documentTemplate = documentTemplate
    }

    public init(
        artifact: PeerArtifactKind?,
        instructions: String?,
        slideCount: Int? = nil,
        slideDeckMode: SlideDeckMode? = nil,
        audioFormat: AudioProductionFormat? = nil,
        infographicOrientation: InfographicOrientation? = nil,
        videoMode: VideoProductionMode? = nil,
        videoAspectRatio: VideoAspectRatio? = nil,
        documentTemplate: DocumentTemplateKind? = nil
    ) {
        self.init(
            artifacts: artifact.map { [$0] } ?? [],
            instructions: instructions,
            slideCount: slideCount,
            slideDeckMode: slideDeckMode,
            audioFormat: audioFormat,
            infographicOrientation: infographicOrientation,
            videoMode: videoMode,
            videoAspectRatio: videoAspectRatio,
            documentTemplate: documentTemplate
        )
    }

    /// Maps the planned Studio artifact to a `RequestedArtifactKind` when one exists.
    public var requestedArtifactKind: RequestedArtifactKind? {
        switch artifact {
        case .whitePaper: return .whitepaper
        case .slides: return .slides
        case .googleSheet: return .sheet
        case .infographic: return .infographic
        case .video: return .video
        case .parallaxStory: return .parallaxStory
        case .tutorial: return .tutorial
        case .studyDeck: return .studyDeck
        case .interactiveExplainer: return .interactiveExplainer
        case .knowledgeMap: return .knowledgeMap
        case .practiceExam: return .practiceExam
        case .decisionMatrix: return .decisionMatrix
        case .audio, .googleDoc, .none: return nil
        }
    }

    private func label(for kind: PeerArtifactKind, compact: Bool) -> String {
        switch kind {
        case .slides:
            if let slideCount {
                return "\(slideCount)-slide deck"
            }
            return compact ? "Slides" : "Google Slides"
        case .audio:
            switch audioFormat {
            case .immersive: return "Immersive Podcast"
            case .podcast: return "Podcast"
            case .audiobook: return "Audiobook"
            case .none: return "Audio"
            }
        case .infographic:
            if let infographicOrientation {
                return "\(infographicOrientation == .landscape ? "Landscape" : "Portrait") Poster"
            }
            return compact ? "Infographic" : "4K Infographic"
        case .googleDoc:
            if let documentTemplate {
                return documentTemplate.displayName
            }
            return compact ? "Document" : "Document Studio"
        default:
            return kind.displayName
        }
    }

    /// Concise live status badge shown above staged files in the Capture composer.
    public var composerBadgeLabel: String {
        guard !artifacts.isEmpty else { return "New project" }
        if artifacts.count == 1 {
            return "New project · \(label(for: artifacts[0], compact: false))"
        }
        let first = label(for: artifacts[0], compact: true)
        let second = label(for: artifacts[1], compact: true)
        if artifacts.count == 2 {
            return "New project · \(first) + \(second)"
        }
        return "New project · \(first) + \(second) +\(artifacts.count - 2)"
    }
}

/// Pure, deterministic intent parser for Capture prompts paired with dropped/attached PDFs or source files.
public enum CaptureAttachmentIntent {
    private static let creationVerbs: Set<String> = [
        "make", "create", "generate", "build", "write", "produce", "draft",
        "turn", "design", "prepare", "convert", "transform", "export",
        "narrate", "quiz", "tutor", "render", "put", "craft", "compose", "compile"
    ]

    private static let analysisOnlyVerbs: Set<String> = [
        "summarize", "summarise", "explain", "analyze", "analyse", "review",
        "read", "digest", "extract", "list", "compare", "check", "proofread",
        "critique", "tldr", "outline", "inspect", "describe", "import", "save", "add", "keep"
    ]

    private static let spelledNumbers: [String: Int] = [
        "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20
    ]

    /// Parses a user prompt paired with attached files into a new-project + optional Studio artifact plan.
    public static func parse(_ rawPrompt: String) -> CaptureAttachmentPlan {
        let trimmed = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return CaptureAttachmentPlan(artifact: nil, instructions: nil)
        }

        let normalized = trimmed
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")

        let rawWords = tokenize(normalized)

        // Pure informational questions ("What does this pdf say about slide decks?", "How do I...", "Can I...")
        // should create a grounded project answering the question without falsely triggering an artifact build.
        // Polite requests ("Can you create a slide deck...", "Could you make...") ARE creation requests.
        if isNonCreationQuestion(rawWords) {
            return CaptureAttachmentPlan(artifact: nil, instructions: trimmed)
        }

        // Strip source-referring phrases ("this pdf", "these lecture slides", "this white paper",
        // "the attached report", "my deck") so the input format never shadows the requested output format.
        let stripped = stripSourceReferences(from: normalized)
        let strippedWords = tokenize(stripped)
        let strippedTokens = Set(strippedWords)

        // Analysis-only commands ("summarize this pdf", "explain this report") with no creation/conversion verb
        // create a grounded project brief rather than launching a Studio artifact.
        // Note: phrases with "into" ("summarize this pdf into a slide deck", "extract these tables into a Google Sheet")
        // explicitly name an output artifact and MUST proceed to artifact matching.
        let hasCreationVerb = !strippedTokens.isDisjoint(with: creationVerbs)
            || strippedTokens.contains("into")
            || normalized.contains("put together")
        let startsWithAnalysisOnly = strippedWords.first.map { analysisOnlyVerbs.contains($0) } ?? false
        if startsWithAnalysisOnly && !hasCreationVerb {
            return CaptureAttachmentPlan(artifact: nil, instructions: trimmed)
        }

        let artifacts = resolveTargetArtifacts(normalized: normalized, stripped: stripped)
        guard !artifacts.isEmpty else {
            return CaptureAttachmentPlan(artifacts: [], instructions: trimmed)
        }

        let slideCount = artifacts.contains(.slides) ? parseSlideCount(from: stripped) : nil
        let slideDeckMode = artifacts.contains(.slides) ? parseSlideDeckMode(from: stripped) : nil
        let audioFormat = artifacts.contains(.audio) ? parseAudioFormat(from: stripped) : nil
        let infographicOrientation = artifacts.contains(.infographic) ? parseInfographicOrientation(from: stripped) : nil
        let videoMode = artifacts.contains(.video) ? parseVideoMode(from: stripped) : nil
        let videoAspectRatio = artifacts.contains(.video) ? parseVideoAspectRatio(from: stripped) : nil
        let documentTemplate = artifacts.contains(.googleDoc) ? parseDocumentTemplate(from: stripped) : nil

        return CaptureAttachmentPlan(
            artifacts: artifacts,
            instructions: trimmed,
            slideCount: slideCount,
            slideDeckMode: slideDeckMode,
            audioFormat: audioFormat,
            infographicOrientation: infographicOrientation,
            videoMode: videoMode,
            videoAspectRatio: videoAspectRatio,
            documentTemplate: documentTemplate
        )
    }

    /// Formats the Capture transcript turn so it reads cleanly in the chat thread and always includes
    /// the attached filename(s) (allowing `CaptureExchange.group` to anchor the created project item).
    public static func formatTurnTranscript(prompt: String, fileNames: [String]) -> String {
        let cleanedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedNames = fileNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanedNames.isEmpty else { return cleanedPrompt }
        let fileList = cleanedNames.joined(separator: ", ")
        if cleanedPrompt.isEmpty {
            return "Attached \(fileList)"
        }
        return "\(cleanedPrompt)\nAttached: \(fileList)"
    }

    // MARK: - Private Parsing Helpers

    private static func tokenize(_ text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func isNonCreationQuestion(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        if ["how", "what", "where", "why", "when", "which", "who", "does", "do", "is", "are"].contains(first) {
            return true
        }
        if ["can", "could", "should", "would", "will"].contains(first) {
            let second = words.dropFirst().first ?? ""
            if second != "you" {
                return true
            }
        }
        return false
    }

    private static func stripSourceReferences(from text: String) -> String {
        var result = text
        // 1. Demonstratives & explicit attachment qualifiers ("this/these/attached/uploaded/dropped <doc/paper/slide deck/...>")
        //    and unambiguous input nouns ("the/my/our <pdf/file/attachment/...>").
        let replacements: [(pattern: String, template: String)] = [
            (
                #"\b(?:this|these|attached|uploaded|dropped)\s+(?:attached\s+|uploaded\s+|dropped\s+)?(?:research\s+|white\s+|lecture\s+|course\s+|slide\s+|lab\s+|pdf\s+)?(?:pdfs?|files?|documents?|docs?|papers?|reports?|slides?\s+decks?|slide\s+decks?|slides?|decks?|presentations?|articles?|books?|chapters?|worksheets?|handouts?|notes?|recordings?|audio|images?|photos?|scans?|attachments?)\b"#,
                " "
            ),
            (
                #"\b(?:the|my|our)\s+(?:attached\s+|uploaded\s+|dropped\s+)?(?:pdf\s+)?(?:pdfs?|files?|attachments?|uploads?|scans?|photos?|images?|recordings?|worksheets?|handouts?|chapters?|books?|articles?|notes?)\b"#,
                " "
            ),
            (
                #"\b(based\s+on|from|using|out\s+of|about|in|of|for|on|over|with|covering|summarize|summarise|summarizing|summarising|explain|explaining|analyze|analyse|analyzing|analysing|review|reviewing|outlining|highlighting|distilling|recapping|read|turn|convert|transform)\s+(?:the|my|our)\s+(?:research\s+|white\s+|lecture\s+|course\s+|slide\s+|lab\s+)?(?:documents?|docs?|papers?|reports?|slides?\s+decks?|slide\s+decks?|slides?|decks?|presentations?|audio)\b"#,
                "$1 "
            ),
        ]
        for (pattern, template) in replacements {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: template)
        }
        return result
    }

    private static func resolveTargetArtifacts(normalized: String, stripped: String) -> [PeerArtifactKind] {
        // 1. Explicit conversion destination: "... into <output>"
        if let intoRange = stripped.range(of: #"\binto\b"#, options: .regularExpression) {
            let afterInto = String(stripped[intoRange.upperBound...])
            let matches = matchArtifactPhrases(in: afterInto)
            if !matches.isEmpty {
                return matches
            }
        }

        // 2. Explicit conversion destination with "to": "(convert|transform|turn|export|save) ... to <output>"
        if stripped.range(of: #"\b(?:convert|transform|turn|export|save)\b"#, options: .regularExpression) != nil,
           let toRange = stripped.range(of: #"\bto\b"#, options: .regularExpression) {
            let afterTo = String(stripped[toRange.upperBound...])
            let matches = matchArtifactPhrases(in: afterTo)
            if !matches.isEmpty {
                return matches
            }
        }

        // 3. Output before source preposition: "create a slide deck and a practice exam based on / from / using / out of ..."
        let sourcePrepositionPattern = #"\b(?:based\s+on|from|using|out\s+of)\b"#
        if let prepRange = stripped.range(of: sourcePrepositionPattern, options: .regularExpression) {
            let beforePrep = String(stripped[..<prepRange.lowerBound])
            let beforeMatches = matchArtifactPhrases(in: beforePrep)
            if !beforeMatches.isEmpty {
                return beforeMatches
            }
            let afterPrep = String(stripped[prepRange.upperBound...])
            let afterMatches = matchArtifactPhrases(in: afterPrep)
            if !afterMatches.isEmpty {
                return afterMatches
            }
        }

        // 4. Full stripped prompt (handles direct phrases like "slide deck", "10 slides and flashcards",
        //    "make flashcards, a study guide, and a podcast", "write a white paper", "narrate this").
        let directMatches = matchArtifactPhrases(in: stripped)
        if !directMatches.isEmpty {
            return directMatches
        }

        // 5. Verb-only triggers that may have had their noun stripped (e.g. "narrate this pdf", "quiz me on this pdf", "tutor me on this pdf")
        var verbMatches: [PeerArtifactKind] = []
        if normalized.range(of: #"\b(?:quiz\s+me|flash\s*cards?|spaced[- ]repetition|active[- ]recall)\b"#, options: .regularExpression) != nil {
            verbMatches.append(.studyDeck)
        }
        if normalized.range(of: #"\b(?:tutor\s+me|tutor\s+(?:this|these)|walk\s+me\s+through)\b"#, options: .regularExpression) != nil {
            verbMatches.append(.tutorial)
        }
        if normalized.range(of: #"\b(?:narrate|read\s+aloud)\b"#, options: .regularExpression) != nil {
            verbMatches.append(.audio)
        }

        return Array(verbMatches.prefix(CaptureAttachmentPlan.maxArtifacts))
    }

    private static func matchArtifactPhrases(in clause: String) -> [PeerArtifactKind] {
        let s = clause.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return [] }

        // Check in specificity order so compound phrases like "study deck", "flashcard deck",
        // "parallax story", "google doc", "lab report", and "google sheet" claim their spans
        // before generic single words ("deck", "report", "slides").
        let orderedMatchers: [(PeerArtifactKind, String)] = [
            (
                .interactiveExplainer,
                #"\b(?:interactive\s+(?:explainer|model|simulat(?:or|ion)|diagram|calculator|sandbox|workbench)|explorable\s+explanation|live\s+(?:model|simulat(?:or|ion))|what[- ]if\s+simulat(?:or|ion))\b"#
            ),
            (
                .knowledgeMap,
                #"\b(?:knowledge\s+map|concept\s+map|prerequisite\s+(?:graph|map|tree)|dependency\s+graph|causal\s+(?:map|graph)|argument\s+map|mind\s*map)\b"#
            ),
            (
                .practiceExam,
                #"\b(?:practice\s+(?:exam|test)|mock\s+(?:exam|test)|timed\s+(?:exam|quiz|test)|midterm\s+(?:exam|practice)|final\s+exam\s+practice|diagnostic\s+(?:exam|test))\b"#
            ),
            (
                .decisionMatrix,
                #"\b(?:decision\s+matrix|weighted\s+matrix|trade[- ]?off\s+(?:matrix|workbench|table)|vendor\s+(?:matrix|scorecard)|pros?\s+and\s+cons?\s+matrix|comparison\s+scorecard)\b"#
            ),
            (
                .studyDeck,
                #"\b(?:study\s+deck|flash\s*card\s*deck|flash\s*cards?|quiz\s+deck|drill\s+(?:cards?|deck)|cloze\s+cards?|spaced[- ]repetition|active[- ]recall|quiz\s+me)\b"#
            ),
            (
                .parallaxStory,
                #"\b(?:parallax\s+story|2\.5d\s+(?:parallax\s+)?story|interactive\s+story|scroll\s+story|visual\s+story)\b"#
            ),
            (
                .tutorial,
                #"\b(?:tutorials?|study\s+guide|worked\s+(?:solutions?|guide)|step[- ]by[- ]step\s+(?:guide|walkthrough)|walkthrough|tutor\s+(?:me|this|these))\b"#
            ),
            (
                .slides,
                #"\b(?:google\s+slides?|slide\s*decks?|slides?\s+deck|pitch\s+deck|keynote\s+deck|presentation\s+deck|presentations?|power\s*point|pptx|(?:\d+|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty)\s*-?\s*slides?|slides?|decks?)\b"#
            ),
            (
                .googleSheet,
                #"\b(?:google\s+sheets?|spreadsheets?|workbooks?|excel(?:\s+sheet)?|sheets?)\b"#
            ),
            (
                .googleDoc,
                #"\b(?:google\s+docs?|google\s+documents?|document\s+studio|docx|executive\s+memo|prd\b|technical\s+rfc|rfc\s+doc|meeting\s+brief|lab\s+report|literature\s+review)\b"#
            ),
            (
                .infographic,
                #"\b(?:infographics?|visual\s+posters?|4k\s+posters?|posters?|chart\s+boards?|one[- ]pager\s+visual)\b"#
            ),
            (
                .video,
                #"\b(?:video\s+overviews?|explainer\s+videos?|cinematic\s+videos?|narrated\s+videos?|short\s+films?|videos?|mp4)\b"#
            ),
            (
                .audio,
                #"\b(?:immersive\s+(?:podcast|audio|show)|two[- ]host\s+podcast|podcasts?|audiobooks?|audio\s+(?:overview|briefing|summary)|narrate|read\s+aloud)\b"#
            ),
            (
                .whitePaper,
                #"\b(?:white\s*papers?|research\s+reports?|executive\s+reports?|deep[- ]dive\s+reports?|illustrated\s+reports?|full\s+reports?|reports?|papers?)\b"#
            ),
        ]

        let ns = s as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        var claimedSpans: [NSRange] = []
        var accepted: [(kind: PeerArtifactKind, location: Int, priority: Int)] = []

        func overlapsClaimed(_ range: NSRange) -> Bool {
            claimedSpans.contains { existing in
                NSIntersectionRange(existing, range).length > 0
            }
        }

        for (priority, entry) in orderedMatchers.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: entry.1, options: [.caseInsensitive]) else {
                continue
            }
            let matches = regex.matches(in: s, options: [], range: fullRange)
            for match in matches {
                let r = match.range
                guard r.length > 0, !overlapsClaimed(r) else { continue }
                claimedSpans.append(r)
                accepted.append((entry.0, r.location, priority))
                break // one match per artifact kind is enough
            }
        }

        accepted.sort { lhs, rhs in
            if lhs.location != rhs.location { return lhs.location < rhs.location }
            return lhs.priority < rhs.priority
        }

        var seen = Set<PeerArtifactKind>()
        var ordered: [PeerArtifactKind] = []
        for item in accepted {
            if seen.insert(item.kind).inserted {
                ordered.append(item.kind)
                if ordered.count >= CaptureAttachmentPlan.maxArtifacts { break }
            }
        }
        return ordered
    }

    private static func parseSlideCount(from text: String) -> Int? {
        // Numeric: "10 slides", "10-slide deck", "8 executive slides", "12 slide presentation"
        if let regex = try? NSRegularExpression(
            pattern: #"\b(\d{1,2})\s*(?:-\s*|\s+(?:[a-z]+\s+)?)?slides?\b"#,
            options: [.caseInsensitive]
        ) {
            let ns = text as NSString
            if let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
               let num = Int(ns.substring(with: match.range(at: 1))) {
                return min(30, max(5, num))
            }
        }
        // Spelled: "six slides", "ten-slide deck", "six executive slides"
        let words = tokenize(text)
        for i in words.indices where words[i] == "slide" || words[i] == "slides" {
            for lookback in 1...2 where i >= lookback {
                if let num = spelledNumbers[words[i - lookback]] {
                    return min(30, max(5, num))
                }
            }
        }
        return nil
    }

    private static func parseSlideDeckMode(from text: String) -> SlideDeckMode? {
        if text.range(of: #"\bkeynote\b"#, options: .regularExpression) != nil { return .keynote }
        if text.range(of: #"\b(?:executive|exec|board|c-suite)\b"#, options: .regularExpression) != nil { return .executive }
        if text.range(of: #"\b(?:technical|engineering|architecture|deep[- ]dive)\b"#, options: .regularExpression) != nil { return .technical }
        if text.range(of: #"\b(?:strategy|strategic|consulting|pitch)\b"#, options: .regularExpression) != nil { return .strategy }
        return nil
    }

    private static func parseAudioFormat(from text: String) -> AudioProductionFormat? {
        if text.range(of: #"\bimmersive\b"#, options: .regularExpression) != nil { return .immersive }
        if text.range(of: #"\b(?:audiobook|narrate|read\s+aloud)\b"#, options: .regularExpression) != nil { return .audiobook }
        if text.range(of: #"\b(?:podcast|two[- ]host|discussion)\b"#, options: .regularExpression) != nil { return .podcast }
        return .podcast
    }

    private static func parseInfographicOrientation(from text: String) -> InfographicOrientation? {
        if text.range(of: #"\b(?:landscape|widescreen|wide|16:9|horizontal)\b"#, options: .regularExpression) != nil {
            return .landscape
        }
        if text.range(of: #"\b(?:portrait|vertical|3:4|tall)\b"#, options: .regularExpression) != nil {
            return .portrait
        }
        return nil
    }

    private static func parseVideoMode(from text: String) -> VideoProductionMode? {
        if text.range(of: #"\b(?:cinematic|veo|film)\b"#, options: .regularExpression) != nil { return .cinematic }
        if text.range(of: #"\b(?:parallax|2\.5d)\b"#, options: .regularExpression) != nil { return .parallax }
        return nil
    }

    private static func parseVideoAspectRatio(from text: String) -> VideoAspectRatio? {
        if text.range(of: #"\b(?:portrait|vertical|9:16|shorts|reels|tiktok)\b"#, options: .regularExpression) != nil {
            return .portrait
        }
        if text.range(of: #"\b(?:landscape|widescreen|16:9|horizontal)\b"#, options: .regularExpression) != nil {
            return .landscape
        }
        return nil
    }

    private static func parseDocumentTemplate(from text: String) -> DocumentTemplateKind? {
        if text.range(of: #"\b(?:executive\s+memo|exec\s+memo|memo)\b"#, options: .regularExpression) != nil {
            return .executiveMemo
        }
        if text.range(of: #"\b(?:prd|rfc|product\s+requirements|technical\s+spec)\b"#, options: .regularExpression) != nil {
            return .prdRfc
        }
        if text.range(of: #"\b(?:meeting\s+brief|briefing\s+doc)\b"#, options: .regularExpression) != nil {
            return .meetingBrief
        }
        if text.range(of: #"\b(?:lab\s+report|laboratory\s+report)\b"#, options: .regularExpression) != nil {
            return .labReport
        }
        if text.range(of: #"\b(?:literature\s+review|lit\s+review)\b"#, options: .regularExpression) != nil {
            return .literatureReview
        }
        return nil
    }
}

// MARK: - Staged Capture File Attachments

/// A validated file attachment staged in the Capture chat composer before sending.
public struct CaptureStagedAttachment: Identifiable, Sendable, Equatable {
    public static let maxFileBytes: Int = 18 * 1024 * 1024
    public static let maxAudioBytes: Int = 22 * 1024 * 1024
    public static let maxAttachments: Int = 6
    public static let maxInlineTextCharacters: Int = 100_000

    public let id: UUID
    public let kind: UserSourceKind
    public let fileName: String
    public let mimeType: String
    public let data: Data
    public let utf8Text: String?

    public init(
        id: UUID = UUID(),
        kind: UserSourceKind,
        fileName: String,
        mimeType: String,
        data: Data,
        utf8Text: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.mimeType = mimeType
        self.data = data
        self.utf8Text = utf8Text
    }

    public var byteSize: Int { data.count }

    public var formattedByteSize: String {
        Int64(max(0, data.count)).formatted(.byteCount(style: .file))
    }

    /// Deduplication fingerprint based on normalized filename + exact byte length.
    public var dedupeKey: String {
        "\(fileName.lowercased())::\(data.count)"
    }

    /// Encodes this staged attachment into the payload fields expected by `/api/sources/ingest`
    /// and `/api/research/reports/:reportId/sources`.
    public var apiPayload: (kind: UserSourceKind, fileName: String, mimeType: String, dataBase64: String?, text: String?) {
        if (kind == .text || kind == .markdown),
           let text = utf8Text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty,
           text.count <= Self.maxInlineTextCharacters {
            return (kind, fileName, mimeType, nil, text)
        }
        return (kind, fileName, mimeType, data.base64EncodedString(), nil)
    }
}

public enum CaptureAttachmentValidationError: LocalizedError, Equatable, Sendable {
    case directoryNotSupported(fileName: String)
    case unsupportedFileType(fileName: String)
    case emptyFile(fileName: String)
    case fileTooLarge(fileName: String, sizeLabel: String, limitMB: Int)
    case invalidPDF(fileName: String)
    case unreadableFile(fileName: String)

    public var errorDescription: String? {
        switch self {
        case .directoryNotSupported(let name):
            return "“\(name)” is a folder — drop PDFs or files inside it instead."
        case .unsupportedFileType(let name):
            return "“\(name)” isn’t a supported source type. Drop PDF, PPTX, DOCX, image, audio, Markdown, or text files."
        case .emptyFile(let name):
            return "“\(name)” is empty."
        case .fileTooLarge(let name, let sizeLabel, let limitMB):
            return "“\(name)” is too large (\(sizeLabel)). Maximum size is \(limitMB) MB."
        case .invalidPDF(let name):
            return "“\(name)” does not appear to be a valid PDF file."
        case .unreadableFile(let name):
            return "Could not read “\(name)”."
        }
    }
}

/// Pure Foundation loader & validator for files dropped or picked into the Capture chat composer.
public enum CaptureStagedAttachmentLoader {
    public static let pptxMimeType = "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    public static let docxMimeType = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

    private static let pdfMagicPrefix = Data([0x25, 0x50, 0x44, 0x46, 0x2D]) // "%PDF-"

    public static func inferSourceFormat(
        forFileName fileName: String,
        fallbackExtension: String? = nil
    ) -> (kind: UserSourceKind, mimeType: String, isTextBased: Bool)? {
        let rawExt = (fileName as NSString).pathExtension.lowercased()
        let ext = rawExt.isEmpty ? (fallbackExtension?.lowercased() ?? "") : rawExt
        switch ext {
        case "pdf":
            return (.pdf, "application/pdf", false)
        case "pptx":
            return (.pptx, pptxMimeType, false)
        case "docx":
            return (.docx, docxMimeType, false)
        case "m4a", "mp4":
            return (.audio, "audio/mp4", false)
        case "mp3":
            return (.audio, "audio/mpeg", false)
        case "wav", "wave":
            return (.audio, "audio/wav", false)
        case "aac":
            return (.audio, "audio/aac", false)
        case "ogg", "oga":
            return (.audio, "audio/ogg", false)
        case "flac":
            return (.audio, "audio/flac", false)
        case "webm":
            return (.audio, "audio/webm", false)
        case "png":
            return (.image, "image/png", false)
        case "jpg", "jpeg":
            return (.image, "image/jpeg", false)
        case "webp":
            return (.image, "image/webp", false)
        case "heic", "heif":
            return (.image, "image/heic", false)
        case "md", "markdown":
            return (.markdown, "text/markdown", true)
        case "txt", "text", "csv":
            return (.text, "text/plain", true)
        default:
            return nil
        }
    }

    /// Loads and validates a local file URL (handling security-scoped access, macOS file-reference URLs,
    /// and size pre-checks off-main-actor).
    public static func load(
        from url: URL,
        preferredFileName: String? = nil,
        fallbackExtension: String? = nil
    ) throws -> CaptureStagedAttachment {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }

        // Resolve macOS Finder file-reference URLs (`file:///.file/id=...`) to their real path URL
        // so filename and extension inference work reliably on Mac Catalyst.
        let resolvedURL: URL = (url as NSURL).filePathURL ?? url
        let cleanFileName = sanitizedFileName(preferred: preferredFileName, url: resolvedURL, fallbackExtension: fallbackExtension)

        if let values = try? resolvedURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) {
            if values.isDirectory == true {
                throw CaptureAttachmentValidationError.directoryNotSupported(fileName: cleanFileName)
            }
            if let format = inferSourceFormat(forFileName: cleanFileName, fallbackExtension: fallbackExtension),
               let reportedSize = values.fileSize {
                let limit = format.kind == .audio ? CaptureStagedAttachment.maxAudioBytes : CaptureStagedAttachment.maxFileBytes
                let limitMB = format.kind == .audio ? 22 : 18
                if reportedSize > limit {
                    let sizeLabel = Int64(reportedSize).formatted(.byteCount(style: .file))
                    throw CaptureAttachmentValidationError.fileTooLarge(fileName: cleanFileName, sizeLabel: sizeLabel, limitMB: limitMB)
                }
            }
        }

        guard let format = inferSourceFormat(forFileName: cleanFileName, fallbackExtension: fallbackExtension) else {
            throw CaptureAttachmentValidationError.unsupportedFileType(fileName: cleanFileName)
        }

        let data: Data
        do {
            data = try Data(contentsOf: resolvedURL)
        } catch {
            throw CaptureAttachmentValidationError.unreadableFile(fileName: cleanFileName)
        }

        return try build(
            data: data,
            fileName: cleanFileName,
            kind: format.kind,
            mimeType: format.mimeType,
            isTextBased: format.isTextBased
        )
    }

    /// Loads one or more staged attachments from a local file URL OR a dropped folder URL.
    /// For regular files, behaves identically to `load(from:)`.
    /// For folders (e.g. dropping a directory of lecture PDFs from Finder/Files), enumerates
    /// supported non-hidden files in deterministic path order up to `maxCount`.
    public static func loadMany(
        from url: URL,
        preferredFileName: String? = nil,
        fallbackExtension: String? = nil,
        maxCount: Int = CaptureStagedAttachment.maxAttachments
    ) throws -> [CaptureStagedAttachment] {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let resolvedURL: URL = (url as NSURL).filePathURL ?? url
        let isDir = (try? resolvedURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        guard isDir else {
            return [try load(from: resolvedURL, preferredFileName: preferredFileName, fallbackExtension: fallbackExtension)]
        }

        let folderName = sanitizedFileName(preferred: preferredFileName, url: resolvedURL, fallbackExtension: nil)
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: resolvedURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw CaptureAttachmentValidationError.directoryNotSupported(fileName: folderName)
        }

        var candidateURLs: [URL] = []
        while let entry = enumerator.nextObject() as? URL {
            let vals = try? entry.resourceValues(forKeys: [.isRegularFileKey])
            guard vals?.isRegularFile == true else { continue }
            if inferSourceFormat(forFileName: entry.lastPathComponent, fallbackExtension: nil) != nil {
                candidateURLs.append(entry)
            }
        }
        candidateURLs.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        guard !candidateURLs.isEmpty else {
            throw CaptureAttachmentValidationError.directoryNotSupported(fileName: folderName)
        }

        let limit = max(1, maxCount)
        var loaded: [CaptureStagedAttachment] = []
        var firstError: Error?
        for fileURL in candidateURLs where loaded.count < limit {
            do {
                loaded.append(try load(from: fileURL, preferredFileName: nil, fallbackExtension: nil))
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if !loaded.isEmpty {
            return loaded
        }
        throw firstError ?? CaptureAttachmentValidationError.directoryNotSupported(fileName: folderName)
    }

    /// Validates raw bytes into a `CaptureStagedAttachment`.
    public static func build(
        data: Data,
        fileName: String,
        kind: UserSourceKind,
        mimeType: String,
        isTextBased: Bool
    ) throws -> CaptureStagedAttachment {
        guard !data.isEmpty else {
            throw CaptureAttachmentValidationError.emptyFile(fileName: fileName)
        }
        let limit = kind == .audio ? CaptureStagedAttachment.maxAudioBytes : CaptureStagedAttachment.maxFileBytes
        let limitMB = kind == .audio ? 22 : 18
        if data.count > limit {
            let sizeLabel = Int64(data.count).formatted(.byteCount(style: .file))
            throw CaptureAttachmentValidationError.fileTooLarge(fileName: fileName, sizeLabel: sizeLabel, limitMB: limitMB)
        }
        if kind == .pdf {
            guard data.count >= pdfMagicPrefix.count && data.prefix(pdfMagicPrefix.count) == pdfMagicPrefix else {
                throw CaptureAttachmentValidationError.invalidPDF(fileName: fileName)
            }
        }
        let decodedText: String? = isTextBased ? String(data: data, encoding: .utf8) : nil
        return CaptureStagedAttachment(
            kind: kind,
            fileName: fileName,
            mimeType: mimeType,
            data: data,
            utf8Text: decodedText
        )
    }

    /// Appends incoming attachments into `existing`, skipping duplicates and capping at `maxAttachments`.
    public static func merge(
        existing: [CaptureStagedAttachment],
        incoming: [CaptureStagedAttachment],
        maxCount: Int = CaptureStagedAttachment.maxAttachments
    ) -> (merged: [CaptureStagedAttachment], addedCount: Int, skippedDuplicates: Int, droppedForCap: Int) {
        var result = existing
        var seen = Set(existing.map(\.dedupeKey))
        var added = 0
        var duplicates = 0
        var dropped = 0
        for item in incoming {
            if !seen.insert(item.dedupeKey).inserted {
                duplicates += 1
                continue
            }
            if result.count >= maxCount {
                dropped += 1
                continue
            }
            result.append(item)
            added += 1
        }
        return (result, added, duplicates, dropped)
    }

    private static func sanitizedFileName(preferred: String?, url: URL, fallbackExtension: String?) -> String {
        let baseRaw: String = {
            if let preferred = preferred?.trimmingCharacters(in: .whitespacesAndNewlines), !preferred.isEmpty {
                return (preferred as NSString).lastPathComponent
            }
            return url.lastPathComponent
        }()
        let cleaned = baseRaw
            .replacingOccurrences(of: #"[\u0000-\u001F\u007F<>:"/\\|?*]"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = cleaned.isEmpty ? "document" : cleaned
        let urlExt = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = (candidate as NSString).pathExtension.isEmpty
            ? (!urlExt.isEmpty ? urlExt : (fallbackExtension ?? ""))
            : ""
        if !ext.isEmpty {
            return "\(candidate).\(ext)"
        }
        return candidate
    }
}
