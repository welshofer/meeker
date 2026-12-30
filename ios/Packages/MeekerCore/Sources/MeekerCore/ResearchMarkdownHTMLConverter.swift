import Foundation

public struct MarkdownSectionSlice: Identifiable, Equatable, Sendable {
    public let id: String
    public let heading: String?
    public let markdown: String

    public init(id: String, heading: String?, markdown: String) {
        self.id = id
        self.heading = heading
        self.markdown = markdown
    }
}

public enum WhitePaperContentBlock: Identifiable, Equatable, Sendable {
    case markdown(id: String, text: String)
    case figure(id: String, asset: WhitePaperAsset, captionOverride: String?)

    public var id: String {
        switch self {
        case let .markdown(id, _): return id
        case let .figure(id, _, _): return id
        }
    }
}

public struct WhitePaperAssetPayload: Sendable {
    public let mimeType: String
    public let data: Data

    public init(mimeType: String, data: Data) {
        self.mimeType = mimeType
        self.data = data
    }
}

/// Pure Swift GitHub-Flavored Markdown -> print-optimized HTML/CSS renderer for
/// exporting gorgeous multi-page Meeker Research Brief PDFs.
public enum ResearchMarkdownHTMLConverter {

    /// The reader splits headings first and figures second. Both passes must agree
    /// about code, including examples that contain shorter runs of backticks.
    private struct BacktickFence {
        private var length = 0
        var isOpen: Bool { length > 0 }

        mutating func consume(_ trimmed: String) -> Bool {
            guard trimmed.hasPrefix("```") else { return length > 0 }
            let ticks = trimmed.prefix { $0 == "`" }.count
            if length == 0 {
                guard !trimmed.dropFirst(ticks).contains("`") else { return false }
                length = ticks
            } else if ticks >= length && ticks == trimmed.count {
                length = 0
            }
            return true
        }
    }

    // MARK: - Precompiled Regular Expressions (PERF-2)

    private static let filenameUnsafeCharsRegex = try! NSRegularExpression(pattern: #"[^A-Za-z0-9\s-]"#)
    private static let horizontalRuleRegex = try! NSRegularExpression(pattern: #"^(-{3,}|\*{3,}|_{3,})$"#)
    private static let orderedListPrefixRegex = try! NSRegularExpression(pattern: #"^(\d+)\.\s+"#)
    private static let inlineCodeRegex = try! NSRegularExpression(pattern: #"`([^`]+)`"#)
    private static let markdownLinkRegex = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)\s]+)\)"#)
    private static let boldItalicRegex = try! NSRegularExpression(pattern: #"\*\*\*(.+?)\*\*\*"#)
    private static let boldAsteriskRegex = try! NSRegularExpression(pattern: #"\*\*(.+?)\*\*"#)
    private static let boldUnderscoreRegex = try! NSRegularExpression(pattern: #"__(.+?)__"#)
    private static let italicRegex = try! NSRegularExpression(pattern: #"(?<!\*)\*(?!\s)(.+?)(?<!\s)\*(?!\*)"#)
    private static let strikethroughRegex = try! NSRegularExpression(pattern: #"~~(.+?)~~"#)
    private static let citationRegex = try! NSRegularExpression(pattern: #"\[(\d{1,2})\]"#)
    private static let standaloneImageRegex = try! NSRegularExpression(pattern: #"^!\[([^\]]*)\]\(([^)\s]+)\)$"#)
    private static let headingPrefixRegex = try! NSRegularExpression(pattern: #"^(#{1,6})\s+"#)
    private static let figurePrefixRegex = try! NSRegularExpression(pattern: #"(?i)^figure\s+\d+\s*[:.—–-]\s*"#)
    private static let sourcePrefixRegex = try! NSRegularExpression(pattern: #"(?i)^source:\s*"#)
    private static let trailingSourceRegex = try! NSRegularExpression(pattern: #"(?i)\s*\(source:\s*[^)]+\)\s*$"#)
    private static let tableSeparatorCellRegex = try! NSRegularExpression(pattern: #"^:?-{3,}:?$"#)

    private static let svgHTMLCommentRegex = try! NSRegularExpression(pattern: #"<!--[\s\S]*?(?:-->|$)"#)
    private static let svgEnvelopeTokenRegex = try! NSRegularExpression(
        pattern: #"(?is)<svg(?:(?=[\s/>])(?:[^>"']|"[^"]*"|'[^']*')*)?>|</svg(?=[\s/>])[^>]*>"#
    )
    private static let svgDangerousPairedTagRegex = try! NSRegularExpression(
        pattern: #"(?is)<(script|foreignObject|iframe|object|embed|applet|animate|animateColor|animateMotion|animateTransform|set|discard|meta|link|base|audio|video|handler|math|img|picture|source|form|input|button|textarea|select|marquee)\b(?:[^>"']|"[^"]*"|'[^']*')*>[\s\S]*?</\1\s*>"#
    )
    private static let svgDangerousSingleTagRegex = try! NSRegularExpression(
        pattern: #"(?is)</?(script|foreignObject|iframe|object|embed|applet|animate|animateColor|animateMotion|animateTransform|set|discard|meta|link|base|audio|video|handler|math|img|picture|source|form|input|button|textarea|select|marquee)\b(?:[^>"']|"[^"]*"|'[^']*')*/?>"#
    )
    private static let svgValidTagNameRegex = try! NSRegularExpression(pattern: #"^[A-Za-z_][A-Za-z0-9_.:-]*$"#)
    private static let svgValidAttrNameRegex = try! NSRegularExpression(pattern: #"^[A-Za-z_:][A-Za-z0-9_.:-]*$"#)
    private static let svgStyleEndBoundaryRegex = try! NSRegularExpression(
        pattern: #"(?i)</(style|svg)(?=[\s/>])"#
    )
    private static let svgCSSCommentRegex = try! NSRegularExpression(pattern: #"(?s)/\*[\s\S]*?(?:\*/|$)"#)
    private static let svgCSSBackslashEscapeRegex = try! NSRegularExpression(
        pattern: #"\\(?:([0-9a-fA-F]{1,6})(?:\r\n|[ \t\r\n\f])?|([^\r\n\f0-9a-fA-F]))"#
    )
    private static let svgCSSUrlRegex = try! NSRegularExpression(
        pattern: #"(?i)url\s*\(([^)]*)(\)|$)"#
    )
    private static let svgSafeFragmentRefRegex = try! NSRegularExpression(
        pattern: #"^#[A-Za-z0-9._-]+$"#
    )
    private static let svgCSSImportRegex = try! NSRegularExpression(
        pattern: #"(?i)@import\b(?:[^;{}'"]|"[^"]*"|'[^']*')*(?:;|$)"#
    )
    private static let svgCSSImageSetPrefixRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:-[a-z0-9-]+-)?image-set\s*\("#
    )
    private static let svgUnsafeSchemeRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:javascript|vbscript)\s*:"#
    )
    private static let svgEntitySinglePassRegex = try! NSRegularExpression(
        pattern: #"(?i)&(?:(amp|lt|gt|quot);?|(apos|lpar|rpar|bsol|commat|colon|semi|tab|newline);|#(x([0-9a-f]+)|(\d+));?)"#
    )
    private static let svgBlockedAttributeNames: Set<String> = [
        "xml:base",
        "srcdoc",
        "formaction",
        "srcset",
        "imagesrcset",
        "ping",
        "action",
        "poster",
        "background",
    ]

    private static let allowedRasterDataURIMimeTypes: Set<String> = [
        "image/png",
        "image/jpeg",
        "image/jpg",
        "image/webp",
        "image/gif",
    ]

    /// Matches a single standalone HTML comment line (`<!-- ... -->`) while rejecting
    /// lines containing visible prose between two comments (`<!-- a --> text <!-- b -->`).
    private static func isStandaloneHTMLCommentLine(_ trimmed: String) -> Bool {
        guard trimmed.hasPrefix("<!--"), trimmed.hasSuffix("-->"), trimmed.count >= 7 else {
            return false
        }
        let inner = trimmed.dropFirst(4).dropLast(3)
        return !inner.contains("-->")
    }

    /// Splits a Markdown brief into ordered sections at top-level `## ` headings (ignoring fenced code blocks).
    public static func splitSections(_ markdown: String) -> [MarkdownSectionSlice] {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let lines = trimmed.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var sections: [(heading: String?, lines: [String])] = []
        var currentHeading: String? = nil
        var currentLines: [String] = []
        var fence = BacktickFence()

        for line in lines {
            let stripped = line.trimmingCharacters(in: .whitespaces)
            let insideFence = fence.consume(stripped)
            if !insideFence && isStandaloneHTMLCommentLine(stripped) {
                continue
            }
            if !insideFence && stripped.hasPrefix("## ") {
                if !currentLines.isEmpty {
                    sections.append((currentHeading, currentLines))
                }
                currentHeading = String(stripped.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                currentLines = [line]
            } else {
                currentLines.append(line)
            }
        }
        if !currentLines.isEmpty {
            sections.append((currentHeading, currentLines))
        }

        return sections.enumerated().map { idx, item in
            MarkdownSectionSlice(
                id: "sec-\(idx)",
                heading: item.heading,
                markdown: item.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    /// Splits a Markdown section into interleaved Markdown prose blocks and interactive figure blocks
    /// so SwiftUI can render prose via MarkdownUI and crisp zoomable images/SVGs natively inline.
    public static func splitSectionContentBlocks(
        _ markdown: String,
        assets: [WhitePaperAsset],
        sectionId: String
    ) -> [WhitePaperContentBlock] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [WhitePaperContentBlock] = []
        var buffer: [String] = []
        var i = 0

        func flushBuffer() {
            let text = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                blocks.append(.markdown(id: "\(sectionId)-md-\(blocks.count)", text: text))
            }
            buffer.removeAll()
        }

        var fence = BacktickFence()
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            let insideFence = fence.consume(trimmed)
            if !insideFence && isStandaloneHTMLCommentLine(trimmed) {
                i += 1
                continue
            }
            if !assets.isEmpty, !insideFence, let img = parseStandaloneImageLine(trimmed) {
                let cleanFile = img.src.replacingOccurrences(of: "assets/", with: "")
                if let asset = assets.first(where: { $0.fileName == cleanFile || $0.id == cleanFile }) {
                    flushBuffer()
                    var captionOverride: String? = nil
                    if i + 1 < lines.count {
                        let nextTrim = lines[i + 1].trimmingCharacters(in: .whitespaces)
                        if nextTrim.hasPrefix("*") && nextTrim.hasSuffix("*") && nextTrim.count > 2 && !nextTrim.hasPrefix("**") {
                            let rawCap = String(nextTrim.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                            captionOverride = sanitizeFigureCaption(rawCap, sourceNote: asset.sourceNote)
                            i += 1
                        }
                    }
                    blocks.append(.figure(id: "\(sectionId)-fig-\(asset.id)-\(blocks.count)", asset: asset, captionOverride: captionOverride))
                    i += 1
                    continue
                }
            }
            buffer.append(lines[i])
            i += 1
        }
        flushBuffer()
        return blocks
    }

    public static func estimatedReadMinutes(for markdown: String) -> Int {
        let words = markdown.split(whereSeparator: \.isWhitespace).count
        return max(1, Int((Double(words) / 220.0).rounded(.up)))
    }

    /// Builds a clean, safe PDF filename (ending in `.pdf`) from a research query title.
    public static func suggestedPDFFilename(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = replaceRegex(trimmed, regex: filenameUnsafeCharsRegex, template: "")
            .split(whereSeparator: \.isWhitespace)
            .prefix(8)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let stem = cleaned.isEmpty ? "Meeker-Research-Brief" : cleaned
        return "\(stem).pdf"
    }

    /// Formats a standalone Markdown export document for a single research item.
    public static func formatResearchMarkdown(
        title: String,
        condensed: String?,
        detailed: String?,
        sources: [GroundingSource]?,
        generatedAt: Date = Date()
    ) -> String {
        var parts: [String] = []
        parts.append("# \(title)")
        parts.append("*Meeker Research Brief · \(DateFormatting.ymdString(generatedAt))*")

        if let condensed = condensed?.trimmingCharacters(in: .whitespacesAndNewlines), !condensed.isEmpty {
            parts.append("> **Executive Summary:** \(condensed)")
        }
        if let detailed = detailed?.trimmingCharacters(in: .whitespacesAndNewlines), !detailed.isEmpty {
            parts.append(detailed)
        }
        if let sources, !sources.isEmpty {
            var lines = ["## Grounded Sources"]
            for (idx, src) in sources.enumerated() {
                lines.append("\(idx + 1). [\(src.title)](\(src.uri))")
            }
            parts.append(lines.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// Compiles multiple grounded research items into a single portable GFM Research Library compendium.
    public static func formatResearchCompendium(
        items: [ActionItem],
        generatedAt: Date = Date()
    ) -> String {
        let researchItems = items.filter {
            $0.kind == .searchQuery && $0.status != .dismissed && $0.status != .undone
        }
        let answered = researchItems.map { $0.exportAnswer != nil }
        let answeredCount = answered.count { $0 }

        var uniqueURIs: Set<String> = []
        var uniqueSources: [GroundingSource] = []
        for item in researchItems {
            for src in item.sources ?? [] where uniqueURIs.insert(src.uri).inserted {
                uniqueSources.append(src)
            }
        }

        var sections: [String] = []
        sections.append("# Meeker Research Library")
        sections.append(
            "*Compiled \(DateFormatting.ymdString(generatedAt)) · \(researchItems.count) topic\(researchItems.count == 1 ? "" : "s") · \(answeredCount) answered · \(uniqueSources.count) verified source\(uniqueSources.count == 1 ? "" : "s")*"
        )

        guard !researchItems.isEmpty else {
            sections.append("_No research reports available yet._")
            return sections.joined(separator: "\n\n")
        }

        let toc = researchItems.enumerated().map { idx, item in
            let badge = answered[idx] ? "Answered" : "Pending"
            return "\(idx + 1). **\(item.title)** (\(badge))"
        }.joined(separator: "\n")
        sections.append("## Contents\n\n\(toc)")

        for (idx, item) in researchItems.enumerated() {
            var body: [String] = ["## \(idx + 1). \(item.title)"]
            if let condensed = item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !condensed.isEmpty {
                body.append("> **Summary:** \(condensed)")
            }
            if let detailed = item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !detailed.isEmpty {
                body.append(detailed)
            } else if !answered[idx] {
                body.append("_Pending grounded search._")
            }
            if let sources = item.sources, !sources.isEmpty {
                let refs = sources.map { "- [\($0.title)](\($0.uri))" }.joined(separator: "\n")
                body.append("### Sources\n\n\(refs)")
            }
            sections.append(body.joined(separator: "\n\n"))
        }

        if !uniqueSources.isEmpty {
            let indexLines = uniqueSources.enumerated().map { idx, src in
                "\(idx + 1). [\(src.title)](\(src.uri))"
            }.joined(separator: "\n")
            sections.append("---\n\n## Verified Source Index\n\n\(indexLines)")
        }

        return sections.joined(separator: "\n\n")
    }

    /// Renders a complete, self-contained HTML5 + print CSS document suitable for iOS PDF pagination.
    public static func buildPrintableHTML(
        title: String,
        condensed: String?,
        detailed: String?,
        sources: [GroundingSource]?,
        style: ReportStyle = .editorial,
        generatedAt: Date = Date()
    ) -> String {
        let bodyMarkdown = (detailed?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? detailed!
            : (condensed ?? "")
        return buildDocumentPrintableHTML(
            kicker: "Meeker Research Brief",
            title: title,
            subtitle: "Generated \(DateFormatting.ymdString(generatedAt)) · Grounded with Gemini & Google Search",
            summaryCalloutLabel: "EXECUTIVE SUMMARY",
            summaryCalloutText: condensed,
            markdownBody: bodyMarkdown,
            sources: sources,
            style: style
        )
    }

    /// Renders a full publication-grade White Paper HTML document with full-bleed cover art,
    /// KPI executive metrics, embedded vector SVG charts + Nano Banana visual figures,
    /// styled in any of Meeker's 5 ReportStyle templates.
    public static func buildWhitePaperPrintableHTML(
        report: WhitePaperReport,
        assetsByFileName: [String: WhitePaperAssetPayload] = [:],
        style: ReportStyle? = nil
    ) -> String {
        let chosenStyle = style ?? report.style
        let dateLabel = String((report.updatedAt.isEmpty ? report.createdAt : report.updatedAt).prefix(10))
        let figureCount = report.figureAssets.count
        let figureLabel = chosenStyle == .tufte
            ? "\(figureCount) visual\(figureCount == 1 ? "" : "s")"
            : "\(figureCount) visual figure\(figureCount == 1 ? "" : "s")"
        let subtitleMeta = "\(dateLabel) · \(report.wordCount) words · \(report.estimatedReadMinutes) min read · \(figureLabel) · \(report.sources.count) verified sources"

        var coverHTML = ""
        if let cover = report.coverAsset,
           let payload = assetsByFileName[cover.fileName] ?? assetsByFileName[cover.id],
           let safeMime = safeDataURIMimeType(payload.mimeType) {
            let dataURI = "data:\(safeMime);base64,\(payload.data.base64EncodedString())"
            coverHTML = """
            <div class="cover-hero-wrap">
              <img class="cover-hero" src="\(dataURI)" alt="\(escapeHTML(cover.title))" />
            </div>
            """
        }

        var metricsHTML = ""
        if let metrics = report.keyMetrics, !metrics.isEmpty {
            let sparkAccent = chosenStyle == .tufte ? "#A62C2B" : "#0F766E"
            let cards = metrics.prefix(4).map { m -> String in
                let valParsed = extractInlineSparkline(m.value)
                let noteParsed = extractInlineSparkline(m.note ?? "")
                let sparkValues = valParsed.values ?? noteParsed.values
                let sparkSVG = sparkValues.map {
                    renderInlineSparklineSVG($0, width: 74, height: 18, accentHex: sparkAccent, inkHex: "#444444")
                } ?? ""
                let cleanVal = valParsed.cleaned.isEmpty ? m.value : valParsed.cleaned
                let cleanNote = noteParsed.cleaned
                let noteHTML = !cleanNote.isEmpty ? "<div class=\"metric-note\">\(escapeHTML(cleanNote))</div>" : ""
                let valInline = sparkSVG.isEmpty
                    ? escapeHTML(cleanVal)
                    : "<span class=\"tufte-spark-wrap\"><span>\(escapeHTML(cleanVal))</span>\(sparkSVG)</span>"
                return """
                <div class="metric-card">
                  <div class="metric-val">\(valInline)</div>
                  <div class="metric-label">\(escapeHTML(m.label))</div>
                  \(noteHTML)
                </div>
                """
            }.joined(separator: "\n")
            metricsHTML = "<section class=\"metrics-grid\">\(cards)</section>"
        }

        return buildDocumentPrintableHTML(
            kicker: "Meeker Research White Paper",
            title: report.title,
            subtitle: report.subtitle?.isEmpty == false ? "\(report.subtitle!) — \(subtitleMeta)" : subtitleMeta,
            summaryCalloutLabel: "EXECUTIVE ABSTRACT",
            summaryCalloutText: report.abstract,
            markdownBody: report.markdown,
            sources: report.sources,
            style: chosenStyle,
            coverHTML: coverHTML,
            metricsHTML: metricsHTML,
            whitePaperAssets: report.assets,
            assetsByFileName: assetsByFileName
        )
    }

    /// General-purpose editorial HTML5 document builder shared by Research Briefs, White Papers, Voice Sessions, and Weekly Digests.
    public static func buildDocumentPrintableHTML(
        kicker: String,
        title: String,
        subtitle: String,
        summaryCalloutLabel: String? = nil,
        summaryCalloutText: String? = nil,
        markdownBody: String,
        sources: [GroundingSource]? = nil,
        style: ReportStyle = .editorial,
        coverHTML: String = "",
        metricsHTML: String = "",
        whitePaperAssets: [WhitePaperAsset] = [],
        assetsByFileName: [String: WhitePaperAssetPayload] = [:]
    ) -> String {
        let escapedKicker = escapeHTML(kicker)
        let escapedTitle = escapeHTML(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Meeker Brief" : title)
        let escapedSubtitle = escapeHTML(subtitle)

        var summaryBlock = ""
        if let callout = summaryCalloutText?.trimmingCharacters(in: .whitespacesAndNewlines), !callout.isEmpty {
            let label = escapeHTML(summaryCalloutLabel ?? "SUMMARY")
            summaryBlock = """
            <section class="summary-callout">
              <div class="summary-label">\(label)</div>
              <p>\(renderInline(callout))</p>
            </section>
            """
        }

        let isTufte = style == .tufte
        let bodyHTML = renderMarkdownBlocks(
            markdownBody,
            assets: whitePaperAssets,
            assetsByFileName: assetsByFileName,
            omitFigureNumbers: isTufte
        )

        var sourcesBlock = ""
        if let sources, !sources.isEmpty {
            let items = sources.enumerated().map { idx, src -> String in
                let safeTitle = escapeHTML(src.title.isEmpty ? src.uri : src.title)
                let displayURL = formatSourceDisplayLine(src.uri)
                let hostLine = displayURL.isEmpty ? "" : "<div class=\"src-host\">\(escapeHTML(displayURL))</div>"
                if let safeHref = sanitizeURL(src.uri) {
                    return """
                    <li>
                      <span class="src-idx">\(idx + 1)</span>
                      <div class="src-meta">
                        <a href="\(escapeHTML(safeHref))">\(safeTitle)</a>
                        \(hostLine)
                      </div>
                    </li>
                    """
                } else {
                    return """
                    <li>
                      <span class="src-idx">\(idx + 1)</span>
                      <div class="src-meta"><span>\(safeTitle)</span></div>
                    </li>
                    """
                }
            }.joined(separator: "\n")

            sourcesBlock = """
            <section class="sources-section">
              <h2>Grounded Sources</h2>
              <ol class="sources-list">
                \(items)
              </ol>
            </section>
            """
        }

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline';" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>\(escapedTitle)</title>
          <style>
            \(styleSheet(for: style))
          </style>
        </head>
        <body\(isTufte ? " class=\"tufte-mode\"" : "")>
          <header class="doc-header">
            <div class="kicker">\(escapedKicker)</div>
            <h1 class="doc-title">\(escapedTitle)</h1>
            <div class="doc-meta">\(escapedSubtitle)</div>
          </header>
          \(coverHTML)
          \(metricsHTML)
          \(summaryBlock)
          <main class="report-body">
            \(bodyHTML)
          </main>
          \(sourcesBlock)
        </body>
        </html>
        """
    }

    private static func styleSheet(for style: ReportStyle) -> String {
        let accent: String
        let accentSoft: String
        let accentBorder: String
        let ink: String
        let muted: String
        let headingFont: String
        let bodyFont: String
        let headerBg: String
        let headerInk: String
        let headerKicker: String
        let tableHeaderBg: String
        let tableHeaderInk: String
        let headerPadding: String
        let headerRadius: String
        let headerAlign: String
        let headerBorder: String
        let paragraphAlign: String

        switch style {
        case .editorial:
            accent = "#b45309"
            accentSoft = "#fffbeb"
            accentBorder = "#fde68a"
            ink = "#1c1917"
            muted = "#6b7280"
            headingFont = "Georgia, 'Iowan Old Style', 'Times New Roman', serif"
            bodyFont = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', Arial, sans-serif"
            headerBg = "linear-gradient(135deg, #1c1917 0%, #292524 100%)"
            headerInk = "#ffffff"
            headerKicker = "#fbbf24"
            tableHeaderBg = "#f5efe6"
            tableHeaderInk = "#78350f"
            headerPadding = "22px 24px 20px 24px"
            headerRadius = "12px"
            headerAlign = "left"
            headerBorder = "none"
            paragraphAlign = "left"
        case .consulting:
            accent = "#0f2942"
            accentSoft = "#f0f6fc"
            accentBorder = "#bfdbfe"
            ink = "#0f172a"
            muted = "#475569"
            headingFont = "-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Helvetica Neue', Arial, sans-serif"
            bodyFont = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', Arial, sans-serif"
            headerBg = "#0f2942"
            headerInk = "#ffffff"
            headerKicker = "#7dd3fc"
            tableHeaderBg = "#0f2942"
            tableHeaderInk = "#ffffff"
            headerPadding = "24px 24px 20px 24px"
            headerRadius = "10px"
            headerAlign = "left"
            headerBorder = "none"
            paragraphAlign = "left"
        case .academic:
            accent = "#1e3a5f"
            accentSoft = "#f9fafb"
            accentBorder = "#d1d5db"
            ink = "#111111"
            muted = "#525252"
            headingFont = "Georgia, 'Times New Roman', Times, serif"
            bodyFont = "Georgia, 'Times New Roman', Times, serif"
            headerBg = "#ffffff"
            headerInk = "#111111"
            headerKicker = "#1e3a5f"
            tableHeaderBg = "#f3f4f6"
            tableHeaderInk = "#111111"
            headerPadding = "6px 0 16px 0"
            headerRadius = "0"
            headerAlign = "center"
            headerBorder = "2px solid #111111"
            paragraphAlign = "justify"
        case .technical:
            accent = "#1d4ed8"
            accentSoft = "#eff6ff"
            accentBorder = "#bfdbfe"
            ink = "#0f172a"
            muted = "#475569"
            headingFont = "'SF Mono', Menlo, Monaco, Consolas, monospace"
            bodyFont = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', Arial, sans-serif"
            headerBg = "#0f172a"
            headerInk = "#f8fafc"
            headerKicker = "#60a5fa"
            tableHeaderBg = "#e2e8f0"
            tableHeaderInk = "#0f172a"
            headerPadding = "20px 22px 18px 22px"
            headerRadius = "8px"
            headerAlign = "left"
            headerBorder = "none"
            paragraphAlign = "left"
        case .minimalist:
            accent = "#111111"
            accentSoft = "#f5f5f5"
            accentBorder = "#e5e5e5"
            ink = "#111111"
            muted = "#666666"
            headingFont = "'Helvetica Neue', Helvetica, Arial, sans-serif"
            bodyFont = "'Helvetica Neue', Helvetica, Arial, sans-serif"
            headerBg = "#ffffff"
            headerInk = "#111111"
            headerKicker = "#525252"
            tableHeaderBg = "#111111"
            tableHeaderInk = "#ffffff"
            headerPadding = "6px 0 16px 0"
            headerRadius = "0"
            headerAlign = "left"
            headerBorder = "2.5px solid #111111"
            paragraphAlign = "left"
        case .tufte:
            accent = "#a62c2b"
            accentSoft = "#f7f7f5"
            accentBorder = "#e2e0da"
            ink = "#111111"
            muted = "#555555"
            headingFont = "'ET Book', 'EB Garamond', 'Palatino Linotype', Palatino, 'Book Antiqua', Georgia, serif"
            bodyFont = "'ET Book', 'EB Garamond', 'Palatino Linotype', Palatino, 'Book Antiqua', Georgia, serif"
            headerBg = "#ffffff"
            headerInk = "#111111"
            headerKicker = "#555555"
            tableHeaderBg = "transparent"
            tableHeaderInk = "#111111"
            headerPadding = "4px 0 14px 0"
            headerRadius = "0"
            headerAlign = "left"
            headerBorder = "0.75pt solid #d6d3c8"
            paragraphAlign = "left"
        }

        return """
        * {
          box-sizing: border-box;
          -webkit-print-color-adjust: exact !important;
          print-color-adjust: exact !important;
        }
        body {
          font-family: \(bodyFont);
          color: \(ink);
          background: #ffffff;
          font-size: 10.6pt;
          line-height: 1.58;
          margin: 0;
          padding: 0;
          -webkit-print-color-adjust: exact !important;
          print-color-adjust: exact !important;
        }
        .doc-header {
          background: \(headerBg);
          color: \(headerInk);
          padding: \(headerPadding);
          border-radius: \(headerRadius);
          border-bottom: \(headerBorder);
          text-align: \(headerAlign);
          margin-bottom: 18px;
          page-break-inside: avoid;
        }
        .kicker {
          font-size: 8pt;
          font-weight: 700;
          letter-spacing: 0.14em;
          text-transform: uppercase;
          color: \(headerKicker);
          margin-bottom: 6px;
        }
        .doc-title {
          font-family: \(headingFont);
          font-size: 20pt;
          font-weight: 700;
          line-height: 1.22;
          color: \(headerInk);
          margin: 0 0 8px 0;
        }
        .doc-meta {
          font-size: 8.6pt;
          opacity: 0.78;
        }
        .cover-hero-wrap {
          margin: 0 0 18px 0;
          page-break-inside: avoid;
        }
        .cover-hero {
          width: 100%;
          max-height: 270px;
          object-fit: cover;
          border-radius: 10px;
          border: 1px solid \(accentBorder);
          display: block;
        }
        .metrics-grid {
          display: flex;
          flex-wrap: wrap;
          gap: 9px;
          margin: 0 0 18px 0;
          page-break-inside: avoid;
        }
        .metric-card {
          flex: 1 1 115px;
          background: \(accentSoft);
          border: 1px solid \(accentBorder);
          border-top: 3px solid \(accent);
          border-radius: 8px;
          padding: 9px 11px;
        }
        .metric-val {
          font-family: \(headingFont);
          font-size: 13.5pt;
          font-weight: 700;
          color: \(accent);
          line-height: 1.2;
        }
        .metric-label {
          font-size: 8pt;
          font-weight: 700;
          color: \(ink);
          margin-top: 3px;
        }
        .metric-note {
          font-size: 7.5pt;
          color: \(muted);
          margin-top: 2px;
        }
        .summary-callout {
          background: \(accentSoft);
          border: 1px solid \(accentBorder);
          border-left: 4px solid \(accent);
          border-radius: 8px;
          padding: 12px 15px;
          margin: 0 0 20px 0;
          page-break-inside: avoid;
        }
        .summary-label {
          font-size: 7.8pt;
          font-weight: 800;
          letter-spacing: 0.12em;
          color: \(accent);
          margin-bottom: 4px;
        }
        .summary-callout p {
          margin: 0;
          font-size: 10.4pt;
          color: \(ink);
        }
        h1, h2, h3, h4, h5, h6 {
          font-family: \(headingFont);
          color: \(ink);
          page-break-after: avoid;
          break-after: avoid;
        }
        h1 { font-size: 16pt; margin: 20px 0 8px 0; }
        h2 {
          font-size: 13.4pt;
          margin: 22px 0 9px 0;
          padding-bottom: 4px;
          border-bottom: 1.4px solid \(accentBorder);
          color: \(accent);
        }
        h3 { font-size: 11.4pt; margin: 15px 0 6px 0; color: \(ink); }
        h4 { font-size: 10.5pt; margin: 12px 0 4px 0; color: \(muted); }
        h5 { font-size: 9.8pt; margin: 10px 0 4px 0; color: \(muted); }
        h6 { font-size: 9.2pt; margin: 9px 0 4px 0; color: \(muted); text-transform: uppercase; letter-spacing: 0.04em; }
        p { margin: 0 0 10px 0; text-align: \(paragraphAlign); orphans: 3; widows: 3; }
        ul, ol { margin: 0 0 12px 0; padding-left: 22px; }
        ul.nested-list { margin: 6px 0 4px 0; padding-left: 18px; }
        li { margin-bottom: 5px; }
        li.task-item { list-style: none; margin-left: -18px; }
        .task-box { color: \(accent); font-weight: 700; margin-right: 6px; }
        blockquote {
          margin: 14px 0;
          padding: 10px 14px;
          background: \(accentSoft);
          border-left: 3.5px solid \(accent);
          border-radius: 0 6px 6px 0;
          color: \(ink);
          page-break-inside: avoid;
          break-inside: avoid;
        }
        blockquote p:last-child { margin-bottom: 0; }
        .table-keep {
          page-break-inside: avoid;
          break-inside: avoid;
        }
        table {
          width: 100%;
          border-collapse: collapse;
          margin: 14px 0 18px 0;
          font-size: 9.4pt;
          page-break-inside: auto;
        }
        .table-keep table {
          page-break-inside: avoid;
          break-inside: avoid;
        }
        thead { display: table-header-group; }
        tr { page-break-inside: avoid; break-inside: avoid; }
        th {
          background: \(tableHeaderBg);
          color: \(tableHeaderInk);
          font-weight: 700;
          text-align: left;
          padding: 7px 9px;
          border: 1px solid \(accentBorder);
        }
        td {
          padding: 6.5px 9px;
          border: 1px solid #e5e7eb;
          vertical-align: top;
        }
        tbody tr:nth-child(even) { background: #fafafa; }
        .wp-figure {
          margin: 18px 0 20px 0;
          padding: 10px;
          background: #ffffff;
          border: 1px solid #e5e7eb;
          border-radius: 9px;
          page-break-inside: avoid;
        }
        .wp-figure img, .wp-figure .svg-frame svg {
          width: 100%;
          height: auto;
          border-radius: 6px;
          display: block;
        }
        .wp-figure figcaption {
          margin-top: 8px;
          font-size: 8.8pt;
          color: \(muted);
          line-height: 1.42;
        }
        .fig-tag {
          font-weight: 700;
          color: \(accent);
          text-transform: uppercase;
          letter-spacing: 0.06em;
          font-size: 8pt;
          margin-right: 6px;
        }
        .fig-src {
          font-size: 7.8pt;
          color: \(muted);
          margin-top: 3px;
        }
        sup.cite {
          color: \(accent);
          font-weight: 700;
          font-size: 7.4pt;
        }
        code {
          font-family: "SF Mono", Menlo, Monaco, Consolas, monospace;
          font-size: 9.2pt;
          background: #f3f4f6;
          color: \(accent);
          padding: 1px 4px;
          border-radius: 4px;
        }
        pre {
          background: #f8fafc;
          border: 1px solid #e2e8f0;
          border-radius: 8px;
          padding: 10px 12px;
          overflow-x: auto;
          margin: 12px 0;
          page-break-inside: avoid;
        }
        pre code { background: transparent; color: #1e293b; padding: 0; font-size: 8.8pt; }
        hr { border: 0; border-top: 1px solid #e5e7eb; margin: 18px 0; }
        a { color: \(accent); text-decoration: underline; }
        .sources-section {
          margin-top: 26px;
          padding-top: 14px;
          border-top: 1.5px solid \(accentBorder);
        }
        .sources-section h2 {
          border-bottom: none;
          margin-top: 0;
          font-size: 11.8pt;
          color: \(ink);
          page-break-after: avoid;
          break-after: avoid;
        }
        .sources-list {
          list-style: none;
          padding-left: 0;
          margin: 0;
          page-break-before: avoid;
          break-before: avoid;
        }
        .sources-list li {
          display: flex;
          align-items: flex-start;
          gap: 8px;
          margin-bottom: 6px;
          font-size: 9pt;
          page-break-inside: avoid;
          break-inside: avoid;
        }
        .sources-list li:first-child {
          page-break-before: avoid;
          break-before: avoid;
        }
        .src-meta { min-width: 0; overflow-wrap: anywhere; }
        .src-idx {
          display: inline-block;
          min-width: 18px;
          height: 18px;
          line-height: 18px;
          text-align: center;
          border-radius: 999px;
          background: \(accentSoft);
          border: 1px solid \(accentBorder);
          color: \(accent);
          font-size: 7.8pt;
          font-weight: 700;
        }
        .src-meta a { font-weight: 600; text-decoration: none; color: \(accent); }
        .src-host { font-size: 8pt; color: \(muted); }
        \(style == .tufte ? """
        body.tufte-mode {
          background: #ffffff;
          color: #111111;
          font-size: 11pt;
          line-height: 1.66;
        }
        body.tufte-mode .kicker {
          font-weight: 400;
          letter-spacing: 0.16em;
          color: #555555;
        }
        body.tufte-mode .doc-title {
          font-size: 23pt;
          font-weight: 400;
          line-height: 1.16;
          color: #111111;
        }
        body.tufte-mode .doc-meta {
          font-style: italic;
          color: #555555;
          opacity: 1;
        }
        body.tufte-mode .cover-hero {
          border: none;
          border-radius: 0;
        }
        body.tufte-mode .metrics-grid {
          border-top: 1.1pt solid #111111;
          border-bottom: 1.1pt solid #111111;
          padding: 10px 0;
          gap: 16px;
        }
        body.tufte-mode .metric-card {
          background: transparent;
          border: none;
          border-radius: 0;
          padding: 0;
        }
        body.tufte-mode .metric-val {
          font-weight: 400;
          font-variant-numeric: tabular-nums;
          color: #a62c2b;
        }
        body.tufte-mode .summary-callout {
          background: transparent;
          border: none;
          border-radius: 0;
          padding: 2px 0 6px 0;
          font-style: italic;
        }
        body.tufte-mode .summary-label {
          font-style: normal;
          font-weight: 400;
          font-variant: small-caps;
          letter-spacing: 0.08em;
          color: #555555;
        }
        body.tufte-mode h2 {
          font-weight: 400;
          font-style: italic;
          color: #111111;
          border-bottom: none;
          padding-bottom: 0;
        }
        body.tufte-mode h3 {
          font-weight: 400;
          font-style: italic;
          color: #222222;
        }
        body.tufte-mode blockquote {
          background: transparent;
          border-left: 1.5px solid #d6d3c8;
          border-radius: 0;
          font-style: italic;
        }
        body.tufte-mode table {
          border-top: 1.15pt solid #111111;
          border-bottom: 1.15pt solid #111111;
          font-variant-numeric: tabular-nums lining-nums;
        }
        body.tufte-mode th {
          background: transparent;
          color: #111111;
          font-weight: 600;
          border: none;
          border-bottom: 0.65pt solid #111111;
          padding: 6px 9px 5px 2px;
        }
        body.tufte-mode td {
          border: none;
          border-bottom: 0.4pt solid #e5e1d4;
          padding: 5.5px 9px 5.5px 2px;
        }
        .tufte-spark-wrap {
          display: inline-flex;
          align-items: center;
          gap: 6px;
          vertical-align: middle;
        }
        .tufte-sparkline {
          display: inline-block;
          vertical-align: middle;
          overflow: visible;
        }
        th.num, td.num {
          text-align: right;
          font-variant-numeric: tabular-nums lining-nums;
        }
        body.tufte-mode tbody tr:last-child td { border-bottom: none; }
        body.tufte-mode tbody tr:nth-child(even) { background: transparent; }
        body.tufte-mode .wp-figure {
          background: transparent;
          border: none;
          border-radius: 0;
          padding: 0;
        }
        body.tufte-mode .wp-figure img,
        body.tufte-mode .wp-figure .svg-frame svg {
          border-radius: 0;
        }
        body.tufte-mode .wp-figure figcaption {
          font-style: italic;
          color: #555555;
        }
        body.tufte-mode sup.cite {
          font-weight: 400;
          color: #a62c2b;
        }
        """ : "")
        """
    }

    // MARK: - Block-Level GFM Markdown Parser

    public static func renderMarkdownBlocks(
        _ markdown: String,
        assets: [WhitePaperAsset] = [],
        assetsByFileName: [String: WhitePaperAssetPayload] = [:],
        omitFigureNumbers: Bool = false
    ) -> String {
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var html: [String] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 1. Fenced code block (supports nested 4+ backtick fences via BacktickFence)
            var fence = BacktickFence()
            if fence.consume(trimmed) {
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    let innerTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    _ = fence.consume(innerTrimmed)
                    if !fence.isOpen {
                        i += 1
                        break
                    }
                    codeLines.append(escapeHTML(lines[i]))
                    i += 1
                }
                html.append("<pre><code>\(codeLines.joined(separator: "\n"))</code></pre>")
                continue
            }

            // 1.5 Standalone Markdown Figure / Image: ![alt](assets/...)
            if let img = parseStandaloneImageLine(trimmed) {
                let cleanFile = img.src.replacingOccurrences(of: "assets/", with: "")
                let meta = assets.first(where: { $0.fileName == cleanFile || $0.id == cleanFile })
                let payload = assetsByFileName[cleanFile] ?? (meta.flatMap { assetsByFileName[$0.id] })

                var captionText = meta?.caption ?? img.alt
                if i + 1 < lines.count {
                    let nextTrim = lines[i + 1].trimmingCharacters(in: .whitespaces)
                    if nextTrim.hasPrefix("*") && nextTrim.hasSuffix("*") && nextTrim.count > 2 && !nextTrim.hasPrefix("**") {
                        captionText = String(nextTrim.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                        i += 1
                    }
                }
                let cleanedCaption = sanitizeFigureCaption(captionText, sourceNote: meta?.sourceNote)
                if !cleanedCaption.isEmpty {
                    captionText = cleanedCaption
                }

                let figTag = omitFigureNumbers ? "" : (meta?.figureNumber.map { "Figure \($0)" } ?? "Figure")
                let figTagHTML = figTag.isEmpty ? "" : "<span class=\"fig-tag\">\(escapeHTML(figTag))</span>"
                let srcNoteHTML = (meta?.sourceNote?.isEmpty == false)
                    ? "<div class=\"fig-src\">\(escapeHTML(meta!.sourceNote!))</div>"
                    : ""
                let visualHTML: String
                if let payload {
                    let normMime = normalizedMimeType(payload.mimeType)
                    if (normMime == "image/svg+xml" || normMime == "image/svg"),
                       let svgString = String(data: payload.data, encoding: .utf8),
                       svgString.lowercased().contains("<svg") {
                        let sanitizedSVG = sanitizeSVG(svgString)
                        visualHTML = sanitizedSVG.lowercased().contains("<svg")
                            ? "<div class=\"svg-frame\">\(sanitizedSVG)</div>"
                            : ""
                    } else if let safeMime = safeDataURIMimeType(payload.mimeType) {
                        let uri = "data:\(safeMime);base64,\(payload.data.base64EncodedString())"
                        visualHTML = "<img src=\"\(uri)\" alt=\"\(escapeHTML(img.alt))\" />"
                    } else {
                        visualHTML = ""
                    }
                } else if let safeURL = sanitizeURL(img.src) {
                    visualHTML = "<img src=\"\(escapeHTML(safeURL))\" alt=\"\(escapeHTML(img.alt))\" />"
                } else {
                    visualHTML = ""
                }

                if !visualHTML.isEmpty {
                    html.append("""
                    <figure class="wp-figure">
                      \(visualHTML)
                      <figcaption>
                        \(figTagHTML)
                        <span>\(renderInline(captionText))</span>
                        \(srcNoteHTML)
                      </figcaption>
                    </figure>
                    """)
                }
                i += 1
                continue
            }

            // 1b. Standalone single HTML comment marker (e.g. <!-- meeker-source:src_123 -->)
            if isStandaloneHTMLCommentLine(trimmed) {
                i += 1
                continue
            }

            // 2. Horizontal rule
            if matchesRegex(trimmed, regex: horizontalRuleRegex) {
                html.append("<hr />")
                i += 1
                continue
            }

            // 3. ATX Heading (# .. ######)
            if let heading = parseHeading(trimmed) {
                html.append("<h\(heading.level)>\(renderInline(heading.text))</h\(heading.level)>")
                i += 1
                continue
            }

            // 4. GFM Pipe Table (header row + delimiter row)
            if i + 1 < lines.count,
               trimmed.contains("|"),
               isTableSeparator(lines[i + 1]) {
                let headers = splitTableCells(trimmed)
                let alignments = parseTableAlignments(lines[i + 1])
                i += 2
                var bodyRows: [[String]] = []
                while i < lines.count {
                    let rowTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrimmed.isEmpty || !rowTrimmed.contains("|") { break }
                    bodyRows.append(splitTableCells(rowTrimmed))
                    i += 1
                }
                html.append(renderTable(headers: headers, alignments: alignments, rows: bodyRows))
                continue
            }

            // 5. Blockquote (> ...)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let qTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qTrim.hasPrefix(">") else { break }
                    let stripped = qTrim.dropFirst().trimmingCharacters(in: .whitespaces)
                    quoteLines.append(stripped)
                    i += 1
                }
                let inner = quoteLines
                    .filter { !$0.isEmpty }
                    .map { "<p>\(renderInline($0))</p>" }
                    .joined(separator: "\n")
                html.append("<blockquote>\(inner)</blockquote>")
                continue
            }

            // 6. Unordered / Task List
            if isUnorderedListItem(trimmed) {
                var listItems: [String] = []
                while i < lines.count {
                    let lTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    guard isUnorderedListItem(lTrim) else { break }
                    let content = String(lTrim.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") {
                        let taskText = String(content.dropFirst(4))
                        listItems.append("<li class=\"task-item\"><span class=\"task-box\">☑</span>\(renderInline(taskText))</li>")
                    } else if content.hasPrefix("[ ] ") {
                        let taskText = String(content.dropFirst(4))
                        listItems.append("<li class=\"task-item\"><span class=\"task-box\">☐</span>\(renderInline(taskText))</li>")
                    } else {
                        listItems.append("<li>\(renderInline(content))</li>")
                    }
                    i += 1
                }
                html.append("<ul>\n\(listItems.joined(separator: "\n"))\n</ul>")
                continue
            }

            // 7. Ordered List (supports nested sub-bullets inside numbered items and explicit start="N")
            if let startNum = orderedListStartNumber(trimmed) {
                var listItems: [String] = []
                while i < lines.count {
                    let lTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    guard let content = orderedListContent(lTrim) else { break }
                    var itemHTML = renderInline(content)
                    i += 1

                    var subBullets: [String] = []
                    while i < lines.count {
                        let subRaw = lines[i]
                        let subTrim = subRaw.trimmingCharacters(in: .whitespaces)
                        if subTrim.isEmpty {
                            // Allow blank line before nested sub-bullets or next ordered step
                            if i + 1 < lines.count {
                                let nextRaw = lines[i + 1]
                                let nextTrim = nextRaw.trimmingCharacters(in: .whitespaces)
                                let isIndentedBullet = isIndentedLine(nextRaw) && isUnorderedListItem(nextTrim)
                                if isIndentedBullet || isOrderedListItem(nextTrim) {
                                    i += 1
                                    continue
                                }
                            }
                            break
                        }
                        if isIndentedLine(subRaw) && isUnorderedListItem(subTrim) {
                            let subContent = String(subTrim.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                            subBullets.append("<li>\(renderInline(subContent))</li>")
                            i += 1
                            continue
                        }
                        break
                    }
                    if !subBullets.isEmpty {
                        itemHTML += "\n<ul class=\"nested-list\">\n\(subBullets.joined(separator: "\n"))\n</ul>"
                    }
                    listItems.append("<li>\(itemHTML)</li>")
                }
                let startAttr = startNum != 1 ? " start=\"\(startNum)\"" : ""
                html.append("<ol\(startAttr)>\n\(listItems.joined(separator: "\n"))\n</ol>")
                continue
            }

            // 8. Paragraph (gather contiguous plain lines)
            var paraLines: [String] = []
            while i < lines.count {
                let pTrim = lines[i].trimmingCharacters(in: .whitespaces)
                var fenceProbe = BacktickFence()
                if pTrim.isEmpty || fenceProbe.consume(pTrim) || pTrim.hasPrefix(">")
                    || isStandaloneHTMLCommentLine(pTrim)
                    || parseStandaloneImageLine(pTrim) != nil
                    || parseHeading(pTrim) != nil || isUnorderedListItem(pTrim) || isOrderedListItem(pTrim) {
                    break
                }
                if i + 1 < lines.count && pTrim.contains("|") && isTableSeparator(lines[i + 1]) {
                    break
                }
                paraLines.append(pTrim)
                i += 1
            }
            if !paraLines.isEmpty {
                html.append("<p>\(renderInline(paraLines.joined(separator: " ")))</p>")
            } else {
                i += 1
            }
        }

        return html.joined(separator: "\n")
    }

    // MARK: - Inline Markdown & Escaping

    public static func renderInline(_ raw: String) -> String {
        // Protect inline code spans first so symbols inside code are never formatted as bold/italic.
        var codePlaceholders: [String] = []
        var working = raw
        do {
            let ns = working as NSString
            let matches = inlineCodeRegex.matches(in: working, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var rebuilt = ""
                var cursor = 0
                for m in matches {
                    rebuilt += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                    let inner = ns.substring(with: m.range(at: 1))
                    let token = "@@MEEKERCODE\(codePlaceholders.count)@@"
                    codePlaceholders.append("<code>\(escapeHTML(inner))</code>")
                    rebuilt += token
                    cursor = m.range.location + m.range.length
                }
                rebuilt += ns.substring(from: cursor)
                working = rebuilt
            }
        }

        // Escape all raw HTML first to prevent XSS/HTML injection.
        var out = escapeHTML(working)

        // Markdown links [label](url): protect emitted anchor tags with placeholders before running
        // emphasis/citation regexes so URLs containing __, *, ~~, or [1] are never corrupted,
        // while still applying inline formatting to link labels (e.g. [**bold**](url)).
        var linkPlaceholders: [String] = []
        do {
            let ns = out as NSString
            let matches = markdownLinkRegex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var rebuilt = ""
                var cursor = 0
                for m in matches {
                    rebuilt += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                    let label = ns.substring(with: m.range(at: 1))
                    let rawURL = ns.substring(with: m.range(at: 2)).replacingOccurrences(of: "&amp;", with: "&")
                    let formattedLabel = applyInlineFormatting(label)
                    if let safeHref = sanitizeURL(rawURL) {
                        let token = "@@MEEKERLINK\(linkPlaceholders.count)@@"
                        linkPlaceholders.append("<a href=\"\(escapeHTML(safeHref))\">\(formattedLabel)</a>")
                        rebuilt += token
                    } else {
                        rebuilt += formattedLabel
                    }
                    cursor = m.range.location + m.range.length
                }
                rebuilt += ns.substring(from: cursor)
                out = rebuilt
            }
        }

        // Bold+Italic, Bold, Italic, Strikethrough, Citations
        out = applyInlineFormatting(out)

        // Restore links before code spans so inline code inside link labels renders properly.
        for (idx, htmlLink) in linkPlaceholders.enumerated() {
            out = out.replacingOccurrences(of: "@@MEEKERLINK\(idx)@@", with: htmlLink)
        }
        for (idx, htmlCode) in codePlaceholders.enumerated() {
            out = out.replacingOccurrences(of: "@@MEEKERCODE\(idx)@@", with: htmlCode)
        }
        return out
    }

    private static func applyInlineFormatting(_ input: String) -> String {
        var out = input
        out = replaceRegex(out, regex: boldItalicRegex, template: "<strong><em>$1</em></strong>")
        out = replaceRegex(out, regex: boldAsteriskRegex, template: "<strong>$1</strong>")
        out = replaceRegex(out, regex: boldUnderscoreRegex, template: "<strong>$1</strong>")
        out = replaceRegex(out, regex: italicRegex, template: "<em>$1</em>")
        out = replaceRegex(out, regex: strikethroughRegex, template: "<del>$1</del>")
        out = replaceRegex(out, regex: citationRegex, template: "<sup class=\"cite\">[$1]</sup>")
        return out
    }

    /// Extracts a single depth-balanced `<svg>...</svg>` root envelope (stripping HTML comments and
    /// failing closed to `""` if absent or unbalanced), then runs an outer fixpoint loop (failing closed
    /// to `""` on non-convergence) that strips active/SMIL/document/foreign-content breakout elements,
    /// parses every tag's attributes with a quote-aware character scanner (blocking all `on*` handlers,
    /// unsafe load attributes, and non-allowlisted `href`/`xlink:href`/`src`), and sanitizes `<style>`
    /// bodies and attribute values after single-pass HTML entity decoding and CSS escape/comment decoding
    /// (`@import`, `image-set()`, and strict `#fragment`-only `url(...)` including unclosed EOF `url(`).
    public static func sanitizeSVG(_ raw: String) -> String {
        guard var out = extractSVGEnvelope(from: raw) else {
            return ""
        }

        var converged = false
        for _ in 0..<32 {
            let before = out
            out = replaceRegex(out, regex: svgHTMLCommentRegex, template: " ")
            for _ in 0..<16 {
                let tagBefore = out
                out = replaceRegex(out, regex: svgDangerousPairedTagRegex, template: "")
                out = replaceRegex(out, regex: svgDangerousSingleTagRegex, template: "")
                if out == tagBefore { break }
            }
            out = sanitizeSVGTagsAndAttributes(in: out)
            guard let rebalanced = extractSVGEnvelope(from: out) else {
                return ""
            }
            out = rebalanced
            if out == before {
                converged = true
                break
            }
        }
        return converged ? out : ""
    }

    private static func extractSVGEnvelope(from raw: String) -> String? {
        let stripped = replaceRegex(raw, regex: svgHTMLCommentRegex, template: " ")
        let ns = stripped as NSString
        let matches = svgEnvelopeTokenRegex.matches(
            in: stripped,
            options: [],
            range: NSRange(location: 0, length: ns.length)
        )
        guard !matches.isEmpty else { return nil }

        var startLocation: Int?
        var depth = 0
        for match in matches {
            let token = ns.substring(with: match.range)
            let isClose = token.hasPrefix("</")
            if startLocation == nil {
                if isClose { continue }
                startLocation = match.range.location
                let inner = token.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
                if inner.hasSuffix("/") {
                    // Self-closing root `<svg .../>`: return just this tag and discard trailing markup.
                    return token
                }
                depth = 1
            } else if isClose {
                depth -= 1
                if depth == 0, let start = startLocation {
                    let end = match.range.location + match.range.length
                    return ns.substring(with: NSRange(location: start, length: end - start))
                }
            } else {
                let inner = token.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.hasSuffix("/") {
                    depth += 1
                }
            }
        }
        return nil
    }

    /// Quote-aware, zero-backtracking character scanner over opening/closing tags and `<style>` bodies.
    /// Validates XML tag/attribute names (eliminating dummy unmatched-quote names like `<script x'>`),
    /// canonicalizes closing tags (`</svg foo>` -> `</svg>`, `</script y">` -> `</script>`), parses
    /// zero-whitespace adjacent attributes cleanly, and prevents attribute-like text inside quoted
    /// values (`data-a=' src=x'`) from breaking quote boundaries.
    private static func sanitizeSVGTagsAndAttributes(in markup: String) -> String {
        var result = ""
        result.reserveCapacity(markup.count)
        var i = markup.startIndex
        let end = markup.endIndex

        func isSpace(_ ch: Character) -> Bool {
            ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "\u{000C}"
        }

        /// Advances past a tag's trailing attributes to its matching `>` (quote-aware on `= "..."` / `= '...'`).
        func skipTagRemainder(from start: String.Index) -> (afterClose: String.Index, closed: Bool) {
            var cursor = start
            while cursor < end {
                while cursor < end, isSpace(markup[cursor]) {
                    cursor = markup.index(after: cursor)
                }
                guard cursor < end else { return (cursor, false) }
                if markup[cursor] == ">" {
                    return (markup.index(after: cursor), true)
                }
                if markup[cursor] == "/" {
                    let afterSlash = markup.index(after: cursor)
                    if afterSlash < end, markup[afterSlash] == ">" {
                        return (markup.index(after: afterSlash), true)
                    }
                    cursor = afterSlash
                    continue
                }
                // Attribute name (unquoted; quotes inside names do not enter quoted value mode per HTML5 §13.2.5.33).
                while cursor < end,
                      !isSpace(markup[cursor]),
                      markup[cursor] != "=",
                      markup[cursor] != "/",
                      markup[cursor] != ">" {
                    cursor = markup.index(after: cursor)
                }
                while cursor < end, isSpace(markup[cursor]) {
                    cursor = markup.index(after: cursor)
                }
                if cursor < end, markup[cursor] == "=" {
                    cursor = markup.index(after: cursor)
                    while cursor < end, isSpace(markup[cursor]) {
                        cursor = markup.index(after: cursor)
                    }
                    if cursor < end, markup[cursor] == "\"" || markup[cursor] == "'" {
                        let quote = markup[cursor]
                        cursor = markup.index(after: cursor)
                        while cursor < end, markup[cursor] != quote {
                            cursor = markup.index(after: cursor)
                        }
                        if cursor < end, markup[cursor] == quote {
                            cursor = markup.index(after: cursor)
                        }
                    } else {
                        while cursor < end, !isSpace(markup[cursor]), markup[cursor] != ">" {
                            if markup[cursor] == "/" {
                                let afterSlash = markup.index(after: cursor)
                                if afterSlash < end, markup[afterSlash] == ">" { break }
                            }
                            cursor = markup.index(after: cursor)
                        }
                    }
                }
            }
            return (cursor, false)
        }

        while i < end {
            guard markup[i] == "<" else {
                result.append(markup[i])
                i = markup.index(after: i)
                continue
            }

            let next = markup.index(after: i)
            guard next < end else {
                result.append("<")
                break
            }

            let second = markup[next]
            if second == "/" {
                // Canonicalize closing tag (strip end-tag attributes like `</svg foo>` or `</script y">`).
                let nameStart = markup.index(after: next)
                var cursor = nameStart
                while cursor < end, !isSpace(markup[cursor]), markup[cursor] != "/", markup[cursor] != ">" {
                    cursor = markup.index(after: cursor)
                }
                let closeTagName = String(markup[nameStart..<cursor])
                let skipped = skipTagRemainder(from: cursor)
                guard skipped.closed else { break }
                if matchesRegex(closeTagName, regex: svgValidTagNameRegex) {
                    result.append("</")
                    result.append(closeTagName)
                    result.append(">")
                } else {
                    result.append(" ")
                }
                i = skipped.afterClose
                continue
            }

            if second == "!" || second == "?" {
                // Strip declarations / processing instructions (e.g. `<!DOCTYPE>`, `<?xml-stylesheet?>`).
                if let closeIdx = markup[next...].firstIndex(of: ">") {
                    result.append(" ")
                    i = markup.index(after: closeIdx)
                } else {
                    break
                }
                continue
            }

            // Read tag name.
            var cursor = next
            while cursor < end, !isSpace(markup[cursor]), markup[cursor] != "/", markup[cursor] != ">" {
                cursor = markup.index(after: cursor)
            }
            let tagName = String(markup[next..<cursor])
            guard !tagName.isEmpty else {
                result.append("<")
                i = next
                continue
            }

            // Parse attributes up to the matching unquoted `>`.
            var sanitizedAttrs: [String] = []
            var selfClosing = false
            var closedTag = false

            while cursor < end {
                while cursor < end, isSpace(markup[cursor]) {
                    cursor = markup.index(after: cursor)
                }
                guard cursor < end else { break }

                if markup[cursor] == ">" {
                    closedTag = true
                    cursor = markup.index(after: cursor)
                    break
                }
                if markup[cursor] == "/" {
                    let afterSlash = markup.index(after: cursor)
                    if afterSlash < end, markup[afterSlash] == ">" {
                        selfClosing = true
                        closedTag = true
                        cursor = markup.index(after: afterSlash)
                        break
                    }
                    cursor = afterSlash
                    continue
                }

                // Read attribute name.
                let nameStart = cursor
                while cursor < end,
                      !isSpace(markup[cursor]),
                      markup[cursor] != "=",
                      markup[cursor] != "/",
                      markup[cursor] != ">" {
                    cursor = markup.index(after: cursor)
                }
                let attrName = String(markup[nameStart..<cursor])
                guard !attrName.isEmpty else {
                    cursor = markup.index(after: cursor)
                    continue
                }

                while cursor < end, isSpace(markup[cursor]) {
                    cursor = markup.index(after: cursor)
                }

                var hasValue = false
                var attrValue = ""
                if cursor < end, markup[cursor] == "=" {
                    hasValue = true
                    cursor = markup.index(after: cursor)
                    while cursor < end, isSpace(markup[cursor]) {
                        cursor = markup.index(after: cursor)
                    }
                    if cursor < end, markup[cursor] == "\"" || markup[cursor] == "'" {
                        let quote = markup[cursor]
                        cursor = markup.index(after: cursor)
                        let valStart = cursor
                        while cursor < end, markup[cursor] != quote {
                            cursor = markup.index(after: cursor)
                        }
                        attrValue = String(markup[valStart..<cursor])
                        if cursor < end, markup[cursor] == quote {
                            cursor = markup.index(after: cursor)
                        }
                    } else {
                        let valStart = cursor
                        while cursor < end,
                              !isSpace(markup[cursor]),
                              markup[cursor] != ">" {
                            // Do not swallow trailing `/>` into an unquoted attribute value.
                            if markup[cursor] == "/" {
                                let afterSlash = markup.index(after: cursor)
                                if afterSlash < end, markup[afterSlash] == ">" {
                                    break
                                }
                            }
                            cursor = markup.index(after: cursor)
                        }
                        attrValue = String(markup[valStart..<cursor])
                    }
                }

                guard matchesRegex(attrName, regex: svgValidAttrNameRegex) else {
                    continue
                }

                let lowerName = attrName.lowercased()
                if lowerName.hasPrefix("on") || svgBlockedAttributeNames.contains(lowerName) {
                    continue
                }

                if lowerName == "href" || lowerName == "xlink:href" || lowerName == "src" {
                    guard hasValue, isSafeSVGHrefValue(attrValue) else { continue }
                    let decoded = decodeSVGEntitiesSinglePass(attrValue)
                    sanitizedAttrs.append("\(attrName)=\"\(escapeSVGAttrValue(decoded))\"")
                } else if hasValue {
                    let safeVal = sanitizeSVGAttributeValue(attrValue, isStyleAttribute: lowerName == "style")
                    sanitizedAttrs.append("\(attrName)=\"\(escapeSVGAttrValue(safeVal))\"")
                } else {
                    sanitizedAttrs.append(attrName)
                }
            }

            guard closedTag else { break }

            guard matchesRegex(tagName, regex: svgValidTagNameRegex) else {
                result.append(" ")
                i = cursor
                continue
            }

            result.append("<")
            result.append(tagName)
            for attr in sanitizedAttrs {
                result.append(" ")
                result.append(attr)
            }
            if selfClosing {
                result.append("/")
            }
            result.append(">")

            if tagName.lowercased() == "style", !selfClosing {
                // Sanitize the entire `<style>` body directly inside the scanner so dummy-quote attributes
                // (`<style x'>`) and CSS comments (`/* <foo a=" */`) can never skip CSS sanitization.
                let tail = String(markup[cursor..<end])
                let tailNS = tail as NSString
                if let boundary = svgStyleEndBoundaryRegex.firstMatch(
                    in: tail,
                    options: [],
                    range: NSRange(location: 0, length: tailNS.length)
                ) {
                    let bodySlice = tailNS.substring(to: boundary.range.location)
                    result.append(sanitizeSVGCSS(bodySlice, isStyleElement: true))
                    let closeKind = tailNS.substring(with: boundary.range(at: 1)).lowercased()
                    let boundaryIdx = markup.index(cursor, offsetBy: bodySlice.count)
                    if closeKind == "style" {
                        let afterTagName = markup.index(boundaryIdx, offsetBy: "</style".count)
                        let skipped = skipTagRemainder(from: afterTagName)
                        if skipped.closed {
                            result.append("</style>")
                            i = skipped.afterClose
                        } else {
                            i = end
                        }
                    } else {
                        // Stopped right before `</svg` for an unclosed `<style>` block.
                        i = boundaryIdx
                    }
                } else {
                    result.append(sanitizeSVGCSS(tail, isStyleElement: true))
                    i = end
                }
            } else {
                i = cursor
            }
        }
        return result
    }

    private static func sanitizeSVGAttributeValue(_ raw: String, isStyleAttribute: Bool) -> String {
        var value = sanitizeSVGCSS(raw, isStyleElement: false)
        if !isStyleAttribute {
            value = replaceRegex(value, regex: svgUnsafeSchemeRegex, template: "")
        }
        return value
    }

    private static func escapeSVGAttrValue(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for ch in value {
            switch ch {
            case "&": out.append("&amp;")
            case "\"": out.append("&quot;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            default: out.append(ch)
            }
        }
        return out
    }

    private static func sanitizeSVGCSS(_ raw: String, isStyleElement: Bool) -> String {
        var out = decodeSVGEntitiesSinglePass(raw)
        out = replaceRegex(out, regex: svgCSSCommentRegex, template: " ")
        out = decodeCSSBackslashEscapes(out)
        out = replaceRegex(out, regex: svgCSSCommentRegex, template: " ")
        out = replaceRegex(out, regex: svgCSSImportRegex, template: " ")
        out = replaceSVGImageSetCalls(in: out)
        out = replaceRegex(out, regex: svgUnsafeSchemeRegex, template: "")

        // Enforce strict `#fragment`-only allowlist on CSS `url(...)` (catching unclosed EOF `url(` too).
        do {
            let ns = out as NSString
            let matches = svgCSSUrlRegex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var rebuilt = ""
                var cursor = 0
                for m in matches {
                    rebuilt += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                    let closing = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
                    let rawArg = m.range(at: 1).location != NSNotFound
                        ? ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                        : ""
                    let quote: String?
                    let unquoted: String
                    if rawArg.hasPrefix("\"") && rawArg.hasSuffix("\"") && rawArg.count >= 2 {
                        quote = "\""
                        unquoted = String(rawArg.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                    } else if rawArg.hasPrefix("'") && rawArg.hasSuffix("'") && rawArg.count >= 2 {
                        quote = "'"
                        unquoted = String(rawArg.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        quote = nil
                        unquoted = rawArg
                    }
                    if closing == ")", matchesRegex(unquoted, regex: svgSafeFragmentRefRegex) {
                        if let quote {
                            rebuilt += "url(\(quote)\(unquoted)\(quote))"
                        } else {
                            rebuilt += "url(\(unquoted))"
                        }
                    } else {
                        rebuilt += "none"
                    }
                    cursor = m.range.location + m.range.length
                }
                rebuilt += ns.substring(from: cursor)
                out = rebuilt
            }
        }

        if isStyleElement {
            // Prevent decoded entities (`&lt;/style&gt;`) from breaking out of `<style>` into SVG/HTML.
            out = out.replacingOccurrences(of: "<", with: " ")
        }
        return out
    }

    private static func replaceSVGImageSetCalls(in css: String) -> String {
        let ns = css as NSString
        let matches = svgCSSImageSetPrefixRegex.matches(in: css, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return css }

        var rebuilt = ""
        var cursor = 0
        for m in matches {
            guard m.range.location >= cursor else { continue }
            rebuilt += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            var scan = m.range.location + m.range.length
            var depth = 1
            var quote: unichar? = nil
            while scan < ns.length && depth > 0 {
                let ch = ns.character(at: scan)
                if let q = quote {
                    if ch == q { quote = nil }
                } else if ch == 0x22 || ch == 0x27 {
                    quote = ch
                } else if ch == 0x28 { // (
                    depth += 1
                } else if ch == 0x29 { // )
                    depth -= 1
                }
                scan += 1
            }
            rebuilt += "none"
            cursor = scan
        }
        rebuilt += ns.substring(from: cursor)
        return rebuilt
    }

    private static func decodeCSSBackslashEscapes(_ raw: String) -> String {
        let ns = raw as NSString
        let matches = svgCSSBackslashEscapeRegex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return raw }

        var rebuilt = ""
        var cursor = 0
        for m in matches {
            rebuilt += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            if m.range(at: 1).location != NSNotFound {
                let hex = ns.substring(with: m.range(at: 1))
                if let val = UInt32(hex, radix: 16),
                   val != 0,
                   val <= 0x10FFFF,
                   let scalar = UnicodeScalar(val) {
                    rebuilt.unicodeScalars.append(scalar)
                } else {
                    rebuilt.append("\u{FFFD}")
                }
            } else if m.range(at: 2).location != NSNotFound {
                rebuilt += ns.substring(with: m.range(at: 2))
            }
            cursor = m.range.location + m.range.length
        }
        rebuilt += ns.substring(from: cursor)
        return rebuilt
    }

    private static func decodeSVGEntitiesSinglePass(_ raw: String) -> String {
        let ns = raw as NSString
        let matches = svgEntitySinglePassRegex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return raw }

        var rebuilt = ""
        var cursor = 0
        for m in matches {
            rebuilt += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            if m.range(at: 1).location != NSNotFound {
                switch ns.substring(with: m.range(at: 1)).lowercased() {
                case "amp": rebuilt.append("&")
                case "lt": rebuilt.append("<")
                case "gt": rebuilt.append(">")
                case "quot": rebuilt.append("\"")
                default: break
                }
            } else if m.range(at: 2).location != NSNotFound {
                switch ns.substring(with: m.range(at: 2)).lowercased() {
                case "apos": rebuilt.append("'")
                case "lpar": rebuilt.append("(")
                case "rpar": rebuilt.append(")")
                case "bsol": rebuilt.append("\\")
                case "commat": rebuilt.append("@")
                case "colon": rebuilt.append(":")
                case "semi": rebuilt.append(";")
                case "tab": rebuilt.append("\t")
                case "newline": rebuilt.append("\n")
                default: break
                }
            } else if m.range(at: 4).location != NSNotFound {
                let hex = ns.substring(with: m.range(at: 4))
                if let val = UInt32(hex, radix: 16), val != 0, val <= 0x10FFFF, let scalar = UnicodeScalar(val) {
                    rebuilt.unicodeScalars.append(scalar)
                } else {
                    rebuilt.append("\u{FFFD}")
                }
            } else if m.range(at: 5).location != NSNotFound {
                let dec = ns.substring(with: m.range(at: 5))
                if let val = UInt32(dec, radix: 10), val != 0, val <= 0x10FFFF, let scalar = UnicodeScalar(val) {
                    rebuilt.unicodeScalars.append(scalar)
                } else {
                    rebuilt.append("\u{FFFD}")
                }
            }
            cursor = m.range.location + m.range.length
        }
        rebuilt += ns.substring(from: cursor)
        return rebuilt
    }

    private static func normalizedMimeType(_ raw: String) -> String {
        let base = raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? raw
        return base.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func safeDataURIMimeType(_ raw: String) -> String? {
        let normalized = normalizedMimeType(raw)
        return allowedRasterDataURIMimeTypes.contains(normalized) ? normalized : nil
    }

    private static func isSafeSVGHrefValue(_ raw: String) -> Bool {
        let decoded = decodeSVGEntitiesSinglePass(raw)
        let compact = String(decoded.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
        })
        guard !compact.isEmpty else { return false }
        if compact.hasPrefix("#") {
            return matchesRegex(compact, regex: svgSafeFragmentRefRegex)
        }
        let lower = compact.lowercased()
        guard lower.hasPrefix("data:") else { return false }
        let afterData = String(lower.dropFirst(5))
        guard let commaIdx = afterData.firstIndex(of: ",") else { return false }
        let meta = String(afterData[..<commaIdx])
        guard meta.hasSuffix(";base64") else { return false }
        let mime = String(meta.dropLast(";base64".count))
        return allowedRasterDataURIMimeTypes.contains(mime)
    }

    public static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func sanitizeURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" || scheme == "mailto" else {
            return nil
        }
        return trimmed
    }

    private static func parseStandaloneImageLine(_ line: String) -> (alt: String, src: String)? {
        guard line.hasPrefix("![") else { return nil }
        let ns = line as NSString
        guard let m = standaloneImageRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        guard line.hasPrefix("#") else { return nil }
        let ns = line as NSString
        guard let m = headingPrefixRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let hashes = m.range(at: 1).length
        let rest = ns.substring(from: m.range.location + m.range.length)
            .trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        return (hashes, rest)
    }

    /// Strips redundant leading `Figure N:` prefixes and trailing `(Source: ...)` clauses so
    /// neither HTML/PDF nor SwiftUI figure views duplicate figure numbers or source attributions.
    public static func sanitizeFigureCaption(_ raw: String, sourceNote: String? = nil) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("*") && s.hasSuffix("*") && s.count > 2 {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        s = replaceRegex(s, regex: figurePrefixRegex, template: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let src = sourceNote?.trimmingCharacters(in: .whitespacesAndNewlines), !src.isEmpty {
            s = stripTrailingParenthesizedSource(s, target: src, allowOptionalSourcePrefix: false)
            let bare = replaceRegex(src, regex: sourcePrefixRegex, template: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !bare.isEmpty {
                s = stripTrailingParenthesizedSource(s, target: bare, allowOptionalSourcePrefix: true)
            }
        }
        s = replaceRegex(s, regex: trailingSourceRegex, template: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s
    }

    private static func stripTrailingParenthesizedSource(
        _ text: String,
        target: String,
        allowOptionalSourcePrefix: Bool
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), !target.isEmpty else { return trimmed }
        let withoutClose = trimmed.dropLast()
        guard let targetRange = withoutClose.range(
            of: target,
            options: [.caseInsensitive, .anchored, .backwards]
        ) else {
            return trimmed
        }
        let beforeTarget = withoutClose[..<targetRange.lowerBound]
        if beforeTarget.hasSuffix("(") {
            return String(beforeTarget.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if allowOptionalSourcePrefix {
            let trimmedBefore = String(beforeTarget).trimmingCharacters(in: .whitespaces)
            if let sourceRange = trimmedBefore.range(
                of: "source:",
                options: [.caseInsensitive, .anchored, .backwards]
            ) {
                let beforeSource = trimmedBefore[..<sourceRange.lowerBound]
                if beforeSource.hasSuffix("(") {
                    return String(beforeSource.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return trimmed
    }

    private static func formatSourceDisplayLine(_ uri: String) -> String {
        guard let url = URL(string: uri), let rawHost = url.host, !rawHost.isEmpty else {
            return ""
        }
        let host = rawHost.lowercased().hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        if host.lowercased().contains("vertexaisearch.cloud.google.com") {
            return ""
        }
        let path = url.path == "/" ? "" : url.path
        let compact = "\(host)\(path)"
        if compact.count > 84 {
            return String(compact.prefix(81)) + "…"
        }
        return compact
    }

    private static func isUnorderedListItem(_ line: String) -> Bool {
        line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ")
    }

    private static func isIndentedLine(_ rawLine: String) -> Bool {
        rawLine.hasPrefix("  ") || rawLine.hasPrefix("\t")
    }

    private static func isOrderedListItem(_ line: String) -> Bool {
        matchesRegex(line, regex: orderedListPrefixRegex)
    }

    private static func orderedListStartNumber(_ line: String) -> Int? {
        let ns = line as NSString
        guard let m = orderedListPrefixRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return Int(ns.substring(with: m.range(at: 1)))
    }

    private static func orderedListContent(_ line: String) -> String? {
        let ns = line as NSString
        guard let m = orderedListPrefixRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(from: m.range.location + m.range.length)
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") || trimmed.contains("-") else { return false }
        let cells = splitTableCells(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            matchesRegex(cell, regex: tableSeparatorCellRegex)
        }
    }

    private static func splitTableCells(_ row: String) -> [String] {
        var s = row.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func parseTableAlignments(_ row: String) -> [String] {
        splitTableCells(row).map { cell in
            let left = cell.hasPrefix(":")
            let right = cell.hasSuffix(":")
            if left && right { return "center" }
            if right { return "right" }
            return "left"
        }
    }

    private static let inlineSparklineRegex = try! NSRegularExpression(
        pattern: #"(?i)\bspark(?:\s*:\s*\[([^\]]+)\]|(?:\s*\(([^)]+)\)))"#
    )
    private static let numericCellRegex = try! NSRegularExpression(
        pattern: #"^[+\-−~≈$€£¥]?\s*\d[\d,]*(?:\.\d+)?(?:\s*[%xXkKmMbBtT]|\s*(?:bp|bps|pts?|ms|s|yr|yrs|mo|GB|TB|GW|MW|MWh))?(?:\s*(?:→|->|–|-)\s*[+\-−~≈$€£¥]?\d[\d,]*(?:\.\d+)?(?:\s*[%xXkKmMbBtT])?)?$"#
    )

    /// Extracts compact Tufte inline sparkline data (`spark(10, 14, 22, 35)` or `spark:[10, 14, 22, 35]`)
    /// from KPI metric values/notes or Markdown table cells. Returns 3..40 finite values plus cleaned text.
    public static func extractInlineSparkline(_ raw: String) -> (cleaned: String, values: [Double]?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased().contains("spark") else {
            return (trimmed, nil)
        }
        let ns = trimmed as NSString
        guard let match = inlineSparklineRegex.firstMatch(
            in: trimmed,
            options: [],
            range: NSRange(location: 0, length: ns.length)
        ) else {
            return (trimmed, nil)
        }
        let bodyRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
        guard bodyRange.location != NSNotFound else { return (trimmed, nil) }
        let body = ns.substring(with: bodyRange)
        let parsed = body
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace })
            .compactMap { token -> Double? in
                let s = String(token)
                    .replacingOccurrences(of: "−", with: "-")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard let v = Double(s), v.isFinite else { return nil }
                return v
            }
        guard parsed.count >= 3, parsed.count <= 40 else { return (trimmed, nil) }
        let before = ns.substring(to: match.range.location)
        let after = ns.substring(from: match.range.location + match.range.length)
        let cleaned = (before + " " + after)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·|;-–—")))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned, parsed)
    }

    /// Renders a word-sized Edward Tufte inline SVG sparkline with min/max dots and crimson endpoint dot.
    public static func renderInlineSparklineSVG(
        _ values: [Double],
        width: Double = 72,
        height: Double = 18,
        accentHex: String = "#A62C2B",
        inkHex: String = "#444444"
    ) -> String {
        let finite = values.filter(\.isFinite).prefix(40)
        guard finite.count >= 2 else { return "" }
        let pts = Array(finite)
        let minV = pts.min() ?? 0
        let maxV = pts.max() ?? 1
        let span = max(1e-9, maxV - minV)
        let padX = 3.0
        let padY = 3.0
        let plotW = max(8.0, width - padX * 2)
        let plotH = max(6.0, height - padY * 2)
        let coords: [(x: Double, y: Double, v: Double)] = pts.enumerated().map { idx, val in
            let x = padX + (plotW * Double(idx)) / Double(max(1, pts.count - 1))
            let y = maxV == minV ? height / 2.0 : padY + plotH * (1.0 - (val - minV) / span)
            return (x, y, val)
        }
        let polyPoints = coords.map { String(format: "%.1f,%.1f", $0.x, $0.y) }.joined(separator: " ")
        var minIdx = 0
        var maxIdx = 0
        for i in pts.indices {
            if pts[i] < pts[minIdx] { minIdx = i }
            if pts[i] > pts[maxIdx] { maxIdx = i }
        }
        let last = coords[coords.count - 1]
        var dots = ""
        if minIdx != coords.count - 1 {
            let c = coords[minIdx]
            dots += String(format: "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"1.6\" fill=\"#666666\"/>", c.x, c.y)
        }
        if maxIdx != coords.count - 1 && maxIdx != minIdx {
            let c = coords[maxIdx]
            dots += String(format: "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"1.6\" fill=\"#666666\"/>", c.x, c.y)
        }
        dots += String(format: "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"2.2\" fill=\"%@\" />", last.x, last.y, escapeHTML(accentHex))
        return String(
            format: "<svg xmlns=\"http://www.w3.org/2000/svg\" class=\"tufte-sparkline\" viewBox=\"0 0 %.0f %.0f\" width=\"%.0f\" height=\"%.0f\" aria-hidden=\"true\"><polyline fill=\"none\" stroke=\"%@\" stroke-width=\"1.25\" stroke-linecap=\"round\" stroke-linejoin=\"round\" points=\"%@\"/>%@</svg>",
            width, height, width, height, escapeHTML(inkHex), polyPoints, dots
        )
    }

    /// Replaces inline `spark(v1, v2, ...)` / `spark:[...]` tokens in Markdown text with crisp Unicode block sparklines
    /// (`▂▄▆█ 10 → 35`) for native SwiftUI `Markdown` views while leaving inline code spans untouched.
    public static func formatSparklineUnicode(_ raw: String) -> String {
        guard raw.lowercased().contains("spark") else { return raw }
        let bars = Array("▁▂▃▄▅▆▇█")
        let segments = raw.split(separator: "`", omittingEmptySubsequences: false)
        var out: [String] = []
        out.reserveCapacity(segments.count)
        for (idx, seg) in segments.enumerated() {
            let str = String(seg)
            if idx % 2 == 1 {
                out.append(str)
                continue
            }
            var replaced = str
            var cursor = 0
            while cursor < (replaced as NSString).length {
                let ns = replaced as NSString
                guard let match = inlineSparklineRegex.firstMatch(
                    in: replaced,
                    options: [],
                    range: NSRange(location: cursor, length: ns.length - cursor)
                ) else { break }
                let token = ns.substring(with: match.range)
                let parsed = extractInlineSparkline(token)
                if let vals = parsed.values, let first = vals.first, let last = vals.last {
                    let lo = vals.min() ?? 0
                    let hi = vals.max() ?? 1
                    let span = max(1e-9, hi - lo)
                    let glyph = vals.map { v -> Character in
                        let norm = hi == lo ? 0.5 : (v - lo) / span
                        let bi = min(bars.count - 1, max(0, Int((norm * Double(bars.count - 1)).rounded())))
                        return bars[bi]
                    }
                    let fmt = { (v: Double) -> String in
                        v.rounded() == v ? String(Int(v)) : String(format: "%.1f", v)
                    }
                    let pretty = "\(String(glyph)) \(fmt(first)) → \(fmt(last))"
                    replaced = ns.replacingCharacters(in: match.range, with: pretty)
                    cursor = match.range.location + (pretty as NSString).length
                } else {
                    cursor = match.range.location + match.range.length
                }
            }
            out.append(replaced)
        }
        return out.joined(separator: "`")
    }

    private static func isNumericTableCell(_ raw: String) -> Bool {
        let extracted = extractInlineSparkline(raw)
        if extracted.values != nil { return true }
        let cleaned = extracted.cleaned
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        return matchesRegex(cleaned, regex: numericCellRegex)
    }

    private static func renderTableCellInline(_ raw: String) -> String {
        let parsed = extractInlineSparkline(raw)
        guard let values = parsed.values else {
            return renderInline(raw)
        }
        let svg = renderInlineSparklineSVG(values, width: 68, height: 16, accentHex: "#A62C2B", inkHex: "#444444")
        if parsed.cleaned.isEmpty {
            return "<span class=\"tufte-spark-wrap\">\(svg)</span>"
        }
        return "<span class=\"tufte-spark-wrap\"><span>\(renderInline(parsed.cleaned))</span>\(svg)</span>"
    }

    private static func renderTable(headers: [String], alignments: [String], rows: [[String]]) -> String {
        let numericCols: Set<Int> = Set(headers.indices.filter { col in
            if col < alignments.count && alignments[col] == "right" { return true }
            let nonEmpty = rows.compactMap { row -> String? in
                guard col < row.count else { return nil }
                let s = row[col].trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty || s == "—" || s == "-" || s == "N/A" ? nil : s
            }
            guard !nonEmpty.isEmpty else { return false }
            let numericCount = nonEmpty.filter(isNumericTableCell).count
            return Double(numericCount) / Double(nonEmpty.count) >= 0.7
        })

        let ths = headers.enumerated().map { idx, text in
            let isNum = numericCols.contains(idx)
            let align = isNum ? "right" : (idx < alignments.count ? alignments[idx] : "left")
            let cls = isNum ? " class=\"num\"" : ""
            return "<th\(cls) style=\"text-align:\(align)\">\(renderInline(text))</th>"
        }.joined()

        let trs = rows.map { cells in
            let tds = headers.indices.map { idx in
                let value = idx < cells.count ? cells[idx] : ""
                let isNum = numericCols.contains(idx)
                let align = isNum ? "right" : (idx < alignments.count ? alignments[idx] : "left")
                let cls = isNum ? " class=\"num\"" : ""
                return "<td\(cls) style=\"text-align:\(align)\">\(renderTableCellInline(value))</td>"
            }.joined()
            return "<tr>\(tds)</tr>"
        }.joined(separator: "\n")

        let tableHTML = """
        <table>
          <thead><tr>\(ths)</tr></thead>
          <tbody>
            \(trs)
          </tbody>
        </table>
        """
        return rows.count <= 8 ? "<div class=\"table-keep\">\n\(tableHTML)\n</div>" : tableHTML
    }

    private static func matchesRegex(_ text: String, regex: NSRegularExpression) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func replaceRegex(_ text: String, regex: NSRegularExpression, template: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}

public enum ResearchPDFDocumentError: Error, LocalizedError, Equatable, Sendable {
    case emptyContent

    public var errorDescription: String? {
        switch self {
        case .emptyContent:
            return "There is no research content to export yet."
        }
    }
}

/// Immutable, `Sendable` printable HTML payload assembled off `@MainActor` before handing off
/// to WebKit/UIKit print formatters.
public struct PreparedPrintableHTML: Equatable, Sendable {
    public let html: String
    public let documentTitle: String
    public let headerLabel: String
    public let filename: String

    public init(html: String, documentTitle: String, headerLabel: String, filename: String) {
        self.html = html
        self.documentTitle = documentTitle
        self.headerLabel = headerLabel
        self.filename = filename
    }
}

/// Pure, nonisolated document preparation pipeline for PDF and ZIP exports so HTML conversion,
/// SVG sanitization, base64 image encoding, and weekly digest aggregation can run off `@MainActor`.
public enum ResearchPDFDocumentBuilder {
    public static func prepareBriefHTML(
        for item: ActionItem,
        style: ReportStyle = .editorial
    ) throws -> PreparedPrintableHTML {
        let condensed = item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let detailed = item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (condensed?.isEmpty == false) || (detailed?.isEmpty == false) else {
            throw ResearchPDFDocumentError.emptyContent
        }
        let html = ResearchMarkdownHTMLConverter.buildPrintableHTML(
            title: item.title,
            condensed: condensed,
            detailed: detailed,
            sources: item.sources,
            style: style
        )
        return PreparedPrintableHTML(
            html: html,
            documentTitle: item.title,
            headerLabel: "MEEKER RESEARCH BRIEF",
            filename: ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: item.title)
        )
    }

    public static func prepareWhitePaperHTML(
        report: WhitePaperReport,
        assetsByFileName: [String: WhitePaperAssetPayload],
        style: ReportStyle
    ) throws -> PreparedPrintableHTML {
        guard !report.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ResearchPDFDocumentError.emptyContent
        }
        let html = ResearchMarkdownHTMLConverter.buildWhitePaperPrintableHTML(
            report: report,
            assetsByFileName: assetsByFileName,
            style: style
        )
        return PreparedPrintableHTML(
            html: html,
            documentTitle: report.title,
            headerLabel: "MEEKER WHITE PAPER",
            filename: ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: report.title)
        )
    }

    public static func prepareSessionHTML(
        title: String,
        transcript: String,
        liveSummary: String,
        ideasSummary: String,
        actionItems: [ActionItem],
        capturedAt: Date,
        compaction: CompactionMetrics? = nil,
        style: ReportStyle = .editorial
    ) throws -> PreparedPrintableHTML {
        let cleanedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTranscript.isEmpty || !liveSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !ideasSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ResearchPDFDocumentError.emptyContent
        }
        let content = MarkdownExporter.sessionPDFContent(
            title: title,
            transcript: cleanedTranscript,
            liveSummary: liveSummary,
            ideasSummary: ideasSummary,
            actionItems: actionItems,
            compaction: compaction,
            capturedAt: capturedAt
        )
        return try prepareMarkdownHTML(
            kicker: "Meeker Voice Session",
            title: title.isEmpty ? "Meeker Voice Session" : title,
            subtitle: content.subtitle,
            markdownBody: content.body,
            style: style
        )
    }

    public static func prepareMarkdownHTML(
        kicker: String,
        title: String,
        subtitle: String,
        summaryLabel: String? = nil,
        summaryText: String? = nil,
        markdownBody: String,
        sources: [GroundingSource]? = nil,
        style: ReportStyle = .editorial
    ) throws -> PreparedPrintableHTML {
        guard !markdownBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ResearchPDFDocumentError.emptyContent
        }
        let html = ResearchMarkdownHTMLConverter.buildDocumentPrintableHTML(
            kicker: kicker,
            title: title,
            subtitle: subtitle,
            summaryCalloutLabel: summaryLabel,
            summaryCalloutText: summaryText,
            markdownBody: markdownBody,
            sources: sources,
            style: style
        )
        return PreparedPrintableHTML(
            html: html,
            documentTitle: title,
            headerLabel: kicker.uppercased(),
            filename: ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: title)
        )
    }

    public static func prepareWeeklyDigestHTML(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        referenceDate: Date = Date(),
        style: ReportStyle = .editorial
    ) throws -> PreparedPrintableHTML {
        let digest = WeeklyDigestBuilder.build(
            sessions: sessions,
            actionItems: actionItems,
            referenceDate: referenceDate
        )
        return try prepareMarkdownHTML(
            kicker: "Meeker Weekly Digest",
            title: "\(digest.title) (\(DateFormatting.ymdString(referenceDate)))",
            subtitle: digest.subtitle,
            summaryLabel: "WEEKLY OVERVIEW",
            summaryText: digest.executiveSummary,
            markdownBody: digest.markdownBody,
            sources: digest.sources.isEmpty ? nil : digest.sources,
            style: style
        )
    }

    public static func suggestedBundleZipFilename(for title: String) -> String {
        let pdfName = ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: title)
        let stem = pdfName.hasSuffix(".pdf") ? String(pdfName.dropLast(4)) : pdfName
        return "\(stem)-whitepaper.zip"
    }
}
