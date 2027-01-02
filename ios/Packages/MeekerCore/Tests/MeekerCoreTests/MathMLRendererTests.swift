import Foundation
import Testing
@testable import MeekerCore

@Suite("MathMLRenderer")
struct MathMLRendererTests {
    @Test func indefiniteIntegralOfSinXCompilesToValidMathML() {
        let ml = MathMLRenderer.latexToMathML(#"\int \sin(x)\,dx = -\cos(x) + C"#)
        #expect(ml.hasPrefix(#"<math xmlns="http://www.w3.org/1998/Math/MathML" display="block">"#))
        #expect(ml.hasSuffix("</math>"))
        #expect(ml.contains(#"<mo stretchy="true" largeop="true">∫</mo>"#))
        #expect(ml.contains(#"<mi mathvariant="normal">sin</mi>"#))
        #expect(ml.contains(#"<mi mathvariant="normal">cos</mi>"#))
        #expect(ml.contains("−") && ml.contains("<mo"))
        #expect(ml.contains("<mi>C</mi>"))
    }

    @Test func definiteIntegralLimitsAndFractionsAndRoots() {
        let definite = MathMLRenderer.latexToMathML(#"\int_0^{\pi} \sin(x)\,dx = 2"#)
        #expect(definite.contains("<msubsup>"))
        #expect(definite.contains("<mn>0</mn>"))
        #expect(definite.contains("<mi>π</mi>"))

        let quadratic = MathMLRenderer.latexToMathML(#"x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#)
        #expect(quadratic.contains("<mfrac>"))
        #expect(quadratic.contains("<msqrt>"))
        #expect(quadratic.contains("<mo>±</mo>"))
        #expect(quadratic.contains("<msup>"))

        let nthRoot = MathMLRenderer.latexToMathML(#"\sqrt[3]{x + 1}"#)
        #expect(nthRoot.contains("<mroot>"))
    }

    @Test func sumsLimitsMatricesAndCasesUseUnderOverAndTables() {
        let series = MathMLRenderer.latexToMathML(#"\sum_{n=1}^{\infty} \frac{1}{n^2} = \frac{\pi^2}{6}"#)
        #expect(series.contains("<munderover>"))
        #expect(series.contains("<mo>∞</mo>"))

        let matrix = MathMLRenderer.latexToMathML(#"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#)
        #expect(matrix.contains("<mtable>"))
        #expect(matrix.contains("<mtr>"))
        #expect(matrix.contains("<mtd>"))
        #expect(matrix.contains(#"<mo stretchy="true" fence="true">(</mo>"#))
        #expect(matrix.contains(#"<mo stretchy="true" fence="true">)</mo>"#))

        let piecewise = MathMLRenderer.latexToMathML(#"|x| = \begin{cases} x & x \ge 0 \\ -x & x < 0 \end{cases}"#)
        #expect(piecewise.contains("<mtable"))
        #expect(piecewise.contains("<mo>≥</mo>"))
    }

    @Test func sanitizeMathMLStripsScriptsAndUnsafeAttributes() {
        let hostile = #"<math xmlns="http://www.w3.org/1998/Math/MathML" onclick="alert(1)"><script>evil()</script><mfrac href="javascript:alert(1)" style="background:url(https://evil.example)"><mi onmouseover="x()">1</mi><mn>2</mn></mfrac><foreignObject><img src="x" onerror="alert(1)"/></foreignObject></math>"#
        let clean = MathMLRenderer.sanitizeMathML(hostile)
        #expect(clean != nil)
        #expect(clean?.contains("<script") == false)
        #expect(clean?.contains("onclick") == false)
        #expect(clean?.contains("onmouseover") == false)
        #expect(clean?.contains("javascript:") == false)
        #expect(clean?.contains("foreignObject") == false)
        #expect(clean?.contains("style=") == false)
        #expect(clean?.contains("<mfrac>") == true)
        #expect(clean?.contains("<mi>1</mi>") == true)
        #expect(clean?.contains("<mn>2</mn>") == true)
    }

    @Test func displayHTMLIncludesStrictCSPAndMathML() {
        let html = MathMLRenderer.buildDisplayHTML(
            latex: #"\int \sin(x)\,dx = -\cos(x) + C"#,
            isDark: true,
            fontSizePt: 20
        )
        #expect(html.contains("Content-Security-Policy"))
        #expect(html.contains("default-src 'none'"))
        #expect(!html.contains("<script"))
        #expect(html.contains("<math"))
        #expect(html.contains("∫"))
    }

    @Test func unbalancedAndDeepLatexTerminatesSafely() {
        let weird = String(repeating: "{", count: 80) + #"\frac{x}{\sqrt{y"# + String(repeating: "}", count: 5)
        let ml = MathMLRenderer.latexToMathML(weird)
        #expect(ml.hasPrefix("<math"))
        #expect(ml.hasSuffix("</math>"))
    }

    @Test func accessibleSummaryProducesSpokenMath() {
        let spoken = MathMLRenderer.accessibleSummary(for: #"\int \sin(x)\,dx = -\cos(x) + C"#)
        #expect(spoken.contains("integral of"))
        #expect(spoken.contains("sin"))
        #expect(spoken.contains("cos"))
    }

    @Test func inlineProseMathCompilesQuadraticAndIgnoresCurrency() {
        let quadraticProse = "To factor the equation $y = x^2 - 8x + 15$, set $y = 0$."
        #expect(MathMLRenderer.containsRenderableMath(quadraticProse) == true)
        let segs = MathMLRenderer.splitInlineMath(quadraticProse)
        #expect(segs == [
            .text("To factor the equation "),
            .inlineMath("y = x^2 - 8x + 15"),
            .text(", set "),
            .inlineMath("y = 0"),
            .text("."),
        ])

        let html = MathMLRenderer.buildMixedProseHTML(quadraticProse, isDark: true)
        #expect(html.contains("default-src 'none'"))
        #expect(html.contains("<msup><mi>x</mi><mrow><mn>2</mn></mrow></msup>"))
        #expect(!html.contains("$y = x^2"))

        let currency = "Coffee costs $5 and lunch costs $15.50 today."
        #expect(MathMLRenderer.containsRenderableMath(currency) == false)

        let importedScan = "Imported Image / Document Scan · Solve\n\nSource text\n$$\\int_{0}^{\\infty} 4 \\cdot \\sin(x) \\, dx$$"
        #expect(MathMLRenderer.containsRenderableMath(importedScan) == true)
        let scanHTML = MathMLRenderer.buildMixedProseHTML(importedScan, isDark: true)
        #expect(scanHTML.contains("<msubsup>"))
        #expect(scanHTML.contains("∞"))
        #expect(!scanHTML.contains("$$\\int"))
    }

    @Test func liveGeneratedImageDecodesResiliently() throws {
        let b64 = Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString()
        let json = """
        {"id":"img_1","title":"Manga Desk","mode":"camera_remix","mimeType":"image/jpeg","imageBase64":"\(b64)","caption":"Transformed from live camera"}
        """
        let decoded = try JSONDecoder().decode(LiveGeneratedImage.self, from: Data(json.utf8))
        #expect(decoded.id == "img_1")
        #expect(decoded.title == "Manga Desk")
        #expect(decoded.mode == "camera_remix")
        #expect(decoded.decodedImageData == Data([0xFF, 0xD8, 0xFF, 0xD9]))
    }

    @Test func mixedProseRendersBoldWithMathAndPrettyPlainTextFormatsUnicode() {
        let line = "**Problem:** $y = x^2 - 8x + 15$ and *roots* $x = 3$"
        let html = MathMLRenderer.buildMixedProseHTML(line, isDark: true)
        #expect(html.contains("<strong>Problem:</strong>"))
        #expect(html.contains("<em>roots</em>"))
        #expect(html.contains("<msup><mi>x</mi><mrow><mn>2</mn></mrow></msup>"))
        #expect(!html.contains("**Problem:**"))

        let pretty = MathMLRenderer.prettyPlainText(for: #"Solve $$\int_{0}^{\infty} 4 \cdot \sin(x) \, dx$$ and $y = x^2 - 8x + 15$"#)
        #expect(pretty.contains("∫₀^∞"))
        #expect(pretty.contains("sin(x)"))
        #expect(pretty.contains("y = x² − 8x + 15"))
        #expect(!pretty.contains("$"))

        let plain = "Coffee costs $5 today."
        #expect(MathMLRenderer.prettyPlainText(for: plain) == plain)
    }

    @Test func markdownAndTranscriptParsersPreserveMultiLineDisplayMathAndTurns() {
        let notes = """
        ### Solving a Quadratic Equation
        - **Problem:** $y = x^2 - 8x + 15$
        1. Factor: $(x - 3)(x - 5) = 0$
        $$
        x = 3 \\quad \\text{or} \\quad x = 5
        $$
        """
        let blocks = MathMLRenderer.parseMarkdownBlocks(notes)
        #expect(blocks.count == 4)
        #expect(blocks[0] == .heading(level: 3, text: "Solving a Quadratic Equation"))
        #expect(blocks[1] == .listItem(indent: false, marker: "•", text: "**Problem:** $y = x^2 - 8x + 15$"))
        #expect(blocks[2] == .listItem(indent: false, marker: "1.", text: "Factor: $(x - 3)(x - 5) = 0$"))
        #expect(blocks[3] == .displayMath(latex: #"x = 3 \quad \text{or} \quad x = 5"#))

        let transcript = """
        You: Can you solve this equation?
        Meeker: **Solving a Quadratic Equation**
        Problem: $y = x^2 - 8x + 15$
        Result: $$x = 3 \\quad \\text{or} \\quad x = 5$$
        You: Can you graph it?
        Meeker: [Camera active] Here is the graph.
        """
        let entries = MathMLRenderer.parseTranscriptEntries(transcript)
        #expect(entries.count == 4)
        #expect(entries[0].role == .user && entries[0].text == "Can you solve this equation?")
        #expect(entries[1].role == .assistant && entries[1].text.contains("$y = x^2 - 8x + 15$"))
        #expect(entries[2].role == .user && entries[2].text == "Can you graph it?")
        #expect(entries[3].role == .assistant && entries[3].text == "Here is the graph.")

        let notesHTML = MathMLRenderer.buildMarkdownOutlineHTML(notes, isDark: true)
        #expect(notesHTML.contains("default-src 'none'"))
        #expect(notesHTML.contains("md-h3"))
        #expect(notesHTML.contains("<strong>Problem:</strong>"))
        #expect(notesHTML.contains("<math"))

        let transcriptHTML = MathMLRenderer.buildTranscriptHTML(transcript, wordCount: 42, isDark: true)
        #expect(transcriptHTML.contains("42 words"))
        #expect(transcriptHTML.contains("speaker user"))
        #expect(transcriptHTML.contains("speaker assistant"))
        #expect(transcriptHTML.contains("math-card"))
        #expect(transcriptHTML.contains("<math"))
    }

    @Test func captureIntentRoutesMathGraphAndChatWithoutFakeProjects() {
        #expect(CaptureIntent.directAssistantMode("Solve y=x^2-8x+15") == .math)
        #expect(CaptureIntent.directAssistantMode("Solve and graph y=x^2-8x+15") == .mathAndVisual)
        #expect(CaptureIntent.directAssistantMode("Factor and plot x^2 - 5x + 6") == .mathAndVisual)
        #expect(CaptureIntent.directAssistantMode("Show me the solution step by step", hasPriorVisual: true) == .math)
        #expect(CaptureIntent.directAssistantMode("Integrate sin(x) dx") == .math)
        #expect(CaptureIntent.directAssistantMode("Now graph it", hasPriorMath: true) == .visual)
        #expect(CaptureIntent.directAssistantMode("Now chart it", hasPriorMath: true) == .visual)
        #expect(CaptureIntent.directAssistantMode("Plot y = sin(x) from 0 to 2pi") == .visual)
        #expect(CaptureIntent.directAssistantMode("Why does this parabola open upward?", hasPriorMath: true) == .chat)
        #expect(CaptureIntent.directAssistantMode("Top 10 retirement cities in the US") == .chat)
        #expect(CaptureIntent.directAssistantMode("Top 10 retirement cities in the US", composerMode: .research) == nil)
        #expect(CaptureIntent.directAssistantMode("Call Maya tomorrow at 2pm", composerMode: .task) == nil)
        #expect(CaptureIntent.directAssistantMode("Remind me to call Maya tomorrow, book a dive today at 2pm, and research kelp recovery.") == nil)
        #expect(CaptureIntent.directAssistantMode("Research top 10 EV SUVs and write a white paper") == nil)
        #expect(CaptureIntent.directAssistantMode("Make 6 slides on battery tech") == nil)
    }

    @Test func markdownTablesParseAlignmentsMathSparklinesAndSafePipes() throws {
        let md = """
        Summary with inline math $L_0 = 1.2$ and a structured benchmark table:

        | Metric | Formula | Trend | Value |
        | :--- | :---: | :---: | ---: |
        | Initial Loss | $L_0 = 1.2$ | ▁▃▆█ 10 → 35 | $1.20$ |
        | Absolute Norm | $|x|$ | ▂▄▅▇ | a \\| b |
        | Vector Norm | $\\|x\\|_2$ | `x | y` | <script>alert(1)</script> |
        | Budget | $5 | $10 | ``p | q`` |

        The norm $|x|$ appears outside tables.
        ---
        """

        let blocks = MathMLRenderer.parseMarkdownBlocks(md)
        let tableBlocks = blocks.compactMap { block -> (headers: [String], alignments: [MathMarkdownBlock.TableAlignment], rows: [[String]])? in
            if case let .table(headers, alignments, rows) = block {
                return (headers, alignments, rows)
            }
            return nil
        }
        #expect(tableBlocks.count == 1)
        let table = try #require(tableBlocks.first)
        #expect(table.headers == ["Metric", "Formula", "Trend", "Value"])
        #expect(table.alignments == [.left, .center, .center, .right])
        #expect(table.rows.count == 4)
        #expect(table.rows[0] == ["Initial Loss", "$L_0 = 1.2$", "▁▃▆█ 10 → 35", "$1.20$"])
        #expect(table.rows[1] == ["Absolute Norm", "$|x|$", "▂▄▅▇", "a | b"])
        #expect(table.rows[2] == ["Vector Norm", #"$\|x\|_2$"#, "`x | y`", "<script>alert(1)</script>"])
        #expect(table.rows[3] == ["Budget", "$5", "$10", "``p | q``"])

        // Trailing prose with $|x|$ followed by --- must stay paragraph + horizontalRule, not a table.
        #expect(blocks.contains(.paragraph(text: "The norm $|x|$ appears outside tables.")))
        #expect(blocks.contains(.horizontalRule))

        for isDark in [false, true] {
            let html = MathMLRenderer.buildMarkdownOutlineHTML(md, isDark: isDark)
            #expect(html.contains("default-src 'none'; style-src 'unsafe-inline';"))
            #expect(!html.contains("<script"))
            #expect(html.contains(#"<div class="md-table-wrap">"#))
            #expect(html.contains("<table>"))
            #expect(html.contains("<thead>"))
            #expect(html.contains("<tbody>"))
            #expect(html.contains("text-align:left"))
            #expect(html.contains("text-align:center"))
            #expect(html.contains("text-align:right"))
            #expect(html.contains("<math"))
            #expect(html.contains("▁▃▆█ 10 → 35"))
            #expect(html.contains("a | b"))
            #expect(html.contains("<code>x | y</code>"))
            #expect(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
            #expect(html.contains(isDark ? "color-scheme: dark;" : "color-scheme: light;"))
            // Currency cells remain literal and are not compiled as math.
            #expect(html.contains("$5"))
            #expect(html.contains("$10"))
        }

        // Also verify tables without outer pipes and CRLF line endings.
        let crlfNoOuterPipes = "Col A | Col B\r\n:--- | ---:\r\n$x^2$ | 99\r\n"
        let crlfBlocks = MathMLRenderer.parseMarkdownBlocks(crlfNoOuterPipes)
        #expect(crlfBlocks == [
            .table(headers: ["Col A", "Col B"], alignments: [.left, .right], rows: [["$x^2$", "99"]]),
        ])
    }

    @Test func markdownFencedCodeBlocksPreserveLiteralContentsAndCloseAtEOF() {
        let md = """
        Inline loss $L_0 = 1.2$ before code.

        ```python
        # Calculate loss
        $$NOT_MATH$$
        echo "$HOME"
        <script>alert(1)</script>
            indented_line = 42
        ```

        ````markdown
        ```swift
        # Nested fence stays verbatim
        ```
        ````

        ~~~bash
        # Tilde fence comment
        $$TILDE_NOT_MATH$$
        ~~~

        ```ruby
        # Unclosed fence at EOF
        $$EOF_NOT_MATH$$
        $HOME
        """

        let blocks = MathMLRenderer.parseMarkdownBlocks(md)
        // None of the '#' comments inside fences may become .heading.
        let headings = blocks.filter {
            if case .heading = $0 { return true }
            return false
        }
        #expect(headings.isEmpty)

        // None of the '$$...$$' lines inside fences may become .displayMath.
        let displayMaths = blocks.filter {
            if case .displayMath = $0 { return true }
            return false
        }
        #expect(displayMaths.isEmpty)

        let codeBlocks = blocks.compactMap { block -> (language: String?, code: String)? in
            if case let .codeBlock(lang, code) = block {
                return (lang, code)
            }
            return nil
        }
        #expect(codeBlocks.count == 4)
        #expect(codeBlocks[0].language == "python")
        #expect(codeBlocks[0].code.contains("# Calculate loss"))
        #expect(codeBlocks[0].code.contains("$$NOT_MATH$$"))
        #expect(codeBlocks[0].code.contains("    indented_line = 42"))
        #expect(codeBlocks[1].language == "markdown")
        #expect(codeBlocks[1].code.contains("```swift"))
        #expect(codeBlocks[1].code.contains("# Nested fence stays verbatim"))
        #expect(codeBlocks[2].language == "bash")
        #expect(codeBlocks[2].code.contains("# Tilde fence comment"))
        #expect(codeBlocks[3].language == "ruby")
        #expect(codeBlocks[3].code.contains("# Unclosed fence at EOF"))
        #expect(codeBlocks[3].code.contains("$$EOF_NOT_MATH$$"))

        let html = MathMLRenderer.buildMarkdownOutlineHTML(md, isDark: true)
        #expect(html.contains("default-src 'none'; style-src 'unsafe-inline';"))
        #expect(!html.contains("<script"))
        #expect(html.contains(#"<pre class="md-code"><code>"#))
        #expect(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        #expect(html.contains("# Calculate loss"))
        #expect(html.contains("$$NOT_MATH$$"))
        #expect(html.contains("$HOME"))
        #expect(html.contains("$$EOF_NOT_MATH$$"))
        #expect(html.contains("<math"))

        // Single-line backtick span with backticks in info string is not a code fence.
        let inlineTicks = MathMLRenderer.parseMarkdownBlocks("```inline```")
        #expect(inlineTicks == [.paragraph(text: "```inline```")])
    }

    @Test func markdownBlockquotesHorizontalRulesAndH4ToH6HeadingsRenderCleanly() {
        let md = """
        #### Subheading
        ##### Detail Level
        ###### Micro Label
        ####### Too Many Hashes

        > Energy-mass equivalence holds in every rest frame:
        > $E = mc^2$ with **relativistic** invariance.
        >
        > Second quoted paragraph.

        ---

        > Single-line quote with $\\alpha + \\beta$.

        ***
        ___
        - - -
        """

        let blocks = MathMLRenderer.parseMarkdownBlocks(md)
        #expect(blocks.contains(.heading(level: 4, text: "Subheading")))
        #expect(blocks.contains(.heading(level: 5, text: "Detail Level")))
        #expect(blocks.contains(.heading(level: 6, text: "Micro Label")))
        #expect(blocks.contains(.paragraph(text: "####### Too Many Hashes")))

        let quotes = blocks.compactMap { block -> [String]? in
            if case let .blockquote(lines) = block { return lines }
            return nil
        }
        #expect(quotes.count == 2)
        #expect(quotes[0] == [
            "Energy-mass equivalence holds in every rest frame:",
            "$E = mc^2$ with **relativistic** invariance.",
            "",
            "Second quoted paragraph.",
        ])
        #expect(quotes[1] == [#"Single-line quote with $\alpha + \beta$."#])

        let ruleCount = blocks.filter { $0 == .horizontalRule }.count
        #expect(ruleCount == 4)

        // Spaced rule "- - -" must not become a list item.
        let listItems = blocks.filter {
            if case .listItem = $0 { return true }
            return false
        }
        #expect(listItems.isEmpty)

        let html = MathMLRenderer.buildMarkdownOutlineHTML(md, isDark: false)
        #expect(html.contains("default-src 'none'; style-src 'unsafe-inline';"))
        #expect(!html.contains("<script"))
        #expect(html.contains(#"<h4 class="md-h4 first">Subheading</h4>"#))
        #expect(html.contains(#"<h5 class="md-h5">Detail Level</h5>"#))
        #expect(html.contains(#"<h6 class="md-h6">Micro Label</h6>"#))
        #expect(!html.contains("#### Subheading"))
        #expect(html.contains("<blockquote"))
        #expect(html.contains("border-left: 3.5px solid"))
        #expect(html.contains("<hr"))
        #expect(html.contains("<math"))
        #expect(html.contains("<strong>relativistic</strong>"))
    }
}
