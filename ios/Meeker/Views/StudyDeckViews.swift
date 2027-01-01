import AVFoundation
import MeekerCore
import SwiftUI
import UIKit

private struct StudyDeckExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Presentation Model

struct StudyDeckPresentation: Identifiable, Sendable, Hashable {
    let reportId: String
    let variantId: String?
    let title: String

    var id: String { "\(reportId)::\(variantId ?? "active")" }

    init(reportId: String, variantId: String? = nil, title: String) {
        self.reportId = reportId
        self.variantId = variantId
        self.title = title
    }
}

// MARK: - Queue Filter & Visual Tokens

private enum StudyDeckPalette {
    /// Adaptive academic teal: #176D73 in light mode, high-contrast luminous teal in dark mode.
    static let accent = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return traits.accessibilityContrast == .high
                ? UIColor(red: 0.42, green: 0.88, blue: 0.90, alpha: 1)
                : UIColor(red: 0.27, green: 0.78, blue: 0.80, alpha: 1)
        }
        return traits.accessibilityContrast == .high
            ? UIColor(red: 0.05, green: 0.34, blue: 0.36, alpha: 1)
            : UIColor(red: 0.09, green: 0.43, blue: 0.45, alpha: 1)
    })
}

private enum StudyDeckQueueFilter: String, CaseIterable, Identifiable, Sendable {
    case dueNow
    case all
    case missed

    var id: String { rawValue }
}

private enum StudyDeckCardFocusField: Hashable {
    case prompt
    case answer
    case summary
}

private extension StudyCardKind {
    var iconName: String {
        switch self {
        case .qa: return "questionmark.bubble.fill"
        case .cloze: return "text.badge.checkmark"
        case .formula: return "function"
        case .scenario: return "cross.case.fill"
        case .multipleChoice: return "checklist"
        case .occlusion: return "rectangle.dashed.and.paperclip"
        }
    }

    var badgeColor: Color {
        switch self {
        case .qa: return StudyDeckPalette.accent
        case .cloze: return MeekerTheme.amber
        case .formula: return MeekerTheme.cobalt
        case .scenario: return MeekerTheme.coral
        case .multipleChoice: return MeekerTheme.sage
        case .occlusion: return MeekerTheme.cobalt
        }
    }
}

private extension StudyCardRating {
    var tintColor: Color {
        switch self {
        case .again: return MeekerTheme.coral
        case .hard: return MeekerTheme.amber
        case .good: return StudyDeckPalette.accent
        case .easy: return MeekerTheme.cobalt
        }
    }

    var shortcutDigit: KeyEquivalent {
        switch self {
        case .again: return "1"
        case .hard: return "2"
        case .good: return "3"
        case .easy: return "4"
        }
    }

    var shortcutLabel: String {
        switch self {
        case .again: return "1"
        case .hard: return "2"
        case .good: return "3"
        case .easy: return "4"
        }
    }
}

// MARK: - Chemistry (\ce{...}) & MathML Preprocessor

/// Lightweight deterministic converter expanding mhchem `\ce{...}` into standard MathML-ready LaTeX
/// so `MathAwareText` and `MathDisplayBlockView` render upright chemical formulas, subscripts,
/// ionic charges, phase states, and equilibrium arrows cleanly with zero JavaScript.
private enum StudyDeckMathFormatter {
    private static let mathTokenRegex = try? NSRegularExpression(
        pattern: #"\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|(?<!\\)\$(?:\\\$|[^$\n])+?(?<!\\)\$"#
    )

    static func containsMathOrChemistry(_ raw: String) -> Bool {
        if raw.contains("\\ce{") { return true }
        return MathMLRenderer.containsRenderableMath(raw)
    }

    /// Expands all `\ce{...}` blocks inside a pure LaTeX math string (such as `frontLatex` / `backLatex`).
    static func expandChemistryInLatex(_ raw: String) -> String {
        guard raw.contains("\\ce{") else { return raw }
        return replaceCeBlocks(in: raw, wrapInInlineDollars: false)
    }

    /// Expands `\ce{...}` inside prose — keeping blocks already inside math delimiters unwrapped,
    /// and wrapping bare `\ce{...}` in `$...$` so `MathAwareText` upgrades to native MathML Core.
    static func prepareProse(_ raw: String) -> String {
        guard raw.contains("\\ce{") else { return raw }
        guard let regex = mathTokenRegex else {
            return replaceCeBlocks(in: raw, wrapInInlineDollars: true)
        }
        let ns = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return replaceCeBlocks(in: raw, wrapInInlineDollars: true)
        }

        var out = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                let proseChunk = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                out += replaceCeBlocks(in: proseChunk, wrapInInlineDollars: true)
            }
            let mathChunk = ns.substring(with: match.range)
            out += replaceCeBlocks(in: mathChunk, wrapInInlineDollars: false)
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            let tail = ns.substring(from: cursor)
            out += replaceCeBlocks(in: tail, wrapInInlineDollars: true)
        }
        return out
    }

    private static func replaceCeBlocks(in input: String, wrapInInlineDollars: Bool) -> String {
        guard input.contains("\\ce{") else { return input }
        let chars = Array(input)
        let n = chars.count
        var out = ""
        var i = 0

        while i < n {
            if i + 3 < n,
               chars[i] == "\\",
               chars[i + 1] == "c",
               chars[i + 2] == "e",
               chars[i + 3] == "{" {
                var depth = 0
                var j = i + 3
                while j < n {
                    if chars[j] == "{" {
                        depth += 1
                    } else if chars[j] == "}" {
                        depth -= 1
                        if depth == 0 { break }
                    }
                    j += 1
                }
                let body = String(chars[(i + 4)..<min(j, n)])
                let converted = convertMhchemBody(body)
                if wrapInInlineDollars {
                    out += "$\(converted)$"
                } else {
                    out += converted
                }
                i = j < n ? j + 1 : n
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }

    private static func convertMhchemBody(_ body: String) -> String {
        let chars = Array(body.trimmingCharacters(in: .whitespacesAndNewlines))
        let n = chars.count
        var out = ""
        var i = 0
        var expectCoefficient = true
        var afterSpeciesAtom = false

        func readBraced(from openIndex: Int) -> (content: String, next: Int) {
            var depth = 0
            var k = openIndex
            while k < n {
                if chars[k] == "{" {
                    depth += 1
                } else if chars[k] == "}" {
                    depth -= 1
                    if depth == 0 {
                        let inner = String(chars[(openIndex + 1)..<k])
                        return (inner, k + 1)
                    }
                }
                k += 1
            }
            return (String(chars[min(openIndex + 1, n)..<n]), n)
        }

        func startsWith(_ token: String, at index: Int) -> Bool {
            let t = Array(token)
            guard index + t.count <= n else { return false }
            for offset in 0..<t.count where chars[index + offset] != t[offset] {
                return false
            }
            return true
        }

        while i < n {
            let ch = chars[i]

            if ch == " " || ch == "\t" || ch == "\n" {
                out += " "
                i += 1
                afterSpeciesAtom = false
                continue
            }

            // Reaction arrows
            if startsWith("<=>", at: i) {
                out += " \\text{ ⇌ } "
                i += 3
                expectCoefficient = true
                afterSpeciesAtom = false
                continue
            }
            if startsWith("<->", at: i) {
                out += " \\leftrightarrow "
                i += 3
                expectCoefficient = true
                afterSpeciesAtom = false
                continue
            }
            if startsWith("->", at: i) {
                out += " \\rightarrow "
                i += 2
                expectCoefficient = true
                afterSpeciesAtom = false
                continue
            }
            if startsWith("<-", at: i) {
                out += " \\leftarrow "
                i += 2
                expectCoefficient = true
                afterSpeciesAtom = false
                continue
            }

            // Hydrate dot (e.g., CuSO4 . 5H2O or CuSO4*5H2O)
            if ch == "*" || (ch == "." && (i == 0 || !chars[i - 1].isNumber)) {
                out += " \\cdot "
                i += 1
                expectCoefficient = true
                afterSpeciesAtom = false
                continue
            }

            // Phase states (aq), (s), (l), (g)
            if ch == "(" {
                var matchedState = false
                for state in ["(aq)", "(s)", "(l)", "(g)"] where startsWith(state, at: i) {
                    out += "\\text{\(state)}"
                    i += state.count
                    expectCoefficient = false
                    afterSpeciesAtom = false
                    matchedState = true
                    break
                }
                if matchedState { continue }
            }

            // Explicit superscript charge / exponent: ^{2-}, ^2-, ^+, ^-
            if ch == "^" {
                if i + 1 < n && chars[i + 1] == "{" {
                    let br = readBraced(from: i + 1)
                    out += "^{\(br.content)}"
                    i = br.next
                } else {
                    var j = i + 1
                    while j < n && chars[j].isNumber { j += 1 }
                    if j < n && (chars[j] == "+" || chars[j] == "-") { j += 1 }
                    if j > i + 1 {
                        out += "^{\(String(chars[(i + 1)..<j]))}"
                        i = j
                    } else {
                        out += "^"
                        i += 1
                    }
                }
                expectCoefficient = false
                afterSpeciesAtom = false
                continue
            }

            // Explicit subscript _{...} or _2
            if ch == "_" {
                if i + 1 < n && chars[i + 1] == "{" {
                    let br = readBraced(from: i + 1)
                    out += "_{\(br.content)}"
                    i = br.next
                } else if i + 1 < n {
                    out += "_{\(chars[i + 1])}"
                    i += 2
                } else {
                    i += 1
                }
                expectCoefficient = false
                afterSpeciesAtom = true
                continue
            }

            // Trailing ionic charge +/- directly attached to a species (NH4+, OH-, H+, Cl-)
            if (ch == "+" || ch == "-") && afterSpeciesAtom {
                let nextCh: Character? = (i + 1 < n) ? chars[i + 1] : nil
                if nextCh == nil || nextCh == " " || nextCh == "," || nextCh == ";" || nextCh == ")" || nextCh == "]" {
                    out += "^{\(ch)}"
                    i += 1
                    afterSpeciesAtom = false
                    continue
                }
            }

            // Standalone reaction operator +
            if ch == "+" {
                out += " + "
                i += 1
                expectCoefficient = true
                afterSpeciesAtom = false
                continue
            }

            // Leading stoichiometric coefficient (e.g., 2 H2O or 2H2O)
            if expectCoefficient && ch.isNumber {
                var j = i
                while j < n && (chars[j].isNumber || chars[j] == "." || chars[j] == "/") { j += 1 }
                let coeff = String(chars[i..<j])
                i = j
                while i < n && chars[i] == " " { i += 1 }
                out += "\(coeff)\\,"
                expectCoefficient = false
                afterSpeciesAtom = false
                continue
            }

            // Element symbols (upright roman)
            if ch.isUppercase && ch.isASCII {
                var j = i
                while j < n && chars[j].isLetter && chars[j].isASCII { j += 1 }
                let elemRun = String(chars[i..<j])
                out += "\\mathrm{\(elemRun)}"
                i = j
                expectCoefficient = false
                afterSpeciesAtom = true
                continue
            }

            // Subscript digits immediately following an element or closing bracket
            if afterSpeciesAtom && ch.isNumber {
                var j = i
                while j < n && chars[j].isNumber { j += 1 }
                out += "_{\(String(chars[i..<j]))}"
                i = j
                expectCoefficient = false
                afterSpeciesAtom = true
                continue
            }

            if ch == "(" || ch == "[" {
                out.append(ch)
                i += 1
                expectCoefficient = false
                afterSpeciesAtom = false
                continue
            }
            if ch == ")" || ch == "]" {
                out.append(ch)
                i += 1
                expectCoefficient = false
                afterSpeciesAtom = true
                continue
            }

            out.append(ch)
            i += 1
            expectCoefficient = false
        }

        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Cloze Blank Parser & Renderer

private enum StudyDeckClozeSegment: Hashable, Sendable {
    case text(String)
    case blank(answer: String?)
}

private enum StudyDeckClozeParser {
    // Matches {{c1::answer}}, {{answer}}, [...], or 3+ consecutive underscores (___)
    private static let tokenRegex = try? NSRegularExpression(
        pattern: #"\{\{(?:c\d+::)?([\s\S]+?)\}\}|\[\.\.\.\]|_{3,}"#
    )

    static func parse(front: String, back: String) -> (segments: [StudyDeckClozeSegment], hasInlineBlanks: Bool, allFilledText: String?) {
        guard let regex = tokenRegex else {
            return ([.text(front)], false, nil)
        }
        let ns = front as NSString
        let matches = regex.matches(in: front, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return ([.text(front)], false, nil)
        }

        let trimmedBack = back.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateBackParts: [String] = {
            if matches.count == 1, !trimmedBack.isEmpty, !trimmedBack.contains("\n"), trimmedBack.count <= 140 {
                return [trimmedBack]
            }
            let semiSplit = trimmedBack
                .split(separator: ";")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if semiSplit.count == matches.count {
                return semiSplit
            }
            return []
        }()

        var segments: [StudyDeckClozeSegment] = []
        var cursor = 0
        var blankIndex = 0
        var filledBuilder = ""

        for match in matches {
            if match.range.location > cursor {
                let textPart = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                segments.append(.text(textPart))
                filledBuilder += textPart
            }

            let capturedAnswer: String?
            if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
                let inner = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                capturedAnswer = inner.isEmpty ? nil : inner
            } else if blankIndex < candidateBackParts.count {
                capturedAnswer = candidateBackParts[blankIndex]
            } else {
                capturedAnswer = nil
            }

            segments.append(.blank(answer: capturedAnswer))
            filledBuilder += capturedAnswer ?? "[...]"
            blankIndex += 1
            cursor = match.range.location + match.range.length
        }

        if cursor < ns.length {
            let tail = ns.substring(from: cursor)
            segments.append(.text(tail))
            filledBuilder += tail
        }

        return (segments, true, filledBuilder)
    }

    static func buildAttributedString(
        segments: [StudyDeckClozeSegment],
        revealed: Bool,
        accentColor: Color
    ) -> AttributedString {
        var result = AttributedString()
        for segment in segments {
            switch segment {
            case .text(let chunk):
                result += AttributedString(chunk)
            case .blank(let answer):
                if revealed, let answer, !answer.isEmpty {
                    var filled = AttributedString(" \(answer) ")
                    filled.font = .title3.weight(.bold)
                    filled.foregroundColor = accentColor
                    filled.backgroundColor = accentColor.opacity(0.14)
                    result += filled
                } else {
                    var placeholder = AttributedString(" [ ··· ] ")
                    placeholder.font = .title3.weight(.bold)
                    placeholder.foregroundColor = accentColor
                    placeholder.backgroundColor = accentColor.opacity(0.12)
                    result += placeholder
                }
            }
        }
        return result
    }

    static func buildMathSafeString(segments: [StudyDeckClozeSegment], revealed: Bool) -> String {
        segments.map { seg in
            switch seg {
            case .text(let chunk):
                return chunk
            case .blank(let answer):
                if revealed, let answer, !answer.isEmpty {
                    if StudyDeckMathFormatter.containsMathOrChemistry(answer) {
                        return " \(answer) "
                    }
                    return "**\(answer)**"
                }
                return "[ ___ ]"
            }
        }.joined()
    }
}

// MARK: - Math / Chemistry Adaptive Text View

private struct StudyDeckRichText: View {
    let text: String
    var font: Font = .body
    var fontSizePt: CGFloat = 17
    var lineSpacing: CGFloat = 3

    private var prepared: String {
        StudyDeckMathFormatter.prepareProse(text)
    }

    var body: some View {
        if StudyDeckMathFormatter.containsMathOrChemistry(text) {
            MathAwareText(
                text: prepared,
                font: font,
                fontSizePt: fontSizePt,
                lineSpacing: lineSpacing
            )
        } else {
            Text(verbatim: text)
                .font(font)
                .lineSpacing(lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

// MARK: - Native Spaced-Repetition Study Deck Player Sheet

struct StudyDeckPlayerSheet: View {
    let reportId: String
    let variantId: String?
    let initialTitle: String

    @Environment(MeekerAppModel.self) private var model: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var isLoading = true
    @State private var loadError: String?
    @State private var variant: StudyDeckVariant?
    @State private var allCards: [StudyCardItem] = []

    @State private var queueFilter: StudyDeckQueueFilter = .dueNow
    @State private var queueCardIds: [String] = []
    @State private var currentIndex: Int = 0

    // Session & Round Analytics
    @State private var roundReviewedTotal: Int = 0
    @State private var roundRememberedCount: Int = 0
    @State private var roundMissedIds: Set<String> = []
    @State private var sessionMissedIds: Set<String> = []
    @State private var requeuedCardIds: Set<String> = []
    @State private var referenceDate: Date = Date()

    // Active Card State
    @State private var isRevealed = false
    @State private var showHint = false
    @State private var selectedChoiceIndex: Int?
    @State private var revealedMaskIds: Set<String> = []
    @State private var handsFreeVoiceEnabled = false
    @State private var speechSynthesizer = AVSpeechSynthesizer()
    @State private var showChemistryReference = false
    @State private var exportFile: StudyDeckExportFile?
    @State private var isExportingDeck = false

    // Sync & Share Feedback
    @State private var syncErrorToast: String?
    @State private var syncToastDismissTask: Task<Void, Never>?
    @State private var resolvedDeckShareURL: URL?
    @State private var isPreparingShareURL = false
    @State private var copiedShareLink = false

    @AccessibilityFocusState private var cardFocus: StudyDeckCardFocusField?

    init(
        reportId: String,
        variantId: String? = nil,
        initialTitle: String
    ) {
        self.reportId = reportId
        self.variantId = variantId
        self.initialTitle = initialTitle
    }

    init(presentation: StudyDeckPresentation) {
        self.init(
            reportId: presentation.reportId,
            variantId: presentation.variantId,
            initialTitle: presentation.title
        )
    }

    // MARK: Derived Properties

    private var accentColor: Color {
        StudyDeckPalette.accent
    }

    private var deckTitle: String {
        let candidate = variant?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return candidate.isEmpty ? initialTitle : candidate
    }

    private var activeSubject: TutorialSubject {
        variant?.parsedSubject ?? .auto
    }

    private var subjectBadgeLabel: String {
        if let subtitle = variant?.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           let courseCode = Self.extractShortCourseCode(from: subtitle) {
            return courseCode
        }
        return activeSubject.shortName
    }

    private var activeProtocolStandard: String? {
        if let cardProto = currentCard?.protocolStandard?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cardProto.isEmpty {
            return cardProto
        }
        if let deckProto = variant?.protocolStandard?.trimmingCharacters(in: .whitespacesAndNewlines),
           !deckProto.isEmpty {
            return deckProto
        }
        return nil
    }

    private var cardsById: [String: StudyCardItem] {
        Dictionary(uniqueKeysWithValues: allCards.map { ($0.id, $0) })
    }

    private var dueCards: [StudyCardItem] {
        allCards.filter { $0.progress.isDue(asOf: referenceDate) }
    }

    private var missedCards: [StudyCardItem] {
        allCards.filter { card in
            sessionMissedIds.contains(card.id) || card.progress.lastRating == .again
        }
    }

    private var masteredCount: Int {
        allCards.filter { Self.isMastered($0.progress) }.count
    }

    private var currentCard: StudyCardItem? {
        guard currentIndex < queueCardIds.count else { return nil }
        return cardsById[queueCardIds[currentIndex]]
    }

    private var isRoundComplete: Bool {
        !queueCardIds.isEmpty && currentIndex >= queueCardIds.count
    }

    private var progressFraction: Double {
        guard !queueCardIds.isEmpty else { return 0 }
        return min(1, max(0, Double(currentIndex) / Double(queueCardIds.count)))
    }

    private var accuracyPercent: Int {
        guard roundReviewedTotal > 0 else { return 100 }
        return Int(((Double(roundRememberedCount) / Double(roundReviewedTotal)) * 100).rounded())
    }

    private var existingStudentDeckURL: URL? {
        if let resolvedDeckShareURL { return resolvedDeckShareURL }
        guard let report = model?.whitePaperReports[reportId],
              let rawShare = report.shareUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawShare.isEmpty else {
            return nil
        }
        if let expires = report.shareExpiresAt,
           let parsed = DateFormatting.parseISO(expires),
           parsed <= Date() {
            return nil
        }
        let base = rawShare.hasSuffix("/") ? String(rawShare.dropLast()) : rawShare
        return URL(string: "\(base)/deck")
    }

    // MARK: Body

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                MeekerTheme.canvas.ignoresSafeArea()

                Group {
                    if isLoading {
                        loadingView
                    } else if let loadError {
                        errorView(message: loadError)
                    } else if allCards.isEmpty {
                        emptyDeckView
                    } else {
                        playerContent
                    }
                }

                if let syncErrorToast {
                    syncToastBanner(syncErrorToast)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .zIndex(10)
                }
            }
            .navigationTitle(deckTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: 10) {
                        if activeSubject == .chemistry || activeSubject == .stem {
                            Button {
                                MeekerHaptics.lightTap()
                                showChemistryReference = true
                            } label: {
                                Image(systemName: "flask.fill")
                                    .foregroundStyle(TutorialStudioPalette.teal)
                            }
                            .accessibilityLabel("Chemistry Quick Reference")
                        }
                        Button {
                            MeekerHaptics.lightTap()
                            handsFreeVoiceEnabled.toggle()
                            if handsFreeVoiceEnabled, let card = currentCard {
                                speakCardText(isRevealed ? card.back : card.front)
                            } else {
                                speechSynthesizer.stopSpeaking(at: .immediate)
                            }
                        } label: {
                            Image(systemName: handsFreeVoiceEnabled ? "speaker.wave.2.fill" : "speaker.slash")
                                .foregroundStyle(handsFreeVoiceEnabled ? accentColor : .secondary)
                        }
                        .accessibilityLabel(handsFreeVoiceEnabled ? "Disable Voice Quiz" : "Enable Hands-Free Voice Quiz")

                        Menu {
                            Button {
                                Task { await exportDeckFile(format: "apkg") }
                            } label: {
                                Label("Export Anki Deck (.apkg)", systemImage: "square.and.arrow.down")
                            }
                            Button {
                                Task { await exportDeckFile(format: "csv") }
                            } label: {
                                Label("Export CSV (Quizlet / Sheets)", systemImage: "tablecells")
                            }
                        } label: {
                            if isExportingDeck {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.down.doc")
                            }
                        }
                        .disabled(isExportingDeck || allCards.isEmpty)
                        .accessibilityLabel("Export Study Deck")

                        toolbarShareControl
                    }
                }
            }
            .sheet(item: $exportFile) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showChemistryReference) {
                ChemistryReferenceSheet()
            }
            .onChange(of: currentIndex) { _, _ in
                revealedMaskIds = []
                if handsFreeVoiceEnabled, let card = currentCard {
                    speakCardText(card.front)
                }
            }
            .onChange(of: isRevealed) { _, revealed in
                if revealed && handsFreeVoiceEnabled, let card = currentCard {
                    speakCardText(card.back)
                }
            }
            .task(id: "\(reportId)::\(variantId ?? "active")") {
                await loadDeck()
            }
            .onDisappear {
                syncToastDismissTask?.cancel()
                speechSynthesizer.stopSpeaking(at: .immediate)
            }
        }
        .macSpaciousSheetSizing()
    }

    // MARK: - Toolbar Share Control

    @ViewBuilder
    private var toolbarShareControl: some View {
        if let shareURL = existingStudentDeckURL {
            ShareLink(
                item: shareURL,
                subject: Text(deckTitle),
                message: Text("Study flashcards for \(deckTitle)")
            ) {
                Label("Share Student Deck", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("studyDeck.shareLink")
        } else if !isLoading && !allCards.isEmpty {
            Button {
                Task { await prepareAndCopyStudentDeckLink() }
            } label: {
                if isPreparingShareURL {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Share Student Deck", systemImage: "square.and.arrow.up")
                }
            }
            .disabled(isPreparingShareURL || model == nil)
            .accessibilityIdentifier("studyDeck.createShareLink")
        }
    }

    // MARK: - Loading & Error States

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(accentColor)
            Text("Loading study deck…")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorView(message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 38))
                .foregroundStyle(MeekerTheme.amber)
                .accessibilityHidden(true)
            Text("Couldn’t load study deck")
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Button {
                Task { await loadDeck() }
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 11)
                    .background(accentColor, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .higTouchTarget(minWidth: nil)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyDeckView: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.on.rectangle.angled")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No cards in this deck yet")
                .font(.headline)
            Text("Generate a Study Deck from your project sources to start spaced-repetition practice.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Main Player Layout

    private var playerContent: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                topMetaAndProgressBar
                queueFilterStrip
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)

            Divider().opacity(0.45)

            ScrollView {
                VStack(spacing: 18) {
                    if let card = currentCard {
                        activeCardView(card)
                            .id("\(card.id)::\(currentIndex)")
                    } else if isRoundComplete {
                        roundCompleteSummaryView
                    } else {
                        filteredQueueEmptyView
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 28)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let card = currentCard {
                bottomActionBar(for: card)
            }
        }
    }

    // MARK: - Top Progress & Metadata Header

    private var topMetaAndProgressBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            MeekerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                PillBadge(
                    subjectBadgeLabel,
                    systemImage: activeSubject.iconName,
                    color: accentColor
                )

                if let proto = activeProtocolStandard {
                    PillBadge(
                        proto,
                        systemImage: "checkmark.shield.fill",
                        color: MeekerTheme.coral
                    )
                }

                PillBadge(
                    "\(masteredCount) mastered",
                    systemImage: "checkmark.seal.fill",
                    color: MeekerTheme.sage,
                    monospacedDigits: true
                )
            }

            HStack(spacing: 10) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(MeekerTheme.field)
                        Capsule()
                            .fill(accentColor)
                            .frame(width: max(progressFraction > 0 ? 8 : 0, proxy.size.width * progressFraction))
                            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: progressFraction)
                    }
                }
                .frame(height: 7)
                .accessibilityHidden(true)

                let total = queueCardIds.count
                let completed = min(currentIndex, total)
                Text("\(completed)/\(total)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .numericTransition(value: completed, reduceMotion: reduceMotion)
                    .accessibilityLabel("\(completed) of \(total) cards reviewed")
            }
        }
    }

    // MARK: - Queue Filter Pills

    private var queueFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill(
                    filter: .dueNow,
                    title: "Due Now",
                    count: dueCards.count,
                    systemImage: "clock.badge.exclamationmark"
                )
                filterPill(
                    filter: .all,
                    title: "All Cards",
                    count: allCards.count,
                    systemImage: "rectangle.stack"
                )
                filterPill(
                    filter: .missed,
                    title: "Missed",
                    count: missedCards.count,
                    systemImage: "arrow.counterclockwise"
                )
            }
        }
    }

    private func filterPill(
        filter: StudyDeckQueueFilter,
        title: String,
        count: Int,
        systemImage: String
    ) -> some View {
        let selected = queueFilter == filter
        return Button {
            guard queueFilter != filter else { return }
            MeekerHaptics.lightTap()
            switchQueue(to: filter)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                Text("\(title) (\(count))")
                    .font(.caption.weight(.semibold).monospacedDigit())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                selected ? accentColor : MeekerTheme.field,
                in: Capsule()
            )
            .foregroundStyle(selected ? .white : .primary)
            .overlay {
                if !selected {
                    Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
            }
            .higTouchTarget(minWidth: nil, minHeight: 36)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("studyDeck.filter.\(filter.rawValue)")
    }

    // MARK: - Active Flashcard Surface

    private func activeCardView(_ card: StudyCardItem) -> some View {
        let isRetry = requeuedCardIds.contains(card.id)
        let cardShape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        return VStack(alignment: .leading, spacing: 18) {
            // Card kind + topic tag + retry indicator
            MeekerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                PillBadge(
                    card.kind.badgeLabel,
                    systemImage: card.kind.iconName,
                    color: card.kind.badgeColor
                )

                if let tag = card.tag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
                    Text(tag)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(MeekerTheme.field, in: Capsule())
                }

                if isRetry {
                    PillBadge(
                        "Retry",
                        systemImage: "arrow.counterclockwise",
                        color: MeekerTheme.coral
                    )
                }
            }

            // Front prompt
            frontPromptSection(for: card)
                .accessibilityFocused($cardFocus, equals: .prompt)

            // Multiple-choice interactive choices
            if card.kind == .multipleChoice, let choices = card.choices, !choices.isEmpty {
                multipleChoiceSection(card: card, choices: choices)
            }

            // Collapsible hint (before reveal)
            if !isRevealed,
               let hint = card.hint?.trimmingCharacters(in: .whitespacesAndNewlines),
               !hint.isEmpty {
                hintSection(hint)
            }

            // Answer section (pre-warmed when math/chemistry back exists for zero-flash reveal)
            answerSection(for: card)
        }
        .padding(22)
        .frame(maxWidth: .infinity, minHeight: 240, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: cardShape)
        .overlay {
            cardShape
                .strokeBorder(
                    isRevealed ? accentColor.opacity(0.42) : Color.primary.opacity(0.10),
                    lineWidth: isRevealed ? 1.5 : 1
                )
                .allowsHitTesting(false)
        }
        .shadow(color: Color.black.opacity(0.05), radius: 12, y: 4)
        .contentShape(cardShape)
        .onTapGesture {
            if !isRevealed && card.kind != .multipleChoice {
                revealCard()
            }
        }
        .accessibilityIdentifier("studyDeck.activeCard")
    }

    @ViewBuilder
    private func frontPromptSection(for card: StudyCardItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if card.kind == .cloze {
                clozePromptView(for: card)
            } else if card.kind == .occlusion, let masks = card.occlusionMasks, !masks.isEmpty {
                StudyDeckRichText(
                    text: card.front,
                    font: .title3.weight(.semibold),
                    fontSizePt: 19,
                    lineSpacing: 4
                )
                .foregroundStyle(.primary)
                occlusionMasksView(masks: masks)
            } else {
                StudyDeckRichText(
                    text: card.front,
                    font: .title3.weight(.semibold),
                    fontSizePt: 20,
                    lineSpacing: 4
                )
                .foregroundStyle(.primary)
            }

            if let frontLatex = card.frontLatex?.trimmingCharacters(in: .whitespacesAndNewlines),
               !frontLatex.isEmpty {
                MathDisplayBlockView(
                    latex: StudyDeckMathFormatter.expandChemistryInLatex(frontLatex),
                    fontSizePt: 21
                )
            }
        }
    }

    @ViewBuilder
    private func clozePromptView(for card: StudyCardItem) -> some View {
        let parsed = StudyDeckClozeParser.parse(front: card.front, back: card.back)
        if parsed.hasInlineBlanks {
            if StudyDeckMathFormatter.containsMathOrChemistry(card.front)
                || StudyDeckMathFormatter.containsMathOrChemistry(card.back) {
                let rawDisplay = StudyDeckClozeParser.buildMathSafeString(
                    segments: parsed.segments,
                    revealed: isRevealed
                )
                StudyDeckRichText(
                    text: rawDisplay,
                    font: .title3.weight(.semibold),
                    fontSizePt: 20,
                    lineSpacing: 5
                )
            } else {
                Text(
                    StudyDeckClozeParser.buildAttributedString(
                        segments: parsed.segments,
                        revealed: isRevealed,
                        accentColor: accentColor
                    )
                )
                .font(.title3.weight(.semibold))
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            }
        } else {
            StudyDeckRichText(
                text: card.front,
                font: .title3.weight(.semibold),
                fontSizePt: 20,
                lineSpacing: 4
            )
        }
    }

    // MARK: - Multiple Choice Section

    private func multipleChoiceSection(card: StudyCardItem, choices: [String]) -> some View {
        let correctIdx = resolvedCorrectChoiceIndex(for: card, choices: choices)
        let choiceLetters = ["A", "B", "C", "D", "E", "F"]
        let shortcutKeys: [KeyEquivalent] = ["a", "b", "c", "d", "e", "f"]

        return VStack(spacing: 10) {
            ForEach(Array(choices.enumerated()), id: \.offset) { idx, choiceText in
                let letter = idx < choiceLetters.count ? choiceLetters[idx] : "\(idx + 1)"
                let isSelected = selectedChoiceIndex == idx
                let isCorrect = correctIdx == idx
                let showOutcome = isRevealed

                let borderColor: Color = {
                    if !showOutcome { return Color.primary.opacity(0.11) }
                    if isCorrect { return MeekerTheme.sage }
                    if isSelected && !isCorrect { return MeekerTheme.coral }
                    return Color.primary.opacity(0.07)
                }()

                let bgColor: Color = {
                    if !showOutcome { return MeekerTheme.field }
                    if isCorrect { return MeekerTheme.sage.opacity(0.14) }
                    if isSelected && !isCorrect { return MeekerTheme.coral.opacity(0.13) }
                    return MeekerTheme.field.opacity(0.5)
                }()

                let badgeColor: Color = {
                    if !showOutcome { return accentColor }
                    if isCorrect { return MeekerTheme.sage }
                    if isSelected && !isCorrect { return MeekerTheme.coral }
                    return .secondary
                }()

                let choiceButton = Button {
                    selectMultipleChoice(idx, card: card, correctIndex: correctIdx)
                } label: {
                    HStack(alignment: .center, spacing: 12) {
                        Text(letter)
                            .font(.caption.weight(.bold).monospacedDigit())
                            .frame(width: 28, height: 28)
                            .background(badgeColor.opacity(showOutcome && (isCorrect || isSelected) ? 0.22 : 0.14), in: Circle())
                            .foregroundStyle(badgeColor)

                        StudyDeckRichText(
                            text: choiceText,
                            font: .subheadline.weight(showOutcome && isCorrect ? .semibold : .regular),
                            fontSizePt: 16,
                            lineSpacing: 2
                        )
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)

                        Spacer(minLength: 4)

                        if showOutcome && isCorrect {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(MeekerTheme.sage)
                        } else if showOutcome && isSelected && !isCorrect {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(MeekerTheme.coral)
                        }
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(bgColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: showOutcome && (isCorrect || isSelected) ? 1.6 : 1)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isRevealed)
                .accessibilityIdentifier("studyDeck.choice.\(idx)")

                if !isRevealed && idx < shortcutKeys.count {
                    choiceButton.keyboardShortcut(shortcutKeys[idx], modifiers: [])
                } else {
                    choiceButton
                }
            }
        }
    }

    private func resolvedCorrectChoiceIndex(for card: StudyCardItem, choices: [String]) -> Int? {
        if let explicit = card.correctChoiceIndex, choices.indices.contains(explicit) {
            return explicit
        }
        let target = card.back.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return choices.firstIndex { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target }
    }

    private func selectMultipleChoice(_ index: Int, card: StudyCardItem, correctIndex: Int?) {
        guard !isRevealed else { return }
        selectedChoiceIndex = index
        if let correctIndex {
            if index == correctIndex {
                MeekerHaptics.actionApproved()
            } else {
                MeekerHaptics.warning()
            }
        } else {
            MeekerHaptics.lightTap()
        }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            isRevealed = true
        }
        cardFocus = .answer
    }

    // MARK: - Collapsible Hint

    private func hintSection(_ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                MeekerHaptics.lightTap()
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                    showHint.toggle()
                }
            } label: {
                Label(
                    showHint ? "Hide Hint" : "Show Hint",
                    systemImage: showHint ? "lightbulb.fill" : "lightbulb"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(MeekerTheme.amber)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(MeekerTheme.amber.opacity(0.12), in: Capsule())
                .higTouchTarget(minWidth: nil, minHeight: 36)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("h", modifiers: [])
            .accessibilityIdentifier("studyDeck.hintToggle")

            if showHint {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lightbulb.fill")
                        .font(.caption)
                        .foregroundStyle(MeekerTheme.amber)
                        .padding(.top, 3)
                    StudyDeckRichText(
                        text: hint,
                        font: .subheadline,
                        fontSizePt: 15,
                        lineSpacing: 3
                    )
                    .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MeekerTheme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
    }

    // MARK: - Answer & Explanation Section

    @ViewBuilder
    private func answerSection(for card: StudyCardItem) -> some View {
        let trimmedBack = card.back.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBackLatex = card.backLatex?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedExplanation = card.explanation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let backNeedsMathPrewarm = StudyDeckMathFormatter.containsMathOrChemistry(trimmedBack)

        if isRevealed {
            Divider().padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accentColor)
                    Text(card.kind == .multipleChoice ? "Answer & Explanation" : "Answer")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accentColor)
                        .textCase(.uppercase)
                }

                if !trimmedBack.isEmpty {
                    StudyDeckRichText(
                        text: trimmedBack,
                        font: .body.weight(.medium),
                        fontSizePt: 18,
                        lineSpacing: 4
                    )
                    .foregroundStyle(.primary)
                    .accessibilityFocused($cardFocus, equals: .answer)
                    .accessibilityIdentifier("studyDeck.answer")
                }

                if let backLatex = trimmedBackLatex, !backLatex.isEmpty {
                    MathDisplayBlockView(
                        latex: StudyDeckMathFormatter.expandChemistryInLatex(backLatex),
                        fontSizePt: 20
                    )
                }

                if let explanation = trimmedExplanation, !explanation.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Why")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        StudyDeckRichText(
                            text: explanation,
                            font: .subheadline,
                            fontSizePt: 15,
                            lineSpacing: 3
                        )
                        .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(accentColor)
                            .frame(width: 3)
                            .padding(.vertical, 8)
                            .padding(.leading, 4)
                    }
                }
            }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
        } else if backNeedsMathPrewarm {
            // Pre-warm MathML WebView invisibly while reading the front so reveal is instantaneous.
            StudyDeckRichText(
                text: trimmedBack,
                font: .body.weight(.medium),
                fontSizePt: 18,
                lineSpacing: 4
            )
            .opacity(0)
            .frame(maxHeight: 0, alignment: .top)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    // MARK: - Bottom Action / SM-2 Rating Bar

    private func bottomActionBar(for card: StudyCardItem) -> some View {
        VStack(spacing: 0) {
            Divider().opacity(0.5)

            Group {
                if !isRevealed {
                    VStack(spacing: 6) {
                        Button {
                            revealCard()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "eye.fill")
                                    .font(.subheadline.weight(.bold))
                                Text("Show Answer")
                                    .font(.subheadline.weight(.bold))
                                if MeekerPlatform.isMac {
                                    Text("Space")
                                        .font(.caption2.weight(.semibold).monospaced())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(accentColor, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.space, modifiers: [])
                        .accessibilityIdentifier("studyDeck.showAnswer")

                        if card.kind != .multipleChoice {
                            Text("Tap card or press Space to flip")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    sm2RatingButtons(for: card)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private func sm2RatingButtons(for card: StudyCardItem) -> some View {
        let ratings: [StudyCardRating] = [.again, .hard, .good, .easy]

        if dynamicTypeSize.isAccessibilitySize {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                ForEach(ratings) { rating in
                    sm2RatingButton(card: card, rating: rating)
                }
            }
        } else {
            HStack(spacing: 8) {
                ForEach(ratings) { rating in
                    sm2RatingButton(card: card, rating: rating)
                }
            }
        }
    }

    private func sm2RatingButton(card: StudyCardItem, rating: StudyCardRating) -> some View {
        let intervalText = StudyDeckScheduler.nextIntervalLabel(for: card.progress, rating: rating)

        return Button {
            submitRating(rating, for: card)
        } label: {
            VStack(spacing: 3) {
                HStack(spacing: 4) {
                    Text(rating.label)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if MeekerPlatform.isMac {
                        Text(rating.shortcutLabel)
                            .font(.caption2.weight(.semibold).monospaced())
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(rating.tintColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
                Text(intervalText)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(rating.tintColor.opacity(0.9))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .padding(.horizontal, 6)
            .background(rating.tintColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(rating.tintColor.opacity(0.42), lineWidth: 1.2)
            }
            .foregroundStyle(rating.tintColor)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .keyboardShortcut(rating.shortcutDigit, modifiers: [])
        .accessibilityLabel("\(rating.label), next review in \(intervalText)")
        .accessibilityIdentifier("studyDeck.rate.\(rating.rawValue)")
    }

    // MARK: - Filtered Empty Queue View

    private var filteredQueueEmptyView: some View {
        VStack(spacing: 16) {
            Image(systemName: queueFilter == .dueNow ? "checkmark.seal.fill" : "sparkles")
                .font(.system(size: 46))
                .foregroundStyle(queueFilter == .dueNow ? MeekerTheme.sage : accentColor)
                .accessibilityHidden(true)

            Text(queueFilter == .dueNow ? "All Caught Up!" : "No Missed Cards")
                .font(.title2.bold())

            Text(
                queueFilter == .dueNow
                    ? "Every card in this deck is scheduled for later. Great spaced-repetition work."
                    : "You haven’t missed any cards in this session yet."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 340)

            Button {
                MeekerHaptics.lightTap()
                switchQueue(to: .all)
            } label: {
                Label("Drill All Cards (\(allCards.count))", systemImage: "play.fill")
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(accentColor, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .higTouchTarget(minWidth: nil)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    // MARK: - Round Complete Summary View

    private var roundCompleteSummaryView: some View {
        let missedInRoundCount = roundMissedIds.count

        return VStack(spacing: 20) {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(MeekerTheme.sage.opacity(0.14))
                        .frame(width: 74, height: 74)
                    Image(systemName: accuracyPercent >= 80 ? "checkmark.seal.fill" : "sparkles")
                        .font(.system(size: 36))
                        .foregroundStyle(accuracyPercent >= 80 ? MeekerTheme.sage : accentColor)
                }
                .accessibilityHidden(true)

                Text("Round Complete")
                    .font(.title2.bold())
                    .accessibilityFocused($cardFocus, equals: .summary)

                Text("Your spaced-repetition intervals are updated and synced.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                summaryStatTile(
                    title: "Accuracy",
                    value: "\(accuracyPercent)%",
                    tint: accuracyPercent >= 80 ? MeekerTheme.sage : MeekerTheme.amber
                )
                summaryStatTile(
                    title: "Reviewed",
                    value: "\(roundReviewedTotal)",
                    tint: accentColor
                )
                summaryStatTile(
                    title: "Mastered",
                    value: "\(masteredCount)/\(allCards.count)",
                    tint: MeekerTheme.cobalt
                )
            }

            VStack(spacing: 10) {
                if missedInRoundCount > 0 {
                    Button {
                        MeekerHaptics.lightTap()
                        startCustomRound(withCardIds: Array(roundMissedIds), filter: .missed)
                    } label: {
                        Label("Review Missed (\(missedInRoundCount))", systemImage: "arrow.counterclockwise")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(MeekerTheme.coral, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("studyDeck.summary.reviewMissed")
                }

                Button {
                    MeekerHaptics.lightTap()
                    switchQueue(to: .all)
                } label: {
                    Label("Drill All Cards (\(allCards.count))", systemImage: "rectangle.stack.fill")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("studyDeck.summary.drillAll")

                if let shareURL = existingStudentDeckURL {
                    ShareLink(
                        item: shareURL,
                        subject: Text(deckTitle),
                        message: Text("Practice these \(allCards.count) flashcards on Meeker")
                    ) {
                        Label("Share Student Deck Link", systemImage: "link")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("studyDeck.summary.shareLink")
                } else {
                    Button {
                        Task { await prepareAndCopyStudentDeckLink() }
                    } label: {
                        HStack(spacing: 8) {
                            if isPreparingShareURL {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: copiedShareLink ? "checkmark" : "link")
                            }
                            Text(copiedShareLink ? "Student Deck Link Copied!" : "Share Student Deck Link")
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(copiedShareLink ? MeekerTheme.sage : .primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isPreparingShareURL || model == nil)
                    .accessibilityIdentifier("studyDeck.summary.createShareLink")
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .accessibilityIdentifier("studyDeck.roundSummary")
    }

    private func summaryStatTile(title: String, value: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Offline / Sync Error Toast

    private func syncToastBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "icloud.slash")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MeekerTheme.amber)
            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                    syncErrorToast = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .higTouchTarget(minWidth: 28, minHeight: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss sync notice")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(MeekerTheme.amber.opacity(0.4), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }

    // MARK: - Actions & Networking

    @ViewBuilder
    private func occlusionMasksView(masks: [StudyOcclusionMask]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tap masked regions to reveal")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            MeekerFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(Array(masks.enumerated()), id: \.element.id) { idx, mask in
                    let shown = isRevealed || revealedMaskIds.contains(mask.id)
                    Button {
                        MeekerHaptics.lightTap()
                        if revealedMaskIds.contains(mask.id) {
                            revealedMaskIds.remove(mask.id)
                        } else {
                            revealedMaskIds.insert(mask.id)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text("#\(idx + 1)")
                                .font(.caption2.weight(.heavy))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background((shown ? MeekerTheme.sage : accentColor).opacity(0.2), in: Capsule())
                            Text(shown ? mask.label : "Tap to reveal")
                                .font(.caption.weight(.bold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            shown ? MeekerTheme.sage.opacity(0.14) : accentColor.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(shown ? MeekerTheme.sage : accentColor, lineWidth: 1.2)
                        )
                        .foregroundStyle(shown ? MeekerTheme.sage : accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func speakCardText(_ raw: String) {
        let cleaned = ChemistrySpeechFormatter.formatForSpeech(raw)
        guard !cleaned.isEmpty else { return }
        speechSynthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96
        speechSynthesizer.speak(utterance)
    }

    private func exportDeckFile(format: String) async {
        guard let activeModel = model else { return }
        isExportingDeck = true
        defer { isExportingDeck = false }
        do {
            let data = try await activeModel.downloadStudyDeckExport(
                reportId: reportId,
                variantId: variantId ?? variant?.id,
                format: format
            )
            let safeSlug = deckTitle
                .replacingOccurrences(of: "[^A-Za-z0-9_-]+", with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            let ext = format == "apkg" ? "apkg" : "csv"
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(safeSlug.isEmpty ? "study-deck" : safeSlug).\(ext)")
            try data.write(to: url, options: .atomic)
            exportFile = StudyDeckExportFile(url: url)
        } catch {
            syncErrorToast = "Export failed: \(error.localizedDescription)"
        }
    }

    private func loadDeck() async {
        guard let activeModel = model else {
            isLoading = false
            loadError = "App session is unavailable."
            return
        }
        isLoading = true
        loadError = nil
        do {
            let response = try await activeModel.fetchStudyDeckCards(
                reportId: reportId,
                variantId: variantId
            )
            variant = response.variant
            allCards = response.cards
            referenceDate = Date()

            // Seed missed filter with any cards whose latest persisted rating was .again
            sessionMissedIds = Set(
                response.cards
                    .filter { $0.progress.lastRating == .again }
                    .map(\.id)
            )

            let initialFilter: StudyDeckQueueFilter = dueCards.isEmpty && !allCards.isEmpty ? .all : .dueNow
            switchQueue(to: initialFilter)
            isLoading = false
        } catch {
            loadError = error.localizedDescription
            isLoading = false
        }
    }

    private func switchQueue(to filter: StudyDeckQueueFilter) {
        referenceDate = Date()
        queueFilter = filter
        let cards: [StudyCardItem]
        switch filter {
        case .dueNow:
            cards = dueCards
        case .all:
            cards = allCards
        case .missed:
            cards = missedCards
        }
        startCustomRound(withCardIds: cards.map(\.id), filter: filter)
    }

    private func startCustomRound(withCardIds ids: [String], filter: StudyDeckQueueFilter) {
        queueFilter = filter
        queueCardIds = ids
        currentIndex = 0
        roundReviewedTotal = 0
        roundRememberedCount = 0
        roundMissedIds = []
        requeuedCardIds = []
        isRevealed = false
        showHint = false
        selectedChoiceIndex = nil
        cardFocus = ids.isEmpty ? nil : .prompt
    }

    private func revealCard() {
        guard !isRevealed else { return }
        MeekerHaptics.lightTap()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            isRevealed = true
        }
        cardFocus = .answer
    }

    private func submitRating(_ rating: StudyCardRating, for card: StudyCardItem) {
        let now = Date()
        let optimistic = StudyDeckScheduler.nextProgress(from: card.progress, rating: rating, now: now)

        if let idx = allCards.firstIndex(where: { $0.id == card.id }) {
            allCards[idx].progress = optimistic
        }

        // Update local variant counters optimistically
        if var updatedVariant = variant {
            updatedVariant.dueCount = allCards.filter { $0.progress.isDue(asOf: now) }.count
            updatedVariant.masteredCount = allCards.filter { Self.isMastered($0.progress) }.count
            variant = updatedVariant
        }

        roundReviewedTotal += 1
        if rating == .again {
            MeekerHaptics.warning()
            roundMissedIds.insert(card.id)
            sessionMissedIds.insert(card.id)
            requeuedCardIds.insert(card.id)
            // Re-queue at the end of the current drill round so the student masters it before finishing.
            queueCardIds.append(card.id)
        } else {
            MeekerHaptics.lightTap()
            roundRememberedCount += 1
            if rating == .good || rating == .easy {
                sessionMissedIds.remove(card.id)
            }
        }

        let nextIndex = currentIndex + 1
        let completedRound = nextIndex >= queueCardIds.count

        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
            currentIndex = nextIndex
            isRevealed = false
            showHint = false
            selectedChoiceIndex = nil
        }

        if completedRound {
            MeekerHaptics.focusCompleted()
            cardFocus = .summary
        } else {
            cardFocus = .prompt
        }

        // Background sync to cloud without blocking instant flashcard cadence
        guard let activeModel = model else { return }
        let targetReportId = reportId
        let targetVariantId = variant?.id ?? variantId
        let targetCardId = card.id

        Task { @MainActor in
            do {
                let response = try await activeModel.submitStudyCardReview(
                    reportId: targetReportId,
                    variantId: targetVariantId,
                    cardId: targetCardId,
                    rating: rating
                )
                if let idx = allCards.firstIndex(where: { $0.id == response.card.id }) {
                    allCards[idx] = response.card
                }
                variant = response.variant
            } catch {
                showSyncToast("Saved locally — couldn’t sync review right now.")
            }
        }
    }

    private func showSyncToast(_ message: String) {
        syncToastDismissTask?.cancel()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            syncErrorToast = message
        }
        syncToastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                syncErrorToast = nil
            }
        }
    }

    private func prepareAndCopyStudentDeckLink() async {
        guard let activeModel = model, !isPreparingShareURL else { return }
        if let existing = existingStudentDeckURL {
            UIPasteboard.general.string = existing.absoluteString
            MeekerHaptics.actionApproved()
            copiedShareLink = true
            activeModel.showToast("Student Study Deck link copied!")
            return
        }
        guard let report = activeModel.whitePaperReports[reportId] else {
            showSyncToast("Open the project while online to create a student share link.")
            return
        }
        isPreparingShareURL = true
        defer { isPreparingShareURL = false }
        do {
            let link = try await activeModel.createShareLink(for: report, allowStudentSync: true)
            guard let raw = link.shareUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                showSyncToast("Share link was created without a public URL.")
                return
            }
            let base = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
            if let deckURL = URL(string: "\(base)/deck") {
                resolvedDeckShareURL = deckURL
                UIPasteboard.general.string = deckURL.absoluteString
                MeekerHaptics.actionApproved()
                copiedShareLink = true
                activeModel.showToast("Student Study Deck link copied!")
            }
        } catch {
            MeekerHaptics.warning()
            showSyncToast("Couldn’t create share link: \(error.localizedDescription)")
        }
    }

    // MARK: - Static Helpers

    private static func isMastered(_ progress: StudyCardProgress) -> Bool {
        progress.repetitions >= 2 && progress.intervalDays >= 3
    }

    private static func extractShortCourseCode(from subtitle: String) -> String? {
        let pattern = #"\b([A-Z]{2,5}\s?\d{2,4}[A-Z]?)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = subtitle as NSString
        guard let match = regex.firstMatch(in: subtitle, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        let code = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return code.count <= 12 ? code : nil
    }
}
