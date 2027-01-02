import Foundation

/// A single step in a structured mathematical derivation displayed during a Live Companion session.
public struct LiveMathStep: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let explanation: String
    public let latex: String
    public let mathML: String?

    public init(
        id: String = UUID().uuidString,
        explanation: String = "",
        latex: String,
        mathML: String? = nil
    ) {
        self.id = id
        self.explanation = explanation
        self.latex = latex
        self.mathML = mathML
    }

    private enum CodingKeys: String, CodingKey {
        case id, explanation, latex, mathML
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        self.explanation = (try? c.decodeIfPresent(String.self, forKey: .explanation)) ?? ""
        self.latex = (try? c.decodeIfPresent(String.self, forKey: .latex)) ?? ""
        self.mathML = try? c.decodeIfPresent(String.self, forKey: .mathML)
    }
}

/// A structured mathematical expression or solution emitted by Meeker Live Companion
/// (for example after reading an equation on camera) and rendered natively via WebKit MathML Core.
public struct LiveMathExpression: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let problemLatex: String?
    public let problemMathML: String?
    public let resultLatex: String
    public let resultMathML: String?
    public let steps: [LiveMathStep]
    public let note: String?
    public let createdAt: String?

    public init(
        id: String = UUID().uuidString,
        title: String,
        problemLatex: String? = nil,
        problemMathML: String? = nil,
        resultLatex: String,
        resultMathML: String? = nil,
        steps: [LiveMathStep] = [],
        note: String? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.title = title
        self.problemLatex = problemLatex
        self.problemMathML = problemMathML
        self.resultLatex = resultLatex
        self.resultMathML = resultMathML
        self.steps = steps
        self.note = note
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, problemLatex, problemMathML, resultLatex, resultMathML, steps, note, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Math Solution"
        self.problemLatex = try? c.decodeIfPresent(String.self, forKey: .problemLatex)
        self.problemMathML = try? c.decodeIfPresent(String.self, forKey: .problemMathML)
        self.resultLatex = (try? c.decodeIfPresent(String.self, forKey: .resultLatex)) ?? ""
        self.resultMathML = try? c.decodeIfPresent(String.self, forKey: .resultMathML)
        self.steps = (try? c.decodeIfPresent([LiveMathStep].self, forKey: .steps)) ?? []
        self.note = try? c.decodeIfPresent(String.self, forKey: .note)
        self.createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
    }
}

/// An image generated or transformed during a Live Companion session (such as a mathematical
/// coordinate-plane graph, a camera style remix like manga/cartoon/B&W, or a voice-prompted illustration).
public struct LiveGeneratedImage: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let caption: String?
    public let prompt: String
    public let mode: String
    public let mimeType: String
    public let imageBase64: String
    public let aspectRatio: String?
    public let model: String?
    public let createdAt: String?

    public init(
        id: String = UUID().uuidString,
        title: String,
        caption: String? = nil,
        prompt: String = "",
        mode: String = "illustration",
        mimeType: String = "image/jpeg",
        imageBase64: String,
        aspectRatio: String? = nil,
        model: String? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.title = title
        self.caption = caption
        self.prompt = prompt
        self.mode = mode
        self.mimeType = mimeType
        self.imageBase64 = imageBase64
        self.aspectRatio = aspectRatio
        self.model = model
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, caption, prompt, mode, mimeType, imageBase64, aspectRatio, model, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Generated Image"
        self.caption = try? c.decodeIfPresent(String.self, forKey: .caption)
        self.prompt = (try? c.decodeIfPresent(String.self, forKey: .prompt)) ?? ""
        self.mode = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? "illustration"
        self.mimeType = (try? c.decodeIfPresent(String.self, forKey: .mimeType)) ?? "image/jpeg"
        self.imageBase64 = (try? c.decodeIfPresent(String.self, forKey: .imageBase64)) ?? ""
        self.aspectRatio = try? c.decodeIfPresent(String.self, forKey: .aspectRatio)
        self.model = try? c.decodeIfPresent(String.self, forKey: .model)
        self.createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
    }

    /// Decodes the embedded base64 payload into raw image bytes.
    public var decodedImageData: Data? {
        Data(base64Encoded: imageBase64, options: .ignoreUnknownCharacters)
    }
}

/// Metadata for a visual (graph, camera remix, or generated image) persisted on a saved Memory session.
/// The binary image bytes live in cloud asset storage and are fetched via `/api/sessions/:id/assets/:assetId`.
public struct SessionSavedVisual: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let assetId: String
    public let title: String
    public let caption: String?
    public let prompt: String?
    public let mode: String
    public let mimeType: String
    public let aspectRatio: String?
    public let model: String?
    public let createdAt: String?

    public init(
        id: String = UUID().uuidString,
        assetId: String,
        title: String,
        caption: String? = nil,
        prompt: String? = nil,
        mode: String = "illustration",
        mimeType: String = "image/jpeg",
        aspectRatio: String? = nil,
        model: String? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.assetId = assetId
        self.title = title
        self.caption = caption
        self.prompt = prompt
        self.mode = mode
        self.mimeType = mimeType
        self.aspectRatio = aspectRatio
        self.model = model
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, assetId, title, caption, prompt, mode, mimeType, aspectRatio, model, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        self.assetId = (try? c.decodeIfPresent(String.self, forKey: .assetId)) ?? ""
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Visual"
        self.caption = try? c.decodeIfPresent(String.self, forKey: .caption)
        self.prompt = try? c.decodeIfPresent(String.self, forKey: .prompt)
        self.mode = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? "illustration"
        self.mimeType = (try? c.decodeIfPresent(String.self, forKey: .mimeType)) ?? "image/jpeg"
        self.aspectRatio = try? c.decodeIfPresent(String.self, forKey: .aspectRatio)
        self.model = try? c.decodeIfPresent(String.self, forKey: .model)
        self.createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
    }
}

/// Structured block parsed from Markdown notes / takeaways, keeping multi-line `$$...$$` / `\[...\]`
/// display equations intact alongside headings, bullets, numbered items, GFM tables, fenced code blocks,
/// blockquotes, horizontal rules, and paragraphs.
public enum MathMarkdownBlock: Hashable, Sendable {
    public enum TableAlignment: String, Hashable, Sendable {
        case left
        case center
        case right
    }

    case heading(level: Int, text: String)
    case listItem(indent: Bool, marker: String, text: String)
    case displayMath(latex: String)
    case paragraph(text: String)
    case table(headers: [String], alignments: [TableAlignment], rows: [[String]])
    case codeBlock(language: String?, code: String)
    case blockquote(lines: [String])
    case horizontalRule
}

/// Chronological entry parsed from a saved Memory conversation transcript.
public struct MemoryTranscriptEntry: Identifiable, Hashable, Sendable {
    public enum Role: String, Hashable, Sendable {
        case user
        case assistant
        case note
        case displayMath
    }

    public let id: Int
    public let role: Role
    public let speakerLabel: String?
    public let text: String

    public init(id: Int, role: Role, speakerLabel: String? = nil, text: String) {
        self.id = id
        self.role = role
        self.speakerLabel = speakerLabel
        self.text = text
    }
}

/// Zero-dependency, offline LaTeX-to-MathML Core compiler and MathML sanitizer for native WebKit rendering.
/// Runs with zero JavaScript and strict offline CSP (`default-src 'none'; style-src 'unsafe-inline';`).
public enum MathMLRenderer {
    // MARK: - Public Entry Points

    /// Resolves either sanitized direct MathML (when valid) or compiles LaTeX into native MathML Core.
    public static func renderMathML(
        latex: String,
        rawMathML: String? = nil,
        displayMode: Bool = true
    ) -> String {
        if let rawMathML, let clean = sanitizeMathML(rawMathML, displayMode: displayMode) {
            return clean
        }
        return latexToMathML(latex, displayMode: displayMode)
    }

    /// Compiles a standard LaTeX math expression into a `<math xmlns="http://www.w3.org/1998/Math/MathML">` block.
    public static func latexToMathML(_ rawLatex: String, displayMode: Bool = true) -> String {
        let stripped = stripOuterDelimiters(rawLatex)
        let tokens = tokenize(stripped)
        var parser = Parser(tokens: tokens, displayMode: displayMode)
        let body = parser.parseSequence(stopAt: [])
        let displayAttr = displayMode ? #" display="block""# : #" display="inline""#
        let inner = body.isEmpty ? "<mrow></mrow>" : body
        return #"<math xmlns="http://www.w3.org/1998/Math/MathML"\#(displayAttr)><mrow>\#(inner)</mrow></math>"#
    }

    /// Strictly sanitizes direct MathML input, permitting only MathML Core presentation tags and safe layout attributes.
    /// Returns `nil` if the input does not contain a `<math` root element or fails basic structure checks.
    public static func sanitizeMathML(_ raw: String, displayMode: Bool = true) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased().contains("<math") else { return nil }

        // Drop dangerous containers completely before tag filtering.
        var cleaned = trimmed
        for rx in dangerousBlockRegexes {
            cleaned = rx.stringByReplacingMatches(
                in: cleaned,
                range: NSRange(location: 0, length: (cleaned as NSString).length),
                withTemplate: ""
            )
        }

        // Extract from <math ...> to </math>
        let ns = cleaned as NSString
        guard let mathMatch = mathEnvelopeRegex.firstMatch(in: cleaned, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let rawEnvelope = ns.substring(with: mathMatch.range)

        // Rebuild strictly from allowed presentation MathML tags & attributes.
        let envelopeNS = rawEnvelope as NSString
        let tagMatches = xmlTagRegex.matches(in: rawEnvelope, range: NSRange(location: 0, length: envelopeNS.length))
        var out = ""
        var cursor = 0
        var sawMathOpen = false

        for m in tagMatches {
            if m.range.location > cursor {
                let textChunk = envelopeNS.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                out += escapeXMLTextPreservingEntities(textChunk)
            }
            let fullTag = envelopeNS.substring(with: m.range)
            let isClosing = fullTag.hasPrefix("</")
            let isSelfClosing = fullTag.hasSuffix("/>")
            let name = envelopeNS.substring(with: m.range(at: 1)).lowercased()

            if allowedMathMLTags.contains(name) {
                if isClosing {
                    out += "</\(name)>"
                } else {
                    let attrSlice = m.range(at: 2).location != NSNotFound
                        ? envelopeNS.substring(with: m.range(at: 2))
                        : ""
                    var safeAttrs = filterSafeAttributes(attrSlice, tagName: name)
                    if name == "math" {
                        sawMathOpen = true
                        if !safeAttrs.contains("xmlns=") {
                            safeAttrs = #" xmlns="http://www.w3.org/1998/Math/MathML""# + safeAttrs
                        }
                        if !safeAttrs.contains("display=") {
                            safeAttrs += displayMode ? #" display="block""# : #" display="inline""#
                        }
                    }
                    out += "<\(name)\(safeAttrs)\(isSelfClosing ? " /" : "")>"
                }
            }
            cursor = m.range.location + m.range.length
        }

        if cursor < envelopeNS.length {
            out += escapeXMLTextPreservingEntities(envelopeNS.substring(from: cursor))
        }

        guard sawMathOpen, out.contains("</math>") else { return nil }
        return out
    }

    /// Builds a self-contained, zero-JavaScript, offline HTML document rendering native WebKit MathML Core.
    public static func buildDisplayHTML(
        latex: String,
        rawMathML: String? = nil,
        isDark: Bool,
        fontSizePt: Double = 20,
        displayMode: Bool = true,
        centered: Bool = true
    ) -> String {
        let mathML = renderMathML(latex: latex, rawMathML: rawMathML, displayMode: displayMode)
        let ink = isDark ? "#F5F2EE" : "#181512"
        let clampedFont = max(13, min(30, fontSizePt))
        let justify = centered ? "center" : "flex-start"

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline';" />
          <style>
            :root { color-scheme: \(isDark ? "dark" : "light"); }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              background: transparent;
              color: \(ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
              -webkit-text-size-adjust: 100%;
            }
            .math-stage {
              display: flex;
              align-items: center;
              justify-content: \(justify);
              min-width: 100%;
              width: max-content;
              padding: 3px 4px;
            }
            math {
              font-family: math, "STIX Two Math", "Cambria Math", "Apple Symbols", "Times New Roman", serif;
              font-size: \(String(format: "%.1f", clampedFont))px;
              line-height: 1.2;
              color: \(ink);
            }
            mtable {
              border-spacing: 0.55em 0.3em;
            }
          </style>
        </head>
        <body>
          <div class="math-stage">\(mathML)</div>
        </body>
        </html>
        """
    }

    /// A parsed segment of mixed natural-language prose and LaTeX math expressions.
    public enum MathTextSegment: Hashable, Sendable {
        case text(String)
        case inlineMath(String)
        case blockMath(String)
    }

    /// Splits a prose string containing `$...$`, `$$...$$`, `\(...\)`, or `\[...\]` into text and math segments.
    /// Carefully ignores currency values like `$15` or `$5 to $20` while converting real math expressions such as
    /// `$y = x^2 - 8x + 15$` or `$$\int \sin(x)\,dx = -\cos(x) + C$$`.
    public static func splitInlineMath(_ text: String) -> [MathTextSegment] {
        guard !text.isEmpty else { return [] }
        let chars = Array(text)
        let n = chars.count
        var segments: [MathTextSegment] = []
        var textBuffer = ""
        var i = 0

        func flushText() {
            if !textBuffer.isEmpty {
                segments.append(.text(textBuffer))
                textBuffer = ""
            }
        }

        func findClosing(_ delimiter: [Character], from start: Int, allowNewlines: Bool) -> Int? {
            let dLen = delimiter.count
            var j = start
            while j + dLen <= n {
                if !allowNewlines && (chars[j] == "\n" || chars[j] == "\r") {
                    return nil
                }
                if chars[j] == "\\" && delimiter == ["$"] && j + 1 < n && chars[j + 1] == "$" {
                    j += 2
                    continue
                }
                var matches = true
                for k in 0..<dLen {
                    if chars[j + k] != delimiter[k] {
                        matches = false
                        break
                    }
                }
                if matches {
                    return j
                }
                j += 1
            }
            return nil
        }

        while i < n {
            // Escaped dollar sign: \$ -> literal $
            if chars[i] == "\\" && i + 1 < n && chars[i + 1] == "$" {
                textBuffer.append("$")
                i += 2
                continue
            }

            // Block display math: $$...$$
            if chars[i] == "$" && i + 1 < n && chars[i + 1] == "$" {
                if let end = findClosing(["$", "$"], from: i + 2, allowNewlines: true) {
                    let inner = String(chars[(i + 2)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !inner.isEmpty {
                        flushText()
                        segments.append(.blockMath(inner))
                        i = end + 2
                        continue
                    }
                }
            }

            // Block display math: \[...\]
            if chars[i] == "\\" && i + 1 < n && chars[i + 1] == "[" {
                if let end = findClosing(["\\", "]"], from: i + 2, allowNewlines: true) {
                    let inner = String(chars[(i + 2)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !inner.isEmpty {
                        flushText()
                        segments.append(.blockMath(inner))
                        i = end + 2
                        continue
                    }
                }
            }

            // Inline math: \(...\)
            if chars[i] == "\\" && i + 1 < n && chars[i + 1] == "(" {
                if let end = findClosing(["\\", ")"], from: i + 2, allowNewlines: false) {
                    let inner = String(chars[(i + 2)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !inner.isEmpty {
                        flushText()
                        segments.append(.inlineMath(inner))
                        i = end + 2
                        continue
                    }
                }
            }

            // Inline math: $...$ (guard against currency like "$15" or "$5 and $10")
            if chars[i] == "$" && (i + 1 < n && chars[i + 1] != "$") {
                if let end = findClosing(["$"], from: i + 1, allowNewlines: false) {
                    let rawInner = String(chars[(i + 1)..<end])
                    if looksLikeInlineMath(rawInner) {
                        flushText()
                        segments.append(.inlineMath(rawInner.trimmingCharacters(in: .whitespaces)))
                        i = end + 1
                        continue
                    }
                }
            }

            // Bare chemistry & SI macros outside $...$: \ce{...}, \qty{...}{...}, \SI{...}{...}, \si{...}
            if chars[i] == "\\", let end = matchBareChemOrSIMacro(in: chars, at: i) {
                let macroText = String(chars[i..<end])
                flushText()
                segments.append(.inlineMath(macroText))
                i = end
                continue
            }

            textBuffer.append(chars[i])
            i += 1
        }

        flushText()
        return segments
    }

    private static func mayContainRenderableMath(_ text: String) -> Bool {
        text.contains("$")
            || text.contains("\\(")
            || text.contains("\\[")
            || text.contains("\\ce")
            || text.contains("\\qty")
            || text.contains("\\SI")
            || text.contains("\\si")
    }

    /// Reads a balanced `{...}` group starting at `start` (which must point to `{`).
    private static func readBalancedBraceGroup(
        in chars: [Character],
        from start: Int,
        allowNewlines: Bool = true
    ) -> (content: String, nextIndex: Int)? {
        guard start < chars.count, chars[start] == "{" else { return nil }
        var depth = 0
        var j = start
        while j < chars.count {
            let ch = chars[j]
            if !allowNewlines && (ch == "\n" || ch == "\r") {
                return nil
            }
            if ch == "\\" && j + 1 < chars.count {
                let escaped = chars[j + 1]
                if escaped == "{" || escaped == "}" || escaped == "\\" {
                    j += 2
                    continue
                }
            }
            if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return (String(chars[(start + 1)..<j]), j + 1)
                }
            }
            j += 1
        }
        return nil
    }

    /// Matches bare `\ce{...}`, `\si{...}`, `\qty{...}{...}`, or `\SI{...}{...}` outside `$...$`.
    private static func matchBareChemOrSIMacro(in chars: [Character], at start: Int) -> Int? {
        let n = chars.count
        guard start < n, chars[start] == "\\" else { return nil }
        var j = start + 1
        guard j < n, chars[j].isLetter else { return nil }
        var cmd = ""
        while j < n && chars[j].isLetter {
            cmd.append(chars[j])
            j += 1
        }
        func skipHorizontalSpaces(_ idx: inout Int) {
            while idx < n && (chars[idx] == " " || chars[idx] == "\t") {
                idx += 1
            }
        }
        switch cmd {
        case "ce", "si":
            skipHorizontalSpaces(&j)
            guard let grp = readBalancedBraceGroup(in: chars, from: j, allowNewlines: false),
                  !grp.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return grp.nextIndex
        case "qty", "SI":
            skipHorizontalSpaces(&j)
            guard let first = readBalancedBraceGroup(in: chars, from: j, allowNewlines: false) else {
                return nil
            }
            var k = first.nextIndex
            skipHorizontalSpaces(&k)
            guard let second = readBalancedBraceGroup(in: chars, from: k, allowNewlines: false) else {
                return nil
            }
            let hasContent = !first.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !second.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return hasContent ? second.nextIndex : nil
        default:
            return nil
        }
    }

    /// Returns `true` when `text` contains at least one renderable inline or display LaTeX expression.
    public static func containsRenderableMath(_ text: String) -> Bool {
        guard mayContainRenderableMath(text) else { return false }
        return splitInlineMath(text).contains { seg in
            switch seg {
            case .text: return false
            case .inlineMath, .blockMath: return true
            }
        }
    }

    private static let inlineCurrencyProseRegex = try? NSRegularExpression(pattern: #"^\d[\d,.]*\s+[a-z]{2,}"#)
    private static let inlineBareNumberRegex = try? NSRegularExpression(pattern: #"^\d[\d,.]*$"#)
    private static let inlineShortSymbolRegex = try? NSRegularExpression(pattern: #"^[A-Za-z]{1,2}$"#)
    private static let mdHeadingRegex = try? NSRegularExpression(pattern: #"^(#{1,6})\s+"#)
    private static let mdNumberedListRegex = try? NSRegularExpression(pattern: #"^\d+\.\s+"#)
    private static let mdHorizontalRuleRegex = try? NSRegularExpression(pattern: #"^(?:(?:-[ \t]*){2,}-|(?:\*[ \t]*){2,}\*|(?:_[ \t]*){2,}_)$"#)
    private static let mdTableSeparatorCellRegex = try? NSRegularExpression(pattern: #"^:?-{1,}:?$"#)
    private static let unicodeTextWrapperRegex = try? NSRegularExpression(pattern: #"\\(?:text|mathrm|mathbf|operatorname|mathit)\{([^{}]*)\}"#)
    private static let unicodeFracRegex = try? NSRegularExpression(pattern: #"\\(?:d|t)?frac\{([^{}]+)\}\{([^{}]+)\}"#)
    private static let unicodeSqrtSingleRegex = try? NSRegularExpression(pattern: #"\\sqrt\{([A-Za-z0-9])\}"#)
    private static let unicodeSqrtGroupRegex = try? NSRegularExpression(pattern: #"\\sqrt\{([^{}]+)\}"#)
    private static let unicodeMultiSpaceRegex = try? NSRegularExpression(pattern: #"\s{2,}"#)

    private static let unicodeSymbolRules: [(NSRegularExpression, String)] = [
        (#"\\iint(?![A-Za-z])"#, "∬"),
        (#"\\iiint(?![A-Za-z])"#, "∭"),
        (#"\\oint(?![A-Za-z])"#, "∮"),
        (#"\\int(?![A-Za-z])"#, "∫"),
        (#"\\sum(?![A-Za-z])"#, "∑"),
        (#"\\prod(?![A-Za-z])"#, "∏"),
        (#"\\infty(?![A-Za-z])"#, "∞"),
        (#"\\pm(?![A-Za-z])"#, "±"),
        (#"\\mp(?![A-Za-z])"#, "∓"),
        (#"\\times(?![A-Za-z])"#, "×"),
        (#"\\cdot(?![A-Za-z])"#, "·"),
        (#"\\div(?![A-Za-z])"#, "÷"),
        (#"\\neq(?![A-Za-z])|\\ne(?![A-Za-z])"#, "≠"),
        (#"\\leq(?![A-Za-z])|\\le(?![A-Za-z])"#, "≤"),
        (#"\\geq(?![A-Za-z])|\\ge(?![A-Za-z])"#, "≥"),
        (#"\\approx(?![A-Za-z])"#, "≈"),
        (#"\\equiv(?![A-Za-z])"#, "≡"),
        (#"\\to(?![A-Za-z])|\\rightarrow(?![A-Za-z])"#, "→"),
        (#"\\Rightarrow(?![A-Za-z])"#, "⇒"),
        (#"\\leftarrow(?![A-Za-z])"#, "←"),
        (#"\\leftrightarrow(?![A-Za-z])"#, "↔"),
        (#"\\rightleftharpoons(?![A-Za-z])"#, "⇌"),
        (#"\\leftrightharpoons(?![A-Za-z])"#, "⇋"),
        (#"\\partial(?![A-Za-z])"#, "∂"),
        (#"\\nabla(?![A-Za-z])"#, "∇"),
        (#"\\pi(?![A-Za-z])"#, "π"),
        (#"\\theta(?![A-Za-z])"#, "θ"),
        (#"\\alpha(?![A-Za-z])"#, "α"),
        (#"\\beta(?![A-Za-z])"#, "β"),
        (#"\\gamma(?![A-Za-z])"#, "γ"),
        (#"\\delta(?![A-Za-z])"#, "δ"),
        (#"\\Delta(?![A-Za-z])"#, "Δ"),
        (#"\\lambda(?![A-Za-z])"#, "λ"),
        (#"\\mu(?![A-Za-z])"#, "μ"),
        (#"\\sigma(?![A-Za-z])"#, "σ"),
        (#"\\omega(?![A-Za-z])"#, "ω"),
        (#"\\Omega(?![A-Za-z])"#, "Ω"),
        (#"\\phi(?![A-Za-z])|\\varphi(?![A-Za-z])"#, "φ"),
        (#"\\left(?![A-Za-z])|\\right(?![A-Za-z])"#, ""),
        (#"\\qquad(?![A-Za-z])"#, "  "),
        (#"\\quad(?![A-Za-z])"#, " "),
        (#"\\,|\\;|\\:|\\!"#, " "),
        (#"\\(sin|cos|tan|cot|sec|csc|log|ln|exp|lim|max|min|det|arcsin|arccos|arctan)(?![A-Za-z])"#, "$1"),
    ].compactMap { pattern, repl in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, repl) }
    }

    private static let accessibleBackslashRules: [(NSRegularExpression, String)] = [
        (#"\\iint\b"#, " double integral of "),
        (#"\\iiint\b"#, " triple integral of "),
        (#"\\oint\b"#, " contour integral of "),
        (#"\\int\b"#, " integral of "),
        (#"\\sum\b"#, " sum of "),
        (#"\\prod\b"#, " product of "),
        (#"\\lim\b"#, " limit "),
        (#"\\infty\b"#, " infinity "),
        (#"\\pm\b"#, " plus or minus "),
        (#"\\mp\b"#, " minus or plus "),
        (#"\\times\b"#, " times "),
        (#"\\cdot\b"#, " times "),
        (#"\\div\b"#, " divided by "),
        (#"\\neq\b"#, " not equal to "),
        (#"\\leq?\b"#, " less than or equal to "),
        (#"\\geq?\b"#, " greater than or equal to "),
        (#"\\approx\b"#, " approximately "),
        (#"\\to\b|\\rightarrow\b"#, " approaches "),
        (#"\\Rightarrow\b"#, " implies "),
        (#"\\rightleftharpoons\b|\\leftrightharpoons\b"#, " in equilibrium with "),
        (#"\\xrightarrow\b"#, " yields "),
        (#"\\xleftarrow\b"#, " from "),
        (#"\\xrightleftharpoons\b"#, " in equilibrium with "),
        (#"\\pi\b"#, " pi "),
        (#"\\theta\b"#, " theta "),
        (#"\\alpha\b"#, " alpha "),
        (#"\\beta\b"#, " beta "),
        (#"\\gamma\b"#, " gamma "),
        (#"\\delta\b"#, " delta "),
        (#"\\Delta\b"#, " Delta "),
        (#"\\lambda\b"#, " lambda "),
        (#"\\sigma\b"#, " sigma "),
        (#"\\omega\b"#, " omega "),
        (#"\\sqrt\b"#, " square root of "),
        (#"\\frac\b|\\dfrac\b|\\tfrac\b"#, " fraction "),
        (#"\\left|\\right"#, ""),
        (#"\\,|\\;|\\:|\\!|\\quad|\\qquad"#, " "),
        (#"\\([a-zA-Z]+)"#, " $1 "),
    ].compactMap { pattern, repl in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, repl) }
    }

    private static let accessibleBracesRegex = try? NSRegularExpression(pattern: #"[{}]"#)
    private static let accessibleWhitespaceRegex = try? NSRegularExpression(pattern: #"\s+"#)

    private static func matchesRegex(_ rx: NSRegularExpression?, in text: String) -> Bool {
        guard let rx else { return false }
        return rx.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func looksLikeInlineMath(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 240 else { return false }
        // Standard LaTeX rule: $ followed by space or ending with space is usually currency/prose.
        if raw.first == " " || raw.last == " " { return false }
        // Reject obvious multi-word currency prose such as "15 to buy lunch and "
        if matchesRegex(inlineCurrencyProseRegex, in: trimmed) {
            return false
        }
        // Reject bare numbers like "$15" or "$20.50" (unless negative/signed like "$-5$")
        if matchesRegex(inlineBareNumberRegex, in: trimmed) {
            return false
        }
        if trimmed.contains("\\") || trimmed.contains("^") || trimmed.contains("_")
            || trimmed.contains("=") || trimmed.contains("<") || trimmed.contains(">") {
            return true
        }
        let hasOperator = trimmed.contains("+") || trimmed.contains("-") || trimmed.contains("*")
            || trimmed.contains("/") || trimmed.contains("±") || trimmed.contains("×") || trimmed.contains("÷")
        let hasParen = trimmed.contains("(") || trimmed.contains(")")
        let hasAbsBars = trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count >= 3
        let hasAlphaNum = trimmed.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
        if (hasOperator || hasParen || hasAbsBars) && hasAlphaNum {
            return true
        }
        // Single variable or short symbol like $x$, $y$, $C$, $dx$
        if matchesRegex(inlineShortSymbolRegex, in: trimmed) {
            return true
        }
        return false
    }

    /// Builds a self-contained, zero-JavaScript, offline HTML document that renders natural-language prose
    /// seamlessly interleaved with native WebKit MathML Core inline & display expressions.
    public static func buildMixedProseHTML(
        _ text: String,
        isDark: Bool,
        fontSizePt: Double = 17
    ) -> String {
        let ink = isDark ? "#F5F2EE" : "#181512"
        let codeBg = isDark ? "rgba(255,255,255,0.10)" : "rgba(24,21,18,0.08)"
        let clampedFont = max(13, min(24, fontSizePt))
        let segments = splitInlineMath(text)

        var bodyHTML = ""
        for segment in segments {
            switch segment {
            case .text(let prose):
                bodyHTML += formatSafeInlineMarkdown(prose)
            case .inlineMath(let expr):
                bodyHTML += latexToMathML(expr, displayMode: false)
            case .blockMath(let expr):
                bodyHTML += #"<div class="math-block">\#(latexToMathML(expr, displayMode: true))</div>"#
            }
        }

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline';" />
          <style>
            :root { color-scheme: \(isDark ? "dark" : "light"); }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              background: transparent;
              color: \(ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
              font-size: \(String(format: "%.1f", clampedFont))px;
              line-height: 1.44;
              -webkit-text-size-adjust: 100%;
              overflow-wrap: break-word;
            }
            .math-prose {
              padding: 2px 0;
            }
            strong { font-weight: 600; }
            em { font-style: italic; }
            code {
              font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
              font-size: 0.9em;
              padding: 1px 4px;
              border-radius: 4px;
              background: \(codeBg);
            }
            .math-block {
              display: flex;
              justify-content: center;
              overflow-x: auto;
              padding: 6px 4px;
              margin: 4px 0;
            }
            math {
              font-family: math, "STIX Two Math", "Cambria Math", "Apple Symbols", "Times New Roman", serif;
              color: \(ink);
            }
            math[display="inline"] {
              font-size: 1.06em;
              vertical-align: baseline;
            }
            math[display="block"] {
              font-size: 1.18em;
            }
          </style>
        </head>
        <body>
          <div class="math-prose">\(bodyHTML)</div>
        </body>
        </html>
        """
    }

    /// Safely converts basic inline Markdown (`**bold**`, `*italic*`, `` `code` ``) on already XML-escaped prose.
    private static func formatSafeInlineMarkdown(_ prose: String) -> String {
        var html = escapeXML(prose)
        let replacements: [(NSRegularExpression?, String)] = [
            (inlineCodeRegex, "<code>$1</code>"),
            (inlineBoldRegex, "<strong>$1</strong>"),
            (inlineItalicRegex, "<em>$1</em>"),
        ]
        for (rx, template) in replacements {
            guard let rx else { continue }
            html = rx.stringByReplacingMatches(
                in: html,
                range: NSRange(location: 0, length: (html as NSString).length),
                withTemplate: template
            )
        }
        return html.replacingOccurrences(of: "\n", with: "<br />")
    }

    private static let inlineCodeRegex = try? NSRegularExpression(pattern: #"`([^`\n]+)`"#)
    private static let inlineBoldRegex = try? NSRegularExpression(pattern: #"\*\*([^*\n]+)\*\*"#)
    private static let inlineItalicRegex = try? NSRegularExpression(pattern: #"(?<!\*)\*([^*\n]+)\*(?!\*)"#)

    /// Converts a string containing LaTeX math delimiters (or bare `\ce{...}`, `\qty{...}{...}`,
    /// `\SI{...}{...}`, `\si{...}` chemistry/SI macros) into clean Unicode mathematical text
    /// suitable for single-line previews, titles, search snippets, and plain-text / PDF summaries.
    /// Returns the original string unchanged when no renderable math is present.
    public static func prettyPlainText(for text: String) -> String {
        guard mayContainRenderableMath(text) else { return text }
        let segments = splitInlineMath(text)
        var hasMath = false
        for seg in segments {
            if case .inlineMath = seg { hasMath = true; break }
            if case .blockMath = seg { hasMath = true; break }
        }
        guard hasMath else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        for seg in segments {
            switch seg {
            case .text(let prose):
                out += prose
            case .inlineMath(let expr):
                out += unicodeMath(for: expr)
            case .blockMath(let expr):
                out += unicodeMath(for: expr)
            }
        }
        return out
    }

    /// Formats a standalone LaTeX math expression into compact, human-readable Unicode mathematical notation.
    public static func unicodeMath(for rawLatex: String) -> String {
        var s = stripOuterDelimiters(rawLatex)
        if s.contains("\\") {
            // Expand chemistry & SI macros (\ce, \qty, \SI, \si, \xrightarrow, \xleftarrow) first
            s = expandChemAndSIMacrosToUnicode(s)
            // Unwrap \text{...}, \mathrm{...}, \mathbf{...}
            s = replaceCompiledRegex(s, regex: unicodeTextWrapperRegex, template: "$1")
            // Simple fractions \frac{a}{b} -> (a)/(b) or a/b
            if s.contains("frac") {
                for _ in 0..<3 {
                    let next = replaceSimpleFractions(s)
                    if next == s { break }
                    s = next
                }
            }
            // Square roots \sqrt{x} -> √(x) or √x
            if s.contains("\\sqrt") {
                s = replaceCompiledRegex(s, regex: unicodeSqrtSingleRegex, template: "√$1")
                s = replaceCompiledRegex(s, regex: unicodeSqrtGroupRegex, template: "√($1)")
            }
            if s.contains("\\") {
                for (rx, repl) in unicodeSymbolRules {
                    s = replaceCompiledRegex(s, regex: rx, template: repl)
                    if !s.contains("\\") { break }
                }
            }
        }
        // Convert simple superscripts & subscripts (^{2}, ^2, _{0}, _0, ^{\infty}, ^{n}, etc.)
        if s.contains("^") || s.contains("_") {
            s = replaceUnicodeScripts(s)
        }
        // Clean remaining LaTeX grouping braces and spaces
        s = s.replacingOccurrences(of: "{", with: "")
            .replacingOccurrences(of: "}", with: "")
            .replacingOccurrences(of: " - ", with: " − ")
        s = replaceCompiledRegex(s, regex: unicodeMultiSpaceRegex, template: " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replaceCompiledRegex(_ input: String, regex: NSRegularExpression?, template: String) -> String {
        guard let rx = regex else { return input }
        return rx.stringByReplacingMatches(
            in: input,
            range: NSRange(location: 0, length: (input as NSString).length),
            withTemplate: template
        )
    }

    private static func replaceSimpleFractions(_ input: String) -> String {
        guard let rx = unicodeFracRegex else { return input }
        let ns = input as NSString
        let matches = rx.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var out = ""
        var cursor = 0
        for m in matches {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            let num = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let den = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            let numStr = num.contains(" ") || num.contains("+") || num.contains("-") ? "(\(num))" : num
            let denStr = den.contains(" ") || den.contains("+") || den.contains("-") ? "(\(den))" : den
            out += "\(numStr)/\(denStr)"
            cursor = m.range.location + m.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    private static func replaceUnicodeScripts(_ input: String) -> String {
        let supMap: [Character: String] = [
            "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
            "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
            "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
            "n": "ⁿ", "i": "ⁱ", "x": "ˣ", "y": "ʸ",
        ]
        let subMap: [Character: String] = [
            "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
            "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
            "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎",
            "n": "ₙ", "i": "ᵢ", "x": "ₓ", "k": "ₖ", "a": "ₐ", "e": "ₑ",
        ]
        func convert(_ text: String, map: [Character: String]) -> String? {
            var res = ""
            for ch in text {
                guard let mapped = map[ch] else { return nil }
                res += mapped
            }
            return res.isEmpty ? nil : res
        }

        let chars = Array(input)
        let n = chars.count
        var out = ""
        var i = 0
        while i < n {
            if (chars[i] == "^" || chars[i] == "_") && i + 1 < n {
                let isSup = chars[i] == "^"
                let map = isSup ? supMap : subMap
                if chars[i + 1] == "{" {
                    var j = i + 2
                    while j < n && chars[j] != "}" { j += 1 }
                    if j < n {
                        let inner = String(chars[(i + 2)..<j]).trimmingCharacters(in: .whitespaces)
                        if let converted = convert(inner, map: map) {
                            out += converted
                        } else {
                            out += "\(chars[i])\(inner)"
                        }
                        i = j + 1
                        continue
                    }
                } else {
                    let single = String(chars[i + 1])
                    if let converted = convert(single, map: map) {
                        out += converted
                    } else {
                        out += "\(chars[i])\(single)"
                    }
                    i += 2
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    /// Parses Markdown notes / takeaways into structured blocks while preserving multi-line
    /// `$$...$$` and `\[...\]` display math blocks, GFM tables, fenced code blocks, blockquotes,
    /// horizontal rules, and H1–H6 headings intact.
    public static func parseMarkdownBlocks(_ markdown: String) -> [MathMarkdownBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")
        var blocks: [MathMarkdownBlock] = []
        var i = 0

        while i < rawLines.count {
            let raw = rawLines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code blocks (3+ backticks or 3+ tildes, safely closed at EOF).
            // Parsed before display math, headings, tables, blockquotes, and rules so code stays verbatim.
            if let fence = parseOpeningCodeFence(trimmed) {
                var codeLines: [String] = []
                var j = i + 1
                while j < rawLines.count {
                    let innerTrimmed = rawLines[j].trimmingCharacters(in: .whitespaces)
                    if isClosingCodeFence(innerTrimmed, char: fence.char, minLength: fence.length) {
                        j += 1
                        break
                    }
                    codeLines.append(rawLines[j])
                    j += 1
                }
                blocks.append(.codeBlock(language: fence.language, code: codeLines.joined(separator: "\n")))
                i = j
                continue
            }

            // Single-line display math: $$...$$ or \[...\]
            if trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count > 4 {
                let inner = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty {
                    blocks.append(.displayMath(latex: inner))
                    i += 1
                    continue
                }
            }
            if trimmed.hasPrefix("\\[") && trimmed.hasSuffix("\\]") && trimmed.count > 4 {
                let inner = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty {
                    blocks.append(.displayMath(latex: inner))
                    i += 1
                    continue
                }
            }

            // Multi-line display math: opening $$ or \[ across lines
            if trimmed == "$$" || trimmed.hasPrefix("$$") || trimmed == "\\[" || trimmed.hasPrefix("\\[") {
                let closer = trimmed.hasPrefix("\\[") ? "\\]" : "$$"
                let openLen = 2
                var body = [String(trimmed.dropFirst(openLen))]
                var j = i + 1
                var foundClose = false
                while j < rawLines.count {
                    let lineT = rawLines[j].trimmingCharacters(in: .whitespaces)
                    if lineT == closer {
                        foundClose = true
                        break
                    }
                    if lineT.hasSuffix(closer) {
                        body.append(String(lineT.dropLast(closer.count)))
                        foundClose = true
                        break
                    }
                    body.append(rawLines[j])
                    j += 1
                }
                if foundClose {
                    let latex = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !latex.isEmpty {
                        blocks.append(.displayMath(latex: latex))
                        i = j + 1
                        continue
                    }
                }
            }

            // Headings (# through ######)
            if trimmed.hasPrefix("#"),
               let rx = mdHeadingRegex,
               let match = rx.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
               let headingRange = Range(match.range, in: trimmed) {
                let hashes = trimmed[headingRange].trimmingCharacters(in: .whitespaces)
                let title = String(trimmed[headingRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty {
                    blocks.append(.heading(level: hashes.count, text: title))
                    i += 1
                    continue
                }
            }

            // GFM Pipe Table (header row + alignment delimiter row + body rows)
            if !trimmed.hasPrefix(">"),
               i + 1 < rawLines.count {
                let headerSplit = splitTableRow(trimmed)
                if headerSplit.pipeCount > 0, !headerSplit.cells.isEmpty {
                    let sepTrimmed = rawLines[i + 1].trimmingCharacters(in: .whitespaces)
                    let sepSplit = splitTableRow(sepTrimmed)
                    if sepSplit.pipeCount > 0,
                       sepSplit.cells.count == headerSplit.cells.count,
                       sepSplit.cells.allSatisfy({ matchesRegex(mdTableSeparatorCellRegex, in: $0) }) {
                        let alignments = parseTableAlignments(sepSplit.cells)
                        let colCount = headerSplit.cells.count
                        var bodyRows: [[String]] = []
                        var j = i + 2
                        while j < rawLines.count {
                            let rowTrimmed = rawLines[j].trimmingCharacters(in: .whitespaces)
                            if rowTrimmed.isEmpty
                                || parseOpeningCodeFence(rowTrimmed) != nil
                                || rowTrimmed.hasPrefix(">")
                                || rowTrimmed.hasPrefix("$$")
                                || rowTrimmed.hasPrefix("\\[")
                                || matchesRegex(mdHeadingRegex, in: rowTrimmed)
                                || matchesRegex(mdHorizontalRuleRegex, in: rowTrimmed) {
                                break
                            }
                            let rowSplit = splitTableRow(rowTrimmed)
                            guard rowSplit.pipeCount > 0 else { break }
                            var cells = Array(rowSplit.cells.prefix(colCount))
                            if cells.count < colCount {
                                cells.append(contentsOf: repeatElement("", count: colCount - cells.count))
                            }
                            bodyRows.append(cells)
                            j += 1
                        }
                        blocks.append(.table(headers: headerSplit.cells, alignments: alignments, rows: bodyRows))
                        i = j
                        continue
                    }
                }
            }

            // Horizontal rules (---, ***, ___, including spaced variants like "- - -")
            if matchesRegex(mdHorizontalRuleRegex, in: trimmed) {
                blocks.append(.horizontalRule)
                i += 1
                continue
            }

            // Blockquotes (single- and multi-line > ...)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                var j = i
                while j < rawLines.count {
                    let qTrim = rawLines[j].trimmingCharacters(in: .whitespaces)
                    guard qTrim.hasPrefix(">") else { break }
                    let content = String(qTrim.dropFirst()).trimmingCharacters(in: .whitespaces)
                    quoteLines.append(content)
                    j += 1
                }
                while quoteLines.first?.isEmpty == true { quoteLines.removeFirst() }
                while quoteLines.last?.isEmpty == true { quoteLines.removeLast() }
                if !quoteLines.isEmpty {
                    blocks.append(.blockquote(lines: quoteLines))
                }
                i = j
                continue
            }

            // Bullets & numbered items
            let indent = raw.hasPrefix("  ") || raw.hasPrefix("\t")
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                blocks.append(.listItem(indent: indent, marker: indent ? "◦" : "•", text: String(trimmed.dropFirst(2))))
                i += 1
                continue
            }
            if trimmed.first?.isNumber == true,
               let rx = mdNumberedListRegex,
               let match = rx.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
               let numRange = Range(match.range, in: trimmed) {
                let num = String(trimmed[numRange]).trimmingCharacters(in: .whitespaces)
                blocks.append(.listItem(indent: indent, marker: num, text: String(trimmed[numRange.upperBound...])))
                i += 1
                continue
            }

            blocks.append(.paragraph(text: trimmed))
            i += 1
        }

        return blocks
    }

    private static func parseOpeningCodeFence(_ trimmed: String) -> (char: Character, length: Int, language: String?)? {
        guard trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~"),
              let ch = trimmed.first else {
            return nil
        }
        let count = trimmed.prefix { $0 == ch }.count
        guard count >= 3 else { return nil }
        let info = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        // Per CommonMark, backtick fence info strings cannot contain backticks (avoids mistaking ```code``` for a fence).
        if ch == "`" && info.contains("`") {
            return nil
        }
        let language = info.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
        return (ch, count, language)
    }

    private static func isClosingCodeFence(_ trimmed: String, char: Character, minLength: Int) -> Bool {
        guard trimmed.count >= minLength else { return false }
        return trimmed.allSatisfy { $0 == char }
    }

    /// Splits a GFM table row on top-level unescaped `|` characters while ignoring escaped `\|`,
    /// backtick code spans (`` `...` ``), and inline math spans (`$...$`, `$$...$$`, `\(...\)`).
    private static func splitTableRow(_ line: String) -> (cells: [String], pipeCount: Int) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return ([], 0) }
        let chars = Array(trimmed)
        let n = chars.count

        var rawCells: [String] = []
        var current = ""
        var pipeCount = 0
        var startsWithPipe = false
        var endsWithPipe = false
        var i = 0

        func findClosingBackticks(from start: Int, count: Int) -> Int? {
            var j = start
            while j < n {
                if chars[j] == "`" {
                    var run = 0
                    while j + run < n && chars[j + run] == "`" {
                        run += 1
                    }
                    if run == count {
                        return j
                    }
                    j += run
                    continue
                }
                j += 1
            }
            return nil
        }

        func findClosingSequence(_ seq: [Character], from start: Int) -> Int? {
            let sLen = seq.count
            var j = start
            while j + sLen <= n {
                if seq == ["$"] && chars[j] == "\\" && j + 1 < n && chars[j + 1] == "$" {
                    j += 2
                    continue
                }
                var matches = true
                for k in 0..<sLen {
                    if chars[j + k] != seq[k] {
                        matches = false
                        break
                    }
                }
                if matches {
                    return j
                }
                j += 1
            }
            return nil
        }

        while i < n {
            let ch = chars[i]

            // 1. Backtick code span (`...`, ``...``, etc.)
            if ch == "`" {
                var tickCount = 0
                while i + tickCount < n && chars[i + tickCount] == "`" {
                    tickCount += 1
                }
                if let closeIdx = findClosingBackticks(from: i + tickCount, count: tickCount) {
                    current += String(chars[i..<(closeIdx + tickCount)])
                    i = closeIdx + tickCount
                    continue
                }
                current += String(chars[i..<(i + tickCount)])
                i += tickCount
                continue
            }

            // 2. Backslash escapes outside code/math
            if ch == "\\" && i + 1 < n {
                let next = chars[i + 1]
                if next == "|" {
                    current.append("|")
                    i += 2
                    continue
                }
                if next == "\\" {
                    current.append("\\")
                    current.append("\\")
                    i += 2
                    continue
                }
                if next == "$" {
                    current.append("\\")
                    current.append("$")
                    i += 2
                    continue
                }
                if next == "(" {
                    if let closeIdx = findClosingSequence(["\\", ")"], from: i + 2) {
                        let inner = String(chars[(i + 2)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                        if !inner.isEmpty {
                            current += String(chars[i..<(closeIdx + 2)])
                            i = closeIdx + 2
                            continue
                        }
                    }
                }
            }

            // 3. Inline/block math spans (`$$...$$` or `$...$`)
            if ch == "$" {
                if i + 1 < n && chars[i + 1] == "$" {
                    if let closeIdx = findClosingSequence(["$", "$"], from: i + 2) {
                        let inner = String(chars[(i + 2)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                        if !inner.isEmpty {
                            current += String(chars[i..<(closeIdx + 2)])
                            i = closeIdx + 2
                            continue
                        }
                    }
                } else if i + 1 < n {
                    if let closeIdx = findClosingSequence(["$"], from: i + 1) {
                        let rawInner = String(chars[(i + 1)..<closeIdx])
                        if looksLikeInlineMath(rawInner) {
                            current += String(chars[i..<(closeIdx + 1)])
                            i = closeIdx + 1
                            continue
                        }
                    }
                }
            }

            // 4. Unescaped top-level pipe separator
            if ch == "|" {
                if i == 0 {
                    startsWithPipe = true
                }
                if i == n - 1 {
                    endsWithPipe = true
                }
                rawCells.append(current)
                current = ""
                pipeCount += 1
                i += 1
                continue
            }

            current.append(ch)
            i += 1
        }

        rawCells.append(current)

        if startsWithPipe && !rawCells.isEmpty {
            rawCells.removeFirst()
        }
        if endsWithPipe && !rawCells.isEmpty {
            rawCells.removeLast()
        }

        let cleaned = rawCells.map { $0.trimmingCharacters(in: .whitespaces) }
        return (cleaned, pipeCount)
    }

    private static func parseTableAlignments(_ separatorCells: [String]) -> [MathMarkdownBlock.TableAlignment] {
        separatorCells.map { cell in
            let left = cell.hasPrefix(":")
            let right = cell.hasSuffix(":")
            if left && right { return .center }
            if right { return .right }
            return .left
        }
    }

    /// Parses a Memory conversation transcript into chronological speaker/math entries so long
    /// conversations render cleanly turn-by-turn without hitting single-WebView height caps.
    public static func parseTranscriptEntries(_ transcript: String) -> [MemoryTranscriptEntry] {
        let rawLines = transcript.components(separatedBy: .newlines)
        var entries: [MemoryTranscriptEntry] = []
        var nextId = 0

        func appendEntry(role: MemoryTranscriptEntry.Role, speakerLabel: String? = nil, text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            entries.append(MemoryTranscriptEntry(id: nextId, role: role, speakerLabel: speakerLabel, text: trimmed))
            nextId += 1
        }

        var currentRole: MemoryTranscriptEntry.Role? = nil
        var currentSpeaker: String? = nil
        var buffer: [String] = []

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                appendEntry(role: currentRole ?? .note, speakerLabel: currentSpeaker, text: joined)
            }
            buffer = []
            currentRole = nil
            currentSpeaker = nil
        }

        var i = 0
        while i < rawLines.count {
            let raw = rawLines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushBuffer()
                i += 1
                continue
            }

            // Standalone display math block (single-line or multi-line $$...$$ or \[...\])
            if (trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count > 4)
                || (trimmed.hasPrefix("\\[") && trimmed.hasSuffix("\\]") && trimmed.count > 4) {
                flushBuffer()
                let inner = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty {
                    appendEntry(role: .displayMath, text: inner)
                    i += 1
                    continue
                }
            }
            if trimmed == "$$" || trimmed == "\\[" {
                let closer = trimmed == "\\[" ? "\\]" : "$$"
                var body: [String] = []
                var j = i + 1
                var foundClose = false
                while j < rawLines.count {
                    let lt = rawLines[j].trimmingCharacters(in: .whitespaces)
                    if lt == closer { foundClose = true; break }
                    body.append(rawLines[j])
                    j += 1
                }
                if foundClose {
                    flushBuffer()
                    appendEntry(role: .displayMath, text: body.joined(separator: "\n"))
                    i = j + 1
                    continue
                }
            }

            if trimmed.hasPrefix("You: ") || trimmed == "You:" {
                flushBuffer()
                let rest = trimmed.hasPrefix("You: ") ? String(trimmed.dropFirst(5)) : ""
                currentRole = .user
                currentSpeaker = "You"
                if !rest.isEmpty { buffer.append(rest) }
                i += 1
                continue
            }

            if trimmed.hasPrefix("Meeker: ") || trimmed == "Meeker:" {
                flushBuffer()
                var rest = trimmed.hasPrefix("Meeker: ") ? String(trimmed.dropFirst(8)) : ""
                if rest.hasPrefix("[Camera active] ") {
                    rest = String(rest.dropFirst("[Camera active] ".count))
                }
                currentRole = .assistant
                currentSpeaker = "Meeker"
                if !rest.isEmpty { buffer.append(rest) }
                i += 1
                continue
            }

            // Keep multi-line structured Meeker turns (like Problem / numbered steps / Result) grouped,
            // but split out standalone `Result: $$...$$` lines cleanly so display math stays crisp.
            if currentRole == .assistant {
                buffer.append(trimmed)
                i += 1
                continue
            }

            if currentRole == nil {
                currentRole = .note
            }
            buffer.append(trimmed)
            i += 1
        }

        flushBuffer()
        return entries
    }

    /// Renders an entire Markdown outline (headings, bullets, numbered steps, bold/italic,
    /// inline `$...$` MathML, and centered `$$...$$` display equations) into ONE zero-JS HTML document.
    public static func buildMarkdownOutlineHTML(
        _ markdown: String,
        isDark: Bool,
        fontSizePt: Double = 15,
        pagePaddingPx: Int = 0
    ) -> String {
        let blocksHTML = renderMarkdownBlocksHTML(parseMarkdownBlocks(markdown))
        return wrapMathDocumentHTML(
            bodyHTML: blocksHTML,
            isDark: isDark,
            fontSizePt: fontSizePt,
            pagePaddingPx: pagePaddingPx
        )
    }

    /// Renders an entire Memory conversation transcript chronologically (speaker labels,
    /// structured math steps, inline `$...$` MathML, centered `$$...$$` display equations,
    /// and imported document scans) into ONE zero-JS HTML document.
    public static func buildTranscriptHTML(
        _ transcript: String,
        wordCount: Int? = nil,
        isDark: Bool,
        fontSizePt: Double = 16,
        pagePaddingPx: Int = 16
    ) -> String {
        let entries = parseTranscriptEntries(transcript)
        var parts: [String] = []
        if let wordCount {
            parts.append(#"<div class="meta">\#(wordCount) words</div>"#)
        }
        for entry in entries {
            switch entry.role {
            case .user:
                let label = escapeXML((entry.speakerLabel ?? "You").uppercased())
                let content = renderMixedInlineHTML(entry.text)
                parts.append(#"<div class="turn"><div class="speaker user">\#(label)</div><div class="user-body">\#(content)</div></div>"#)
            case .assistant:
                let label = escapeXML((entry.speakerLabel ?? "Meeker").uppercased())
                let inner: String
                if entry.text.contains("\n") && (entry.text.contains("**") || entry.text.contains("1. ") || entry.text.contains("- ") || entry.text.contains("$$")) {
                    inner = renderMarkdownBlocksHTML(parseMarkdownBlocks(entry.text))
                } else {
                    inner = #"<div class="prose-body">\#(renderMixedInlineHTML(entry.text))</div>"#
                }
                parts.append(#"<div class="turn"><div class="speaker assistant">\#(label)</div>\#(inner)</div>"#)
            case .displayMath:
                parts.append(#"<div class="math-card">\#(latexToMathML(entry.text, displayMode: true))</div>"#)
            case .note:
                let content = renderMixedInlineHTML(entry.text)
                parts.append(#"<div class="turn"><div class="prose-body">\#(content)</div></div>"#)
            }
        }
        return wrapMathDocumentHTML(
            bodyHTML: parts.joined(separator: "\n"),
            isDark: isDark,
            fontSizePt: fontSizePt,
            pagePaddingPx: pagePaddingPx
        )
    }

    private static func renderMixedInlineHTML(_ text: String) -> String {
        var out = ""
        for segment in splitInlineMath(text) {
            switch segment {
            case .text(let prose):
                out += formatSafeInlineMarkdown(prose)
            case .inlineMath(let expr):
                out += latexToMathML(expr, displayMode: false)
            case .blockMath(let expr):
                out += #"<div class="math-card">\#(latexToMathML(expr, displayMode: true))</div>"#
            }
        }
        return out
    }

    private static func renderMarkdownBlocksHTML(_ blocks: [MathMarkdownBlock]) -> String {
        var parts: [String] = []
        for (idx, block) in blocks.enumerated() {
            switch block {
            case .heading(let level, let text):
                let clampedLevel = max(1, min(6, level))
                let cls = "md-h\(clampedLevel)"
                let topCls = idx == 0 ? " first" : ""
                parts.append(#"<h\#(clampedLevel) class="\#(cls)\#(topCls)">\#(renderMixedInlineHTML(text))</h\#(clampedLevel)>"#)
            case .displayMath(let latex):
                parts.append(#"<div class="math-card">\#(latexToMathML(latex, displayMode: true))</div>"#)
            case .listItem(let indent, let marker, let text):
                let indentCls = indent ? " indent" : ""
                parts.append(#"<div class="md-item\#(indentCls)"><span class="md-marker">\#(escapeXML(marker))</span><div class="md-text">\#(renderMixedInlineHTML(text))</div></div>"#)
            case .paragraph(let text):
                parts.append(#"<div class="md-p">\#(renderMixedInlineHTML(text))</div>"#)
            case .table(let headers, let alignments, let rows):
                let headerCells = headers.enumerated().map { colIdx, cell -> String in
                    let align = colIdx < alignments.count ? alignments[colIdx] : .left
                    return #"<th style="text-align:\#(align.rawValue)">\#(renderMixedInlineHTML(cell))</th>"#
                }.joined()
                let bodyHTML = rows.map { row -> String in
                    let rowCells = (0..<headers.count).map { colIdx -> String in
                        let cell = colIdx < row.count ? row[colIdx] : ""
                        let align = colIdx < alignments.count ? alignments[colIdx] : .left
                        return #"<td style="text-align:\#(align.rawValue)">\#(renderMixedInlineHTML(cell))</td>"#
                    }.joined()
                    return "<tr>\(rowCells)</tr>"
                }.joined(separator: "\n")
                parts.append(#"<div class="md-table-wrap"><table><thead><tr>\#(headerCells)</tr></thead><tbody>\#(bodyHTML)</tbody></table></div>"#)
            case .codeBlock(_, let code):
                parts.append(#"<pre class="md-code"><code>\#(escapeXML(code))</code></pre>"#)
            case .blockquote(let lines):
                var paragraphs: [[String]] = []
                var current: [String] = []
                for line in lines {
                    if line.isEmpty {
                        if !current.isEmpty {
                            paragraphs.append(current)
                            current = []
                        }
                    } else {
                        current.append(line)
                    }
                }
                if !current.isEmpty {
                    paragraphs.append(current)
                }
                let inner = paragraphs
                    .map { "<p>\(renderMixedInlineHTML($0.joined(separator: "\n")))</p>" }
                    .joined()
                parts.append(#"<blockquote class="md-quote">\#(inner)</blockquote>"#)
            case .horizontalRule:
                parts.append(#"<hr class="md-hr" />"#)
            }
        }
        return parts.joined(separator: "\n")
    }

    private static func wrapMathDocumentHTML(
        bodyHTML: String,
        isDark: Bool,
        fontSizePt: Double,
        pagePaddingPx: Int
    ) -> String {
        let ink = isDark ? "#F5F2EE" : "#181512"
        let secondaryInk = isDark ? "rgba(245,242,238,0.78)" : "rgba(24,21,18,0.74)"
        let muted = isDark ? "rgba(245,242,238,0.62)" : "rgba(24,21,18,0.58)"
        let amber = isDark ? "#F09B4B" : "#C96A1B"
        let cardBg = isDark ? "rgba(255,255,255,0.08)" : "rgba(24,21,18,0.06)"
        let codeBg = isDark ? "rgba(255,255,255,0.10)" : "rgba(24,21,18,0.08)"
        let codeBlockBg = isDark ? "rgba(255,255,255,0.07)" : "rgba(24,21,18,0.05)"
        let border = isDark ? "rgba(245,242,238,0.16)" : "rgba(24,21,18,0.14)"
        let tableHeaderBg = isDark ? "rgba(240,155,75,0.16)" : "rgba(201,106,27,0.12)"
        let tableHeaderBorder = isDark ? "rgba(240,155,75,0.34)" : "rgba(201,106,27,0.32)"
        let tableStripeBg = isDark ? "rgba(255,255,255,0.04)" : "rgba(201,106,27,0.04)"
        let quoteBg = isDark ? "rgba(240,155,75,0.10)" : "rgba(201,106,27,0.07)"
        let clampedFont = max(13, min(22, fontSizePt))
        let pad = max(0, min(32, pagePaddingPx))

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline';" />
          <style>
            :root { color-scheme: \(isDark ? "dark" : "light"); }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              background: transparent;
              color: \(ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
              font-size: \(String(format: "%.1f", clampedFont))px;
              line-height: 1.46;
              -webkit-text-size-adjust: 100%;
              overflow-wrap: break-word;
            }
            .math-doc {
              padding: \(pad)px;
              display: flex;
              flex-direction: column;
              gap: 8px;
            }
            .meta {
              font-size: 0.88em;
              color: \(muted);
              margin-bottom: 4px;
            }
            .turn {
              display: flex;
              flex-direction: column;
              gap: 4px;
              margin-bottom: 10px;
            }
            .speaker {
              font-size: 0.75em;
              font-weight: 700;
              letter-spacing: 0.04em;
            }
            .speaker.user { color: \(muted); }
            .speaker.assistant { color: \(amber); }
            .user-body {
              font-size: 1.05em;
              font-weight: 600;
              line-height: 1.4;
            }
            .prose-body {
              line-height: 1.48;
            }
            .md-h1, .md-h2, .md-h3, .md-h4, .md-h5, .md-h6 {
              margin: 0;
              line-height: 1.3;
            }
            .md-h1 {
              font-size: 1.24em;
              font-weight: 700;
              margin-top: 10px;
            }
            .md-h2 {
              font-size: 1.12em;
              font-weight: 700;
              margin-top: 8px;
            }
            .md-h3 {
              font-size: 1.02em;
              font-weight: 650;
              margin-top: 6px;
            }
            .md-h4 {
              font-size: 0.96em;
              font-weight: 650;
              margin-top: 5px;
            }
            .md-h5 {
              font-size: 0.90em;
              font-weight: 650;
              letter-spacing: 0.01em;
              color: \(secondaryInk);
              margin-top: 4px;
            }
            .md-h6 {
              font-size: 0.85em;
              font-weight: 650;
              letter-spacing: 0.03em;
              text-transform: uppercase;
              color: \(secondaryInk);
              margin-top: 4px;
            }
            .md-h1.first, .md-h2.first, .md-h3.first, .md-h4.first, .md-h5.first, .md-h6.first { margin-top: 0; }
            .md-item {
              display: flex;
              align-items: baseline;
              gap: 8px;
            }
            .md-item.indent {
              padding-left: 18px;
            }
            .md-marker {
              color: \(amber);
              font-size: 0.86em;
              font-weight: 650;
              min-width: 16px;
              flex-shrink: 0;
            }
            .md-item.indent .md-marker { color: \(muted); }
            .md-text { flex: 1; min-width: 0; }
            .md-p { margin: 0; }
            .md-table-wrap {
              width: 100%;
              max-width: 100%;
              overflow-x: auto;
              -webkit-overflow-scrolling: touch;
              margin: 4px 0;
              border-radius: 10px;
              border: 1px solid \(border);
            }
            .md-table-wrap table {
              width: 100%;
              border-collapse: collapse;
              font-size: 0.9em;
              line-height: 1.38;
              font-variant-numeric: tabular-nums;
            }
            .md-table-wrap th,
            .md-table-wrap td {
              padding: 7px 10px;
              vertical-align: top;
              border-bottom: 1px solid \(border);
              overflow-wrap: break-word;
            }
            .md-table-wrap th {
              font-weight: 650;
              color: \(ink);
              background: \(tableHeaderBg);
              border-bottom: 1.5px solid \(tableHeaderBorder);
            }
            .md-table-wrap tbody tr:nth-child(even) {
              background: \(tableStripeBg);
            }
            .md-table-wrap tbody tr:last-child td {
              border-bottom: none;
            }
            pre.md-code {
              max-width: 100%;
              margin: 4px 0;
              padding: 10px 12px;
              border-radius: 10px;
              background: \(codeBlockBg);
              border: 1px solid \(border);
              overflow-x: auto;
              -webkit-overflow-scrolling: touch;
              line-height: 1.42;
            }
            pre.md-code code {
              display: block;
              padding: 0;
              background: transparent;
              border-radius: 0;
              font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
              font-size: 0.86em;
              white-space: pre;
              overflow-wrap: normal;
            }
            blockquote.md-quote {
              margin: 4px 0;
              padding: 8px 12px;
              border-left: 3.5px solid \(amber);
              border-radius: 0 10px 10px 0;
              background: \(quoteBg);
              color: \(ink);
            }
            blockquote.md-quote p {
              margin: 0 0 6px 0;
            }
            blockquote.md-quote p:last-child {
              margin-bottom: 0;
            }
            hr.md-hr {
              width: 100%;
              border: none;
              border-top: 1px solid \(border);
              margin: 6px 0;
            }
            strong { font-weight: 650; }
            em { font-style: italic; }
            code {
              font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
              font-size: 0.9em;
              padding: 1px 4px;
              border-radius: 4px;
              background: \(codeBg);
            }
            .math-card {
              display: flex;
              justify-content: center;
              overflow-x: auto;
              padding: 8px 10px;
              margin: 4px 0;
              border-radius: 10px;
              background: \(cardBg);
            }
            math {
              font-family: math, "STIX Two Math", "Cambria Math", "Apple Symbols", "Times New Roman", serif;
              color: \(ink);
            }
            math[display="inline"] {
              font-size: 1.06em;
              vertical-align: baseline;
            }
            math[display="block"] {
              font-size: 1.18em;
            }
          </style>
        </head>
        <body>
          <div class="math-doc">\(bodyHTML)</div>
        </body>
        </html>
        """
    }

    /// Conservative initial height estimate (in points) for mixed prose + inline MathML before WebKit reports exact contentSize.
    public static func estimatedProseHeight(for text: String, widthPt: Double = 320, fontSizePt: Double = 17) -> Double {
        let charsPerLine = max(24.0, (widthPt / max(10.0, fontSizePt * 0.54)))
        let paragraphs = text.components(separatedBy: .newlines)
        var lines = 0.0
        for p in paragraphs {
            lines += max(1.0, ceil(Double(max(1, p.count)) / charsPerLine))
        }
        let blockBoost = Double(splitInlineMath(text).filter {
            if case .blockMath = $0 { return true }
            return false
        }.count) * 44.0
        return max(30.0, lines * (fontSizePt * 1.48) + 8.0 + blockBoost)
    }

    /// Estimates an initial intrinsic height (in points) for a LaTeX expression before WebKit finishes layout.
    public static func estimatedHeight(for latex: String, fontSizePt: Double = 20) -> Double {
        let lower = latex.lowercased()
        if lower.contains("\\begin{") {
            let rows = max(2, lower.components(separatedBy: "\\\\").count)
            return Double(rows) * (fontSizePt * 1.45) + 12
        }
        if lower.contains("\\frac") || lower.contains("\\dfrac") || lower.contains("\\binom")
            || lower.contains("\\sum") || lower.contains("\\prod") || lower.contains("\\int") || lower.contains("\\lim") {
            return max(44, fontSizePt * 2.4)
        }
        return max(30, fontSizePt * 1.65)
    }

    /// Builds a single self-contained, zero-JS HTML document rendering all derivation steps of a
    /// `LiveMathExpression` inside one `WKWebView` instead of spawning `N` WebViews per card.
    public static func buildStepsHTML(
        _ steps: [LiveMathStep],
        isDark: Bool,
        fontSizePt: Double = 16
    ) -> String {
        let ink = isDark ? "#F5F2EE" : "#181512"
        let secondary = isDark ? "rgba(245,242,238,0.68)" : "rgba(24,21,18,0.62)"
        let accent = "#D97706"
        let clampedFont = max(13, min(22, fontSizePt))

        var rowsHTML = ""
        for (idx, step) in steps.enumerated() {
            let explanation = step.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
            let latex = step.latex.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawMathML = step.mathML?.trimmingCharacters(in: .whitespacesAndNewlines)
            rowsHTML += #"<div class="math-step">"#
            if !explanation.isEmpty {
                rowsHTML += #"<div class="step-expl"><span class="step-num">\#(idx + 1).</span><span>\#(formatSafeInlineMarkdown(explanation))</span></div>"#
            }
            if !latex.isEmpty || !(rawMathML?.isEmpty ?? true) {
                let mathBlock: String
                if let rawMathML, !rawMathML.isEmpty,
                   let sanitized = sanitizeMathML(rawMathML, displayMode: true) {
                    mathBlock = sanitized
                } else {
                    mathBlock = latexToMathML(latex, displayMode: true)
                }
                rowsHTML += #"<div class="step-math">\#(mathBlock)</div>"#
            }
            rowsHTML += "</div>"
        }

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline';" />
          <style>
            :root { color-scheme: \(isDark ? "dark" : "light"); }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              background: transparent;
              color: \(ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
              -webkit-text-size-adjust: 100%;
            }
            .math-doc {
              display: flex;
              flex-direction: column;
              gap: 6px;
              padding: 1px 0;
            }
            .math-step {
              display: flex;
              flex-direction: column;
              gap: 2px;
            }
            .step-expl {
              display: flex;
              align-items: baseline;
              gap: 5px;
              font-size: 12px;
              line-height: 1.35;
              color: \(secondary);
            }
            .step-num {
              font-weight: 700;
              color: \(accent);
              flex-shrink: 0;
            }
            .step-math {
              padding-left: 14px;
              overflow-x: auto;
              padding-top: 1px;
              padding-bottom: 1px;
            }
            math {
              font-family: math, "STIX Two Math", "Cambria Math", "Apple Symbols", "Times New Roman", serif;
              font-size: \(String(format: "%.1f", clampedFont))px;
              color: \(ink);
            }
          </style>
        </head>
        <body>
          <div class="math-doc">\(rowsHTML)</div>
        </body>
        </html>
        """
    }

    /// Produces a readable VoiceOver / plain-text summary for a LaTeX expression.
    public static func accessibleSummary(for latex: String) -> String {
        var text = stripOuterDelimiters(latex)
        if text.contains("\\") {
            text = expandChemAndSIMacrosToAccessible(text)
            for (rx, repl) in accessibleBackslashRules {
                text = replaceCompiledRegex(text, regex: rx, template: repl)
                if !text.contains("\\") { break }
            }
        }
        if text.contains("{") || text.contains("}") {
            text = replaceCompiledRegex(text, regex: accessibleBracesRegex, template: " ")
        }
        text = replaceCompiledRegex(text, regex: accessibleWhitespaceRegex, template: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Delimiter & Tokenizer

    private static func stripOuterDelimiters(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("$$") && s.hasSuffix("$$") && s.count >= 4 {
            s = String(s.dropFirst(2).dropLast(2))
        } else if s.hasPrefix("\\[") && s.hasSuffix("\\]") && s.count >= 4 {
            s = String(s.dropFirst(2).dropLast(2))
        } else if s.hasPrefix("\\(") && s.hasSuffix("\\)") && s.count >= 4 {
            s = String(s.dropFirst(2).dropLast(2))
        } else if s.hasPrefix("$") && s.hasSuffix("$") && s.count >= 2 {
            s = String(s.dropFirst().dropLast())
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum Token: Equatable {
        case command(String)
        case number(String)
        case letter(String)
        case symbol(String)
        case chemRaw(String)
        case siQty(value: String, unit: String)
        case siUnit(String)
        case lbrace
        case rbrace
        case lbracket
        case rbracket
        case caret
        case underscore
        case amp
        case newline // \\
    }

    private static func tokenize(_ input: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isWhitespace {
                i += 1
                continue
            }
            if ch == "\\" {
                i += 1
                guard i < chars.count else { break }
                let next = chars[i]
                if next == "\\" {
                    tokens.append(.newline)
                    i += 1
                } else if next.isLetter {
                    var name = ""
                    while i < chars.count && chars[i].isLetter {
                        name.append(chars[i])
                        i += 1
                    }
                    if name == "ce" {
                        var k = i
                        while k < chars.count && chars[k].isWhitespace { k += 1 }
                        if let grp = readBalancedBraceGroup(in: chars, from: k) {
                            tokens.append(.chemRaw(grp.content))
                            i = grp.nextIndex
                            continue
                        }
                    } else if name == "qty" || name == "SI" {
                        var k = i
                        while k < chars.count && chars[k].isWhitespace { k += 1 }
                        if let first = readBalancedBraceGroup(in: chars, from: k) {
                            var k2 = first.nextIndex
                            while k2 < chars.count && chars[k2].isWhitespace { k2 += 1 }
                            if let second = readBalancedBraceGroup(in: chars, from: k2) {
                                tokens.append(.siQty(value: first.content, unit: second.content))
                                i = second.nextIndex
                                continue
                            }
                        }
                    } else if name == "si" {
                        var k = i
                        while k < chars.count && chars[k].isWhitespace { k += 1 }
                        if let grp = readBalancedBraceGroup(in: chars, from: k) {
                            tokens.append(.siUnit(grp.content))
                            i = grp.nextIndex
                            continue
                        }
                    }
                    tokens.append(.command(name))
                } else {
                    tokens.append(.command(String(next)))
                    i += 1
                }
            } else if ch == "{" {
                tokens.append(.lbrace); i += 1
            } else if ch == "}" {
                tokens.append(.rbrace); i += 1
            } else if ch == "[" {
                tokens.append(.lbracket); i += 1
            } else if ch == "]" {
                tokens.append(.rbracket); i += 1
            } else if ch == "^" {
                tokens.append(.caret); i += 1
            } else if ch == "_" {
                tokens.append(.underscore); i += 1
            } else if ch == "&" {
                tokens.append(.amp); i += 1
            } else if ch.isNumber || (ch == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                var num = ""
                var seenDot = false
                while i < chars.count {
                    let c = chars[i]
                    if c.isNumber {
                        num.append(c); i += 1
                    } else if c == "." && !seenDot {
                        seenDot = true; num.append(c); i += 1
                    } else {
                        break
                    }
                }
                tokens.append(.number(num))
            } else if ch.isLetter {
                tokens.append(.letter(String(ch)))
                i += 1
            } else {
                tokens.append(.symbol(String(ch)))
                i += 1
            }
        }
        return tokens
    }

    // MARK: - Recursive-Descent LaTeX Parser -> MathML Core

    private struct Parser {
        let tokens: [Token]
        let displayMode: Bool
        var pos: Int = 0
        var depth: Int = 0
        private static let maxDepth = 48

        var current: Token? { pos < tokens.count ? tokens[pos] : nil }

        mutating func advance() -> Token? {
            guard pos < tokens.count else { return nil }
            let t = tokens[pos]
            pos += 1
            return t
        }

        mutating func parseSequence(stopAt: Set<String>) -> String {
            guard depth < Self.maxDepth else { return "" }
            depth += 1
            defer { depth -= 1 }

            var parts: [String] = []
            while let tok = current {
                if tok == .rbrace && stopAt.contains("}") { break }
                if tok == .rbracket && stopAt.contains("]") { break }
                if tok == .amp && stopAt.contains("&") { break }
                if tok == .newline && stopAt.contains("\\\\") { break }
                if case .command("right") = tok, stopAt.contains("\\right") { break }
                if case .command("end") = tok, stopAt.contains("\\end") { break }

                let beforePos = pos
                if let item = parseScriptedAtom() {
                    parts.append(item)
                }
                if pos == beforePos {
                    // Always make forward progress on unexpected tokens
                    _ = advance()
                }
            }
            return parts.joined()
        }

        mutating func parseScriptedAtom() -> String? {
            guard let atom = parseAtom() else { return nil }
            var sub: String?
            var sup: String?
            var primeCount = 0

            while let tok = current {
                if tok == .underscore && sub == nil {
                    _ = advance()
                    sub = parseGroupOrAtom()
                } else if tok == .caret && sup == nil {
                    _ = advance()
                    sup = parseGroupOrAtom()
                } else if tok == .symbol("'") {
                    _ = advance()
                    primeCount += 1
                } else {
                    break
                }
            }

            if primeCount > 0 {
                let primes = String(repeating: "′", count: min(primeCount, 4))
                let primeML = "<mo>\(primes)</mo>"
                if let existingSup = sup {
                    sup = "<mrow>\(primeML)\(existingSup)</mrow>"
                } else {
                    sup = primeML
                }
            }

            let usesUnderOver = displayMode && atom.prefersUnderOver
            switch (sub, sup) {
            case (nil, nil):
                return atom.mathML
            case (let lo?, nil):
                return usesUnderOver
                    ? "<munder>\(atom.mathML)\(wrapRow(lo))</munder>"
                    : "<msub>\(atom.mathML)\(wrapRow(lo))</msub>"
            case (nil, let hi?):
                return usesUnderOver
                    ? "<mover>\(atom.mathML)\(wrapRow(hi))</mover>"
                    : "<msup>\(atom.mathML)\(wrapRow(hi))</msup>"
            case (let lo?, let hi?):
                return usesUnderOver
                    ? "<munderover>\(atom.mathML)\(wrapRow(lo))\(wrapRow(hi))</munderover>"
                    : "<msubsup>\(atom.mathML)\(wrapRow(lo))\(wrapRow(hi))</msubsup>"
            }
        }

        mutating func parseGroupOrAtom() -> String {
            guard let tok = current else { return "<mrow></mrow>" }
            if tok == .lbrace {
                _ = advance()
                let inner = parseSequence(stopAt: ["}"])
                if current == .rbrace { _ = advance() }
                return wrapRow(inner)
            }
            if let atom = parseAtom() {
                return atom.mathML
            }
            return "<mrow></mrow>"
        }

        mutating func parseOptionalBracketGroup() -> String? {
            guard current == .lbracket else { return nil }
            _ = advance()
            let inner = parseSequence(stopAt: ["]"])
            if current == .rbracket { _ = advance() }
            return wrapRow(inner)
        }

        mutating func parseRawGroupText() -> String {
            guard current == .lbrace else {
                if case .letter(let s) = current { _ = advance(); return s }
                if case .number(let n) = current { _ = advance(); return n }
                if case .command(let c) = current { _ = advance(); return c }
                return ""
            }
            _ = advance()
            var out = ""
            var braceLevel = 1
            while let tok = advance() {
                switch tok {
                case .lbrace:
                    braceLevel += 1
                    out += "{"
                case .rbrace:
                    braceLevel -= 1
                    if braceLevel == 0 { return out }
                    out += "}"
                case .letter(let s), .number(let s), .symbol(let s):
                    out += s
                case .chemRaw(let raw):
                    out += raw
                case .siQty(let val, let unit):
                    out += formatSIQuantityUnicode(value: val, unit: unit)
                case .siUnit(let unit):
                    out += formatSIUnitUnicode(unit)
                case .lbracket: out += "["
                case .rbracket: out += "]"
                case .caret: out += "^"
                case .underscore: out += "_"
                case .amp: out += "&"
                case .newline: out += " "
                case .command(let c):
                    if c == " " || c == "," || c == ";" || c == "quad" {
                        out += " "
                    } else if let sym = Self.greekLetters[c] ?? Self.operatorSymbols[c] {
                        out += sym
                    } else {
                        out += c
                    }
                }
            }
            return out
        }

        struct Atom {
            let mathML: String
            let prefersUnderOver: Bool
        }

        mutating func parseAtom() -> Atom? {
            guard let tok = advance() else { return nil }
            switch tok {
            case .lbrace:
                let inner = parseSequence(stopAt: ["}"])
                if current == .rbrace { _ = advance() }
                return Atom(mathML: wrapRow(inner), prefersUnderOver: false)
            case .rbrace:
                return nil
            case .number(let n):
                return Atom(mathML: "<mn>\(escapeXML(n))</mn>", prefersUnderOver: false)
            case .letter(let s):
                return Atom(mathML: "<mi>\(escapeXML(s))</mi>", prefersUnderOver: false)
            case .chemRaw(let raw):
                return Atom(mathML: compileChemistryMathML(raw), prefersUnderOver: false)
            case .siQty(let value, let unit):
                return Atom(mathML: compileSIQuantityMathML(value: value, unit: unit), prefersUnderOver: false)
            case .siUnit(let unit):
                return Atom(mathML: compileSIUnitMathML(unit), prefersUnderOver: false)
            case .lbracket:
                return Atom(mathML: #"<mo stretchy="false">[</mo>"#, prefersUnderOver: false)
            case .rbracket:
                return Atom(mathML: #"<mo stretchy="false">]</mo>"#, prefersUnderOver: false)
            case .symbol(let s):
                if s == "-" {
                    let prev: Token? = pos >= 2 ? tokens[pos - 2] : nil
                    let isPrefix: Bool
                    switch prev {
                    case nil, .lbrace, .lbracket, .amp, .newline:
                        isPrefix = true
                    case .symbol(let ps) where ["=", "(", ",", "+", "-", "<", ">", ":", ";"].contains(ps):
                        isPrefix = true
                    case .command(let pc) where ["left", "pm", "mp", "le", "leq", "ge", "geq", "neq", "approx", "equiv", "to", "rightarrow", "Rightarrow", "rightleftharpoons", "leftrightharpoons", "xrightarrow", "xleftarrow", "xrightleftharpoons", "implies", "quad", "qquad"].contains(pc):
                        isPrefix = true
                    default:
                        isPrefix = false
                    }
                    if isPrefix {
                        return Atom(mathML: #"<mo form="prefix" lspace="0em" rspace="0.08em">−</mo>"#, prefersUnderOver: false)
                    }
                    return Atom(mathML: "<mo>−</mo>", prefersUnderOver: false)
                }
                return Atom(mathML: "<mo>\(escapeXML(s))</mo>", prefersUnderOver: false)
            case .caret, .underscore, .amp:
                return nil
            case .newline:
                return Atom(mathML: #"<mspace width="0.5em" />"#, prefersUnderOver: false)
            case .command(let cmd):
                return parseCommand(cmd)
            }
        }

        mutating func parseCommand(_ cmd: String) -> Atom {
            switch cmd {
            case "frac", "dfrac", "tfrac":
                let num = parseGroupOrAtom()
                let den = parseGroupOrAtom()
                return Atom(mathML: "<mfrac>\(num)\(den)</mfrac>", prefersUnderOver: false)

            case "xrightarrow", "xleftarrow", "xrightleftharpoons":
                let arrow: String = {
                    switch cmd {
                    case "xleftarrow": return "←"
                    case "xrightleftharpoons": return "⇌"
                    default: return "→"
                    }
                }()
                let below = parseOptionalBracketGroup()
                let above = parseGroupOrAtom()
                let hasBelow = below.map { !Self.isEmptyMathML($0) } ?? false
                let hasAbove = !Self.isEmptyMathML(above)
                let arrowML = #"<mo stretchy="true" lspace="0.28em" rspace="0.28em">\#(arrow)</mo>"#
                if hasBelow, let below, hasAbove {
                    return Atom(mathML: "<munderover>\(arrowML)\(below)\(above)</munderover>", prefersUnderOver: false)
                } else if hasBelow, let below {
                    return Atom(mathML: "<munder>\(arrowML)\(below)</munder>", prefersUnderOver: false)
                } else if hasAbove {
                    return Atom(mathML: "<mover>\(arrowML)\(above)</mover>", prefersUnderOver: false)
                } else {
                    return Atom(mathML: arrowML, prefersUnderOver: false)
                }

            case "ce":
                let raw = parseRawGroupText()
                return Atom(mathML: compileChemistryMathML(raw), prefersUnderOver: false)

            case "qty", "SI":
                let val = parseRawGroupText()
                let unit = parseRawGroupText()
                return Atom(mathML: compileSIQuantityMathML(value: val, unit: unit), prefersUnderOver: false)

            case "si":
                let unit = parseRawGroupText()
                return Atom(mathML: compileSIUnitMathML(unit), prefersUnderOver: false)

            case "binom", "dbinom", "tbinom":
                let top = parseGroupOrAtom()
                let bot = parseGroupOrAtom()
                return Atom(
                    mathML: #"<mrow><mo stretchy="true">(</mo><mfrac linethickness="0">\#(top)\#(bot)</mfrac><mo stretchy="true">)</mo></mrow>"#,
                    prefersUnderOver: false
                )

            case "sqrt":
                if let index = parseOptionalBracketGroup() {
                    let radicand = parseGroupOrAtom()
                    return Atom(mathML: "<mroot>\(radicand)\(index)</mroot>", prefersUnderOver: false)
                } else {
                    let radicand = parseGroupOrAtom()
                    return Atom(mathML: "<msqrt>\(radicand)</msqrt>", prefersUnderOver: false)
                }

            case "left":
                let openDelim = parseDelimiterToken()
                let inner = parseSequence(stopAt: ["\\right", "}"])
                var closeDelim = ""
                if case .command("right") = current {
                    _ = advance()
                    closeDelim = parseDelimiterToken()
                }
                let openML = openDelim.isEmpty ? "" : #"<mo stretchy="true" fence="true">\#(escapeXML(openDelim))</mo>"#
                let closeML = closeDelim.isEmpty ? "" : #"<mo stretchy="true" fence="true">\#(escapeXML(closeDelim))</mo>"#
                return Atom(mathML: "<mrow>\(openML)\(inner)\(closeML)</mrow>", prefersUnderOver: false)

            case "right":
                let delim = parseDelimiterToken()
                return Atom(
                    mathML: delim.isEmpty ? "" : #"<mo stretchy="true">\#(escapeXML(delim))</mo>"#,
                    prefersUnderOver: false
                )

            case "begin":
                let envName = parseRawGroupText().trimmingCharacters(in: .whitespacesAndNewlines)
                return parseEnvironment(envName)

            case "text", "textrm", "textit", "textbf", "mbox":
                let txt = parseRawGroupText()
                return Atom(mathML: "<mtext>\(escapeXML(txt))</mtext>", prefersUnderOver: false)

            case "mathrm", "operatorname":
                let txt = parseRawGroupText()
                return Atom(mathML: #"<mi mathvariant="normal">\#(escapeXML(txt))</mi>"#, prefersUnderOver: false)

            case "mathbf", "boldsymbol", "bm":
                let inner = parseGroupOrAtom()
                return Atom(mathML: #"<mstyle mathvariant="bold">\#(inner)</mstyle>"#, prefersUnderOver: false)

            case "mathbb":
                let txt = parseRawGroupText()
                let mapped = txt.map { Self.blackboardBold[$0] ?? String($0) }.joined()
                return Atom(mathML: #"<mi mathvariant="normal">\#(escapeXML(mapped))</mi>"#, prefersUnderOver: false)

            case "hat", "widehat":
                let base = parseGroupOrAtom()
                return Atom(mathML: #"<mover>\#(base)<mo stretchy="true">^</mo></mover>"#, prefersUnderOver: false)

            case "bar", "overline":
                let base = parseGroupOrAtom()
                return Atom(mathML: #"<mover>\#(base)<mo stretchy="true">‾</mo></mover>"#, prefersUnderOver: false)

            case "underline":
                let base = parseGroupOrAtom()
                return Atom(mathML: #"<munder>\#(base)<mo stretchy="true">_</mo></munder>"#, prefersUnderOver: false)

            case "vec":
                let base = parseGroupOrAtom()
                return Atom(mathML: #"<mover>\#(base)<mo stretchy="true">→</mo></mover>"#, prefersUnderOver: false)

            case "tilde", "widetilde":
                let base = parseGroupOrAtom()
                return Atom(mathML: #"<mover>\#(base)<mo stretchy="true">~</mo></mover>"#, prefersUnderOver: false)

            case "dot":
                let base = parseGroupOrAtom()
                return Atom(mathML: #"<mover>\#(base)<mo>˙</mo></mover>"#, prefersUnderOver: false)

            case "ddot":
                let base = parseGroupOrAtom()
                return Atom(mathML: #"<mover>\#(base)<mo>¨</mo></mover>"#, prefersUnderOver: false)

            case "int", "iint", "iiint", "oint":
                let sym = Self.integralSymbols[cmd] ?? "∫"
                return Atom(mathML: #"<mo stretchy="true" largeop="true">\#(sym)</mo>"#, prefersUnderOver: false)

            case "sum", "prod", "coprod", "bigcup", "bigcap":
                let sym = Self.bigOpSymbols[cmd] ?? "∑"
                return Atom(mathML: #"<mo stretchy="true" largeop="true">\#(sym)</mo>"#, prefersUnderOver: true)

            case "lim", "limsup", "liminf", "max", "min", "sup", "inf":
                let label: String = {
                    switch cmd {
                    case "limsup": return "lim sup"
                    case "liminf": return "lim inf"
                    default: return cmd
                    }
                }()
                return Atom(mathML: #"<mo>\#(label)</mo>"#, prefersUnderOver: true)

            case "displaystyle", "textstyle", "scriptstyle", "limits", "nolimits", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr":
                return Atom(mathML: "", prefersUnderOver: false)

            case ",", ":", ";", " ":
                return Atom(mathML: #"<mspace width="0.18em" />"#, prefersUnderOver: false)
            case "!":
                return Atom(mathML: "", prefersUnderOver: false)
            case "quad":
                return Atom(mathML: #"<mspace width="1em" />"#, prefersUnderOver: false)
            case "qquad":
                return Atom(mathML: #"<mspace width="2em" />"#, prefersUnderOver: false)
            case "{":
                return Atom(mathML: "<mo>{</mo>", prefersUnderOver: false)
            case "}":
                return Atom(mathML: "<mo>}</mo>", prefersUnderOver: false)
            case "|":
                return Atom(mathML: "<mo>‖</mo>", prefersUnderOver: false)
            case "%", "$", "#", "&", "_":
                return Atom(mathML: "<mo>\(escapeXML(cmd))</mo>", prefersUnderOver: false)

            default:
                if Self.uprightFunctions.contains(cmd) {
                    return Atom(
                        mathML: #"<mi mathvariant="normal">\#(escapeXML(cmd))</mi><mo>&#x2061;</mo>"#,
                        prefersUnderOver: false
                    )
                }
                if let greek = Self.greekLetters[cmd] {
                    let isUpper = cmd.first?.isUppercase == true
                    let variant = isUpper ? #" mathvariant="normal""# : ""
                    return Atom(mathML: "<mi\(variant)>\(greek)</mi>", prefersUnderOver: false)
                }
                if let op = Self.operatorSymbols[cmd] {
                    return Atom(mathML: "<mo>\(escapeXML(op))</mo>", prefersUnderOver: false)
                }
                return Atom(mathML: #"<mi mathvariant="normal">\#(escapeXML(cmd))</mi>"#, prefersUnderOver: false)
            }
        }

        mutating func parseDelimiterToken() -> String {
            guard let tok = advance() else { return "" }
            switch tok {
            case .symbol("."): return ""
            case .symbol(let s): return s
            case .lbracket: return "["
            case .rbracket: return "]"
            case .command("{"): return "{"
            case .command("}"): return "}"
            case .command("|"): return "‖"
            case .command("langle"): return "⟨"
            case .command("rangle"): return "⟩"
            case .command("lfloor"): return "⌊"
            case .command("rfloor"): return "⌋"
            case .command("lceil"): return "⌈"
            case .command("rceil"): return "⌉"
            case .command("vert"): return "|"
            case .command("Vert"): return "‖"
            default: return ""
            }
        }

        mutating func parseEnvironment(_ envName: String) -> Atom {
            var rows: [[String]] = []
            var currentRow: [String] = []

            while current != nil {
                if case .command("end") = current {
                    _ = advance()
                    _ = parseRawGroupText()
                    break
                }
                let cell = parseSequence(stopAt: ["&", "\\\\", "\\end"])
                currentRow.append(cell)
                if current == .amp {
                    _ = advance()
                } else if current == .newline {
                    _ = advance()
                    rows.append(currentRow)
                    currentRow = []
                } else if case .command("end") = current {
                    _ = advance()
                    _ = parseRawGroupText()
                    break
                } else {
                    break
                }
            }
            if !currentRow.isEmpty && !(currentRow.count == 1 && currentRow[0].isEmpty) {
                rows.append(currentRow)
            }

            let alignAttr = (envName == "cases" || envName.hasPrefix("align"))
                ? #" columnalign="left""#
                : ""
            let tableRows = rows.map { cols in
                let tds = cols.map { "<mtd>\(wrapRow($0))</mtd>" }.joined()
                return "<mtr>\(tds)</mtr>"
            }.joined()
            let table = "<mtable\(alignAttr.isEmpty ? "" : " \(alignAttr)")>\(tableRows)</mtable>"

            let (openFence, closeFence): (String, String) = {
                switch envName {
                case "pmatrix": return ("(", ")")
                case "bmatrix": return ("[", "]")
                case "Bmatrix": return ("{", "}")
                case "vmatrix": return ("|", "|")
                case "Vmatrix": return ("‖", "‖")
                case "cases": return ("{", "")
                default: return ("", "")
                }
            }()

            let openML = openFence.isEmpty ? "" : #"<mo stretchy="true" fence="true">\#(escapeXML(openFence))</mo>"#
            let closeML = closeFence.isEmpty ? "" : #"<mo stretchy="true" fence="true">\#(escapeXML(closeFence))</mo>"#
            return Atom(mathML: "<mrow>\(openML)\(table)\(closeML)</mrow>", prefersUnderOver: false)
        }

        private func wrapRow(_ inner: String) -> String {
            if inner.isEmpty { return "<mrow></mrow>" }
            return "<mrow>\(inner)</mrow>"
        }

        private static func isEmptyMathML(_ ml: String) -> Bool {
            ml.isEmpty || ml == "<mrow></mrow>"
        }

        private static let integralSymbols: [String: String] = [
            "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮",
        ]

        private static let bigOpSymbols: [String: String] = [
            "sum": "∑", "prod": "∏", "coprod": "∐", "bigcup": "⋃", "bigcap": "⋂",
        ]

        private static let uprightFunctions: Set<String> = [
            "sin", "cos", "tan", "cot", "sec", "csc",
            "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "coth",
            "ln", "log", "exp", "det", "arg", "deg", "dim", "gcd", "hom", "ker", "lg", "mod", "Pr",
        ]

        static let greekLetters: [String: String] = [
            "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ",
            "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
            "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
            "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
            "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ",
            "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ",
            "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
            "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ",
            "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ",
            "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        ]

        static let operatorSymbols: [String: String] = [
            "pm": "±", "mp": "∓", "times": "×", "cdot": "·", "div": "÷", "ast": "∗", "star": "⋆",
            "circ": "∘", "degree": "°", "bullet": "•",
            "neq": "≠", "ne": "≠", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥",
            "approx": "≈", "equiv": "≡", "sim": "∼", "simeq": "≃", "cong": "≅", "propto": "∝",
            "ll": "≪", "gg": "≫",
            "infty": "∞", "partial": "∂", "nabla": "∇", "ell": "ℓ", "hbar": "ℏ",
            "to": "→", "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔",
            "rightleftharpoons": "⇌", "leftrightharpoons": "⇋",
            "Rightarrow": "⇒", "Leftarrow": "⇐", "Leftrightarrow": "⇔", "iff": "⇔", "implies": "⇒",
            "mapsto": "↦", "uparrow": "↑", "downarrow": "↓",
            "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "subseteq": "⊆",
            "supset": "⊃", "supseteq": "⊇", "cup": "∪", "cap": "∩", "setminus": "∖", "emptyset": "∅", "varnothing": "∅",
            "forall": "∀", "exists": "∃", "neg": "¬", "lnot": "¬", "land": "∧", "lor": "∨",
            "therefore": "∴", "because": "∵",
            "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱",
            "angle": "∠", "perp": "⊥", "parallel": "∥", "triangle": "△",
            "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
            "vert": "|", "Vert": "‖", "mid": "∣",
        ]

        private static let blackboardBold: [Character: String] = [
            "C": "ℂ", "H": "ℍ", "N": "ℕ", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "Z": "ℤ",
        ]
    }

    // MARK: - Chemistry (\ce) & SI Units (\qty, \SI, \si)

    private static let siPrefixes: [String: String] = [
        "giga": "G", "mega": "M", "kilo": "k", "hecto": "h", "deca": "da",
        "deci": "d", "centi": "c", "milli": "m", "micro": "μ", "nano": "n", "pico": "p", "femto": "f",
    ]

    private static let siUnitSymbols: [String: String] = [
        "mol": "mol", "mole": "mol",
        "liter": "L", "litre": "L", "L": "L",
        "gram": "g", "g": "g",
        "kilogram": "kg", "kg": "kg",
        "kelvin": "K", "K": "K",
        "celsius": "°C", "degreeCelsius": "°C", "degree": "°",
        "joule": "J", "J": "J",
        "kilojoule": "kJ", "kJ": "kJ",
        "meter": "m", "metre": "m", "m": "m",
        "second": "s", "s": "s",
        "minute": "min", "min": "min",
        "hour": "h", "h": "h",
        "pascal": "Pa", "Pa": "Pa",
        "atmosphere": "atm", "atm": "atm",
        "bar": "bar", "torr": "torr", "mmHg": "mmHg",
        "molar": "M", "M": "M",
        "hertz": "Hz", "Hz": "Hz",
        "newton": "N", "N": "N",
        "volt": "V", "V": "V",
        "ampere": "A", "A": "A",
        "coulomb": "C", "C": "C",
        "watt": "W", "W": "W",
        "ohm": "Ω", "angstrom": "Å", "percent": "%",
        "calorie": "cal", "cal": "cal",
        "electronvolt": "eV", "eV": "eV",
        "amu": "u", "atomicmassunit": "u",
    ]

    private static let chemPhaseOrder: [String] = ["aq", "cr", "g", "l", "s"]

    private static let unicodeSupChars: [Character: String] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
        "n": "ⁿ", "i": "ⁱ", "*": "∗",
    ]

    private static let unicodeSubChars: [Character: String] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎",
        "n": "ₙ", "i": "ᵢ", "x": "ₓ", "y": "ᵧ", "k": "ₖ", "a": "ₐ", "e": "ₑ",
    ]

    private static func mapToUnicodeScript(_ text: String, superscript: Bool) -> String {
        let map = superscript ? unicodeSupChars : unicodeSubChars
        var out = ""
        for ch in text {
            if let mapped = map[ch] {
                out += mapped
            } else {
                out.append(ch)
            }
        }
        return out
    }

    /// Compiles an `mhchem` `\ce{...}` body into native MathML Core presentation markup.
    /// Supports stoichiometric coefficients, nested groups `Ca(NO3)2`, hydrates `CuSO4.5H2O`,
    /// nuclide prescripts `^{14}_{6}C`, ionic charges (`^2+`, `^-`, `NH4+`, `SO4^2-`),
    /// phases `(g)/(l)/(s)/(aq)`, and reaction arrows (`->`, `<=>`, `<-`, `<->`, `->[above][below]`).
    private static func compileChemistryMathML(_ raw: String, depth: Int = 0) -> String {
        guard depth < 12 else { return "<mtext>\(escapeXML(raw))</mtext>" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let bounded = trimmed.count > 2048 ? String(trimmed.prefix(2048)) : trimmed
        let chars = Array(bounded)
        let n = chars.count

        func matches(_ lit: String, at idx: Int) -> Bool {
            let litChars = Array(lit)
            guard idx + litChars.count <= n else { return false }
            for k in 0..<litChars.count where chars[idx + k] != litChars[k] {
                return false
            }
            return true
        }

        func matchPhase(at idx: Int) -> (label: String, nextIndex: Int)? {
            guard idx < n, chars[idx] == "(" else { return nil }
            for phase in chemPhaseOrder {
                let pat = "(\(phase))"
                if matches(pat, at: idx) {
                    let after = idx + pat.count
                    if after < n && chars[after].isNumber { return nil }
                    return (phase, after)
                }
            }
            return nil
        }

        func readBracketRaw(from start: Int) -> (content: String, nextIndex: Int)? {
            guard start < n, chars[start] == "[" else { return nil }
            var bDepth = 0
            var cDepth = 0
            var j = start
            while j < n {
                let ch = chars[j]
                if ch == "{" {
                    cDepth += 1
                } else if ch == "}" && cDepth > 0 {
                    cDepth -= 1
                } else if cDepth == 0 {
                    if ch == "[" {
                        bDepth += 1
                    } else if ch == "]" {
                        bDepth -= 1
                        if bDepth == 0 {
                            return (String(chars[(start + 1)..<j]), j + 1)
                        }
                    }
                }
                j += 1
            }
            return nil
        }

        func findMatchingClose(_ open: Character, _ close: Character, from start: Int) -> Int? {
            guard start < n, chars[start] == open else { return nil }
            var level = 0
            var j = start
            while j < n {
                if chars[j] == open {
                    level += 1
                } else if chars[j] == close {
                    level -= 1
                    if level == 0 { return j }
                }
                j += 1
            }
            return nil
        }

        func compileArrowLabel(_ rawLabel: String) -> String {
            let clean = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return "" }
            if clean.contains("\\") || clean.contains("_") || clean.contains("^") {
                var p = Parser(tokens: tokenize(clean), displayMode: false)
                let inner = p.parseSequence(stopAt: [])
                return inner.isEmpty ? "" : "<mrow>\(inner)</mrow>"
            }
            if clean.contains(" ") || (clean.first?.isLowercase == true && clean.allSatisfy { $0.isLetter || $0 == "." }) {
                return "<mtext>\(escapeXML(clean))</mtext>"
            }
            let chem = compileChemistryMathML(clean, depth: depth + 1)
            return chem.isEmpty ? "<mtext>\(escapeXML(clean))</mtext>" : chem
        }

        func formatCharge(_ rawCharge: String) -> String {
            let clean = rawCharge.trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty else { return "<mrow></mrow>" }
            if clean.contains("\\") {
                var p = Parser(tokens: tokenize(clean), displayMode: false)
                let inner = p.parseSequence(stopAt: [])
                return inner.isEmpty ? "<mrow></mrow>" : "<mrow>\(inner)</mrow>"
            }
            var pieces: [String] = []
            let arr = Array(clean)
            var k = 0
            while k < arr.count {
                let ch = arr[k]
                if ch.isNumber {
                    var num = ""
                    while k < arr.count && (arr[k].isNumber || arr[k] == ".") {
                        num.append(arr[k])
                        k += 1
                    }
                    pieces.append("<mn>\(escapeXML(num))</mn>")
                } else if ch == "-" {
                    pieces.append("<mo>−</mo>")
                    k += 1
                } else if ch == "+" {
                    pieces.append("<mo>+</mo>")
                    k += 1
                } else if ch == "*" {
                    pieces.append("<mo>∗</mo>")
                    k += 1
                } else if ch.isLetter {
                    pieces.append("<mi>\(escapeXML(String(ch)))</mi>")
                    k += 1
                } else if ch.isWhitespace {
                    k += 1
                } else {
                    pieces.append("<mo>\(escapeXML(String(ch)))</mo>")
                    k += 1
                }
            }
            if pieces.isEmpty { return "<mrow></mrow>" }
            if pieces.count == 1 { return pieces[0] }
            return "<mrow>\(pieces.joined())</mrow>"
        }

        func readScriptValue(afterCaret: Bool, index i: inout Int) -> String? {
            guard i < n else { return nil }
            if let grp = readBalancedBraceGroup(in: chars, from: i) {
                i = grp.nextIndex
                return afterCaret ? formatCharge(grp.content) : {
                    let clean = grp.content.trimmingCharacters(in: .whitespaces)
                    if !clean.isEmpty && clean.allSatisfy({ $0.isNumber }) {
                        return "<mn>\(escapeXML(clean))</mn>"
                    }
                    var p = Parser(tokens: tokenize(grp.content), displayMode: false)
                    let inner = p.parseSequence(stopAt: [])
                    return inner.isEmpty ? nil : "<mrow>\(inner)</mrow>"
                }()
            }
            if afterCaret {
                var tok = ""
                if chars[i].isNumber {
                    while i < n && chars[i].isNumber {
                        tok.append(chars[i]); i += 1
                    }
                    if i < n && (chars[i] == "+" || chars[i] == "-") {
                        tok.append(chars[i]); i += 1
                    }
                } else if chars[i] == "+" || chars[i] == "-" {
                    tok.append(chars[i]); i += 1
                    while i < n && chars[i].isNumber {
                        tok.append(chars[i]); i += 1
                    }
                } else {
                    tok.append(chars[i]); i += 1
                }
                return formatCharge(tok)
            } else {
                if chars[i].isNumber {
                    var digits = ""
                    while i < n && chars[i].isNumber {
                        digits.append(chars[i]); i += 1
                    }
                    return "<mn>\(escapeXML(digits))</mn>"
                }
                let ch = chars[i]; i += 1
                return "<mi>\(escapeXML(String(ch)))</mi>"
            }
        }

        func attachScripts(to baseML: String, index i: inout Int) -> String {
            var subML: String? = nil
            var supML: String? = nil

            for _ in 0..<2 {
                if i >= n { break }
                if subML == nil && chars[i].isNumber {
                    var digits = ""
                    while i < n && chars[i].isNumber {
                        digits.append(chars[i]); i += 1
                    }
                    subML = "<mn>\(escapeXML(digits))</mn>"
                    continue
                }
                if subML == nil && chars[i] == "_" {
                    i += 1
                    subML = readScriptValue(afterCaret: false, index: &i)
                    continue
                }
                if supML == nil && chars[i] == "^" {
                    i += 1
                    supML = readScriptValue(afterCaret: true, index: &i)
                    continue
                }
                if supML == nil && (chars[i] == "+" || chars[i] == "-") {
                    if chars[i] == "-" && i + 1 < n && chars[i + 1] == ">" {
                        break
                    }
                    let nextIdx = i + 1
                    let isChargeEnd: Bool = {
                        if nextIdx >= n { return true }
                        let nxt = chars[nextIdx]
                        if nxt.isWhitespace || nxt == ")" || nxt == "]" || nxt == "}" || nxt == "," || nxt == ";" {
                            return true
                        }
                        if matchPhase(at: nextIdx) != nil { return true }
                        if matches("->", at: nextIdx) || matches("<-", at: nextIdx)
                            || matches("<=>", at: nextIdx) || matches("<->", at: nextIdx) {
                            return true
                        }
                        return false
                    }()
                    if isChargeEnd {
                        let sign = chars[i]
                        i += 1
                        supML = sign == "-" ? "<mo>−</mo>" : "<mo>+</mo>"
                        continue
                    }
                }
                break
            }

            switch (subML, supML) {
            case (nil, nil):
                return baseML
            case (let lo?, nil):
                return "<msub>\(baseML)\(lo)</msub>"
            case (nil, let hi?):
                return "<msup>\(baseML)\(hi)</msup>"
            case (let lo?, let hi?):
                return "<msubsup>\(baseML)\(lo)\(hi)</msubsup>"
            }
        }

        var parts: [String] = []
        var i = 0
        var expectCoefficient = true

        while i < n {
            let before = i
            let ch = chars[i]

            // 1. Whitespace
            if ch.isWhitespace {
                while i < n && chars[i].isWhitespace { i += 1 }
                continue
            }

            // 2. Reaction arrows (with optional mhchem [above][below] labels)
            let arrowMatch: (symbol: String, length: Int)? = {
                if matches("<=>>", at: i) || matches("<<=>", at: i) { return ("⇌", 4) }
                if matches("<=>", at: i) { return ("⇌", 3) }
                if matches("<->", at: i) { return ("↔", 3) }
                if matches("->", at: i) { return ("→", 2) }
                if matches("<-", at: i) { return ("←", 2) }
                return nil
            }()
            if let arrow = arrowMatch {
                i += arrow.length
                var aboveML = ""
                var belowML = ""
                if let firstBracket = readBracketRaw(from: i) {
                    aboveML = compileArrowLabel(firstBracket.content)
                    i = firstBracket.nextIndex
                    if let secondBracket = readBracketRaw(from: i) {
                        belowML = compileArrowLabel(secondBracket.content)
                        i = secondBracket.nextIndex
                    }
                }
                let arrowOp = #"<mo stretchy="true" lspace="0.28em" rspace="0.28em">\#(arrow.symbol)</mo>"#
                if !aboveML.isEmpty && !belowML.isEmpty {
                    parts.append("<munderover>\(arrowOp)\(belowML)\(aboveML)</munderover>")
                } else if !aboveML.isEmpty {
                    parts.append("<mover>\(arrowOp)\(aboveML)</mover>")
                } else if !belowML.isEmpty {
                    parts.append("<munder>\(arrowOp)\(belowML)</munder>")
                } else {
                    parts.append(#"<mo lspace="0.28em" rspace="0.28em">\#(arrow.symbol)</mo>"#)
                }
                expectCoefficient = true
                continue
            }

            // 3. Leading nuclide / isotope pre-scripts: ^{14}_{6}C or _{6}^{14}C
            if ch == "^" || ch == "_" {
                var preSup: String? = nil
                var preSub: String? = nil
                for _ in 0..<2 {
                    if i < n && chars[i] == "^" && preSup == nil {
                        i += 1
                        preSup = readScriptValue(afterCaret: true, index: &i)
                    } else if i < n && chars[i] == "_" && preSub == nil {
                        i += 1
                        preSub = readScriptValue(afterCaret: false, index: &i)
                    } else {
                        break
                    }
                }
                switch (preSub, preSup) {
                case (let lo?, let hi?):
                    parts.append("<msubsup><mrow></mrow>\(lo)\(hi)</msubsup>")
                case (let lo?, nil):
                    parts.append("<msub><mrow></mrow>\(lo)</msub>")
                case (nil, let hi?):
                    parts.append("<msup><mrow></mrow>\(hi)</msup>")
                case (nil, nil):
                    break
                }
                expectCoefficient = false
                continue
            }

            // 4. Hydrate dot (CuSO4.5H2O, CuSO4*5H2O, CuSO4·5H2O)
            if ch == "*" || ch == "·" || (ch == "." && !expectCoefficient) {
                parts.append("<mo>·</mo>")
                i += 1
                expectCoefficient = true
                continue
            }

            // 5. Stoichiometric coefficient (2, 0.5, 1/2)
            if expectCoefficient && ch.isNumber {
                var num = ""
                var seenDot = false
                while i < n {
                    if chars[i].isNumber {
                        num.append(chars[i]); i += 1
                    } else if chars[i] == "." && !seenDot && i + 1 < n && chars[i + 1].isNumber {
                        seenDot = true; num.append(chars[i]); i += 1
                    } else {
                        break
                    }
                }
                if !seenDot && i < n && chars[i] == "/" && i + 1 < n && chars[i + 1].isNumber {
                    i += 1
                    var den = ""
                    while i < n && chars[i].isNumber {
                        den.append(chars[i]); i += 1
                    }
                    parts.append(#"<mfrac><mn>\#(escapeXML(num))</mn><mn>\#(escapeXML(den))</mn></mfrac><mspace width="0.14em" />"#)
                } else {
                    parts.append("<mn>\(escapeXML(num))</mn>")
                }
                expectCoefficient = false
                continue
            }

            // 6. Phase annotation: (g), (l), (s), (aq), (cr)
            if let phase = matchPhase(at: i) {
                parts.append(#"<mrow><mo stretchy="false">(</mo><mi mathvariant="normal">\#(escapeXML(phase.label))</mi><mo stretchy="false">)</mo></mrow>"#)
                i = phase.nextIndex
                expectCoefficient = false
                continue
            }

            // 7. Parenthesized or bracketed chemical group: (NO3)2, [Fe(CN)6]^4-, [H^+]
            if ch == "(" || ch == "[" {
                let closeCh: Character = ch == "(" ? ")" : "]"
                if let closeIdx = findMatchingClose(ch, closeCh, from: i) {
                    let inner = String(chars[(i + 1)..<closeIdx])
                    let innerML = compileChemistryMathML(inner, depth: depth + 1)
                    let baseML = #"<mrow><mo stretchy="false">\#(ch)</mo>\#(innerML)<mo stretchy="false">\#(closeCh)</mo></mrow>"#
                    i = closeIdx + 1
                    parts.append(attachScripts(to: baseML, index: &i))
                    expectCoefficient = false
                    continue
                }
                parts.append(#"<mo stretchy="false">\#(ch)</mo>"#)
                i += 1
                expectCoefficient = false
                continue
            }

            // 8. Element symbol: Uppercase letter + optional lowercase letter (Ca, Cl, Fe, O, H...)
            if ch.isUppercase {
                var sym = String(ch)
                i += 1
                if i < n && chars[i].isLowercase {
                    sym.append(chars[i])
                    i += 1
                }
                let baseML = #"<mi mathvariant="normal">\#(escapeXML(sym))</mi>"#
                parts.append(attachScripts(to: baseML, index: &i))
                expectCoefficient = false
                continue
            }

            // 9. LaTeX command inside \ce{...} (e.g. \Delta, \frac{1}{2}, \text{heat}, \uparrow)
            if ch == "\\" {
                i += 1
                if i < n {
                    if chars[i].isLetter {
                        var cmd = ""
                        while i < n && chars[i].isLetter {
                            cmd.append(chars[i]); i += 1
                        }
                        if cmd == "frac" || cmd == "dfrac" || cmd == "tfrac" {
                            let first = readBalancedBraceGroup(in: chars, from: i)
                            if let first {
                                i = first.nextIndex
                                let second = readBalancedBraceGroup(in: chars, from: i)
                                if let second {
                                    i = second.nextIndex
                                    var p1 = Parser(tokens: tokenize(first.content), displayMode: false)
                                    var p2 = Parser(tokens: tokenize(second.content), displayMode: false)
                                    parts.append("<mfrac><mrow>\(p1.parseSequence(stopAt: []))</mrow><mrow>\(p2.parseSequence(stopAt: []))</mrow></mfrac>")
                                    expectCoefficient = false
                                    continue
                                }
                            }
                        } else if cmd == "text" || cmd == "textrm" || cmd == "mathrm" {
                            if let grp = readBalancedBraceGroup(in: chars, from: i) {
                                i = grp.nextIndex
                                parts.append("<mtext>\(escapeXML(grp.content))</mtext>")
                                expectCoefficient = false
                                continue
                            }
                        } else if cmd == "rightleftharpoons" || cmd == "leftrightharpoons" {
                            let sym = cmd == "leftrightharpoons" ? "⇋" : "⇌"
                            parts.append(#"<mo lspace="0.28em" rspace="0.28em">\#(sym)</mo>"#)
                            expectCoefficient = true
                            continue
                        } else if cmd == "rightarrow" || cmd == "to" || cmd == "leftarrow" || cmd == "leftrightarrow" {
                            let sym = Parser.operatorSymbols[cmd] ?? "→"
                            parts.append(#"<mo lspace="0.28em" rspace="0.28em">\#(sym)</mo>"#)
                            expectCoefficient = true
                            continue
                        } else if let greek = Parser.greekLetters[cmd] {
                            let isUpper = cmd.first?.isUppercase == true
                            let baseML = isUpper
                                ? #"<mi mathvariant="normal">\#(greek)</mi>"#
                                : "<mi>\(greek)</mi>"
                            parts.append(attachScripts(to: baseML, index: &i))
                            expectCoefficient = false
                            continue
                        } else if let op = Parser.operatorSymbols[cmd] {
                            parts.append("<mo>\(escapeXML(op))</mo>")
                            expectCoefficient = (cmd == "cdot")
                            continue
                        } else {
                            parts.append(#"<mi mathvariant="normal">\#(escapeXML(cmd))</mi>"#)
                            expectCoefficient = false
                            continue
                        }
                    } else {
                        let esc = chars[i]; i += 1
                        if esc == " " || esc == "," || esc == ";" || esc == ":" {
                            parts.append(#"<mspace width="0.18em" />"#)
                        } else {
                            parts.append("<mo>\(escapeXML(String(esc)))</mo>")
                        }
                        continue
                    }
                }
                continue
            }

            // 10. Lowercase particles (e^-, p^+, n^0) or lowercase words (heat, aq)
            if ch.isLowercase {
                if (ch == "e" || ch == "p" || ch == "n"),
                   i + 1 < n,
                   (chars[i + 1] == "^" || chars[i + 1] == "+" || chars[i + 1] == "-") {
                    i += 1
                    let baseML = #"<mi mathvariant="normal">\#(ch)</mi>"#
                    parts.append(attachScripts(to: baseML, index: &i))
                    expectCoefficient = false
                    continue
                }
                var word = ""
                while i < n && chars[i].isLowercase {
                    word.append(chars[i]); i += 1
                }
                parts.append(#"<mi mathvariant="normal">\#(escapeXML(word))</mi>"#)
                expectCoefficient = false
                continue
            }

            // 11. Operators & bonds (+, -, =, #, ,, ;)
            if ch == "+" {
                parts.append("<mo>+</mo>")
                i += 1
                expectCoefficient = true
                continue
            }
            if ch == "-" {
                parts.append("<mo>−</mo>")
                i += 1
                expectCoefficient = false
                continue
            }
            if ch == "=" {
                parts.append("<mo>=</mo>")
                i += 1
                expectCoefficient = true
                continue
            }
            if ch == "#" {
                parts.append("<mo>≡</mo>")
                i += 1
                expectCoefficient = false
                continue
            }
            if ch == "," || ch == ";" {
                parts.append("<mo>\(ch)</mo>")
                i += 1
                expectCoefficient = true
                continue
            }
            if ch == "{" {
                if let grp = readBalancedBraceGroup(in: chars, from: i) {
                    parts.append(compileChemistryMathML(grp.content, depth: depth + 1))
                    i = grp.nextIndex
                    expectCoefficient = false
                    continue
                }
            }
            if ch.isNumber {
                var num = ""
                while i < n && chars[i].isNumber {
                    num.append(chars[i]); i += 1
                }
                parts.append("<mn>\(escapeXML(num))</mn>")
                expectCoefficient = false
                continue
            }

            parts.append("<mo>\(escapeXML(String(ch)))</mo>")
            i += 1
            if i == before { i += 1 }
        }

        let joined = parts.joined()
        return joined.isEmpty ? "<mrow></mrow>" : "<mrow>\(joined)</mrow>"
    }

    private struct SIUnitToken {
        var text: String
        var power: String?
    }

    private struct ParsedSIUnit {
        var numerator: [SIUnitToken]
        var denominator: [SIUnitToken]
    }

    /// Parses an `siunitx` unit specification (macro-based like `\kilo\joule\per\mol` or literal like `g/mol`)
    /// into structured numerator & denominator unit tokens.
    private static func parseSIUnit(_ rawUnit: String) -> ParsedSIUnit {
        let trimmed = rawUnit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ParsedSIUnit(numerator: [], denominator: []) }
        let chars = Array(trimmed)
        let n = chars.count

        var numerator: [SIUnitToken] = []
        var denominator: [SIUnitToken] = []
        var inDenominator = false
        var pendingPrefix = ""
        var pendingPower: String? = nil

        func appendUnit(_ symbol: String) {
            let full = pendingPrefix + symbol
            pendingPrefix = ""
            let tok = SIUnitToken(text: full, power: pendingPower)
            pendingPower = nil
            if inDenominator {
                denominator.append(tok)
            } else {
                numerator.append(tok)
            }
        }

        func attachPowerToLast(_ pow: String) {
            if inDenominator {
                if !denominator.isEmpty {
                    denominator[denominator.count - 1].power = pow
                    return
                }
            } else if !numerator.isEmpty {
                numerator[numerator.count - 1].power = pow
                return
            }
            pendingPower = pow
        }

        var i = 0
        while i < n {
            let before = i
            let ch = chars[i]
            if ch.isWhitespace || ch == "." || ch == "*" || ch == "·" || ch == "~" {
                i += 1
                continue
            }
            if ch == "/" {
                inDenominator = true
                i += 1
                continue
            }
            if ch == "^" {
                i += 1
                if i < n {
                    if let grp = readBalancedBraceGroup(in: chars, from: i) {
                        attachPowerToLast(grp.content.trimmingCharacters(in: .whitespaces))
                        i = grp.nextIndex
                    } else {
                        var pStr = ""
                        if chars[i] == "-" || chars[i] == "+" {
                            pStr.append(chars[i]); i += 1
                        }
                        while i < n && chars[i].isNumber {
                            pStr.append(chars[i]); i += 1
                        }
                        if pStr.isEmpty && i < n {
                            pStr.append(chars[i]); i += 1
                        }
                        if !pStr.isEmpty { attachPowerToLast(pStr) }
                    }
                }
                continue
            }
            if ch == "\\" {
                i += 1
                guard i < n else { break }
                if chars[i].isLetter {
                    var cmd = ""
                    while i < n && chars[i].isLetter {
                        cmd.append(chars[i]); i += 1
                    }
                    if cmd == "per" {
                        inDenominator = true
                    } else if cmd == "squared" {
                        attachPowerToLast("2")
                    } else if cmd == "cubed" {
                        attachPowerToLast("3")
                    } else if cmd == "tothe" {
                        var k = i
                        while k < n && chars[k].isWhitespace { k += 1 }
                        if let grp = readBalancedBraceGroup(in: chars, from: k) {
                            attachPowerToLast(grp.content.trimmingCharacters(in: .whitespaces))
                            i = grp.nextIndex
                        }
                    } else if cmd == "raiseto" {
                        var k = i
                        while k < n && chars[k].isWhitespace { k += 1 }
                        if let grp = readBalancedBraceGroup(in: chars, from: k) {
                            pendingPower = grp.content.trimmingCharacters(in: .whitespaces)
                            i = grp.nextIndex
                        }
                    } else if cmd == "cdot" || cmd == "times" {
                        continue
                    } else if let prefix = siPrefixes[cmd] {
                        pendingPrefix += prefix
                    } else if let unit = siUnitSymbols[cmd] {
                        appendUnit(unit)
                    } else if let greek = Parser.greekLetters[cmd] {
                        appendUnit(greek)
                    } else {
                        appendUnit(cmd)
                    }
                } else {
                    let esc = chars[i]; i += 1
                    if esc == "%" { appendUnit("%") }
                }
                continue
            }
            if ch.isLetter || ch == "°" || ch == "%" || ch == "μ" || ch == "Ω" || ch == "Å" {
                var text = ""
                while i < n && (chars[i].isLetter || chars[i] == "°" || chars[i] == "%" || chars[i] == "μ" || chars[i] == "Ω" || chars[i] == "Å") {
                    text.append(chars[i]); i += 1
                }
                appendUnit(text)
                continue
            }
            if ch == "(" || ch == ")" {
                i += 1
                continue
            }
            if ch.isNumber {
                var num = ""
                while i < n && chars[i].isNumber {
                    num.append(chars[i]); i += 1
                }
                appendUnit(num)
                continue
            }
            i += 1
            if i == before { i += 1 }
        }

        if !pendingPrefix.isEmpty {
            appendUnit("")
        }
        return ParsedSIUnit(numerator: numerator, denominator: denominator)
    }

    private static func formatPowerMathML(_ rawPower: String) -> String {
        let p = rawPower.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty else { return "<mrow></mrow>" }
        if p.hasPrefix("-") {
            let rest = String(p.dropFirst())
            if !rest.isEmpty && rest.allSatisfy({ $0.isNumber }) {
                return "<mrow><mo>−</mo><mn>\(escapeXML(rest))</mn></mrow>"
            }
        }
        if p.allSatisfy({ $0.isNumber }) {
            return "<mn>\(escapeXML(p))</mn>"
        }
        var parser = Parser(tokens: tokenize(p), displayMode: false)
        let inner = parser.parseSequence(stopAt: [])
        return inner.isEmpty ? "<mn>\(escapeXML(p))</mn>" : "<mrow>\(inner)</mrow>"
    }

    private static func compileSIUnitMathML(_ rawUnit: String) -> String {
        let parsed = parseSIUnit(rawUnit)
        func renderToken(_ tok: SIUnitToken, negatePower: Bool = false) -> String {
            let base = #"<mi mathvariant="normal">\#(escapeXML(tok.text))</mi>"#
            if negatePower {
                let negated: String = {
                    guard let existing = tok.power, !existing.isEmpty else { return "-1" }
                    return existing.hasPrefix("-") ? String(existing.dropFirst()) : "-\(existing)"
                }()
                return "<msup>\(base)\(formatPowerMathML(negated))</msup>"
            }
            guard let pow = tok.power, !pow.isEmpty else { return base }
            return "<msup>\(base)\(formatPowerMathML(pow))</msup>"
        }

        var parts: [String] = []
        if !parsed.numerator.isEmpty {
            parts.append(parsed.numerator.map { renderToken($0) }.joined(separator: "<mo>·</mo>"))
            if !parsed.denominator.isEmpty {
                parts.append("<mo>/</mo>")
                if parsed.denominator.count == 1 {
                    parts.append(renderToken(parsed.denominator[0]))
                } else {
                    let denom = parsed.denominator.map { renderToken($0) }.joined(separator: "<mo>·</mo>")
                    parts.append(#"<mo stretchy="false">(</mo>\#(denom)<mo stretchy="false">)</mo>"#)
                }
            }
        } else if !parsed.denominator.isEmpty {
            parts.append(parsed.denominator.map { renderToken($0, negatePower: true) }.joined(separator: "<mo>·</mo>"))
        } else {
            let clean = rawUnit.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                parts.append(#"<mi mathvariant="normal">\#(escapeXML(clean))</mi>"#)
            }
        }
        let joined = parts.joined()
        return joined.isEmpty ? "<mrow></mrow>" : "<mrow>\(joined)</mrow>"
    }

    private static func parseScientificNumber(_ raw: String) -> (negative: Bool, mantissa: String, expNegative: Bool, exponent: String)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let chars = Array(s)
        var i = 0
        var negative = false
        if chars[i] == "-" || chars[i] == "−" {
            negative = true; i += 1
        } else if chars[i] == "+" {
            i += 1
        }
        var mantissa = ""
        var seenDot = false
        while i < chars.count {
            if chars[i].isNumber {
                mantissa.append(chars[i]); i += 1
            } else if chars[i] == "." && !seenDot {
                seenDot = true; mantissa.append(chars[i]); i += 1
            } else {
                break
            }
        }
        guard !mantissa.isEmpty, i < chars.count, (chars[i] == "e" || chars[i] == "E") else { return nil }
        i += 1
        guard i < chars.count else { return nil }
        var expNeg = false
        if chars[i] == "-" || chars[i] == "−" {
            expNeg = true; i += 1
        } else if chars[i] == "+" {
            i += 1
        }
        var expDigits = ""
        while i < chars.count && chars[i].isNumber {
            expDigits.append(chars[i]); i += 1
        }
        guard !expDigits.isEmpty, i == chars.count else { return nil }
        return (negative, mantissa, expNeg, expDigits)
    }

    private static func compileSIValueMathML(_ rawValue: String) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let sci = parseScientificNumber(trimmed) {
            let signML = sci.negative ? #"<mo form="prefix" lspace="0em" rspace="0.08em">−</mo>"# : ""
            let expML = sci.expNegative
                ? "<mrow><mo>−</mo><mn>\(escapeXML(sci.exponent))</mn></mrow>"
                : "<mn>\(escapeXML(sci.exponent))</mn>"
            return "\(signML)<mn>\(escapeXML(sci.mantissa))</mn><mo>×</mo><msup><mn>10</mn>\(expML)</msup>"
        }
        // Plain signed decimal number
        var body = trimmed
        var negative = false
        if body.hasPrefix("-") || body.hasPrefix("−") {
            negative = true
            body = String(body.dropFirst()).trimmingCharacters(in: .whitespaces)
        } else if body.hasPrefix("+") {
            body = String(body.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if !body.isEmpty && body.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," }) {
            let signML = negative ? #"<mo form="prefix" lspace="0em" rspace="0.08em">−</mo>"# : ""
            return "\(signML)<mn>\(escapeXML(body))</mn>"
        }
        var p = Parser(tokens: tokenize(trimmed), displayMode: false)
        return p.parseSequence(stopAt: [])
    }

    private static func compileSIQuantityMathML(value: String, unit: String) -> String {
        let valML = compileSIValueMathML(value)
        let unitML = compileSIUnitMathML(unit)
        let hasUnit = !unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if valML.isEmpty { return unitML }
        if !hasUnit { return "<mrow>\(valML)</mrow>" }
        return #"<mrow>\#(valML)<mspace width="0.18em" />\#(unitML)</mrow>"#
    }

    private static func formatSIUnitUnicode(_ rawUnit: String) -> String {
        let parsed = parseSIUnit(rawUnit)
        func fmt(_ tok: SIUnitToken, negatePower: Bool = false) -> String {
            if negatePower {
                let negated: String = {
                    guard let existing = tok.power, !existing.isEmpty else { return "-1" }
                    return existing.hasPrefix("-") ? String(existing.dropFirst()) : "-\(existing)"
                }()
                return tok.text + mapToUnicodeScript(negated, superscript: true)
            }
            guard let pow = tok.power, !pow.isEmpty else { return tok.text }
            return tok.text + mapToUnicodeScript(pow, superscript: true)
        }
        if !parsed.numerator.isEmpty {
            let num = parsed.numerator.map { fmt($0) }.joined(separator: "·")
            if parsed.denominator.isEmpty { return num }
            if parsed.denominator.count == 1 {
                return "\(num)/\(fmt(parsed.denominator[0]))"
            }
            let den = parsed.denominator.map { fmt($0) }.joined(separator: "·")
            return "\(num)/(\(den))"
        }
        if !parsed.denominator.isEmpty {
            return parsed.denominator.map { fmt($0, negatePower: true) }.joined(separator: "·")
        }
        return rawUnit.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func formatSIValueUnicode(_ rawValue: String) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let sci = parseScientificNumber(trimmed) {
            let sign = sci.negative ? "−" : ""
            let expSign = sci.expNegative ? "⁻" : ""
            return "\(sign)\(sci.mantissa) × 10\(expSign)\(mapToUnicodeScript(sci.exponent, superscript: true))"
        }
        if trimmed.hasPrefix("-") {
            return "−" + trimmed.dropFirst()
        }
        return trimmed
    }

    private static func formatSIQuantityUnicode(value: String, unit: String) -> String {
        let val = formatSIValueUnicode(value)
        let u = formatSIUnitUnicode(unit)
        if val.isEmpty { return u }
        if u.isEmpty { return val }
        return "\(val) \(u)"
    }

    /// Formats a `\ce{...}` body into compact Unicode chemistry notation (e.g. `2H₂(g) + O₂(g) → 2H₂O(l)`).
    private static func formatChemistryUnicode(_ raw: String, depth: Int = 0) -> String {
        guard depth < 12 else { return raw }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let chars = Array(trimmed)
        let n = chars.count

        func matches(_ lit: String, at idx: Int) -> Bool {
            let litChars = Array(lit)
            guard idx + litChars.count <= n else { return false }
            for k in 0..<litChars.count where chars[idx + k] != litChars[k] { return false }
            return true
        }

        func matchPhase(at idx: Int) -> (label: String, nextIndex: Int)? {
            guard idx < n, chars[idx] == "(" else { return nil }
            for phase in chemPhaseOrder {
                let pat = "(\(phase))"
                if matches(pat, at: idx) {
                    let after = idx + pat.count
                    if after < n && chars[after].isNumber { return nil }
                    return (phase, after)
                }
            }
            return nil
        }

        func findClose(_ open: Character, _ close: Character, from start: Int) -> Int? {
            var level = 0
            var j = start
            while j < n {
                if chars[j] == open { level += 1 }
                else if chars[j] == close {
                    level -= 1
                    if level == 0 { return j }
                }
                j += 1
            }
            return nil
        }

        func readSupOrSubUnicode(superscript: Bool, index i: inout Int) -> String {
            guard i < n else { return "" }
            if let grp = readBalancedBraceGroup(in: chars, from: i) {
                i = grp.nextIndex
                return mapToUnicodeScript(grp.content.trimmingCharacters(in: .whitespaces), superscript: superscript)
            }
            var tok = ""
            if superscript {
                if chars[i].isNumber {
                    while i < n && chars[i].isNumber { tok.append(chars[i]); i += 1 }
                    if i < n && (chars[i] == "+" || chars[i] == "-") { tok.append(chars[i]); i += 1 }
                } else if chars[i] == "+" || chars[i] == "-" {
                    tok.append(chars[i]); i += 1
                    while i < n && chars[i].isNumber { tok.append(chars[i]); i += 1 }
                } else {
                    tok.append(chars[i]); i += 1
                }
            } else {
                if chars[i].isNumber {
                    while i < n && chars[i].isNumber { tok.append(chars[i]); i += 1 }
                } else {
                    tok.append(chars[i]); i += 1
                }
            }
            return mapToUnicodeScript(tok, superscript: superscript)
        }

        func attachUnicodeScripts(index i: inout Int) -> String {
            var sub = ""
            var sup = ""
            for _ in 0..<2 {
                if i >= n { break }
                if sub.isEmpty && chars[i].isNumber {
                    var digits = ""
                    while i < n && chars[i].isNumber { digits.append(chars[i]); i += 1 }
                    sub = mapToUnicodeScript(digits, superscript: false)
                    continue
                }
                if sub.isEmpty && chars[i] == "_" {
                    i += 1
                    sub = readSupOrSubUnicode(superscript: false, index: &i)
                    continue
                }
                if sup.isEmpty && chars[i] == "^" {
                    i += 1
                    sup = readSupOrSubUnicode(superscript: true, index: &i)
                    continue
                }
                if sup.isEmpty && (chars[i] == "+" || chars[i] == "-") {
                    if chars[i] == "-" && i + 1 < n && chars[i + 1] == ">" { break }
                    let nextIdx = i + 1
                    let isEnd = nextIdx >= n
                        || chars[nextIdx].isWhitespace
                        || chars[nextIdx] == ")" || chars[nextIdx] == "]" || chars[nextIdx] == ","
                        || matchPhase(at: nextIdx) != nil
                        || matches("->", at: nextIdx) || matches("<-", at: nextIdx) || matches("<=>", at: nextIdx)
                    if isEnd {
                        sup = chars[i] == "-" ? "⁻" : "⁺"
                        i += 1
                        continue
                    }
                }
                break
            }
            return sub + sup
        }

        var out = ""
        var i = 0
        var expectCoeff = true

        while i < n {
            let before = i
            let ch = chars[i]
            if ch.isWhitespace {
                while i < n && chars[i].isWhitespace { i += 1 }
                if !out.isEmpty && !out.hasSuffix(" ") { out += " " }
                continue
            }
            if matches("<=>>", at: i) || matches("<<=>", at: i) {
                out = out.trimmingCharacters(in: .whitespaces) + " ⇌ "
                i += 4; expectCoeff = true; continue
            }
            if matches("<=>", at: i) {
                out = out.trimmingCharacters(in: .whitespaces) + " ⇌ "
                i += 3; expectCoeff = true; continue
            }
            if matches("<->", at: i) {
                out = out.trimmingCharacters(in: .whitespaces) + " ↔ "
                i += 3; expectCoeff = true; continue
            }
            if matches("->", at: i) {
                out = out.trimmingCharacters(in: .whitespaces) + " → "
                i += 2; expectCoeff = true; continue
            }
            if matches("<-", at: i) {
                out = out.trimmingCharacters(in: .whitespaces) + " ← "
                i += 2; expectCoeff = true; continue
            }
            if ch == "^" || ch == "_" {
                let isSup = ch == "^"
                i += 1
                out += readSupOrSubUnicode(superscript: isSup, index: &i)
                expectCoeff = false
                continue
            }
            if ch == "*" || ch == "·" || (ch == "." && !expectCoeff) {
                out += "·"
                i += 1; expectCoeff = true; continue
            }
            if expectCoeff && ch.isNumber {
                while i < n && (chars[i].isNumber || chars[i] == "." || chars[i] == "/") {
                    out.append(chars[i]); i += 1
                }
                expectCoeff = false; continue
            }
            if let phase = matchPhase(at: i) {
                out += "(\(phase.label))"
                i = phase.nextIndex; expectCoeff = false; continue
            }
            if ch == "(" || ch == "[" {
                let closeCh: Character = ch == "(" ? ")" : "]"
                if let closeIdx = findClose(ch, closeCh, from: i) {
                    let inner = String(chars[(i + 1)..<closeIdx])
                    out += "\(ch)\(formatChemistryUnicode(inner, depth: depth + 1))\(closeCh)"
                    i = closeIdx + 1
                    out += attachUnicodeScripts(index: &i)
                    expectCoeff = false; continue
                }
            }
            if ch.isUppercase {
                out.append(ch); i += 1
                if i < n && chars[i].isLowercase { out.append(chars[i]); i += 1 }
                out += attachUnicodeScripts(index: &i)
                expectCoeff = false; continue
            }
            if (ch == "e" || ch == "p" || ch == "n"),
               i + 1 < n,
               (chars[i + 1] == "^" || chars[i + 1] == "+" || chars[i + 1] == "-") {
                out.append(ch); i += 1
                out += attachUnicodeScripts(index: &i)
                expectCoeff = false; continue
            }
            if ch == "+" {
                out = out.trimmingCharacters(in: .whitespaces) + " + "
                i += 1; expectCoeff = true; continue
            }
            if ch == "#" {
                out += "≡"; i += 1; expectCoeff = false; continue
            }
            if ch == "\\" {
                i += 1
                var cmd = ""
                while i < n && chars[i].isLetter { cmd.append(chars[i]); i += 1 }
                if let sym = Parser.greekLetters[cmd] ?? Parser.operatorSymbols[cmd] {
                    out += sym
                } else {
                    out += cmd
                }
                expectCoeff = false; continue
            }
            out.append(ch)
            i += 1
            if i == before { i += 1 }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func expandChemAndSIMacrosToUnicode(_ input: String) -> String {
        let chars = Array(input)
        let n = chars.count
        var out = ""
        var i = 0

        func skipSpaces(_ idx: inout Int) {
            while idx < n && chars[idx].isWhitespace { idx += 1 }
        }

        while i < n {
            if chars[i] == "\\" && i + 1 < n && chars[i + 1].isLetter {
                var j = i + 1
                var cmd = ""
                while j < n && chars[j].isLetter {
                    cmd.append(chars[j]); j += 1
                }
                if cmd == "ce" {
                    var k = j; skipSpaces(&k)
                    if let grp = readBalancedBraceGroup(in: chars, from: k) {
                        out += formatChemistryUnicode(grp.content)
                        i = grp.nextIndex
                        continue
                    }
                } else if cmd == "qty" || cmd == "SI" {
                    var k = j; skipSpaces(&k)
                    if let first = readBalancedBraceGroup(in: chars, from: k) {
                        var k2 = first.nextIndex; skipSpaces(&k2)
                        if let second = readBalancedBraceGroup(in: chars, from: k2) {
                            out += formatSIQuantityUnicode(value: first.content, unit: second.content)
                            i = second.nextIndex
                            continue
                        }
                    }
                } else if cmd == "si" {
                    var k = j; skipSpaces(&k)
                    if let grp = readBalancedBraceGroup(in: chars, from: k) {
                        out += formatSIUnitUnicode(grp.content)
                        i = grp.nextIndex
                        continue
                    }
                } else if cmd == "xrightarrow" || cmd == "xleftarrow" || cmd == "xrightleftharpoons" {
                    let arrow: String = {
                        switch cmd {
                        case "xleftarrow": return "←"
                        case "xrightleftharpoons": return "⇌"
                        default: return "→"
                        }
                    }()
                    var k = j; skipSpaces(&k)
                    if k < n && chars[k] == "[" {
                        var bDepth = 0
                        while k < n {
                            if chars[k] == "[" { bDepth += 1 }
                            else if chars[k] == "]" {
                                bDepth -= 1
                                if bDepth == 0 { k += 1; break }
                            }
                            k += 1
                        }
                        skipSpaces(&k)
                    }
                    if let above = readBalancedBraceGroup(in: chars, from: k) {
                        let label = unicodeMath(for: above.content)
                        out += label.isEmpty ? " \(arrow) " : " \(arrow)(\(label)) "
                        i = above.nextIndex
                        continue
                    }
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private static func expandChemAndSIMacrosToAccessible(_ input: String) -> String {
        let chars = Array(input)
        let n = chars.count
        var out = ""
        var i = 0

        func skipSpaces(_ idx: inout Int) {
            while idx < n && chars[idx].isWhitespace { idx += 1 }
        }

        while i < n {
            if chars[i] == "\\" && i + 1 < n && chars[i + 1].isLetter {
                var j = i + 1
                var cmd = ""
                while j < n && chars[j].isLetter {
                    cmd.append(chars[j]); j += 1
                }
                if cmd == "ce" {
                    var k = j; skipSpaces(&k)
                    if let grp = readBalancedBraceGroup(in: chars, from: k) {
                        let spoken = grp.content
                            .replacingOccurrences(of: "<=>", with: " in equilibrium with ")
                            .replacingOccurrences(of: "<->", with: " resonates with ")
                            .replacingOccurrences(of: "->", with: " yields ")
                            .replacingOccurrences(of: "<-", with: " from ")
                            .replacingOccurrences(of: " + ", with: " plus ")
                        out += " \(spoken) "
                        i = grp.nextIndex
                        continue
                    }
                } else if cmd == "qty" || cmd == "SI" {
                    var k = j; skipSpaces(&k)
                    if let first = readBalancedBraceGroup(in: chars, from: k) {
                        var k2 = first.nextIndex; skipSpaces(&k2)
                        if let second = readBalancedBraceGroup(in: chars, from: k2) {
                            out += " \(formatSIQuantityUnicode(value: first.content, unit: second.content)) "
                            i = second.nextIndex
                            continue
                        }
                    }
                } else if cmd == "si" {
                    var k = j; skipSpaces(&k)
                    if let grp = readBalancedBraceGroup(in: chars, from: k) {
                        out += " \(formatSIUnitUnicode(grp.content)) "
                        i = grp.nextIndex
                        continue
                    }
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    // MARK: - XML / MathML Sanitization Helpers

    private static let allowedMathMLTags: Set<String> = [
        "math", "mrow", "mi", "mn", "mo", "mtext", "mspace",
        "msup", "msub", "msubsup", "mfrac", "msqrt", "mroot",
        "munder", "mover", "munderover", "mtable", "mtr", "mtd",
        "mfenced", "mstyle", "mpadded", "mphantom", "menclose", "semantics",
    ]

    private static let allowedMathMLAttrs: Set<String> = [
        "xmlns", "display", "stretchy", "largeop", "mathvariant",
        "linethickness", "columnalign", "rowalign", "fence",
        "separator", "lspace", "rspace", "width", "height", "depth", "notation",
    ]

    private static let dangerousBlockRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?is)<(script|style|iframe|object|embed|foreignobject|annotation-xml)\b[^>]*>.*?</\1>"#),
        try! NSRegularExpression(pattern: #"(?is)<(script|style|iframe|object|embed|foreignobject|annotation-xml)\b[^>]*/>"#),
    ]

    private static let mathEnvelopeRegex = try! NSRegularExpression(
        pattern: #"(?is)<math\b[^>]*>.*?</math>"#
    )

    private static let xmlTagRegex = try! NSRegularExpression(
        pattern: #"(?s)<\/?([A-Za-z][A-Za-z0-9:-]*)(\s+[^<>]*?)?\s*\/?>"#
    )

    private static let xmlAttrRegex = try! NSRegularExpression(
        pattern: #"([A-Za-z][A-Za-z0-9:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#
    )

    private static func filterSafeAttributes(_ rawAttrs: String, tagName: String) -> String {
        guard !rawAttrs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        let ns = rawAttrs as NSString
        let matches = xmlAttrRegex.matches(in: rawAttrs, range: NSRange(location: 0, length: ns.length))
        var out = ""
        for m in matches {
            let key = ns.substring(with: m.range(at: 1)).lowercased()
            guard allowedMathMLAttrs.contains(key) else { continue }
            let val: String
            if m.range(at: 2).location != NSNotFound {
                val = ns.substring(with: m.range(at: 2))
            } else if m.range(at: 3).location != NSNotFound {
                val = ns.substring(with: m.range(at: 3))
            } else {
                continue
            }
            if key == "xmlns" && (tagName != "math" || val != "http://www.w3.org/1998/Math/MathML") {
                continue
            }
            if key == "display" && val != "block" && val != "inline" {
                continue
            }
            let lowerVal = val.lowercased()
            if lowerVal.contains("javascript:") || lowerVal.contains("vbscript:") || lowerVal.contains("data:") {
                continue
            }
            out += #" \#(key)="\#(escapeXML(val))""#
        }
        return out
    }

    private static func escapeXML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static let entityPlaceholderRegex = try! NSRegularExpression(
        pattern: #"&(?:[A-Za-z][A-Za-z0-9]+|#[0-9]+|#x[0-9A-Fa-f]+);"#
    )

    private static func escapeXMLTextPreservingEntities(_ raw: String) -> String {
        let ns = raw as NSString
        let matches = entityPlaceholderRegex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return escapeXML(raw) }
        var out = ""
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                out += escapeXML(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            }
            out += ns.substring(with: m.range)
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            out += escapeXML(ns.substring(from: cursor))
        }
        return out
    }
}
