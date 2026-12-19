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
/// display equations intact alongside headings, bullets, numbered items, and paragraphs.
public enum MathMarkdownBlock: Hashable, Sendable {
    case heading(level: Int, text: String)
    case listItem(indent: Bool, marker: String, text: String)
    case displayMath(latex: String)
    case paragraph(text: String)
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

            textBuffer.append(chars[i])
            i += 1
        }

        flushText()
        return segments
    }

    /// Returns `true` when `text` contains at least one renderable inline or display LaTeX expression.
    public static func containsRenderableMath(_ text: String) -> Bool {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return false }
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
    private static let mdHeadingRegex = try? NSRegularExpression(pattern: #"^(#{1,3})\s+"#)
    private static let mdNumberedListRegex = try? NSRegularExpression(pattern: #"^\d+\.\s+"#)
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
        let hasAlphaNum = trimmed.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
        if (hasOperator || hasParen) && hasAlphaNum {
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

    /// Converts a string containing LaTeX math delimiters into clean Unicode mathematical text
    /// suitable for single-line previews, titles, search snippets, and plain-text / PDF summaries.
    /// Returns the original string unchanged when no renderable math is present.
    public static func prettyPlainText(for text: String) -> String {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return text }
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
    /// `$$...$$` and `\[...\]` display math blocks intact.
    public static func parseMarkdownBlocks(_ markdown: String) -> [MathMarkdownBlock] {
        let rawLines = markdown.components(separatedBy: .newlines)
        var blocks: [MathMarkdownBlock] = []
        var i = 0

        while i < rawLines.count {
            let raw = rawLines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                i += 1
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

            // Headings (#, ##, ###)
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
                let cls = level <= 2 ? "md-h2" : "md-h3"
                let topCls = idx == 0 ? " first" : ""
                parts.append(#"<div class="\#(cls)\#(topCls)">\#(renderMixedInlineHTML(text))</div>"#)
            case .displayMath(let latex):
                parts.append(#"<div class="math-card">\#(latexToMathML(latex, displayMode: true))</div>"#)
            case .listItem(let indent, let marker, let text):
                let indentCls = indent ? " indent" : ""
                parts.append(#"<div class="md-item\#(indentCls)"><span class="md-marker">\#(escapeXML(marker))</span><div class="md-text">\#(renderMixedInlineHTML(text))</div></div>"#)
            case .paragraph(let text):
                parts.append(#"<div class="md-p">\#(renderMixedInlineHTML(text))</div>"#)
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
        let muted = isDark ? "rgba(245,242,238,0.62)" : "rgba(24,21,18,0.58)"
        let amber = isDark ? "#F09B4B" : "#C96A1B"
        let cardBg = isDark ? "rgba(255,255,255,0.08)" : "rgba(24,21,18,0.06)"
        let codeBg = isDark ? "rgba(255,255,255,0.10)" : "rgba(24,21,18,0.08)"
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
            .md-h2.first, .md-h3.first { margin-top: 0; }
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
                    case .command(let pc) where ["left", "pm", "mp", "le", "leq", "ge", "geq", "neq", "approx", "equiv", "to", "rightarrow", "Rightarrow", "implies", "quad", "qquad"].contains(pc):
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

        private static let greekLetters: [String: String] = [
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

        private static let operatorSymbols: [String: String] = [
            "pm": "±", "mp": "∓", "times": "×", "cdot": "·", "div": "÷", "ast": "∗", "star": "⋆",
            "circ": "∘", "degree": "°", "bullet": "•",
            "neq": "≠", "ne": "≠", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥",
            "approx": "≈", "equiv": "≡", "sim": "∼", "simeq": "≃", "cong": "≅", "propto": "∝",
            "ll": "≪", "gg": "≫",
            "infty": "∞", "partial": "∂", "nabla": "∇", "ell": "ℓ", "hbar": "ℏ",
            "to": "→", "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔",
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
