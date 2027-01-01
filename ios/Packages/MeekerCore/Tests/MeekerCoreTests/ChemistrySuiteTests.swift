import Foundation
import Testing
@testable import MeekerCore

@Suite("Chemistry Suite v3.1 — 118 Elements, Spoken Chemistry, Explainer & Balanced Equations")
struct ChemistrySuiteTests {
    @Test("All 118 IUPAC elements exist with positive atomic masses and calculate transuranic & hydrate molar masses")
    func full118ElementTableAndMolarMass() throws {
        #expect(ChemistrySpeechFormatter.elementNames.count == 118)
        #expect(ChemistrySpeechFormatter.atomicMassBySymbol.count == 118)
        #expect(ChemistrySpeechFormatter.elementNames["Og"] == "oganesson")
        #expect(ChemistrySpeechFormatter.elementNames["Pu"] == "plutonium")

        // Water: 2*1.008 + 15.999 = 18.015
        let h2o = try #require(ChemistrySpeechFormatter.molarMass(forFormula: "H2O"))
        #expect(abs(h2o - 18.015) < 0.01)

        // Hydrate: CuSO4·5H2O = 63.546 + 32.06 + 4*15.999 + 5*18.015 = 249.677
        let hydrate = try #require(ChemistrySpeechFormatter.molarMass(forFormula: "CuSO4·5H2O"))
        #expect(abs(hydrate - 249.677) < 0.1)

        // Transuranic (Z=94): PuO2 = 244 + 2*15.999 = 275.998
        let puo2 = try #require(ChemistrySpeechFormatter.molarMass(forFormula: "PuO2"))
        #expect(abs(puo2 - 275.998) < 0.05)
    }

    @Test("ChemistrySpeechFormatter expands mhchem \\ce{} and SI \\qty/\\si into natural spoken English")
    func spokenChemistryFormatting() {
        let rxn = ChemistrySpeechFormatter.formatForSpeech(#"\ce{2 H2(g) + O2(g) -> 2 H2O(l)}"#)
        #expect(rxn.contains("yields"))
        #expect(rxn.contains("gas"))
        #expect(rxn.contains("liquid"))
        #expect(!rxn.contains("\\ce"))

        let eq = ChemistrySpeechFormatter.formatForSpeech(#"\ce{CH3COOH(aq) <=> CH3COO^-(aq) + H^+(aq)}"#)
        #expect(eq.contains("equilibrium"))
        #expect(eq.contains("aqueous"))
        #expect(eq.contains("minus"))
        #expect(eq.contains("plus"))

        let iso = ChemistrySpeechFormatter.formatForSpeech(#"Decay of \ce{^{14}_{6}C} at \qty{298}{K} and \qty{7.9e3}{kg/m^3}"#)
        #expect(iso.contains("carbon 14"))
        #expect(iso.contains("298 kelvin"))
        #expect(iso.contains("7.9 times 10 to the 3 kilograms per cubic meter"))
    }

    @Test("ExplainerDomainKind includes chemistry and PracticeExamQuestionKind includes balanced_equation")
    func newChemistryEnumCasesRoundTrip() throws {
        #expect(ExplainerDomainKind.allCases.contains(.chemistry))
        let domData = try JSONEncoder().encode(ExplainerDomainKind.chemistry)
        #expect(try JSONDecoder().decode(ExplainerDomainKind.self, from: domData) == .chemistry)

        let qJson = """
        {
          "id": "q_bal",
          "number": 3,
          "kind": "balanced_equation",
          "topic": "Stoichiometry",
          "points": 10,
          "prompt": "Balance the synthesis of iron(III) chloride.",
          "expectedEquation": "2 Fe(s) + 3 Cl2(g) -> 2 FeCl3(s)",
          "requireReducedCoefficients": true,
          "modelAnswer": "2 Fe(s) + 3 Cl2(g) -> 2 FeCl3(s)",
          "explanation": "2 Fe and 6 Cl on each side."
        }
        """
        let q = try JSONDecoder().decode(PracticeExamQuestion.self, from: Data(qJson.utf8))
        #expect(q.kind == .balancedEquation)
        #expect(q.expectedEquation == "2 Fe(s) + 3 Cl2(g) -> 2 FeCl3(s)")
        #expect(q.requireReducedCoefficients == true)
    }
}
