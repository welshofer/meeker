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
            if !fence.consume(stripped) && stripped.hasPrefix("## ") {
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
        guard !assets.isEmpty else {
            let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [.markdown(id: "\(sectionId)-md-0", text: trimmed)]
        }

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
            if !fence.consume(trimmed), let img = parseStandaloneImageLine(trimmed) {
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
        let cleaned = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[^A-Za-z0-9\s-]"#, with: "", options: .regularExpression)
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
        let subtitleMeta = "\(dateLabel) · \(report.wordCount) words · \(report.estimatedReadMinutes) min read · \(figureCount) visual figure\(figureCount == 1 ? "" : "s") · \(report.sources.count) verified sources"

        var coverHTML = ""
        if let cover = report.coverAsset,
           let payload = assetsByFileName[cover.fileName] ?? assetsByFileName[cover.id] {
            let dataURI = "data:\(payload.mimeType);base64,\(payload.data.base64EncodedString())"
            coverHTML = """
            <div class="cover-hero-wrap">
              <img class="cover-hero" src="\(dataURI)" alt="\(escapeHTML(cover.title))" />
            </div>
            """
        }

        var metricsHTML = ""
        if let metrics = report.keyMetrics, !metrics.isEmpty {
            let cards = metrics.prefix(4).map { m -> String in
                let noteHTML = (m.note?.isEmpty == false) ? "<div class=\"metric-note\">\(escapeHTML(m.note!))</div>" : ""
                return """
                <div class="metric-card">
                  <div class="metric-val">\(escapeHTML(m.value))</div>
                  <div class="metric-label">\(escapeHTML(m.label))</div>
                  \(noteHTML)
                </div>
                """
            }.joined(separator: "\n")
            metricsHTML = "<section class=\"metrics-grid\">\(cards)</section>"
        }

        return buildDocumentPrintableHTML(
            kicker: "Meeker Research White Paper · \(chosenStyle.badgeLabel)",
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

        let bodyHTML = renderMarkdownBlocks(markdownBody, assets: whitePaperAssets, assetsByFileName: assetsByFileName)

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
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>\(escapedTitle)</title>
          <style>
            \(styleSheet(for: style))
          </style>
        </head>
        <body>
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
        h1, h2, h3, h4 {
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
        """
    }

    // MARK: - Block-Level GFM Markdown Parser

    public static func renderMarkdownBlocks(
        _ markdown: String,
        assets: [WhitePaperAsset] = [],
        assetsByFileName: [String: WhitePaperAssetPayload] = [:]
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

            // 1. Fenced code block
            if trimmed.hasPrefix("```") {
                var codeLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(escapeHTML(lines[i]))
                    i += 1
                }
                if i < lines.count { i += 1 }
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

                let figTag = meta?.figureNumber.map { "Figure \($0)" } ?? "Figure"
                let srcNoteHTML = (meta?.sourceNote?.isEmpty == false)
                    ? "<div class=\"fig-src\">\(escapeHTML(meta!.sourceNote!))</div>"
                    : ""
                let visualHTML: String
                if let payload {
                    if payload.mimeType.lowercased().contains("svg"),
                       let svgString = String(data: payload.data, encoding: .utf8),
                       svgString.contains("<svg") {
                        visualHTML = "<div class=\"svg-frame\">\(svgString)</div>"
                    } else {
                        let uri = "data:\(payload.mimeType);base64,\(payload.data.base64EncodedString())"
                        visualHTML = "<img src=\"\(uri)\" alt=\"\(escapeHTML(img.alt))\" />"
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
                        <span class="fig-tag">\(escapeHTML(figTag))</span>
                        <span>\(renderInline(captionText))</span>
                        \(srcNoteHTML)
                      </figcaption>
                    </figure>
                    """)
                }
                i += 1
                continue
            }

            // 2. Horizontal rule
            if trimmed.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil {
                html.append("<hr />")
                i += 1
                continue
            }

            // 3. ATX Heading (# .. ####)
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
                    guard let range = lTrim.range(of: #"^\d+\.\s+"#, options: .regularExpression) else { break }
                    let content = String(lTrim[range.upperBound...])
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
                if pTrim.isEmpty || pTrim.hasPrefix("```") || pTrim.hasPrefix(">")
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
        if let codeRegex = try? NSRegularExpression(pattern: #"`([^`]+)`"#) {
            let ns = working as NSString
            let matches = codeRegex.matches(in: working, range: NSRange(location: 0, length: ns.length))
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

        // Escape all raw HTML first to prevent XSS/HTML injection.
        var out = escapeHTML(working)

        // Markdown links [label](url)
        if let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)\s]+)\)"#) {
            let ns = out as NSString
            let matches = linkRegex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            var rebuilt = ""
            var cursor = 0
            for m in matches {
                rebuilt += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                let label = ns.substring(with: m.range(at: 1))
                let rawURL = ns.substring(with: m.range(at: 2)).replacingOccurrences(of: "&amp;", with: "&")
                if let safeHref = sanitizeURL(rawURL) {
                    rebuilt += "<a href=\"\(escapeHTML(safeHref))\">\(label)</a>"
                } else {
                    rebuilt += label
                }
                cursor = m.range.location + m.range.length
            }
            rebuilt += ns.substring(from: cursor)
            out = rebuilt
        }

        // Bold+Italic, Bold, Italic, Strikethrough
        out = replaceRegex(out, pattern: #"\*\*\*(.+?)\*\*\*"#, template: "<strong><em>$1</em></strong>")
        out = replaceRegex(out, pattern: #"\*\*(.+?)\*\*"#, template: "<strong>$1</strong>")
        out = replaceRegex(out, pattern: #"__(.+?)__"#, template: "<strong>$1</strong>")
        out = replaceRegex(out, pattern: #"(?<!\*)\*(?!\s)(.+?)(?<!\s)\*(?!\*)"#, template: "<em>$1</em>")
        out = replaceRegex(out, pattern: #"~~(.+?)~~"#, template: "<del>$1</del>")
        out = replaceRegex(out, pattern: #"\[(\d{1,2})\]"#, template: "<sup class=\"cite\">[$1]</sup>")

        for (idx, htmlCode) in codePlaceholders.enumerated() {
            out = out.replacingOccurrences(of: "@@MEEKERCODE\(idx)@@", with: htmlCode)
        }
        return out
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
        guard line.hasPrefix("!["),
              let regex = try? NSRegularExpression(pattern: #"^!\[([^\]]*)\]\(([^)\s]+)\)$"#) else {
            return nil
        }
        let ns = line as NSString
        guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        guard let range = line.range(of: #"^(#{1,4})\s+"#, options: .regularExpression) else { return nil }
        let hashes = line[range].filter { $0 == "#" }.count
        let text = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (hashes, text)
    }

    /// Strips redundant leading `Figure N:` prefixes and trailing `(Source: ...)` clauses so
    /// neither HTML/PDF nor SwiftUI figure views duplicate figure numbers or source attributions.
    public static func sanitizeFigureCaption(_ raw: String, sourceNote: String? = nil) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("*") && s.hasSuffix("*") && s.count > 2 {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        s = replaceRegex(s, pattern: #"(?i)^figure\s+\d+\s*[:.—–-]\s*"#, template: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let src = sourceNote?.trimmingCharacters(in: .whitespacesAndNewlines), !src.isEmpty {
            let escapedFull = NSRegularExpression.escapedPattern(for: src)
            s = replaceRegex(s, pattern: #"(?i)\s*\("# + escapedFull + #"\)\s*$"#, template: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let bare = replaceRegex(src, pattern: #"(?i)^source:\s*"#, template: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !bare.isEmpty {
                let escapedBare = NSRegularExpression.escapedPattern(for: bare)
                s = replaceRegex(s, pattern: #"(?i)\s*\((?:source:\s*)?"# + escapedBare + #"\)\s*$"#, template: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        s = replaceRegex(s, pattern: #"(?i)\s*\(source:\s*[^)]+\)\s*$"#, template: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s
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
        line.range(of: #"^\d+\.\s+"#, options: .regularExpression) != nil
    }

    private static func orderedListStartNumber(_ line: String) -> Int? {
        guard let range = line.range(of: #"^\d+(?=\.\s+)"#, options: .regularExpression) else { return nil }
        return Int(line[range])
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") || trimmed.contains("-") else { return false }
        let cells = splitTableCells(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            cell.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil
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

    private static func renderTable(headers: [String], alignments: [String], rows: [[String]]) -> String {
        let ths = headers.enumerated().map { idx, text in
            let align = idx < alignments.count ? alignments[idx] : "left"
            return "<th style=\"text-align:\(align)\">\(renderInline(text))</th>"
        }.joined()

        let trs = rows.map { cells in
            let tds = headers.indices.map { idx in
                let value = idx < cells.count ? cells[idx] : ""
                let align = idx < alignments.count ? alignments[idx] : "left"
                return "<td style=\"text-align:\(align)\">\(renderInline(value))</td>"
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

    private static func replaceRegex(_ text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
