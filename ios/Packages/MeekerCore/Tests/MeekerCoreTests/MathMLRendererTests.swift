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
}
