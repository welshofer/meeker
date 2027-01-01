import Foundation

// MARK: - Complete 118-Element IUPAC Lookup & Spoken Chemistry Formatter

public enum ChemistrySpeechFormatter {
    /// Complete 118-element IUPAC atomic masses (Z = 1 through Z = 118) matching `cloud/src/services/chemistry-reference.ts`.
    public static let elementNames: [String: String] = [
        "H": "hydrogen", "He": "helium", "Li": "lithium", "Be": "beryllium", "B": "boron", "C": "carbon",
        "N": "nitrogen", "O": "oxygen", "F": "fluorine", "Ne": "neon", "Na": "sodium", "Mg": "magnesium",
        "Al": "aluminum", "Si": "silicon", "P": "phosphorus", "S": "sulfur", "Cl": "chlorine", "Ar": "argon",
        "K": "potassium", "Ca": "calcium", "Sc": "scandium", "Ti": "titanium", "V": "vanadium", "Cr": "chromium",
        "Mn": "manganese", "Fe": "iron", "Co": "cobalt", "Ni": "nickel", "Cu": "copper", "Zn": "zinc",
        "Ga": "gallium", "Ge": "germanium", "As": "arsenic", "Se": "selenium", "Br": "bromine", "Kr": "krypton",
        "Rb": "rubidium", "Sr": "strontium", "Y": "yttrium", "Zr": "zirconium", "Nb": "niobium", "Mo": "molybdenum",
        "Tc": "technetium", "Ru": "ruthenium", "Rh": "rhodium", "Pd": "palladium", "Ag": "silver", "Cd": "cadmium",
        "In": "indium", "Sn": "tin", "Sb": "antimony", "Te": "tellurium", "I": "iodine", "Xe": "xenon",
        "Cs": "cesium", "Ba": "barium", "La": "lanthanum", "Ce": "cerium", "Pr": "praseodymium", "Nd": "neodymium",
        "Pm": "promethium", "Sm": "samarium", "Eu": "europium", "Gd": "gadolinium", "Tb": "terbium", "Dy": "dysprosium",
        "Ho": "holmium", "Er": "erbium", "Tm": "thulium", "Yb": "ytterbium", "Lu": "lutetium", "Hf": "hafnium",
        "Ta": "tantalum", "W": "tungsten", "Re": "rhenium", "Os": "osmium", "Ir": "iridium", "Pt": "platinum",
        "Au": "gold", "Hg": "mercury", "Tl": "thallium", "Pb": "lead", "Bi": "bismuth", "Po": "polonium",
        "At": "astatine", "Rn": "radon", "Fr": "francium", "Ra": "radium", "Ac": "actinium", "Th": "thorium",
        "Pa": "protactinium", "U": "uranium", "Np": "neptunium", "Pu": "plutonium", "Am": "americium", "Cm": "curium",
        "Bk": "berkelium", "Cf": "californium", "Es": "einsteinium", "Fm": "fermium", "Md": "mendelevium", "No": "nobelium",
        "Lr": "lawrencium", "Rf": "rutherfordium", "Db": "dubnium", "Sg": "seaborgium", "Bh": "bohrium", "Hs": "hassium",
        "Mt": "meitnerium", "Ds": "darmstadtium", "Rg": "roentgenium", "Cn": "copernicium", "Nh": "nihonium", "Fl": "flerovium",
        "Mc": "moscovium", "Lv": "livermorium", "Ts": "tennessine", "Og": "oganesson",
    ]

    public static let atomicMassBySymbol: [String: Double] = [
        "H": 1.008, "He": 4.0026, "Li": 6.94, "Be": 9.0122, "B": 10.81, "C": 12.011, "N": 14.007, "O": 15.999,
        "F": 18.998, "Ne": 20.180, "Na": 22.990, "Mg": 24.305, "Al": 26.982, "Si": 28.085, "P": 30.974, "S": 32.06,
        "Cl": 35.45, "Ar": 39.948, "K": 39.098, "Ca": 40.078, "Sc": 44.956, "Ti": 47.867, "V": 50.942, "Cr": 51.996,
        "Mn": 54.938, "Fe": 55.845, "Co": 58.933, "Ni": 58.693, "Cu": 63.546, "Zn": 65.38, "Ga": 69.723, "Ge": 72.630,
        "As": 74.922, "Se": 78.971, "Br": 79.904, "Kr": 83.798, "Rb": 85.468, "Sr": 87.62, "Y": 88.906, "Zr": 91.224,
        "Nb": 92.906, "Mo": 95.95, "Tc": 98.0, "Ru": 101.07, "Rh": 102.91, "Pd": 106.42, "Ag": 107.87, "Cd": 112.41,
        "In": 114.82, "Sn": 118.71, "Sb": 121.76, "Te": 127.60, "I": 126.90, "Xe": 131.29, "Cs": 132.91, "Ba": 137.33,
        "La": 138.91, "Ce": 140.12, "Pr": 140.91, "Nd": 144.24, "Pm": 145.0, "Sm": 150.36, "Eu": 151.96, "Gd": 157.25,
        "Tb": 158.93, "Dy": 162.50, "Ho": 164.93, "Er": 167.26, "Tm": 168.93, "Yb": 173.05, "Lu": 174.97, "Hf": 178.49,
        "Ta": 180.95, "W": 183.84, "Re": 186.21, "Os": 190.23, "Ir": 192.22, "Pt": 195.08, "Au": 196.97, "Hg": 200.59,
        "Tl": 204.38, "Pb": 207.2, "Bi": 208.98, "Po": 209.0, "At": 210.0, "Rn": 222.0, "Fr": 223.0, "Ra": 226.0,
        "Ac": 227.0, "Th": 232.04, "Pa": 231.04, "U": 238.03, "Np": 237.0, "Pu": 244.0, "Am": 243.0, "Cm": 247.0,
        "Bk": 247.0, "Cf": 251.0, "Es": 252.0, "Fm": 257.0, "Md": 258.0, "No": 259.0, "Lr": 266.0, "Rf": 267.0,
        "Db": 268.0, "Sg": 269.0, "Bh": 270.0, "Hs": 277.0, "Mt": 278.0, "Ds": 281.0, "Rg": 282.0, "Cn": 285.0,
        "Nh": 286.0, "Fl": 289.0, "Mc": 290.0, "Lv": 293.0, "Ts": 294.0, "Og": 294.0,
    ]

    /// Computes molar mass in g/mol for any valid chemical formula or hydrate (all 118 IUPAC elements).
    public static func molarMass(forFormula raw: String) -> Double? {
        let cleaned = raw
            .replacingOccurrences(of: "\\ce{", with: "")
            .replacingOccurrences(of: "}", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let segments = cleaned
            .replacingOccurrences(of: "·", with: ".")
            .replacingOccurrences(of: "*", with: ".")
            .split(separator: ".")
        var total = 0.0
        for seg in segments {
            let s = String(seg)
            guard !s.isEmpty else { continue }
            var idx = s.startIndex
            var multStr = ""
            while idx < s.endIndex, s[idx].isNumber {
                multStr.append(s[idx])
                idx = s.index(after: idx)
            }
            let mult = Double(multStr) ?? 1.0
            let body = String(s[idx...])
            guard let segMass = parseFormulaGroup(body) else { return nil }
            total += mult * segMass
        }
        return total > 0 ? total : nil
    }

    private static func parseFormulaGroup(_ s: String) -> Double? {
        var stack: [Double] = [0.0]
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "(" || ch == "[" {
                stack.append(0.0)
                i += 1
            } else if ch == ")" || ch == "]" {
                guard stack.count > 1 else { return nil }
                i += 1
                var numStr = ""
                while i < chars.count, chars[i].isNumber {
                    numStr.append(chars[i])
                    i += 1
                }
                let mult = Double(numStr) ?? 1.0
                let popped = stack.removeLast()
                stack[stack.count - 1] += popped * mult
            } else if ch.isUppercase {
                var sym = String(ch)
                i += 1
                if i < chars.count, chars[i].isLowercase {
                    sym.append(chars[i])
                    i += 1
                }
                guard let mass = atomicMassBySymbol[sym] else { return nil }
                var numStr = ""
                while i < chars.count, chars[i].isNumber {
                    numStr.append(chars[i])
                    i += 1
                }
                let count = Double(numStr) ?? 1.0
                stack[stack.count - 1] += mass * count
            } else {
                return nil
            }
        }
        guard stack.count == 1 else { return nil }
        return stack[0]
    }

    /// Converts chemistry & SI LaTeX (`\ce{...}`, `\qty{...}{...}`, `\SI{...}{...}`, `\si{...}`)
    /// into natural spoken English for `AVSpeechSynthesizer` (Hands-Free Voice Quiz Mode).
    public static func formatForSpeech(_ raw: String) -> String {
        var out = raw
        out = expandCeMacros(out)
        out = expandQtyMacros(out)
        out = expandSiMacros(out)
        out = out
            .replacingOccurrences(of: #"\$\$?"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\{\{|\}\}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\\Delta\b"#, with: "delta", options: .regularExpression)
            .replacingOccurrences(of: #"\\times\b"#, with: "times", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return out
    }

    private static func expandCeMacros(_ input: String) -> String {
        var result = ""
        var i = input.startIndex
        while i < input.endIndex {
            if input[i...].hasPrefix("\\ce{") {
                let bodyStart = input.index(i, offsetBy: 4)
                if let closeIdx = findMatchingBrace(in: input, from: bodyStart) {
                    let body = String(input[bodyStart..<closeIdx])
                    result += speakChemistryBody(body)
                    i = input.index(after: closeIdx)
                    continue
                }
            }
            result.append(input[i])
            i = input.index(after: i)
        }
        return result
    }

    private static func expandQtyMacros(_ input: String) -> String {
        var result = ""
        var i = input.startIndex
        while i < input.endIndex {
            let prefixLen: Int?
            if input[i...].hasPrefix("\\qty{") {
                prefixLen = 5
            } else if input[i...].hasPrefix("\\SI{") {
                prefixLen = 4
            } else {
                prefixLen = nil
            }
            if let len = prefixLen {
                let numStart = input.index(i, offsetBy: len)
                if let numEnd = findMatchingBrace(in: input, from: numStart) {
                    let afterNum = input.index(after: numEnd)
                    if afterNum < input.endIndex, input[afterNum] == "{" {
                        let unitStart = input.index(after: afterNum)
                        if let unitEnd = findMatchingBrace(in: input, from: unitStart) {
                            let numStr = speakScientificNumber(String(input[numStart..<numEnd]))
                            let unitStr = speakSiUnit(String(input[unitStart..<unitEnd]))
                            result += "\(numStr) \(unitStr)"
                            i = input.index(after: unitEnd)
                            continue
                        }
                    }
                }
            }
            result.append(input[i])
            i = input.index(after: i)
        }
        return result
    }

    private static func expandSiMacros(_ input: String) -> String {
        var result = ""
        var i = input.startIndex
        while i < input.endIndex {
            if input[i...].hasPrefix("\\si{") {
                let start = input.index(i, offsetBy: 4)
                if let end = findMatchingBrace(in: input, from: start) {
                    result += speakSiUnit(String(input[start..<end]))
                    i = input.index(after: end)
                    continue
                }
            }
            result.append(input[i])
            i = input.index(after: i)
        }
        return result
    }

    private static func findMatchingBrace(in s: String, from start: String.Index) -> String.Index? {
        var depth = 1
        var idx = start
        while idx < s.endIndex {
            if s[idx] == "{" { depth += 1 }
            else if s[idx] == "}" {
                depth -= 1
                if depth == 0 { return idx }
            }
            idx = s.index(after: idx)
        }
        return nil
    }

    private static func speakChemistryBody(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Nuclear isotopes e.g. ^{14}_{6}C -> "carbon 14"
        if let rx = try? NSRegularExpression(pattern: #"\^\{?(\d+)\}?(?:_\{?\d+\}?)?([A-Z][a-z]?)"#) {
            let ns = s as NSString
            let matches = rx.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let massNum = ns.substring(with: m.range(at: 1))
                let sym = ns.substring(with: m.range(at: 2))
                let elName = elementNames[sym] ?? spellSymbol(sym)
                if let r = Range(m.range, in: s) {
                    s.replaceSubrange(r, with: " \(elName) \(massNum) ")
                }
            }
        }

        // Reaction arrows with optional conditions
        s = s.replacingOccurrences(of: #"->\[(?:\\Delta|heat)\]"#, with: " yields with heat ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"->\[([^\]]+)\]"#, with: " yields with $1 ", options: .regularExpression)
        s = s.replacingOccurrences(of: "<=>", with: " is in equilibrium with ")
        s = s.replacingOccurrences(of: "<->", with: " is in equilibrium with ")
        s = s.replacingOccurrences(of: "⇌", with: " is in equilibrium with ")
        s = s.replacingOccurrences(of: "-->", with: " yields ")
        s = s.replacingOccurrences(of: "->", with: " yields ")
        s = s.replacingOccurrences(of: "→", with: " yields ")

        // Standalone plus between species
        s = s.replacingOccurrences(of: #"\s+\+\s+"#, with: " plus ", options: .regularExpression)

        // Hydrate dot
        s = s.replacingOccurrences(of: #"\s*[\*·.]\s*(\d+)"#, with: " dot $1 ", options: .regularExpression)

        // State symbols
        s = s.replacingOccurrences(of: "(aq)", with: " aqueous ")
        s = s.replacingOccurrences(of: "(g)", with: " gas ")
        s = s.replacingOccurrences(of: "(l)", with: " liquid ")
        s = s.replacingOccurrences(of: "(s)", with: " solid ")

        // Electrons
        s = s.replacingOccurrences(of: #"\be\^?\{?-\}?"#, with: " electron ", options: .regularExpression)

        // Charges: ^{2-}, ^2-, ^{3+}, ^+, ^-
        s = s.replacingOccurrences(of: #"\^\{?(\d+)\+\}?"#, with: " $1 plus ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\^\{?(\d+)-\}?"#, with: " $1 minus ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\^\{?\+\}?"#, with: " plus ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\^\{?-\}?"#, with: " minus ", options: .regularExpression)

        // Tokenize formulas so chemical symbols like Fe2O3 become "F e 2 O 3" instead of "fee two oh three"
        let tokens = s.split(whereSeparator: \.isWhitespace).map(String.init)
        let spoken = tokens.map { token -> String in
            if ["yields", "with", "heat", "is", "in", "equilibrium", "plus", "minus", "dot",
                "aqueous", "gas", "liquid", "solid", "electron"].contains(token.lowercased()) {
                return token
            }
            if elementNames.values.contains(token.lowercased()) || token.allSatisfy({ $0.isNumber || $0 == "." }) {
                return token
            }
            return spellChemicalToken(token)
        }
        return spoken.joined(separator: " ")
    }

    private static func spellSymbol(_ sym: String) -> String {
        sym.map { String($0) }.joined(separator: " ")
    }

    private static func spellChemicalToken(_ token: String) -> String {
        var parts: [String] = []
        let chars = Array(token)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isUppercase {
                var sym = String(ch)
                i += 1
                if i < chars.count, chars[i].isLowercase {
                    sym.append(chars[i])
                    i += 1
                }
                parts.append(spellSymbol(sym))
            } else if ch.isNumber {
                var num = ""
                while i < chars.count, chars[i].isNumber {
                    num.append(chars[i])
                    i += 1
                }
                parts.append(num)
            } else if ch == "+" {
                parts.append("plus")
                i += 1
            } else if ch == "-" {
                parts.append("minus")
                i += 1
            } else if ch == "(" || ch == ")" {
                i += 1
            } else {
                parts.append(String(ch))
                i += 1
            }
        }
        return parts.joined(separator: " ")
    }

    private static func speakScientificNumber(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rx = try? NSRegularExpression(pattern: #"^(-?\d+(?:\.\d+)?)[eE]([+-]?\d+)$"#),
           let m = rx.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) {
            let ns = trimmed as NSString
            let mantissa = ns.substring(with: m.range(at: 1))
            let exp = ns.substring(with: m.range(at: 2)).replacingOccurrences(of: "+", with: "")
            return "\(mantissa) times 10 to the \(exp)"
        }
        return trimmed
    }

    private static func speakSiUnit(_ raw: String) -> String {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact: [String: String] = [
            "g/mol": "grams per mole",
            "kJ/mol": "kilojoules per mole",
            "J/mol": "joules per mole",
            "g/cm^3": "grams per cubic centimeter",
            "kg/m^3": "kilograms per cubic meter",
            "mol/L": "moles per liter",
            "M": "molar",
            "mL": "milliliters",
            "L": "liters",
            "g": "grams",
            "kg": "kilograms",
            "mol": "moles",
            "K": "kelvin",
            "atm": "atmospheres",
            "kPa": "kilopascals",
            "mmHg": "millimeters of mercury",
            "kJ": "kilojoules",
            "J": "joules",
        ]
        if let mapped = exact[clean] { return mapped }
        return clean
            .replacingOccurrences(of: "\\per", with: " per ")
            .replacingOccurrences(of: "\\mol", with: "moles")
            .replacingOccurrences(of: "\\liter", with: "liter")
            .replacingOccurrences(of: "\\gram", with: "grams")
            .replacingOccurrences(of: "\\kilo", with: "kilo")
            .replacingOccurrences(of: "\\joule", with: "joules")
            .replacingOccurrences(of: "\\kelvin", with: "kelvin")
            .replacingOccurrences(of: "/", with: " per ")
            .replacingOccurrences(of: "^3", with: " cubed")
            .replacingOccurrences(of: "^2", with: " squared")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
