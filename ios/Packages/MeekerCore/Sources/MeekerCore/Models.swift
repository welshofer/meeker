import Foundation

// MARK: - Autonomy & Filters

public enum AutonomyMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case manual
    case consent
    case auto

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .manual: return "Manual"
        case .consent: return "Consent"
        case .auto: return "Auto"
        }
    }

    public var subtitle: String {
        switch self {
        case .manual: return "Review every item before acting"
        case .consent: return "Act only on explicit spoken commands"
        case .auto: return "Auto-execute confident actions"
        }
    }

    public var iconName: String {
        switch self {
        case .manual: return "hand.raised.fill"
        case .consent: return "checkmark.shield.fill"
        case .auto: return "bolt.fill"
        }
    }

    public var next: AutonomyMode {
        switch self {
        case .manual: return .consent
        case .consent: return .auto
        case .auto: return .manual
        }
    }
}

public enum ResearchDepth: String, Codable, CaseIterable, Sendable, Identifiable {
    case brief
    case deep
    case compare

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .brief: return "Brief"
        case .deep: return "Deep Dive"
        case .compare: return "Compare"
        }
    }

    public var iconName: String {
        switch self {
        case .brief: return "bolt.fill"
        case .deep: return "text.book.closed.fill"
        case .compare: return "tablecells.fill"
        }
    }
}

public enum ReportStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case editorial
    case consulting
    case academic
    case technical
    case minimalist
    case tufte

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        if let exact = ReportStyle(rawValue: raw) {
            self = exact
        } else if raw == "crispy" || raw == "tufte_evidence" {
            self = .tufte
        } else {
            self = .editorial
        }
    }

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .editorial: return "Editorial Executive"
        case .consulting: return "Strategy Consulting"
        case .academic: return "Academic Paper"
        case .technical: return "Technical Spec"
        case .minimalist: return "Swiss Minimalist"
        case .tufte: return "Crispy"
        }
    }

    public var shortName: String {
        switch self {
        case .editorial: return "Editorial"
        case .consulting: return "Consulting"
        case .academic: return "Academic"
        case .technical: return "Technical"
        case .minimalist: return "Minimalist"
        case .tufte: return "Crispy"
        }
    }

    public var tagline: String {
        switch self {
        case .editorial: return "Warm amber & serif headlines, magazine hero art"
        case .consulting: return "Deep navy header bands, KPI cards & structured grids"
        case .academic: return "Classic journal serif, centered abstract & crisp rules"
        case .technical: return "Cobalt accents, monospace spec metadata & clean tables"
        case .minimalist: return "Stark monochrome Swiss grid with generous whitespace"
        case .tufte: return "Crisp white paper, refined serif typography, dense charts & zero figure numbers"
        }
    }

    public var accentHex: String {
        switch self {
        case .editorial: return "#B45309"
        case .consulting: return "#0F2942"
        case .academic: return "#1E3A5F"
        case .technical: return "#1D4ED8"
        case .minimalist: return "#111111"
        case .tufte: return "#A62C2B"
        }
    }

    public var badgeLabel: String {
        switch self {
        case .editorial: return "MAGAZINE"
        case .consulting: return "EXECUTIVE"
        case .academic: return "JOURNAL"
        case .technical: return "RFC / SPEC"
        case .minimalist: return "SWISS"
        case .tufte: return "CRISPY"
        }
    }
}

// MARK: - Curated Visual Themes (v2.4.0)

public enum VisualThemeCategory: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case executive
    case editorial
    case technical
    case illustrated
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .executive: return "Executive"
        case .editorial: return "Editorial"
        case .technical: return "Data & Tech"
        case .illustrated: return "Illustrated"
        case .dark: return "Dark & Bold"
        }
    }

    public var iconName: String {
        switch self {
        case .executive: return "briefcase.fill"
        case .editorial: return "newspaper.fill"
        case .technical: return "chart.xyaxis.line"
        case .illustrated: return "paintpalette.fill"
        case .dark: return "moon.stars.fill"
        }
    }
}

public struct VisualThemePreset: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var shortName: String
    public var category: VisualThemeCategory
    public var tagline: String
    public var isDark: Bool
    public var baseStyle: ReportStyle
    public var canvasBgHex: String
    public var surfaceBgHex: String
    public var darkBgHex: String
    public var accentHex: String
    public var secondaryHex: String
    public var iconName: String

    public init(
        id: String,
        name: String,
        shortName: String,
        category: VisualThemeCategory,
        tagline: String,
        isDark: Bool,
        baseStyle: ReportStyle,
        canvasBgHex: String,
        surfaceBgHex: String,
        darkBgHex: String,
        accentHex: String,
        secondaryHex: String,
        iconName: String
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.category = category
        self.tagline = tagline
        self.isDark = isDark
        self.baseStyle = baseStyle
        self.canvasBgHex = canvasBgHex
        self.surfaceBgHex = surfaceBgHex
        self.darkBgHex = darkBgHex
        self.accentHex = accentHex
        self.secondaryHex = secondaryHex
        self.iconName = iconName
    }

    public static let all: [VisualThemePreset] = [
        // 1. Executive & Boardroom
        VisualThemePreset(
            id: "executive_summary",
            name: "Executive Summary",
            shortName: "Executive",
            category: .executive,
            tagline: "Crisp boardroom hierarchy with deep navy authority and ice-blue KPI highlights.",
            isDark: false,
            baseStyle: .consulting,
            canvasBgHex: "#FFFFFF",
            surfaceBgHex: "#F1F5F9",
            darkBgHex: "#0F2942",
            accentHex: "#0F2942",
            secondaryHex: "#0284C7",
            iconName: "briefcase.fill"
        ),
        VisualThemePreset(
            id: "xsf_blueprint",
            name: "Architectural White",
            shortName: "Architectural",
            category: .executive,
            tagline: "Luxury off-white paper, expansive negative space, and architectural precision.",
            isDark: false,
            baseStyle: .minimalist,
            canvasBgHex: "#FAF9F6",
            surfaceBgHex: "#F2EFE9",
            darkBgHex: "#18181B",
            accentHex: "#1E3A5F",
            secondaryHex: "#B45309",
            iconName: "square.grid.3x3.topleft.filled"
        ),
        VisualThemePreset(
            id: "aurora_indigo",
            name: "Aurora Indigo",
            shortName: "Aurora",
            category: .executive,
            tagline: "Fintech clarity with deep navy ink and electric violet signal accents.",
            isDark: false,
            baseStyle: .consulting,
            canvasBgHex: "#FFFFFF",
            surfaceBgHex: "#F5F3FF",
            darkBgHex: "#1C1E54",
            accentHex: "#533AFD",
            secondaryHex: "#0D253D",
            iconName: "sparkles"
        ),
        VisualThemePreset(
            id: "carbon_mono",
            name: "Carbon Mono",
            shortName: "Carbon",
            category: .executive,
            tagline: "Stark monochrome developer polish with a single electric-blue signal.",
            isDark: false,
            baseStyle: .minimalist,
            canvasBgHex: "#FAFAFA",
            surfaceBgHex: "#F4F4F5",
            darkBgHex: "#171717",
            accentHex: "#171717",
            secondaryHex: "#0070F3",
            iconName: "square.stack.3d.up.fill"
        ),

        // 2. Editorial & Print
        VisualThemePreset(
            id: "editorial_magazine",
            name: "Editorial Magazine",
            shortName: "Editorial",
            category: .editorial,
            tagline: "Warm cream newsprint, classic serif authority, burnished amber and teal.",
            isDark: false,
            baseStyle: .editorial,
            canvasBgHex: "#FAF7F2",
            surfaceBgHex: "#F3EDE2",
            darkBgHex: "#292524",
            accentHex: "#B45309",
            secondaryHex: "#0F766E",
            iconName: "newspaper.fill"
        ),
        VisualThemePreset(
            id: "swiss_modernism",
            name: "Swiss Modernism",
            shortName: "Swiss",
            category: .editorial,
            tagline: "International Typographic Style: stark grids, bold grotesque type, primary red.",
            isDark: false,
            baseStyle: .minimalist,
            canvasBgHex: "#FFFFFF",
            surfaceBgHex: "#F5F5F5",
            darkBgHex: "#111111",
            accentHex: "#DC2626",
            secondaryHex: "#1D4ED8",
            iconName: "rectangle.split.3x3"
        ),
        VisualThemePreset(
            id: "illustrated_editorial",
            name: "Illustrated Editorial",
            shortName: "Illustrated",
            category: .editorial,
            tagline: "Story-driven magazine spread blending custom spot illustration with crisp copy.",
            isDark: false,
            baseStyle: .editorial,
            canvasBgHex: "#FBF8F3",
            surfaceBgHex: "#F4ECE1",
            darkBgHex: "#1F2937",
            accentHex: "#C2410C",
            secondaryHex: "#0D9488",
            iconName: "book.pages.fill"
        ),
        VisualThemePreset(
            id: "mathematical_zen",
            name: "Mathematical Zen",
            shortName: "Zen Grid",
            category: .editorial,
            tagline: "Ultra-sparse golden-ratio geometry, calm organic olive, museum-catalogue poise.",
            isDark: false,
            baseStyle: .academic,
            canvasBgHex: "#F8F6F1",
            surfaceBgHex: "#EFECE4",
            darkBgHex: "#1C1917",
            accentHex: "#3F6212",
            secondaryHex: "#78716C",
            iconName: "circle.grid.cross"
        ),
        VisualThemePreset(
            id: "tufte_evidence",
            name: "Crispy",
            shortName: "Crispy",
            category: .editorial,
            tagline: "Crisp white paper, refined serif typography, dense data visuals & zero chartjunk.",
            isDark: false,
            baseStyle: .tufte,
            canvasBgHex: "#FFFFFF",
            surfaceBgHex: "#F7F7F5",
            darkBgHex: "#262320",
            accentHex: "#A62C2B",
            secondaryHex: "#355C7D",
            iconName: "text.book.closed.fill"
        ),

        // 3. Data, Systems & Technical
        VisualThemePreset(
            id: "data_dashboard",
            name: "Data Dashboard",
            shortName: "Dashboard",
            category: .technical,
            tagline: "Multi-panel analytical telemetry with crisp KPI tiles, sparklines, and charts.",
            isDark: false,
            baseStyle: .technical,
            canvasBgHex: "#F8FAFC",
            surfaceBgHex: "#FFFFFF",
            darkBgHex: "#0F172A",
            accentHex: "#1D4ED8",
            secondaryHex: "#0891B2",
            iconName: "chart.xyaxis.line"
        ),
        VisualThemePreset(
            id: "vintage_blueprint",
            name: "Vintage Blueprint",
            shortName: "Blueprint",
            category: .technical,
            tagline: "Cyanotype engineering drafting sheet with crisp white technical callouts.",
            isDark: true,
            baseStyle: .technical,
            canvasBgHex: "#0B2545",
            surfaceBgHex: "#13315C",
            darkBgHex: "#061529",
            accentHex: "#38BDF8",
            secondaryHex: "#FDE047",
            iconName: "ruler.fill"
        ),
        VisualThemePreset(
            id: "isometric_3d",
            name: "Isometric 3D",
            shortName: "Isometric",
            category: .technical,
            tagline: "Crisp 30-degree isometric modular blocks, connected flows, and vibrant cobalt.",
            isDark: false,
            baseStyle: .technical,
            canvasBgHex: "#F6F8FC",
            surfaceBgHex: "#FFFFFF",
            darkBgHex: "#1E1B4B",
            accentHex: "#4F46E5",
            secondaryHex: "#06B6D4",
            iconName: "cube.transparent.fill"
        ),
        VisualThemePreset(
            id: "compilers_canvas",
            name: "Compiler's Canvas",
            shortName: "IDE Dark",
            category: .technical,
            tagline: "Dark-mode IDE aesthetic with matte midnight panels and syntax-highlighted data.",
            isDark: true,
            baseStyle: .technical,
            canvasBgHex: "#0D1117",
            surfaceBgHex: "#161B22",
            darkBgHex: "#010409",
            accentHex: "#58A6FF",
            secondaryHex: "#3FB950",
            iconName: "chevron.left.forwardslash.chevron.right"
        ),

        // 4. Illustrated, Tactile & Artisanal
        VisualThemePreset(
            id: "risograph_print",
            name: "Risograph Print",
            shortName: "Risograph",
            category: .illustrated,
            tagline: "Tactile two-to-three-color spot-ink print with halftone grain and zine charm.",
            isDark: false,
            baseStyle: .editorial,
            canvasBgHex: "#F7F5EE",
            surfaceBgHex: "#EFECE1",
            darkBgHex: "#1E293B",
            accentHex: "#E11D48",
            secondaryHex: "#1658B3",
            iconName: "paintpalette.fill"
        ),
        VisualThemePreset(
            id: "cypress_gouache",
            name: "Cypress Gouache",
            shortName: "Gouache",
            category: .illustrated,
            tagline: "Heritage botanical matte gouache in deep forest pine, warm cream, and gold.",
            isDark: false,
            baseStyle: .editorial,
            canvasBgHex: "#F8F2DE",
            surfaceBgHex: "#EFE7CE",
            darkBgHex: "#143930",
            accentHex: "#1B5E3B",
            secondaryHex: "#B08D57",
            iconName: "leaf.fill"
        ),
        VisualThemePreset(
            id: "cut_paper_collage",
            name: "Cut-Paper Collage",
            shortName: "Collage",
            category: .illustrated,
            tagline: "Playful layered construction-paper shapes with soft shadows and bold craft.",
            isDark: false,
            baseStyle: .editorial,
            canvasBgHex: "#FFFDF7",
            surfaceBgHex: "#F5F2EA",
            darkBgHex: "#0A1530",
            accentHex: "#5645D4",
            secondaryHex: "#DD5B00",
            iconName: "scissors"
        ),
        VisualThemePreset(
            id: "terracotta_linocut",
            name: "Terracotta Linocut",
            shortName: "Linocut",
            category: .illustrated,
            tagline: "Bold hand-carved relief block print with fiery terracotta and rich ink.",
            isDark: false,
            baseStyle: .editorial,
            canvasBgHex: "#F9F4EC",
            surfaceBgHex: "#EFE6D8",
            darkBgHex: "#1C1410",
            accentHex: "#C2410C",
            secondaryHex: "#7C2D12",
            iconName: "flame.fill"
        ),

        // 5. Dark, Cinematic & Bold
        VisualThemePreset(
            id: "eclipse_dark",
            name: "Eclipse Dark",
            shortName: "Eclipse",
            category: .dark,
            tagline: "Obsidian dark surfaces, hairline borders, and a luminous lavender-blue accent.",
            isDark: true,
            baseStyle: .technical,
            canvasBgHex: "#090A0D",
            surfaceBgHex: "#14161B",
            darkBgHex: "#010102",
            accentHex: "#5E6AD2",
            secondaryHex: "#828FFF",
            iconName: "moon.stars.fill"
        ),
        VisualThemePreset(
            id: "cyber_galactic",
            name: "Cyber-Galactic",
            shortName: "Cyber HUD",
            category: .dark,
            tagline: "Futuristic glass HUD telemetry over deep indigo space with cyan-violet glow.",
            isDark: true,
            baseStyle: .technical,
            canvasBgHex: "#060B19",
            surfaceBgHex: "#0F172A",
            darkBgHex: "#020617",
            accentHex: "#00E5FF",
            secondaryHex: "#A855F7",
            iconName: "rays"
        ),
        VisualThemePreset(
            id: "noir_monochrome",
            name: "Noir Editorial",
            shortName: "Noir",
            category: .dark,
            tagline: "High-contrast monochrome studio drama punctuated by one vermilion slash.",
            isDark: true,
            baseStyle: .minimalist,
            canvasBgHex: "#0E0E10",
            surfaceBgHex: "#1A1A1E",
            darkBgHex: "#000000",
            accentHex: "#DA291C",
            secondaryHex: "#E5E5E5",
            iconName: "camera.aperture"
        ),
        VisualThemePreset(
            id: "vesper_luxe",
            name: "Vesper Plum & Gold",
            shortName: "Vesper",
            category: .dark,
            tagline: "Velvet aubergine dark canvas illuminated by antique gold leaf and soft lilac.",
            isDark: true,
            baseStyle: .editorial,
            canvasBgHex: "#1A102B",
            surfaceBgHex: "#26183D",
            darkBgHex: "#110A1E",
            accentHex: "#D4AF37",
            secondaryHex: "#C4B5FD",
            iconName: "crown.fill"
        ),
    ]

    private static let byId: [String: VisualThemePreset] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.id, $0) }
    )

    private static let aliasMap: [String: String] = [
        "executive-summary": "executive_summary",
        "executive": "executive_summary",
        "xsf-collective-blueprint": "xsf_blueprint",
        "xsf": "xsf_blueprint",
        "architectural": "xsf_blueprint",
        "architectural-white": "xsf_blueprint",
        "aurora": "aurora_indigo",
        "stripe": "aurora_indigo",
        "carbon": "carbon_mono",
        "vercel": "carbon_mono",
        "editorial": "editorial_magazine",
        "magazine": "editorial_magazine",
        "swiss-modernism": "swiss_modernism",
        "swiss": "swiss_modernism",
        "illustrated-editorial": "illustrated_editorial",
        "illustrated": "illustrated_editorial",
        "mathematical-zen": "mathematical_zen",
        "zen": "mathematical_zen",
        "tufte": "tufte_evidence",
        "tufte-evidence": "tufte_evidence",
        "edward-tufte": "tufte_evidence",
        "tufte-monograph": "tufte_evidence",
        "evidence-broadsheet": "tufte_evidence",
        "crispy": "tufte_evidence",
        "crispy-evidence": "tufte_evidence",
        "crispy-monograph": "tufte_evidence",
        "data-dashboard": "data_dashboard",
        "dashboard": "data_dashboard",
        "vintage-blueprint": "vintage_blueprint",
        "blueprint": "vintage_blueprint",
        "isometric-3d": "isometric_3d",
        "isometric": "isometric_3d",
        "compilers-canvas": "compilers_canvas",
        "compiler": "compilers_canvas",
        "ide": "compilers_canvas",
        "risograph": "risograph_print",
        "riso": "risograph_print",
        "collage": "cut_paper_collage",
        "cut-paper-collage": "cut_paper_collage",
        "confetti": "cut_paper_collage",
        "cypress": "cypress_gouache",
        "gouache": "cypress_gouache",
        "botanical": "cypress_gouache",
        "terracotta": "terracotta_linocut",
        "linocut": "terracotta_linocut",
        "woodcut": "terracotta_linocut",
        "eclipse": "eclipse_dark",
        "linear": "eclipse_dark",
        "dark": "eclipse_dark",
        "cyber-galactic": "cyber_galactic",
        "cyber": "cyber_galactic",
        "hud": "cyber_galactic",
        "neon": "cyber_galactic",
        "noir": "noir_monochrome",
        "monochrome": "noir_monochrome",
        "vesper": "vesper_luxe",
        "plum": "vesper_luxe",
        "luxe": "vesper_luxe",
    ]

    public static func themes(in category: VisualThemeCategory) -> [VisualThemePreset] {
        all.filter { $0.category == category }
    }

    public static func find(_ id: String?) -> VisualThemePreset? {
        guard let raw = id?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let clean = raw.lowercased()
        if let direct = byId[clean] { return direct }

        let underscored = clean.replacingOccurrences(of: #"[\s-]+"#, with: "_", options: .regularExpression)
        if let match = byId[underscored] { return match }

        let dashed = clean.replacingOccurrences(of: #"[\s_]+"#, with: "-", options: .regularExpression)
        if let aliased = aliasMap[clean], let preset = byId[aliased] { return preset }
        if let aliased = aliasMap[dashed], let preset = byId[aliased] { return preset }
        if let aliased = aliasMap[underscored], let preset = byId[aliased] { return preset }

        for theme in all {
            let tName = theme.name.lowercased()
            let tShort = theme.shortName.lowercased()
            let tSpacedId = theme.id.replacingOccurrences(of: "_", with: " ")
            if clean.contains(tName) || clean.contains(tShort) || clean.contains(tSpacedId) {
                return theme
            }
        }
        return nil
    }

    public static func defaultTheme(for style: ReportStyle) -> VisualThemePreset {
        let targetId: String
        switch style {
        case .editorial: targetId = "editorial_magazine"
        case .consulting: targetId = "executive_summary"
        case .academic: targetId = "mathematical_zen"
        case .technical: targetId = "data_dashboard"
        case .minimalist: targetId = "swiss_modernism"
        case .tufte: targetId = "tufte_evidence"
        }
        return byId[targetId] ?? all[0]
    }

    public static func resolve(_ id: String?, fallbackStyle: ReportStyle = .editorial) -> VisualThemePreset {
        find(id) ?? defaultTheme(for: fallbackStyle)
    }
}

public enum WhitePaperAssetKind: String, Codable, Hashable, Sendable {
    case cover
    case chart
    case diagram
    case infographic
    case photo

    public var displayName: String {
        switch self {
        case .cover: return "Cover Art"
        case .chart: return "Data Chart"
        case .diagram: return "Diagram"
        case .infographic: return "Infographic"
        case .photo: return "Editorial Visual"
        }
    }

    public var iconName: String {
        switch self {
        case .cover: return "photo.artframe"
        case .chart: return "chart.bar.xaxis"
        case .diagram: return "point.3.connected.trianglepath.dotted"
        case .infographic: return "rectangle.3.group.fill"
        case .photo: return "camera.aperture"
        }
    }
}

public enum WhitePaperJobStatus: String, Codable, Hashable, Sendable {
    case queued
    case planning
    case researching
    case writing
    case illustrating
    case packaging
    case completed
    case failed

    public var isInProgress: Bool {
        switch self {
        case .queued, .planning, .researching, .writing, .illustrating, .packaging:
            return true
        case .completed, .failed:
            return false
        }
    }
}

public enum WhitePaperAudioStatus: String, Codable, Hashable, Sendable {
    case queued
    case synthesizing
    case encoding
    case completed
    case failed

    public var isInProgress: Bool {
        switch self {
        case .queued, .synthesizing, .encoding: return true
        case .completed, .failed: return false
        }
    }
}

public enum WhitePaperSlidesStatus: String, Codable, Hashable, Sendable {
    case queued
    case planning
    case illustrating
    case building
    case completed
    case failed

    public var isInProgress: Bool {
        switch self {
        case .queued, .planning, .illustrating, .building: return true
        case .completed, .failed: return false
        }
    }
}

public enum WhitePaperSheetStatus: String, Codable, Hashable, Sendable {
    case queued
    case researching
    case structuring
    case building
    case completed
    case failed

    public var isInProgress: Bool {
        switch self {
        case .queued, .researching, .structuring, .building: return true
        case .completed, .failed: return false
        }
    }
}

public enum EditorialVoice: String, Codable, CaseIterable, Sendable, Identifiable {
    case briefer
    case `operator`
    case analyst
    case scholar
    case narrator

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .briefer: return "Executive Briefer"
        case .operator: return "Plain-Spoken Operator"
        case .analyst: return "Skeptical Analyst"
        case .scholar: return "Academic Survey"
        case .narrator: return "Explanatory Narrator"
        }
    }

    public var shortName: String {
        switch self {
        case .briefer: return "Briefer"
        case .operator: return "Operator"
        case .analyst: return "Analyst"
        case .scholar: return "Academic"
        case .narrator: return "Narrator"
        }
    }

    public var tagline: String {
        switch self {
        case .briefer: return "Answer-first boardroom synthesis & clear trade-offs"
        case .operator: return "Direct, practical prose with zero consultant fluff"
        case .analyst: return "Evidence-first scrutiny that surfaces weak claims"
        case .scholar: return "Methodical literature synthesis with balanced sourcing"
        case .narrator: return "Vivid, clear teaching prose for broader audiences"
        }
    }

    public var iconName: String {
        switch self {
        case .briefer: return "briefcase.fill"
        case .operator: return "wrench.and.screwdriver.fill"
        case .analyst: return "magnifyingglass.circle.fill"
        case .scholar: return "graduationcap.fill"
        case .narrator: return "book.pages.fill"
        }
    }
}

public enum InfographicOrientation: String, Codable, CaseIterable, Sendable, Identifiable {
    case portrait
    case landscape

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .portrait: return "Portrait (3:4)"
        case .landscape: return "Landscape (16:9)"
        }
    }

    public var shortName: String {
        switch self {
        case .portrait: return "Portrait"
        case .landscape: return "Landscape"
        }
    }

    public var aspectRatio: Double {
        switch self {
        case .portrait: return 3.0 / 4.0
        case .landscape: return 16.0 / 9.0
        }
    }

    public var iconName: String {
        switch self {
        case .portrait: return "rectangle.portrait.fill"
        case .landscape: return "rectangle.fill"
        }
    }
}

public enum WhitePaperInfographicStatus: String, Codable, Hashable, Sendable {
    case queued
    case researching
    case planning
    case rendering
    case completed
    case failed

    public var isInProgress: Bool {
        switch self {
        case .queued, .researching, .planning, .rendering: return true
        case .completed, .failed: return false
        }
    }
}

public enum VideoProductionMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case explainer
    case parallax = "parallax"
    case cinematic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .explainer: return "Explainer"
        case .parallax: return "2.5D Parallax"
        case .cinematic: return "Cinematic (Veo)"
        }
    }

    public var shortName: String {
        switch self {
        case .explainer: return "Explainer"
        case .parallax: return "Parallax"
        case .cinematic: return "Cinematic"
        }
    }

    public var tagline: String {
        switch self {
        case .explainer: return "Fast NotebookLM-style slides, charts & artwork"
        case .parallax: return "3-plane Vertex Nano Banana 3 depth & native alpha"
        case .cinematic: return "Vertex AI Veo 3.1 motion clips + crisp data plates"
        }
    }

    public var iconName: String {
        switch self {
        case .explainer: return "play.rectangle.on.rectangle"
        case .parallax: return "square.3.layers.3d"
        case .cinematic: return "sparkles.tv"
        }
    }
}

public enum WhitePaperParallaxStoryStatus: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case queued
    case planning
    case rendering
    case completed
    case failed

    public var id: String { rawValue }

    public var isActive: Bool {
        self == .queued || self == .planning || self == .rendering
    }

    public var isInProgress: Bool {
        isActive
    }
}

public struct ParallaxStoryStat: Codable, Hashable, Sendable {
    public let value: String
    public let label: String

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }
}

public struct ParallaxStorySceneMeta: Codable, Identifiable, Sendable, Hashable {
    public let id: String
    public let index: Int
    public let kicker: String
    public let title: String
    public let subtitle: String?
    public let body: String
    public let copyPosition: String
    public let inkTone: String
    public let accentHex: String
    public let stats: [ParallaxStoryStat]?
    public let sceneAssetId: String
    public let midAssetId: String?
    public let nearAssetId: String?
    public let planeCount: Int

    public init(
        id: String,
        index: Int,
        kicker: String,
        title: String,
        subtitle: String? = nil,
        body: String,
        copyPosition: String,
        inkTone: String,
        accentHex: String,
        stats: [ParallaxStoryStat]? = nil,
        sceneAssetId: String,
        midAssetId: String? = nil,
        nearAssetId: String? = nil,
        planeCount: Int = 1
    ) {
        self.id = id
        self.index = index
        self.kicker = kicker
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.copyPosition = copyPosition
        self.inkTone = inkTone
        self.accentHex = accentHex
        self.stats = stats
        self.sceneAssetId = sceneAssetId
        self.midAssetId = midAssetId
        self.nearAssetId = nearAssetId
        self.planeCount = planeCount
    }

    private enum CodingKeys: String, CodingKey {
        case id, index, kicker, title, subtitle, body, copyPosition, inkTone, accentHex, stats
        case sceneAssetId, midAssetId, nearAssetId, planeCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedIndex: Int
        if let idxInt = try? c.decodeIfPresent(Int.self, forKey: .index) {
            decodedIndex = idxInt
        } else if let idxDouble = try? c.decodeIfPresent(Double.self, forKey: .index) {
            decodedIndex = Int(idxDouble.rounded())
        } else {
            decodedIndex = 0
        }
        self.index = decodedIndex

        let rawId = (try? c.decodeIfPresent(String.self, forKey: .id))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawId, !rawId.isEmpty {
            self.id = rawId
        } else {
            self.id = "scene_\(decodedIndex)"
        }
        self.kicker = (try? c.decodeIfPresent(String.self, forKey: .kicker)) ?? ""
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Scene \(decodedIndex + 1)"
        self.subtitle = try? c.decodeIfPresent(String.self, forKey: .subtitle)
        self.body = (try? c.decodeIfPresent(String.self, forKey: .body)) ?? ""
        self.copyPosition = (try? c.decodeIfPresent(String.self, forKey: .copyPosition)) ?? "left"
        self.inkTone = (try? c.decodeIfPresent(String.self, forKey: .inkTone)) ?? "light"
        self.accentHex = (try? c.decodeIfPresent(String.self, forKey: .accentHex)) ?? "#B45309"
        self.stats = try? c.decodeIfPresent([ParallaxStoryStat].self, forKey: .stats)
        self.sceneAssetId = (try? c.decodeIfPresent(String.self, forKey: .sceneAssetId)) ?? ""
        self.midAssetId = try? c.decodeIfPresent(String.self, forKey: .midAssetId)
        self.nearAssetId = try? c.decodeIfPresent(String.self, forKey: .nearAssetId)
        if let planesInt = try? c.decodeIfPresent(Int.self, forKey: .planeCount) {
            self.planeCount = max(1, planesInt)
        } else if let planesDouble = try? c.decodeIfPresent(Double.self, forKey: .planeCount) {
            self.planeCount = max(1, Int(planesDouble.rounded()))
        } else {
            var count = 1
            if let mid = self.midAssetId, !mid.isEmpty { count += 1 }
            if let near = self.nearAssetId, !near.isEmpty { count += 1 }
            self.planeCount = count
        }
    }

    public var layerAssetIds: [String] {
        var ids: [String] = []
        if !sceneAssetId.isEmpty { ids.append(sceneAssetId) }
        if let midAssetId, !midAssetId.isEmpty { ids.append(midAssetId) }
        if let nearAssetId, !nearAssetId.isEmpty { ids.append(nearAssetId) }
        return ids
    }
}

public struct ParallaxStoryVariant: Codable, Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let style: String
    public let visualThemeId: String
    public let visualThemeName: String
    public let sceneCount: Int
    public let layerCount: Int
    public let scenes: [ParallaxStorySceneMeta]
    public let thumbnailAssetId: String?
    public let qa: VisualQaSummary?
    public let createdAt: String

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        style: String,
        visualThemeId: String,
        visualThemeName: String,
        sceneCount: Int,
        layerCount: Int,
        scenes: [ParallaxStorySceneMeta] = [],
        thumbnailAssetId: String? = nil,
        qa: VisualQaSummary? = nil,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.sceneCount = sceneCount
        self.layerCount = layerCount
        self.scenes = scenes
        self.thumbnailAssetId = thumbnailAssetId
        self.qa = qa
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, style, visualThemeId, visualThemeName
        case sceneCount, layerCount, scenes, thumbnailAssetId, qa, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawId = (try? c.decodeIfPresent(String.self, forKey: .id))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawId, !rawId.isEmpty {
            self.id = rawId
        } else {
            self.id = "story_\(UUID().uuidString.prefix(10).lowercased())"
        }
        let rawTitle = (try? c.decodeIfPresent(String.self, forKey: .title))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawTitle, !rawTitle.isEmpty {
            self.title = rawTitle
        } else {
            self.title = "Interactive Story"
        }
        self.subtitle = try? c.decodeIfPresent(String.self, forKey: .subtitle)
        let rawStyle = (try? c.decodeIfPresent(String.self, forKey: .style))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedStyleStr = (rawStyle?.isEmpty == false) ? rawStyle! : ReportStyle.editorial.rawValue
        self.style = resolvedStyleStr

        let fallbackReportStyle = ReportStyle(rawValue: resolvedStyleStr) ?? .editorial
        let rawThemeId = (try? c.decodeIfPresent(String.self, forKey: .visualThemeId))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTheme = VisualThemePreset.resolve(rawThemeId, fallbackStyle: fallbackReportStyle)
        self.visualThemeId = (rawThemeId?.isEmpty == false) ? rawThemeId! : resolvedTheme.id
        let rawThemeName = (try? c.decodeIfPresent(String.self, forKey: .visualThemeName))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.visualThemeName = (rawThemeName?.isEmpty == false) ? rawThemeName! : resolvedTheme.name

        let decodedScenes = (try? c.decodeIfPresent([ParallaxStorySceneMeta].self, forKey: .scenes)) ?? []
        self.scenes = decodedScenes

        if let scInt = try? c.decodeIfPresent(Int.self, forKey: .sceneCount) {
            self.sceneCount = max(0, scInt)
        } else if let scDouble = try? c.decodeIfPresent(Double.self, forKey: .sceneCount) {
            self.sceneCount = max(0, Int(scDouble.rounded()))
        } else {
            self.sceneCount = decodedScenes.count
        }

        if let lcInt = try? c.decodeIfPresent(Int.self, forKey: .layerCount) {
            self.layerCount = max(0, lcInt)
        } else if let lcDouble = try? c.decodeIfPresent(Double.self, forKey: .layerCount) {
            self.layerCount = max(0, Int(lcDouble.rounded()))
        } else {
            self.layerCount = decodedScenes.reduce(0) { $0 + $1.planeCount }
        }

        self.thumbnailAssetId = try? c.decodeIfPresent(String.self, forKey: .thumbnailAssetId)
        self.qa = try? c.decodeIfPresent(VisualQaSummary.self, forKey: .qa)
        let rawCreated = (try? c.decodeIfPresent(String.self, forKey: .createdAt))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawCreated, !rawCreated.isEmpty {
            self.createdAt = rawCreated
        } else {
            self.createdAt = DateFormatting.isoString()
        }
    }
}

public enum TutorialSubject: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case auto
    case math
    case chemistry
    case stem
    case coding
    case emergencyCare = "emergency_care"
    case filmMedia = "film_media"
    case humanities

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto-Detect"
        case .math: return "Mathematics"
        case .chemistry: return "Chemistry"
        case .stem: return "STEM & Quantitative"
        case .coding: return "CS & Coding"
        case .emergencyCare: return "Emergency Care & BLS"
        case .filmMedia: return "Film & Media"
        case .humanities: return "Humanities & Writing"
        }
    }

    public var shortName: String {
        switch self {
        case .auto: return "Auto"
        case .math: return "Math"
        case .chemistry: return "Chem"
        case .stem: return "STEM"
        case .coding: return "Coding"
        case .emergencyCare: return "BLS/Aid"
        case .filmMedia: return "Film"
        case .humanities: return "Humanities"
        }
    }

    public var iconName: String {
        switch self {
        case .auto: return "sparkles"
        case .math: return "function"
        case .chemistry: return "flask.fill"
        case .stem: return "atom"
        case .coding: return "chevron.left.forwardslash.chevron.right"
        case .emergencyCare: return "cross.case.fill"
        case .filmMedia: return "film.fill"
        case .humanities: return "books.vertical.fill"
        }
    }
}

public enum TutorialDrillMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case socratic
    case scenarioCheckoff = "scenario_checkoff"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .socratic: return "Socratic Tutor"
        case .scenarioCheckoff: return "Skills Checkoff Drill"
        }
    }
}

public enum TutorialCoachingMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case tutor
    case selfStudy = "self_study"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tutor: return "Side-by-Side Tutor"
        case .selfStudy: return "Self-Study"
        }
    }

    public var subtitle: String {
        switch self {
        case .tutor: return "Includes Ask & Listen-For prompts for coaching alongside a student"
        case .selfStudy: return "Includes Pause & Try hints and self-checks for solo study"
        }
    }

    public var iconName: String {
        switch self {
        case .tutor: return "person.2.fill"
        case .selfStudy: return "person.fill.checkmark"
        }
    }
}

public enum WhitePaperTutorialStatus: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case queued
    case analyzing
    case verifying
    case authoring
    case rendering
    case completed
    case failed

    public var id: String { rawValue }

    public var isActive: Bool {
        switch self {
        case .queued, .analyzing, .verifying, .authoring, .rendering:
            return true
        case .completed, .failed:
            return false
        }
    }
}

public enum WhitePaperStudyDeckStatus: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case queued
    case analyzing
    case generating
    case completed
    case failed

    public var id: String { rawValue }

    public var isActive: Bool {
        switch self {
        case .queued, .analyzing, .generating:
            return true
        case .completed, .failed:
            return false
        }
    }
}

public enum WhitePaperExplainerStatus: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case queued
    case planning
    case verifying
    case rendering
    case completed
    case failed

    public var id: String { rawValue }

    public var isActive: Bool {
        switch self {
        case .queued, .planning, .verifying, .rendering:
            return true
        case .completed, .failed:
            return false
        }
    }
}

public enum ExplainerDomainKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case auto
    case climate
    case compensation
    case population
    case pricing
    case math
    case physics
    case chemistry
    case finance
    case systems

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto-Detect"
        case .climate: return "Climate Model"
        case .compensation: return "Comp Plan"
        case .population: return "Population"
        case .pricing: return "Pricing"
        case .math: return "Math Equations"
        case .physics: return "Physics Model"
        case .chemistry: return "Chemistry Lab"
        case .finance: return "Finance"
        case .systems: return "Systems Model"
        }
    }

    public var shortName: String {
        switch self {
        case .auto: return "Auto"
        case .climate: return "Climate"
        case .compensation: return "Comp"
        case .population: return "Population"
        case .pricing: return "Pricing"
        case .math: return "Math"
        case .physics: return "Physics"
        case .chemistry: return "Chemistry"
        case .finance: return "Finance"
        case .systems: return "Systems"
        }
    }
}

public struct InteractiveExplainerVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var domain: String
    public var style: String
    public var visualThemeId: String
    public var visualThemeName: String
    public var controlCount: Int
    public var visualCount: Int
    public var presetCount: Int
    public var specAssetId: String
    public var htmlAssetId: String
    public var thumbnailAssetId: String?
    public var createdAt: String
    public var updatedAt: String

    public var parsedDomain: ExplainerDomainKind {
        ExplainerDomainKind(rawValue: domain) ?? .systems
    }

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        domain: String = "systems",
        style: String = "editorial",
        visualThemeId: String = "executive_summary",
        visualThemeName: String = "Executive Summary",
        controlCount: Int = 4,
        visualCount: Int = 3,
        presetCount: Int = 3,
        specAssetId: String = "",
        htmlAssetId: String = "",
        thumbnailAssetId: String? = nil,
        createdAt: String = DateFormatting.isoString(),
        updatedAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.domain = domain
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.controlCount = controlCount
        self.visualCount = visualCount
        self.presetCount = presetCount
        self.specAssetId = specAssetId
        self.htmlAssetId = htmlAssetId
        self.thumbnailAssetId = thumbnailAssetId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum StudyCardKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case qa
    case cloze
    case formula
    case scenario
    case multipleChoice = "multiple_choice"
    case occlusion

    public var id: String { rawValue }

    public var badgeLabel: String {
        switch self {
        case .qa: return "Q&A"
        case .cloze: return "Fill Blank"
        case .formula: return "Formula"
        case .scenario: return "Scenario"
        case .multipleChoice: return "Quiz"
        case .occlusion: return "Occlusion"
        }
    }
}

public struct StudyOcclusionMask: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var label: String

    public init(id: String, x: Double, y: Double, w: Double, h: Double, label: String) {
        self.id = id
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.label = label
    }
}

public enum StudyCardRating: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case again
    case hard
    case good
    case easy

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .again: return "Again"
        case .hard: return "Hard"
        case .good: return "Good"
        case .easy: return "Easy"
        }
    }
}

public struct StudyCardProgress: Codable, Hashable, Sendable {
    public var easeFactor: Double
    public var intervalDays: Double
    public var repetitions: Int
    public var lapses: Int
    public var dueAt: String
    public var lastReviewedAt: String?
    public var lastRating: StudyCardRating?

    public init(
        easeFactor: Double = 2.5,
        intervalDays: Double = 0,
        repetitions: Int = 0,
        lapses: Int = 0,
        dueAt: String = DateFormatting.isoString(),
        lastReviewedAt: String? = nil,
        lastRating: StudyCardRating? = nil
    ) {
        self.easeFactor = easeFactor
        self.intervalDays = intervalDays
        self.repetitions = repetitions
        self.lapses = lapses
        self.dueAt = dueAt
        self.lastReviewedAt = lastReviewedAt
        self.lastRating = lastRating
    }

    public func isDue(asOf now: Date = Date()) -> Bool {
        guard let parsed = DateFormatting.parseISO(dueAt) else { return true }
        return parsed <= now
    }
}

public struct StudyCardItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: StudyCardKind
    public var front: String
    public var frontLatex: String?
    public var back: String
    public var backLatex: String?
    public var hint: String?
    public var choices: [String]?
    public var correctChoiceIndex: Int?
    public var explanation: String?
    public var tag: String?
    public var protocolStandard: String?
    public var imageAssetId: String?
    public var occlusionMasks: [StudyOcclusionMask]?
    public var progress: StudyCardProgress

    public init(
        id: String = UUID().uuidString,
        kind: StudyCardKind = .qa,
        front: String,
        frontLatex: String? = nil,
        back: String,
        backLatex: String? = nil,
        hint: String? = nil,
        choices: [String]? = nil,
        correctChoiceIndex: Int? = nil,
        explanation: String? = nil,
        tag: String? = nil,
        protocolStandard: String? = nil,
        imageAssetId: String? = nil,
        occlusionMasks: [StudyOcclusionMask]? = nil,
        progress: StudyCardProgress = StudyCardProgress()
    ) {
        self.id = id
        self.kind = kind
        self.front = front
        self.frontLatex = frontLatex
        self.back = back
        self.backLatex = backLatex
        self.hint = hint
        self.choices = choices
        self.correctChoiceIndex = correctChoiceIndex
        self.explanation = explanation
        self.tag = tag
        self.protocolStandard = protocolStandard
        self.imageAssetId = imageAssetId
        self.occlusionMasks = occlusionMasks
        self.progress = progress
    }
}

public struct CourseStudyQueueItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(reportId)::\(variantId)::\(card.id)" }
    public var reportId: String
    public var variantId: String
    public var deckTitle: String
    public var collectionName: String
    public var card: StudyCardItem
    public var isDue: Bool
}

public struct CourseStudyQueueResponse: Codable, Hashable, Sendable {
    public var collectionName: String
    public var totalCards: Int
    public var totalDue: Int
    public var deckCount: Int
    public var items: [CourseStudyQueueItem]
}

public struct StudyDeckVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var subject: String
    public var visualThemeId: String
    public var visualThemeName: String
    public var cardCount: Int
    public var dueCount: Int
    public var masteredCount: Int
    public var cardsAssetId: String
    public var htmlAssetId: String?
    public var thumbnailAssetId: String?
    public var protocolStandard: String?
    public var sourceSummary: String?
    public var createdAt: String
    public var updatedAt: String

    public var parsedSubject: TutorialSubject {
        TutorialSubject(rawValue: subject) ?? .auto
    }

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        subject: String = "auto",
        visualThemeId: String = "editorial-magazine",
        visualThemeName: String = "Editorial Magazine",
        cardCount: Int = 0,
        dueCount: Int = 0,
        masteredCount: Int = 0,
        cardsAssetId: String = "",
        htmlAssetId: String? = nil,
        thumbnailAssetId: String? = nil,
        protocolStandard: String? = nil,
        sourceSummary: String? = nil,
        createdAt: String = DateFormatting.isoString(),
        updatedAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.subject = subject
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.cardCount = cardCount
        self.dueCount = dueCount
        self.masteredCount = masteredCount
        self.cardsAssetId = cardsAssetId
        self.htmlAssetId = htmlAssetId
        self.thumbnailAssetId = thumbnailAssetId
        self.protocolStandard = protocolStandard
        self.sourceSummary = sourceSummary
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct StudyDeckCardsResponse: Codable, Hashable, Sendable {
    public var variant: StudyDeckVariant
    public var cards: [StudyCardItem]

    public init(variant: StudyDeckVariant, cards: [StudyCardItem]) {
        self.variant = variant
        self.cards = cards
    }
}

public struct StudyCardReviewResponse: Codable, Hashable, Sendable {
    public var variant: StudyDeckVariant
    public var card: StudyCardItem

    public init(variant: StudyDeckVariant, card: StudyCardItem) {
        self.variant = variant
        self.card = card
    }
}

public struct DueStudyDeckSummaryItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(reportId)::\(variantId)" }
    public var reportId: String
    public var variantId: String
    public var title: String
    public var collectionName: String?
    public var dueCount: Int
    public var cardCount: Int
    public var subject: String

    public init(
        reportId: String,
        variantId: String,
        title: String,
        collectionName: String? = nil,
        dueCount: Int,
        cardCount: Int,
        subject: String
    ) {
        self.reportId = reportId
        self.variantId = variantId
        self.title = title
        self.collectionName = collectionName
        self.dueCount = dueCount
        self.cardCount = cardCount
        self.subject = subject
    }
}

public struct DueStudyDecksSummary: Codable, Hashable, Sendable {
    public var totalDueCards: Int
    public var totalDecks: Int
    public var topDecks: [DueStudyDeckSummaryItem]

    public init(totalDueCards: Int = 0, totalDecks: Int = 0, topDecks: [DueStudyDeckSummaryItem] = []) {
        self.totalDueCards = totalDueCards
        self.totalDecks = totalDecks
        self.topDecks = topDecks
    }
}

public struct SyllabusExamMilestone: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(date)::\(title)" }
    public var title: String
    public var date: String
    public var kind: String
    public var weightPercent: Double?
    public var notes: String?

    public init(title: String, date: String, kind: String = "exam", weightPercent: Double? = nil, notes: String? = nil) {
        self.title = title
        self.date = date
        self.kind = kind
        self.weightPercent = weightPercent
        self.notes = notes
    }
}

public struct SyllabusImportResult: Codable, Hashable, Sendable {
    public var reportId: String
    public var actionItemId: String?
    public var courseName: String
    public var courseCode: String?
    public var instructor: String?
    public var meetingSchedule: String?
    public var gradeRule: String?
    public var protocolStandard: String?
    public var detectedSubject: String
    public var examMilestones: [SyllabusExamMilestone]
    public var topics: [String]
    public var createdActionItemIds: [String]
    public var nextExamDate: String?
    public var nextExamLabel: String?

    public var parsedSubject: TutorialSubject {
        TutorialSubject(rawValue: detectedSubject) ?? .auto
    }

    public init(
        reportId: String = "",
        actionItemId: String? = nil,
        courseName: String,
        courseCode: String? = nil,
        instructor: String? = nil,
        meetingSchedule: String? = nil,
        gradeRule: String? = nil,
        protocolStandard: String? = nil,
        detectedSubject: String = "auto",
        examMilestones: [SyllabusExamMilestone] = [],
        topics: [String] = [],
        createdActionItemIds: [String] = [],
        nextExamDate: String? = nil,
        nextExamLabel: String? = nil
    ) {
        self.reportId = reportId
        self.actionItemId = actionItemId
        self.courseName = courseName
        self.courseCode = courseCode
        self.instructor = instructor
        self.meetingSchedule = meetingSchedule
        self.gradeRule = gradeRule
        self.protocolStandard = protocolStandard
        self.detectedSubject = detectedSubject
        self.examMilestones = examMilestones
        self.topics = topics
        self.createdActionItemIds = createdActionItemIds
        self.nextExamDate = nextExamDate
        self.nextExamLabel = nextExamLabel
    }
}

public struct CheckoffStepState: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var critical: Bool?
    public var status: String
    public var note: String?

    public init(id: String, label: String, critical: Bool? = nil, status: String = "pending", note: String? = nil) {
        self.id = id
        self.label = label
        self.critical = critical
        self.status = status
        self.note = note
    }
}

public struct LiveCheckoffSession: Codable, Hashable, Sendable {
    public var scenarioTitle: String
    public var protocolStandard: String?
    public var patientProfile: String?
    public var timeLimitSeconds: Int?
    public var startedAt: String
    public var steps: [CheckoffStepState]
    public var completed: Bool?
    public var scorePercent: Int?

    public init(
        scenarioTitle: String,
        protocolStandard: String? = nil,
        patientProfile: String? = nil,
        timeLimitSeconds: Int? = nil,
        startedAt: String = DateFormatting.isoString(),
        steps: [CheckoffStepState] = [],
        completed: Bool? = nil,
        scorePercent: Int? = nil
    ) {
        self.scenarioTitle = scenarioTitle
        self.protocolStandard = protocolStandard
        self.patientProfile = patientProfile
        self.timeLimitSeconds = timeLimitSeconds
        self.startedAt = startedAt
        self.steps = steps
        self.completed = completed
        self.scorePercent = scorePercent
    }
}

public enum TutorialProblemMasteryStatus: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case unreviewed
    case mastered
    case revisit
    case stuck

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .unreviewed: return "Not Yet"
        case .mastered: return "Got It"
        case .revisit: return "Revisit"
        case .stuck: return "Stuck"
        }
    }

    public var iconName: String {
        switch self {
        case .unreviewed: return "circle"
        case .mastered: return "checkmark.circle.fill"
        case .revisit: return "arrow.clockwise.circle.fill"
        case .stuck: return "exclamationmark.triangle.fill"
        }
    }

    public var needsPractice: Bool {
        self == .revisit || self == .stuck
    }
}

public struct TutorialProblemProgressEntry: Codable, Sendable, Hashable {
    public let status: TutorialProblemMasteryStatus
    public let note: String?
    public let updatedAt: String

    public init(status: TutorialProblemMasteryStatus, note: String? = nil, updatedAt: String = DateFormatting.isoString()) {
        self.status = status
        self.note = note
        self.updatedAt = updatedAt
    }
}

public enum TutorialDocumentKind: String, Codable, Sendable {
    case tutor
    case worksheet
}

public enum TutorialPracticeDifficulty: String, Codable, CaseIterable, Identifiable, Sendable {
    case same
    case stepUp = "step_up"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .same: return "Same Difficulty"
        case .stepUp: return "Step-Up Challenge"
        }
    }

    public var subtitle: String {
        switch self {
        case .same: return "Isomorphic twin problems with fresh numbers and exact same skills."
        case .stepUp: return "Slightly tougher variations adding an extra twist on the same topics."
        }
    }
}

public enum TutorialCoachMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case gentleHint = "gentle_hint"
    case deeper
    case alternateMethod = "alternate_method"
    case checkWork = "check_work"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .gentleHint: return "Gentle Hint"
        case .deeper: return "Explain Deeper"
        case .alternateMethod: return "Alternate Way"
        case .checkWork: return "Check Work"
        }
    }

    public var iconName: String {
        switch self {
        case .gentleHint: return "lightbulb.fill"
        case .deeper: return "magnifyingglass.circle.fill"
        case .alternateMethod: return "arrow.triangle.branch"
        case .checkWork: return "camera.viewfinder"
        }
    }
}

public struct VisualQaRubric: Codable, Sendable, Hashable {
    public let faithfulness: Int
    public let readability: Int
    public let layout: Int
    public let aesthetics: Int

    public init(faithfulness: Int, readability: Int, layout: Int, aesthetics: Int) {
        self.faithfulness = faithfulness
        self.readability = readability
        self.layout = layout
        self.aesthetics = aesthetics
    }
}

public struct VisualQaSummary: Codable, Sendable, Hashable {
    public let score: Int
    public let passed: Bool
    public let rounds: Int
    public let archetypeId: String?
    public let rubric: VisualQaRubric?
    public let defects: [String]?
    public let engine: String?
    public let auditedCount: Int?
    public let lowScoreCount: Int?
    public let auditedAt: String?

    public init(
        score: Int,
        passed: Bool,
        rounds: Int = 1,
        archetypeId: String? = nil,
        rubric: VisualQaRubric? = nil,
        defects: [String]? = nil,
        engine: String? = "paperviz",
        auditedCount: Int? = nil,
        lowScoreCount: Int? = nil,
        auditedAt: String? = nil
    ) {
        self.score = score
        self.passed = passed
        self.rounds = rounds
        self.archetypeId = archetypeId
        self.rubric = rubric
        self.defects = defects
        self.engine = engine
        self.auditedCount = auditedCount
        self.lowScoreCount = lowScoreCount
        self.auditedAt = auditedAt
    }

    public var needsPolish: Bool {
        score < 85 || (lowScoreCount ?? 0) > 0
    }

    public var tierLabel: String {
        if score >= 90 { return "Publication Ready" }
        if score >= 82 { return "Verified" }
        return "Polish Suggested"
    }

    public var archetypeDisplayName: String? {
        guard let raw = archetypeId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
            .split(separator: "_")
            .map { $0.capitalized }
            .joined(separator: " ")
    }
}

public struct TutorialMathVerificationSummary: Codable, Sendable, Hashable {
    public let verified: Bool
    public let engine: String
    public let verifiedProblemCount: Int
    public let totalProblemCount: Int
    public let codeExecutionUsed: Bool
    public let summary: String?

    public init(
        verified: Bool,
        engine: String = "python_sympy",
        verifiedProblemCount: Int,
        totalProblemCount: Int,
        codeExecutionUsed: Bool = false,
        summary: String? = nil
    ) {
        self.verified = verified
        self.engine = engine
        self.verifiedProblemCount = verifiedProblemCount
        self.totalProblemCount = totalProblemCount
        self.codeExecutionUsed = codeExecutionUsed
        self.summary = summary
    }

    public var shortBadgeLabel: String {
        let prefix = codeExecutionUsed || engine == "python_sympy" ? "SymPy" : "Verified"
        if totalProblemCount > 0 {
            return "\(prefix) \(verifiedProblemCount)/\(totalProblemCount)"
        }
        return prefix
    }
}

public struct TutorialDiagramQaEntry: Codable, Identifiable, Sendable, Hashable {
    public let problemId: String
    public let problemNumberLabel: String
    public let diagramId: String
    public let assetId: String?
    public let title: String
    public let archetypeId: String?
    public let qa: VisualQaSummary

    public var id: String { "\(problemId)::\(diagramId)" }
}

public struct TutorialWeakSpotPoolSummary: Codable, Sendable, Hashable {
    public let variantWeakCount: Int
    public let projectWeakCount: Int
    public let subjectWeakCount: Int
    public let stuckCount: Int
    public let revisitCount: Int

    public init(
        variantWeakCount: Int = 0,
        projectWeakCount: Int = 0,
        subjectWeakCount: Int = 0,
        stuckCount: Int = 0,
        revisitCount: Int = 0
    ) {
        self.variantWeakCount = variantWeakCount
        self.projectWeakCount = projectWeakCount
        self.subjectWeakCount = subjectWeakCount
        self.stuckCount = stuckCount
        self.revisitCount = revisitCount
    }
}

public enum TutorialWeakSpotDrillScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case variant
    case project
    case subject

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .variant: return "This Tutorial"
        case .project: return "This Project"
        case .subject: return "All Subject Tutorials"
        }
    }
}

public struct TutorialVariant: Codable, Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let learnerName: String?
    public let subject: String
    public let coachingMode: String
    public let style: String
    public let visualThemeId: String
    public let visualThemeName: String
    public let problemCount: Int
    public let plotCount: Int
    public let pageCount: Int?
    public let verifiedMath: Bool
    public let mathQa: TutorialMathVerificationSummary?
    public let visualQa: VisualQaSummary?
    public let pdfEngine: String
    public let pdfAssetId: String?
    public let worksheetPdfAssetId: String?
    public let worksheetTexAssetId: String?
    public let worksheetPageCount: Int?
    public let worksheetDriveUrl: String?
    public let htmlAssetId: String
    public let texAssetId: String?
    public let jsonAssetId: String?
    public let thumbnailAssetId: String?
    public let driveUrl: String?
    public let byteSize: Int?
    public let problemProgress: [String: TutorialProblemProgressEntry]?
    public let isPracticeSet: Bool?
    public let isWeakSpotDrill: Bool?
    public let drillSourceSummary: String?
    public let isCramSheet: Bool?
    public let cramSourceCount: Int?
    public let audioWalkthroughAssetId: String?
    public let audioWalkthroughDurationSeconds: Int?
    public let sourceVariantId: String?
    public let createdAt: String

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        learnerName: String? = nil,
        subject: String = "math",
        coachingMode: String = "tutor",
        style: String = ReportStyle.academic.rawValue,
        visualThemeId: String = "academic_journal",
        visualThemeName: String = "Academic Journal",
        problemCount: Int = 1,
        plotCount: Int = 0,
        pageCount: Int? = nil,
        verifiedMath: Bool = false,
        mathQa: TutorialMathVerificationSummary? = nil,
        visualQa: VisualQaSummary? = nil,
        pdfEngine: String = "xelatex",
        pdfAssetId: String? = nil,
        worksheetPdfAssetId: String? = nil,
        worksheetTexAssetId: String? = nil,
        worksheetPageCount: Int? = nil,
        worksheetDriveUrl: String? = nil,
        htmlAssetId: String = "",
        texAssetId: String? = nil,
        jsonAssetId: String? = nil,
        thumbnailAssetId: String? = nil,
        driveUrl: String? = nil,
        byteSize: Int? = nil,
        problemProgress: [String: TutorialProblemProgressEntry]? = nil,
        isPracticeSet: Bool? = nil,
        isWeakSpotDrill: Bool? = nil,
        drillSourceSummary: String? = nil,
        isCramSheet: Bool? = nil,
        cramSourceCount: Int? = nil,
        audioWalkthroughAssetId: String? = nil,
        audioWalkthroughDurationSeconds: Int? = nil,
        sourceVariantId: String? = nil,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.learnerName = learnerName
        self.subject = subject
        self.coachingMode = coachingMode
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.problemCount = problemCount
        self.plotCount = plotCount
        self.pageCount = pageCount
        self.verifiedMath = verifiedMath
        self.mathQa = mathQa
        self.visualQa = visualQa
        self.pdfEngine = pdfEngine
        self.pdfAssetId = pdfAssetId
        self.worksheetPdfAssetId = worksheetPdfAssetId
        self.worksheetTexAssetId = worksheetTexAssetId
        self.worksheetPageCount = worksheetPageCount
        self.worksheetDriveUrl = worksheetDriveUrl
        self.htmlAssetId = htmlAssetId
        self.texAssetId = texAssetId
        self.jsonAssetId = jsonAssetId
        self.thumbnailAssetId = thumbnailAssetId
        self.driveUrl = driveUrl
        self.byteSize = byteSize
        self.problemProgress = problemProgress
        self.isPracticeSet = isPracticeSet
        self.isWeakSpotDrill = isWeakSpotDrill
        self.drillSourceSummary = drillSourceSummary
        self.isCramSheet = isCramSheet
        self.cramSourceCount = cramSourceCount
        self.audioWalkthroughAssetId = audioWalkthroughAssetId
        self.audioWalkthroughDurationSeconds = audioWalkthroughDurationSeconds
        self.sourceVariantId = sourceVariantId
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, learnerName, subject, coachingMode
        case style, visualThemeId, visualThemeName
        case problemCount, plotCount, pageCount, verifiedMath, mathQa, visualQa, pdfEngine
        case pdfAssetId, worksheetPdfAssetId, worksheetTexAssetId, worksheetPageCount, worksheetDriveUrl
        case htmlAssetId, texAssetId, jsonAssetId, thumbnailAssetId
        case driveUrl, byteSize, problemProgress, isPracticeSet, isWeakSpotDrill, drillSourceSummary
        case isCramSheet, cramSourceCount, audioWalkthroughAssetId, audioWalkthroughDurationSeconds
        case sourceVariantId, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawId = (try? c.decodeIfPresent(String.self, forKey: .id))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = (rawId?.isEmpty == false) ? rawId! : "tut_\(UUID().uuidString.prefix(10).lowercased())"
        let rawTitle = (try? c.decodeIfPresent(String.self, forKey: .title))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = (rawTitle?.isEmpty == false) ? rawTitle! : "Tutorial Guide"
        self.subtitle = try? c.decodeIfPresent(String.self, forKey: .subtitle)
        self.learnerName = try? c.decodeIfPresent(String.self, forKey: .learnerName)
        self.subject = (try? c.decodeIfPresent(String.self, forKey: .subject)) ?? "math"
        self.coachingMode = (try? c.decodeIfPresent(String.self, forKey: .coachingMode)) ?? "tutor"
        let rawStyle = (try? c.decodeIfPresent(String.self, forKey: .style))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.style = (rawStyle?.isEmpty == false) ? rawStyle! : ReportStyle.academic.rawValue
        let fallbackStyle = ReportStyle(rawValue: self.style) ?? .academic
        let rawThemeId = (try? c.decodeIfPresent(String.self, forKey: .visualThemeId))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTheme = VisualThemePreset.resolve(rawThemeId, fallbackStyle: fallbackStyle)
        self.visualThemeId = (rawThemeId?.isEmpty == false) ? rawThemeId! : resolvedTheme.id
        let rawThemeName = (try? c.decodeIfPresent(String.self, forKey: .visualThemeName))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.visualThemeName = (rawThemeName?.isEmpty == false) ? rawThemeName! : resolvedTheme.name
        self.problemCount = max(0, (try? c.decodeIfPresent(Int.self, forKey: .problemCount)) ?? 0)
        self.plotCount = max(0, (try? c.decodeIfPresent(Int.self, forKey: .plotCount)) ?? 0)
        self.pageCount = try? c.decodeIfPresent(Int.self, forKey: .pageCount)
        self.verifiedMath = (try? c.decodeIfPresent(Bool.self, forKey: .verifiedMath)) ?? false
        self.mathQa = try? c.decodeIfPresent(TutorialMathVerificationSummary.self, forKey: .mathQa)
        self.visualQa = try? c.decodeIfPresent(VisualQaSummary.self, forKey: .visualQa)
        self.pdfEngine = (try? c.decodeIfPresent(String.self, forKey: .pdfEngine)) ?? "html"
        self.pdfAssetId = try? c.decodeIfPresent(String.self, forKey: .pdfAssetId)
        self.worksheetPdfAssetId = try? c.decodeIfPresent(String.self, forKey: .worksheetPdfAssetId)
        self.worksheetTexAssetId = try? c.decodeIfPresent(String.self, forKey: .worksheetTexAssetId)
        self.worksheetPageCount = try? c.decodeIfPresent(Int.self, forKey: .worksheetPageCount)
        self.worksheetDriveUrl = try? c.decodeIfPresent(String.self, forKey: .worksheetDriveUrl)
        self.htmlAssetId = (try? c.decodeIfPresent(String.self, forKey: .htmlAssetId)) ?? ""
        self.texAssetId = try? c.decodeIfPresent(String.self, forKey: .texAssetId)
        self.jsonAssetId = try? c.decodeIfPresent(String.self, forKey: .jsonAssetId)
        self.thumbnailAssetId = try? c.decodeIfPresent(String.self, forKey: .thumbnailAssetId)
        self.driveUrl = try? c.decodeIfPresent(String.self, forKey: .driveUrl)
        self.byteSize = try? c.decodeIfPresent(Int.self, forKey: .byteSize)
        self.problemProgress = try? c.decodeIfPresent([String: TutorialProblemProgressEntry].self, forKey: .problemProgress)
        self.isPracticeSet = try? c.decodeIfPresent(Bool.self, forKey: .isPracticeSet)
        self.isWeakSpotDrill = try? c.decodeIfPresent(Bool.self, forKey: .isWeakSpotDrill)
        self.drillSourceSummary = try? c.decodeIfPresent(String.self, forKey: .drillSourceSummary)
        self.isCramSheet = try? c.decodeIfPresent(Bool.self, forKey: .isCramSheet)
        self.cramSourceCount = try? c.decodeIfPresent(Int.self, forKey: .cramSourceCount)
        self.audioWalkthroughAssetId = try? c.decodeIfPresent(String.self, forKey: .audioWalkthroughAssetId)
        self.audioWalkthroughDurationSeconds = try? c.decodeIfPresent(Int.self, forKey: .audioWalkthroughDurationSeconds)
        self.sourceVariantId = try? c.decodeIfPresent(String.self, forKey: .sourceVariantId)
        let rawCreated = (try? c.decodeIfPresent(String.self, forKey: .createdAt))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.createdAt = (rawCreated?.isEmpty == false) ? rawCreated! : DateFormatting.isoString()
    }

    public var hasCompiledPDF: Bool {
        guard let pdf = pdfAssetId?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !pdf.isEmpty
    }

    public var parsedSubject: TutorialSubject {
        TutorialSubject(rawValue: subject.lowercased()) ?? .math
    }

    public var parsedCoachingMode: TutorialCoachingMode {
        TutorialCoachingMode(rawValue: coachingMode.lowercased()) ?? .tutor
    }
}

public struct TutorialGenerateResponse: Codable, Sendable {
    public let report: WhitePaperReport
    public let status: String
    public let variantId: String?
    public let cached: Bool?

    public init(
        report: WhitePaperReport,
        status: String,
        variantId: String? = nil,
        cached: Bool? = nil
    ) {
        self.report = report
        self.status = status
        self.variantId = variantId
        self.cached = cached
    }
}

public struct TutorialDriveExportResponse: Codable, Sendable {
    public let driveUrl: String
    public let fileId: String
    public let report: WhitePaperReport

    public init(driveUrl: String, fileId: String, report: WhitePaperReport) {
        self.driveUrl = driveUrl
        self.fileId = fileId
        self.report = report
    }
}

public struct TutorialRetypesetResponse: Codable, Sendable {
    public let report: WhitePaperReport
    public let variant: TutorialVariant
    public let retypesetMs: Int?

    public init(report: WhitePaperReport, variant: TutorialVariant, retypesetMs: Int? = nil) {
        self.report = report
        self.variant = variant
        self.retypesetMs = retypesetMs
    }
}

public struct TutorialGuideStepOutline: Codable, Identifiable, Sendable, Hashable {
    public let stepNumber: Int
    public let title: String
    public let explanation: String

    public var id: Int { stepNumber }
}

public struct TutorialGuideProblemOutline: Codable, Identifiable, Sendable, Hashable {
    public let id: String
    public let numberLabel: String
    public let shortTitle: String
    public let topicTag: String
    public let statement: String
    public let exactAnswerText: String
    public let coachingPrompt: String
    public let commonMistake: String
    public let steps: [TutorialGuideStepOutline]
    public var status: TutorialProblemMasteryStatus
    public var note: String?
}

public struct TutorialGuideProgressSummary: Codable, Sendable, Hashable {
    public let total: Int
    public let mastered: Int
    public let revisit: Int
    public let stuck: Int
    public let unreviewed: Int

    public init(total: Int, mastered: Int, revisit: Int, stuck: Int, unreviewed: Int) {
        self.total = total
        self.mastered = mastered
        self.revisit = revisit
        self.stuck = stuck
        self.unreviewed = unreviewed
    }
}

public struct TutorialGuideOutline: Codable, Sendable, Hashable {
    public let variantId: String
    public let title: String
    public let subtitle: String
    public let subject: String
    public let learnerName: String?
    public let coachingMode: String
    public let verifiedMath: Bool
    public let mathQa: TutorialMathVerificationSummary?
    public let visualQa: VisualQaSummary?
    public var diagrams: [TutorialDiagramQaEntry]?
    public let weakSpotPool: TutorialWeakSpotPoolSummary?
    public let isPracticeSet: Bool?
    public let isWeakSpotDrill: Bool?
    public let drillSourceSummary: String?
    public var problems: [TutorialGuideProblemOutline]
    public var summary: TutorialGuideProgressSummary
}

public struct TutorialWeakSpotDrillResponse: Codable, Sendable {
    public let report: WhitePaperReport
    public let status: String
    public let variantId: String?
    public let selectedCount: Int?
}

public struct TutorialDiagramRegenerateResponse: Codable, Sendable {
    public let report: WhitePaperReport
    public let variant: TutorialVariant
    public let diagram: TutorialDiagramQaEntry
}

public struct TutorialAudioWalkthroughResponse: Codable, Sendable {
    public let report: WhitePaperReport
    public let variant: TutorialVariant
    public let assetId: String
    public let mimeType: String
    public let durationSeconds: Int
    public let cached: Bool
}

public struct StudentFlaggedProblemNote: Sendable, Hashable, Identifiable {
    public let id: String
    public let problemId: String
    public let status: TutorialProblemMasteryStatus
    public let note: String
    public let updatedAt: String

    public init(problemId: String, status: TutorialProblemMasteryStatus, note: String, updatedAt: String) {
        self.id = "\(problemId)::\(updatedAt)"
        self.problemId = problemId
        self.status = status
        self.note = note
        self.updatedAt = updatedAt
    }
}

public struct ProjectTutorialMasterySnapshot: Sendable, Hashable {
    public let tutorialCount: Int
    public let totalProblems: Int
    public let mastered: Int
    public let revisit: Int
    public let stuck: Int
    public let unreviewed: Int
    public let hasCramSheet: Bool
    public let primarySubject: TutorialSubject
    public let learnerName: String?
    public let latestVariantId: String?
    public let flaggedNotes: [StudentFlaggedProblemNote]

    public var weakSpotCount: Int { revisit + stuck }
    public var readinessPercent: Int {
        guard totalProblems > 0 else { return 0 }
        return Int((Double(mastered) / Double(totalProblems) * 100.0).rounded())
    }
}

public struct CourseCollectionSummary: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let projectCount: Int
    public let reportIds: [String]
    public let primaryReportId: String?
    public let nearestDaysRemaining: Int?
    public let nearestTargetLabel: String?
    public let tutorialCount: Int
    public let totalProblems: Int
    public let mastered: Int
    public let weakSpotCount: Int
    public let learnerName: String?

    public var readinessPercent: Int {
        guard totalProblems > 0 else { return 0 }
        return Int((Double(mastered) / Double(totalProblems) * 100.0).rounded())
    }

    public var countdownBadgeText: String? {
        guard let days = nearestDaysRemaining else { return nil }
        let label = (nearestTargetLabel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? nearestTargetLabel!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "Target"
        if days < 0 { return "\(label) · Past" }
        if days == 0 { return "\(label) · Today" }
        if days == 1 { return "\(label) · Tomorrow" }
        return "\(label) · \(days)d"
    }

    public static func summarize(
        projects: [ActionItem],
        reportsById: [String: WhitePaperReport],
        now: Date = Date()
    ) -> [CourseCollectionSummary] {
        var grouped: [String: (displayName: String, items: [ActionItem])] = [:]
        for item in projects where item.kind == .searchQuery && item.status != .dismissed && item.status != .undone {
            guard let raw = item.collectionName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { continue }
            let key = raw.lowercased()
            if var existing = grouped[key] {
                existing.items.append(item)
                grouped[key] = existing
            } else {
                grouped[key] = (displayName: raw, items: [item])
            }
        }
        return grouped.map { key, group in
            var reportIds: [String] = []
            var nearestDays: Int?
            var nearestLabel: String?
            var tutorialCount = 0
            var totalProblems = 0
            var mastered = 0
            var weakSpots = 0
            var learnerName: String?

            let sortedItems = group.items.sorted { $0.updatedAt > $1.updatedAt }
            for item in sortedItems {
                if let days = item.daysUntilTargetDate(now: now), days >= 0 {
                    if nearestDays == nil || days < nearestDays! {
                        nearestDays = days
                        nearestLabel = item.targetDateLabel
                    }
                }
                if let rid = item.whitePaperId?.trimmingCharacters(in: .whitespacesAndNewlines), !rid.isEmpty {
                    if !reportIds.contains(rid) { reportIds.append(rid) }
                    if let snap = reportsById[rid]?.tutorialMasterySnapshot() {
                        tutorialCount += snap.tutorialCount
                        totalProblems += snap.totalProblems
                        mastered += snap.mastered
                        weakSpots += snap.weakSpotCount
                        if learnerName == nil { learnerName = snap.learnerName }
                    }
                }
            }
            return CourseCollectionSummary(
                id: key,
                name: group.displayName,
                projectCount: group.items.count,
                reportIds: reportIds,
                primaryReportId: reportIds.first,
                nearestDaysRemaining: nearestDays,
                nearestTargetLabel: nearestLabel,
                tutorialCount: tutorialCount,
                totalProblems: totalProblems,
                mastered: mastered,
                weakSpotCount: weakSpots,
                learnerName: learnerName
            )
        }
        .sorted { lhs, rhs in
            if let ld = lhs.nearestDaysRemaining, let rd = rhs.nearestDaysRemaining, ld != rd {
                return ld < rd
            }
            if lhs.nearestDaysRemaining != nil && rhs.nearestDaysRemaining == nil { return true }
            if lhs.nearestDaysRemaining == nil && rhs.nearestDaysRemaining != nil { return false }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

public struct StudyReviewNudge: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let actionItemId: String
    public let reportId: String?
    public let projectTitle: String
    public let collectionName: String?
    public let targetDateLabel: String?
    public let daysRemaining: Int?
    public let weakSpotCount: Int
    public let stuckCount: Int
    public let readinessPercent: Int
    public let hasAudioWalkthrough: Bool
    public let latestVariantId: String?
    public let topStudentNote: String?
    public let urgencyScore: Int

    public var headline: String {
        if let days = daysRemaining, days >= 0 {
            let label = (targetDateLabel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? targetDateLabel!.trimmingCharacters(in: .whitespacesAndNewlines)
                : "Exam"
            let when = days == 0 ? "today" : (days == 1 ? "tomorrow" : "in \(days)d")
            if weakSpotCount > 0 {
                return "\(label) \(when) · \(weakSpotCount) weak \(weakSpotCount == 1 ? "spot" : "spots")"
            }
            return "\(label) \(when) · \(readinessPercent)% ready"
        }
        return "\(weakSpotCount) weak \(weakSpotCount == 1 ? "spot" : "spots") ready for a 10-min drill"
    }

    public static func compute(
        projects: [ActionItem],
        reportsById: [String: WhitePaperReport],
        now: Date = Date(),
        limit: Int = 4
    ) -> [StudyReviewNudge] {
        var results: [StudyReviewNudge] = []
        for item in projects where item.kind == .searchQuery && item.status != .dismissed && item.status != .undone {
            let reportId = item.whitePaperId?.trimmingCharacters(in: .whitespacesAndNewlines)
            let report = reportId.flatMap { reportsById[$0] }
            let snap = report?.tutorialMasterySnapshot()
            let days = item.daysUntilTargetDate(now: now)
            let isUpcomingExam = days != nil && days! >= 0 && days! <= 14
            let weakCount = snap?.weakSpotCount ?? 0
            guard weakCount > 0 || isUpcomingExam else { continue }

            let stuckCount = snap?.stuck ?? 0
            let hasAudio = (report?.tutorialVariants ?? []).contains { $0.audioWalkthroughAssetId != nil }
            let staleBoost: Int = {
                if let latestUpdate = snap?.flaggedNotes.first?.updatedAt,
                   let d = DateFormatting.parseISO(latestUpdate) {
                    let hours = now.timeIntervalSince(d) / 3600.0
                    if hours >= 48 { return 15 }
                    if hours >= 20 { return 8 }
                }
                return 0
            }()
            var score = weakCount * 10 + stuckCount * 8 + staleBoost
            if let days, days >= 0 && days <= 14 {
                score += max(5, (15 - days) * 4)
            }
            results.append(StudyReviewNudge(
                id: "nudge_\(item.id)",
                actionItemId: item.id,
                reportId: reportId,
                projectTitle: item.title,
                collectionName: item.collectionName,
                targetDateLabel: item.targetDateLabel,
                daysRemaining: days,
                weakSpotCount: weakCount,
                stuckCount: stuckCount,
                readinessPercent: snap?.readinessPercent ?? 0,
                hasAudioWalkthrough: hasAudio,
                latestVariantId: snap?.latestVariantId,
                topStudentNote: snap?.flaggedNotes.first?.note,
                urgencyScore: score
            ))
        }
        return Array(results.sorted { lhs, rhs in
            if lhs.urgencyScore != rhs.urgencyScore { return lhs.urgencyScore > rhs.urgencyScore }
            return lhs.projectTitle.localizedCaseInsensitiveCompare(rhs.projectTitle) == .orderedAscending
        }.prefix(max(1, limit)))
    }
}

public struct LiveSlidesContext: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(reportId)::\(variantId ?? "default")::\(activeSlideIndex)" }
    public let reportId: String
    public let variantId: String?
    public let deckTitle: String
    public let activeSlideIndex: Int
    public let totalSlides: Int
    public let slideTitle: String
    public let slideBullets: [String]
    public let speakerNotes: String
    public let narrativeArcName: String?

    public init(
        reportId: String,
        variantId: String? = nil,
        deckTitle: String,
        activeSlideIndex: Int,
        totalSlides: Int,
        slideTitle: String,
        slideBullets: [String] = [],
        speakerNotes: String = "",
        narrativeArcName: String? = nil
    ) {
        self.reportId = reportId
        self.variantId = variantId
        self.deckTitle = deckTitle
        self.activeSlideIndex = activeSlideIndex
        self.totalSlides = totalSlides
        self.slideTitle = slideTitle
        self.slideBullets = slideBullets
        self.speakerNotes = speakerNotes
        self.narrativeArcName = narrativeArcName
    }
}

public struct LiveAudioContext: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(reportId)::\(variantId ?? "default")::\(Int(pausedAtSeconds))" }
    public let reportId: String
    public let variantId: String?
    public let title: String
    public let format: AudioProductionFormat
    public let pausedAtSeconds: Double
    public let currentChapter: String?
    public let currentSpeaker: String?
    public let hostVoices: String?
    public let transcriptExcerpt: String

    public init(
        reportId: String,
        variantId: String? = nil,
        title: String,
        format: AudioProductionFormat,
        pausedAtSeconds: Double,
        currentChapter: String? = nil,
        currentSpeaker: String? = nil,
        hostVoices: String? = nil,
        transcriptExcerpt: String
    ) {
        self.reportId = reportId
        self.variantId = variantId
        self.title = title
        self.format = format
        self.pausedAtSeconds = pausedAtSeconds
        self.currentChapter = currentChapter
        self.currentSpeaker = currentSpeaker
        self.hostVoices = hostVoices
        self.transcriptExcerpt = transcriptExcerpt
    }

    public var formattedPausedTime: String {
        let secs = max(0, Int(pausedAtSeconds.rounded()))
        return String(format: "%d:%02d", secs / 60, secs % 60)
    }
}

public struct AudioTranscriptTurn: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let speaker: String
    public let voiceName: String?
    public let text: String
    public let startMs: Int
    public let endMs: Int
    public let chapterIndex: Int?
    public let chapterTitle: String?

    public init(
        index: Int,
        speaker: String,
        voiceName: String? = nil,
        text: String,
        startMs: Int,
        endMs: Int,
        chapterIndex: Int? = nil,
        chapterTitle: String? = nil
    ) {
        self.index = index
        self.speaker = speaker
        self.voiceName = voiceName
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
    }

    public var startSeconds: TimeInterval { Double(max(0, startMs)) / 1000.0 }
    public var endSeconds: TimeInterval { Double(max(0, endMs)) / 1000.0 }
}

public struct AudioChapter: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let title: String
    public let startMs: Int
    public let endMs: Int
    public let turnStartIndex: Int
    public let turnEndIndex: Int

    public init(
        index: Int,
        title: String,
        startMs: Int,
        endMs: Int,
        turnStartIndex: Int,
        turnEndIndex: Int
    ) {
        self.index = index
        self.title = title
        self.startMs = startMs
        self.endMs = endMs
        self.turnStartIndex = turnStartIndex
        self.turnEndIndex = turnEndIndex
    }

    public var startSeconds: TimeInterval { Double(max(0, startMs)) / 1000.0 }
}

public struct AudioTranscriptPayload: Codable, Sendable, Hashable {
    public let variantId: String
    public let format: AudioProductionFormat
    public let title: String
    public let durationSeconds: Int
    public let chapters: [AudioChapter]
    public let turns: [AudioTranscriptTurn]
    public let createdAt: String

    public init(
        variantId: String,
        format: AudioProductionFormat,
        title: String,
        durationSeconds: Int,
        chapters: [AudioChapter],
        turns: [AudioTranscriptTurn],
        createdAt: String
    ) {
        self.variantId = variantId
        self.format = format
        self.title = title
        self.durationSeconds = durationSeconds
        self.chapters = chapters
        self.turns = turns
        self.createdAt = createdAt
    }

    /// Returns the turn actively playing at `seconds`, or the most recent preceding turn.
    public func activeTurn(at seconds: TimeInterval) -> AudioTranscriptTurn? {
        guard !turns.isEmpty else { return nil }
        let ms = Int((seconds * 1000.0).rounded())
        if let exact = turns.first(where: { ms >= $0.startMs && ms < $0.endMs }) {
            return exact
        }
        return turns.last(where: { $0.startMs <= ms }) ?? turns.first
    }

    /// Returns the chapter actively playing at `seconds`.
    public func activeChapter(at seconds: TimeInterval) -> AudioChapter? {
        guard !chapters.isEmpty else { return nil }
        let ms = Int((seconds * 1000.0).rounded())
        if let exact = chapters.first(where: { ms >= $0.startMs && ms < $0.endMs }) {
            return exact
        }
        return chapters.last(where: { $0.startMs <= ms }) ?? chapters.first
    }

    /// Formats the recent spoken turns up to `seconds` for seeding "Ask the Hosts" Live Q&A.
    public func excerptUpTo(seconds: TimeInterval, maxTurns: Int = 10) -> String {
        let cutoffMs = Int(((seconds + 1.5) * 1000.0).rounded())
        let recent = turns.filter { $0.startMs <= cutoffMs }.suffix(max(1, maxTurns))
        return recent.map { turn in
            let voice = turn.voiceName.map { " (\($0))" } ?? ""
            return "\(turn.speaker)\(voice): \(turn.text)"
        }.joined(separator: "\n")
    }
}

public struct AudioVariant: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let format: AudioProductionFormat
    public let podcastStyle: PodcastStyle?
    public let voiceName: String?
    public let cohostVoiceName: String?
    public let immersive: ImmersivePodcastSettings?
    public let assetId: String
    public let transcriptAssetId: String?
    public let fileName: String?
    public let mimeType: String?
    public let durationSeconds: Int
    public let byteSize: Int?
    public let chapterCount: Int?
    public let turnCount: Int?
    public let chapters: [AudioChapter]?
    public let createdAt: String
    public let updatedAt: String

    public init(
        id: String,
        title: String,
        format: AudioProductionFormat,
        podcastStyle: PodcastStyle? = nil,
        voiceName: String? = nil,
        cohostVoiceName: String? = nil,
        immersive: ImmersivePodcastSettings? = nil,
        assetId: String,
        transcriptAssetId: String? = nil,
        fileName: String? = nil,
        mimeType: String? = nil,
        durationSeconds: Int,
        byteSize: Int? = nil,
        chapterCount: Int? = nil,
        turnCount: Int? = nil,
        chapters: [AudioChapter]? = nil,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.title = title
        self.format = format
        self.podcastStyle = podcastStyle
        self.voiceName = voiceName
        self.cohostVoiceName = cohostVoiceName
        self.immersive = immersive
        self.assetId = assetId
        self.transcriptAssetId = transcriptAssetId
        self.fileName = fileName
        self.mimeType = mimeType
        self.durationSeconds = durationSeconds
        self.byteSize = byteSize
        self.chapterCount = chapterCount
        self.turnCount = turnCount
        self.chapters = chapters
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var formattedDuration: String? {
        guard durationSeconds > 0 else { return nil }
        return String(format: "%d:%02d", durationSeconds / 60, durationSeconds % 60)
    }

    public var castLabel: String? {
        if format == .immersive, let cast = immersive?.cast, !cast.isEmpty {
            return cast.map(\.voiceName).joined(separator: ", ")
        }
        let voices = [voiceName, format == .podcast ? cohostVoiceName : nil]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return voices.isEmpty ? nil : voices.joined(separator: " & ")
    }
}

public struct LiveTutorialContext: Codable, Sendable, Hashable {
    public let reportId: String
    public let variantId: String?
    public let problemId: String?
    public let tutorialTitle: String
    public let problemLabel: String?
    public let problemTitle: String?
    public let autoStartCamera: Bool

    public init(
        reportId: String,
        variantId: String? = nil,
        problemId: String? = nil,
        tutorialTitle: String,
        problemLabel: String? = nil,
        problemTitle: String? = nil,
        autoStartCamera: Bool = true
    ) {
        self.reportId = reportId
        self.variantId = variantId
        self.problemId = problemId
        self.tutorialTitle = tutorialTitle
        self.problemLabel = problemLabel
        self.problemTitle = problemTitle
        self.autoStartCamera = autoStartCamera
    }
}

public struct LiveTutorialFocusUpdate: Sendable, Hashable {
    public let reportId: String
    public let variantId: String
    public let problemId: String
    public let numberLabel: String
    public let shortTitle: String
    public let topicTag: String
    public let status: TutorialProblemMasteryStatus
    public let note: String?

    public init(
        reportId: String,
        variantId: String,
        problemId: String,
        numberLabel: String,
        shortTitle: String,
        topicTag: String,
        status: TutorialProblemMasteryStatus,
        note: String? = nil
    ) {
        self.reportId = reportId
        self.variantId = variantId
        self.problemId = problemId
        self.numberLabel = numberLabel
        self.shortTitle = shortTitle
        self.topicTag = topicTag
        self.status = status
        self.note = note
    }
}

public struct TutorialGuideOutlineResponse: Codable, Sendable {
    public let outline: TutorialGuideOutline
}

public struct TutorialProgressUpdateResponse: Codable, Sendable {
    public let report: WhitePaperReport
    public let variant: TutorialVariant
    public let problemProgress: [String: TutorialProblemProgressEntry]
}

public struct TutorialCoachResult: Codable, Sendable {
    public let problemId: String
    public let numberLabel: String
    public let mode: String
    public let verdict: String
    public let headline: String
    public let whatWentWell: String
    public let spotOfDivergence: String?
    public let guidance: String
    public let nextCoachingQuestion: String
    public let renderedHtml: String
}

public struct TutorialCoachResponse: Codable, Sendable {
    public let result: TutorialCoachResult
}

public struct ParallaxStoryGenerateResponse: Codable, Sendable {
    public let report: WhitePaperReport
    public let status: String
    public let variantId: String?
    public let cached: Bool?

    public init(
        report: WhitePaperReport,
        status: String,
        variantId: String? = nil,
        cached: Bool? = nil
    ) {
        self.report = report
        self.status = status
        self.variantId = variantId
        self.cached = cached
    }
}

// MARK: - Unified Project Knowledge & Peer-Artifact Studio Hub (v2.8.0)

public enum ProjectOriginKind: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case webResearch = "web_research"
    case userSources = "user_sources"
    case hybrid = "hybrid"

    public var id: String { rawValue }

    public var displayBadge: String {
        switch self {
        case .webResearch: return "WEB RESEARCH"
        case .userSources: return "USER SOURCES ONLY"
        case .hybrid: return "RESEARCH + SOURCES"
        }
    }
}

public enum WhitePaperLengthPreset: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case brief = "brief"
    case comprehensive = "comprehensive"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .brief: return "Executive Brief"
        case .comprehensive: return "Comprehensive"
        }
    }

    public var detailLabel: String {
        switch self {
        case .brief: return "~1.5K words"
        case .comprehensive: return "~3.5K–4.5K words"
        }
    }
}

public struct WhitePaperVariant: Codable, Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let abstract: String
    public let style: String
    public let editorialVoice: String?
    public let visualThemeId: String
    public let visualThemeName: String
    public let lengthPreset: String?
    public let wordCount: Int
    public let estimatedReadMinutes: Int
    public let markdownAssetId: String?
    public let createdAt: String

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        abstract: String = "",
        style: String = ReportStyle.editorial.rawValue,
        editorialVoice: String? = nil,
        visualThemeId: String = "editorial_magazine",
        visualThemeName: String = "Editorial Magazine",
        lengthPreset: String? = nil,
        wordCount: Int = 0,
        estimatedReadMinutes: Int = 1,
        markdownAssetId: String? = nil,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.abstract = abstract
        self.style = style
        self.editorialVoice = editorialVoice
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.lengthPreset = lengthPreset
        self.wordCount = wordCount
        self.estimatedReadMinutes = estimatedReadMinutes
        self.markdownAssetId = markdownAssetId
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, abstract, style, editorialVoice
        case visualThemeId, visualThemeName, lengthPreset
        case wordCount, estimatedReadMinutes, markdownAssetId, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        let rawId = (try? c.decodeIfPresent(String.self, forKey: .id))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawId, !rawId.isEmpty {
            self.id = rawId
        } else {
            self.id = "wpv_\(UUID().uuidString.prefix(10).lowercased())"
        }

        let rawTitle = (try? c.decodeIfPresent(String.self, forKey: .title))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawTitle, !rawTitle.isEmpty {
            self.title = rawTitle
        } else {
            self.title = "White Paper"
        }

        self.subtitle = try? c.decodeIfPresent(String.self, forKey: .subtitle)
        self.abstract = (try? c.decodeIfPresent(String.self, forKey: .abstract)) ?? ""

        let rawStyle = (try? c.decodeIfPresent(String.self, forKey: .style))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedStyleStr: String
        if let rawStyle, !rawStyle.isEmpty {
            resolvedStyleStr = rawStyle
        } else {
            resolvedStyleStr = ReportStyle.editorial.rawValue
        }
        self.style = resolvedStyleStr

        self.editorialVoice = try? c.decodeIfPresent(String.self, forKey: .editorialVoice)

        let fallbackReportStyle = ReportStyle(rawValue: resolvedStyleStr) ?? .editorial
        let rawThemeId = (try? c.decodeIfPresent(String.self, forKey: .visualThemeId))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTheme = VisualThemePreset.resolve(rawThemeId, fallbackStyle: fallbackReportStyle)
        if let rawThemeId, !rawThemeId.isEmpty {
            self.visualThemeId = rawThemeId
        } else {
            self.visualThemeId = resolvedTheme.id
        }

        let rawThemeName = (try? c.decodeIfPresent(String.self, forKey: .visualThemeName))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawThemeName, !rawThemeName.isEmpty {
            self.visualThemeName = rawThemeName
        } else {
            self.visualThemeName = resolvedTheme.name
        }

        self.lengthPreset = try? c.decodeIfPresent(String.self, forKey: .lengthPreset)

        let decodedWords: Int
        if let wInt = try? c.decodeIfPresent(Int.self, forKey: .wordCount) {
            decodedWords = max(0, wInt)
        } else if let wDouble = try? c.decodeIfPresent(Double.self, forKey: .wordCount) {
            decodedWords = max(0, Int(wDouble.rounded()))
        } else {
            decodedWords = 0
        }
        self.wordCount = decodedWords

        if let mInt = try? c.decodeIfPresent(Int.self, forKey: .estimatedReadMinutes) {
            self.estimatedReadMinutes = max(0, mInt)
        } else if let mDouble = try? c.decodeIfPresent(Double.self, forKey: .estimatedReadMinutes) {
            self.estimatedReadMinutes = max(0, Int(mDouble.rounded()))
        } else {
            self.estimatedReadMinutes = decodedWords > 0 ? max(1, Int((Double(decodedWords) / 220.0).rounded())) : 1
        }

        self.markdownAssetId = try? c.decodeIfPresent(String.self, forKey: .markdownAssetId)

        let rawCreated = (try? c.decodeIfPresent(String.self, forKey: .createdAt))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawCreated, !rawCreated.isEmpty {
            self.createdAt = rawCreated
        } else {
            self.createdAt = DateFormatting.isoString()
        }
    }

    public var visualTheme: VisualThemePreset {
        let fallbackStyle = ReportStyle(rawValue: style) ?? .editorial
        return VisualThemePreset.resolve(visualThemeId, fallbackStyle: fallbackStyle)
    }
}

public enum PeerArtifactKind: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case whitePaper = "whitepaper"
    case tutorial = "tutorial"
    case studyDeck = "study_deck"
    case interactiveExplainer = "interactive_explainer"
    case knowledgeMap = "knowledge_map"
    case practiceExam = "practice_exam"
    case decisionMatrix = "decision_matrix"
    case video = "video"
    case parallaxStory = "parallax_story"
    case audio = "audio"
    case infographic = "infographic"
    case slides = "slides"
    case googleDoc = "google_doc"
    case googleSheet = "google_sheet"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .whitePaper: return "White Paper"
        case .tutorial: return "Tutorial"
        case .studyDeck: return "Study Deck"
        case .interactiveExplainer: return "Interactive Explainer"
        case .knowledgeMap: return "Knowledge Map"
        case .practiceExam: return "Practice Exam"
        case .decisionMatrix: return "Decision Matrix"
        case .video: return "Video"
        case .parallaxStory: return "2.5D Story"
        case .audio: return "Audio"
        case .infographic: return "4K Poster"
        case .slides: return "Slides"
        case .googleDoc: return "Google Doc"
        case .googleSheet: return "Google Sheet"
        }
    }

    public var shortLabel: String {
        switch self {
        case .whitePaper: return "Paper"
        case .tutorial: return "Tutorial"
        case .studyDeck: return "Cards"
        case .interactiveExplainer: return "Explainer"
        case .knowledgeMap: return "Map"
        case .practiceExam: return "Exam"
        case .decisionMatrix: return "Decision"
        case .video: return "Video"
        case .parallaxStory: return "2.5D Story"
        case .audio: return "Audio"
        case .infographic: return "4K"
        case .slides: return "Slides"
        case .googleDoc: return "Doc"
        case .googleSheet: return "Sheet"
        }
    }

    public var iconName: String {
        switch self {
        case .whitePaper: return "doc.richtext.fill"
        case .tutorial: return "graduationcap.fill"
        case .studyDeck: return "rectangle.on.rectangle.angled"
        case .interactiveExplainer: return "slider.horizontal.below.square.and.square.filled"
        case .knowledgeMap: return "point.3.connected.trianglepath.dotted"
        case .practiceExam: return "timer.square"
        case .decisionMatrix: return "scale.3d"
        case .video: return "play.rectangle.fill"
        case .parallaxStory: return "square.3.layers.3d.top.filled"
        case .audio: return "headphones"
        case .infographic: return "photo.artframe"
        case .slides: return "rectangle.stack.fill"
        case .googleDoc: return "doc.text.fill"
        case .googleSheet: return "tablecells.fill"
        }
    }

    public var summaryDescription: String {
        switch self {
        case .whitePaper: return "Long-form illustrated report with citations & themes"
        case .tutorial: return "Step-by-step worked solutions, exact graphs & coaching PDF"
        case .studyDeck: return "Spaced-repetition flashcards, cloze & active-recall quiz deck"
        case .interactiveExplainer: return "Live HTML model with sliders, switches & reactive SVG charts"
        case .knowledgeMap: return "Interactive concept graph, prerequisites & live mastery heatmap"
        case .practiceExam: return "Timed mock exam with auto-graded diagnostics & printable packet"
        case .decisionMatrix: return "Weighted option scoring, sensitivity flip analysis & 1-page decision memo"
        case .video: return "Narrated explainer, 2.5D parallax, or Veo cinematic MP4"
        case .parallaxStory: return "Interactive multi-plane 2.5D scroll story"
        case .audio: return "Audiobook, two-host podcast or immersive show"
        case .infographic: return "4K publication-grade visual poster & chart board"
        case .slides: return "Executive Google Slides deck with speaker notes"
        case .googleDoc: return "Formatted Google Doc with embedded figures in Drive"
        case .googleSheet: return "Structured multi-tab Google Sheet with live formulas"
        }
    }
}

public enum KnowledgeMapMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case conceptPrerequisite = "concept_prerequisite"
    case causalArgument = "causal_argument"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .conceptPrerequisite: return "Prerequisite Graph"
        case .causalArgument: return "Causal & Argument Map"
        }
    }

    public var shortName: String {
        switch self {
        case .conceptPrerequisite: return "Prerequisites"
        case .causalArgument: return "Causal Map"
        }
    }

    public var subtitle: String {
        switch self {
        case .conceptPrerequisite: return "Layered study roadmap with live mastery heatmap"
        case .causalArgument: return "Claims, causes, supporting evidence & counter-arguments"
        }
    }
}

public enum WhitePaperKnowledgeMapStatus: String, Codable, Sendable {
    case queued
    case extracting
    case layout
    case rendering
    case completed
    case failed

    public var isActive: Bool {
        switch self {
        case .queued, .extracting, .layout, .rendering: return true
        case .completed, .failed: return false
        }
    }
}

public struct KnowledgeMapVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var mode: String
    public var style: String
    public var visualThemeId: String
    public var visualThemeName: String
    public var nodeCount: Int
    public var edgeCount: Int
    public var clusterCount: Int
    public var specAssetId: String
    public var svgAssetId: String
    public var htmlAssetId: String
    public var thumbnailAssetId: String?
    public var createdAt: String
    public var updatedAt: String

    public var parsedMode: KnowledgeMapMode {
        KnowledgeMapMode(rawValue: mode) ?? .conceptPrerequisite
    }

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        mode: String = "concept_prerequisite",
        style: String = "editorial",
        visualThemeId: String = "executive_summary",
        visualThemeName: String = "Executive Summary",
        nodeCount: Int = 10,
        edgeCount: Int = 12,
        clusterCount: Int = 3,
        specAssetId: String = "",
        svgAssetId: String = "",
        htmlAssetId: String = "",
        thumbnailAssetId: String? = nil,
        createdAt: String = DateFormatting.isoString(),
        updatedAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.mode = mode
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.nodeCount = nodeCount
        self.edgeCount = edgeCount
        self.clusterCount = clusterCount
        self.specAssetId = specAssetId
        self.svgAssetId = svgAssetId
        self.htmlAssetId = htmlAssetId
        self.thumbnailAssetId = thumbnailAssetId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct KnowledgeMapNodeMastery: Codable, Hashable, Sendable {
    public var nodeId: String
    public var status: String
    public var lapseCount: Int
    public var masteryScore: Int
}

public struct KnowledgeMapMasteryResponse: Codable, Hashable, Sendable {
    public var variantId: String
    public var mastery: [KnowledgeMapNodeMastery]
}

public enum PracticeExamMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case quiz
    case midterm
    case final
    case clinicalPractical = "clinical_practical"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .quiz: return "Timed Quiz"
        case .midterm: return "Midterm Exam"
        case .final: return "Final Exam"
        case .clinicalPractical: return "Clinical Practical"
        }
    }

    public var shortName: String {
        switch self {
        case .quiz: return "Quiz"
        case .midterm: return "Midterm"
        case .final: return "Final"
        case .clinicalPractical: return "Practical"
        }
    }

    public var defaultMinutes: Int {
        switch self {
        case .quiz: return 15
        case .midterm: return 45
        case .final: return 90
        case .clinicalPractical: return 30
        }
    }

    public var defaultQuestionCount: Int {
        switch self {
        case .quiz: return 8
        case .midterm: return 12
        case .final: return 18
        case .clinicalPractical: return 10
        }
    }
}

public enum PracticeExamQuestionKind: String, Codable, Hashable, Sendable {
    case mcq
    case numericSymbolic = "numeric_symbolic"
    case balancedEquation = "balanced_equation"
    case shortAnswer = "short_answer"
    case freeResponseInk = "free_response_ink"
    case clinicalVignette = "clinical_vignette"
}

public enum WhitePaperPracticeExamStatus: String, Codable, Sendable {
    case queued
    case authoring
    case rendering
    case completed
    case failed

    public var isActive: Bool {
        switch self {
        case .queued, .authoring, .rendering: return true
        case .completed, .failed: return false
        }
    }
}

public struct PracticeExamVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var mode: String
    public var subject: String
    public var style: String
    public var visualThemeId: String
    public var visualThemeName: String
    public var questionCount: Int
    public var timeLimitMinutes: Int
    public var totalPoints: Int
    public var passingPercent: Int
    public var attemptCount: Int
    public var lastScorePercent: Int?
    public var bestScorePercent: Int?
    public var specAssetId: String
    public var packetAssetId: String
    public var answerKeyAssetId: String
    public var htmlAssetId: String
    public var thumbnailAssetId: String?
    public var attemptsAssetId: String?
    public var createdAt: String
    public var updatedAt: String

    public var parsedMode: PracticeExamMode {
        PracticeExamMode(rawValue: mode) ?? .midterm
    }

    public var parsedSubject: TutorialSubject {
        TutorialSubject(rawValue: subject.lowercased()) ?? .stem
    }

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        mode: String = "midterm",
        subject: String = "stem",
        style: String = "academic",
        visualThemeId: String = "editorial_magazine",
        visualThemeName: String = "Editorial Magazine",
        questionCount: Int = 12,
        timeLimitMinutes: Int = 45,
        totalPoints: Int = 120,
        passingPercent: Int = 75,
        attemptCount: Int = 0,
        lastScorePercent: Int? = nil,
        bestScorePercent: Int? = nil,
        specAssetId: String = "",
        packetAssetId: String = "",
        answerKeyAssetId: String = "",
        htmlAssetId: String = "",
        thumbnailAssetId: String? = nil,
        attemptsAssetId: String? = nil,
        createdAt: String = DateFormatting.isoString(),
        updatedAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.mode = mode
        self.subject = subject
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.questionCount = questionCount
        self.timeLimitMinutes = timeLimitMinutes
        self.totalPoints = totalPoints
        self.passingPercent = passingPercent
        self.attemptCount = attemptCount
        self.lastScorePercent = lastScorePercent
        self.bestScorePercent = bestScorePercent
        self.specAssetId = specAssetId
        self.packetAssetId = packetAssetId
        self.answerKeyAssetId = answerKeyAssetId
        self.htmlAssetId = htmlAssetId
        self.thumbnailAssetId = thumbnailAssetId
        self.attemptsAssetId = attemptsAssetId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct PracticeExamQuestion: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var number: Int
    public var kind: PracticeExamQuestionKind
    public var topic: String
    public var points: Int
    public var prompt: String
    public var promptLatex: String?
    public var choices: [String]?
    public var correctChoiceIndex: Int?
    public var expectedNumeric: Double?
    public var tolerance: Double?
    public var requiredSigFigs: Int?
    public var unit: String?
    public var expectedEquation: String?
    public var requireReducedCoefficients: Bool?
    public var rubricKeywords: [String]?
    public var modelAnswer: String
    public var explanation: String
    public var commonTrap: String?
    public var sourceRef: String?
}

public struct PracticeExamSpec: Codable, Hashable, Sendable {
    public var title: String
    public var subtitle: String
    public var mode: String
    public var subject: String
    public var timeLimitMinutes: Int
    public var totalPoints: Int
    public var passingPercent: Int
    public var instructions: String
    public var questions: [PracticeExamQuestion]
}

public struct PracticeExamAttemptAnswer: Codable, Hashable, Sendable {
    public var questionId: String
    public var selectedChoiceIndex: Int?
    public var textAnswer: String?
    public var inkImageBase64: String?
    public var flagged: Bool?
    public var secondsSpent: Int?

    public init(
        questionId: String,
        selectedChoiceIndex: Int? = nil,
        textAnswer: String? = nil,
        inkImageBase64: String? = nil,
        flagged: Bool? = nil,
        secondsSpent: Int? = nil
    ) {
        self.questionId = questionId
        self.selectedChoiceIndex = selectedChoiceIndex
        self.textAnswer = textAnswer
        self.inkImageBase64 = inkImageBase64
        self.flagged = flagged
        self.secondsSpent = secondsSpent
    }
}

public struct PracticeExamQuestionGrade: Codable, Hashable, Sendable, Identifiable {
    public var id: String { questionId }
    public var questionId: String
    public var number: Int
    public var topic: String
    public var kind: String
    public var pointsEarned: Int
    public var pointsPossible: Int
    public var correct: Bool
    public var errorCategory: String?
    public var feedback: String
    public var modelAnswer: String
    public var explanation: String
}

public struct PracticeExamTopicBreakdown: Codable, Hashable, Sendable, Identifiable {
    public var id: String { topic }
    public var topic: String
    public var earned: Int
    public var possible: Int
    public var percent: Int
}

public struct PracticeExamAttemptResult: Codable, Hashable, Sendable, Identifiable {
    public var id: String { attemptId }
    public var attemptId: String
    public var variantId: String
    public var submittedAt: String
    public var elapsedSeconds: Int
    public var scorePoints: Int
    public var totalPoints: Int
    public var scorePercent: Int
    public var passed: Bool
    public var questionGrades: [PracticeExamQuestionGrade]
    public var topicBreakdown: [PracticeExamTopicBreakdown]
    public var errorBreakdown: [String: Int]
    public var weakTopics: [String]
    public var summaryFeedback: String
}

public struct PracticeExamPayloadResponse: Codable, Hashable, Sendable {
    public var variant: PracticeExamVariant
    public var spec: PracticeExamSpec
    public var attempts: [PracticeExamAttemptResult]
}

public struct PracticeExamSubmitResponse: Codable, Hashable, Sendable {
    public var ok: Bool
    public var result: PracticeExamAttemptResult
    public var variant: PracticeExamVariant
    public var report: WhitePaperReport?
}

public struct PracticeExamRemediateResponse: Codable, Hashable, Sendable {
    public var ok: Bool
    public var target: String
    public var weakTopics: [String]
}

public enum WhitePaperDecisionMatrixStatus: String, Codable, Sendable {
    case queued
    case analyzing
    case rendering
    case completed
    case failed

    public var isActive: Bool {
        switch self {
        case .queued, .analyzing, .rendering: return true
        case .completed, .failed: return false
        }
    }
}

public struct DecisionMatrixVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var decisionQuestion: String
    public var style: String
    public var visualThemeId: String
    public var visualThemeName: String
    public var optionCount: Int
    public var criterionCount: Int
    public var winnerName: String?
    public var specAssetId: String
    public var memoAssetId: String
    public var htmlAssetId: String
    public var thumbnailAssetId: String?
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        decisionQuestion: String = "",
        style: String = "consulting",
        visualThemeId: String = "executive_summary",
        visualThemeName: String = "Executive Summary",
        optionCount: Int = 3,
        criterionCount: Int = 4,
        winnerName: String? = nil,
        specAssetId: String = "",
        memoAssetId: String = "",
        htmlAssetId: String = "",
        thumbnailAssetId: String? = nil,
        createdAt: String = DateFormatting.isoString(),
        updatedAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.decisionQuestion = decisionQuestion
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.optionCount = optionCount
        self.criterionCount = criterionCount
        self.winnerName = winnerName
        self.specAssetId = specAssetId
        self.memoAssetId = memoAssetId
        self.htmlAssetId = htmlAssetId
        self.thumbnailAssetId = thumbnailAssetId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct DecisionOption: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var tagline: String
    public var summary: String
    public var pros: [String]
    public var cons: [String]
}

public struct DecisionCriterion: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var weight: Double
    public var direction: String
    public var description: String?
    public var isDealbreaker: Bool?
}

public struct DecisionCell: Codable, Hashable, Sendable {
    public var optionId: String
    public var criterionId: String
    public var score: Double
    public var displayValue: String
    public var note: String
    public var sourceRef: String?
    public var confidence: String
    public var passed: Bool?
}

public struct DecisionMatrixSpec: Codable, Hashable, Sendable {
    public var title: String
    public var subtitle: String
    public var decisionQuestion: String
    public var executiveSummary: String
    public var options: [DecisionOption]
    public var criteria: [DecisionCriterion]
    public var cells: [DecisionCell]
    public var dealbreakers: [String]
    public var unknowns: [String]
    public var recommendedActions: [String]
}

public struct RankedDecisionOption: Codable, Hashable, Sendable, Identifiable {
    public var id: String { optionId }
    public var optionId: String
    public var name: String
    public var rank: Int
    public var weightedScore: Double
    public var disqualified: Bool
    public var disqualifiedBy: [String]
}

public struct DecisionSensitivityFlip: Codable, Hashable, Sendable {
    public var criterionId: String
    public var criterionName: String
    public var currentWeightPct: Int
    public var requiredWeightPct: Int
    public var deltaPct: Int
    public var challengerOptionId: String
    public var challengerName: String
    public var explanation: String
}

public struct DecisionMatrixEvaluation: Codable, Hashable, Sendable {
    public var ranked: [RankedDecisionOption]
    public var winnerId: String?
    public var winnerName: String?
    public var runnerUpMargin: Double
    public var topFlip: DecisionSensitivityFlip?
}

public struct DecisionMatrixPayloadResponse: Codable, Hashable, Sendable {
    public var variant: DecisionMatrixVariant
    public var spec: DecisionMatrixSpec
    public var evaluation: DecisionMatrixEvaluation
}

public struct DecisionMatrixCommitResponse: Codable, Hashable, Sendable {
    public var ok: Bool
    public var createdCount: Int
    public var items: [ActionItem]
}

public struct UnifiedArtifactDescriptor: Codable, Identifiable, Sendable, Hashable {
    public let id: String
    public let reportId: String
    public let actionItemId: String
    public let projectTitle: String
    public let kind: PeerArtifactKind
    public let variantId: String
    public let title: String
    public let subtitle: String
    public let badge: String
    public let visualThemeId: String?
    public let thumbnailAssetId: String?
    public let externalURL: String?
    public let createdAt: String

    public init(
        id: String,
        reportId: String,
        actionItemId: String,
        projectTitle: String,
        kind: PeerArtifactKind,
        variantId: String,
        title: String,
        subtitle: String = "",
        badge: String = "",
        visualThemeId: String? = nil,
        thumbnailAssetId: String? = nil,
        externalURL: String? = nil,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.reportId = reportId
        self.actionItemId = actionItemId
        self.projectTitle = projectTitle
        self.kind = kind
        self.variantId = variantId
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.visualThemeId = visualThemeId
        self.thumbnailAssetId = thumbnailAssetId
        self.externalURL = externalURL
        self.createdAt = createdAt
    }

    public static func makeId(reportId: String, kind: PeerArtifactKind, variantId: String) -> String {
        "\(reportId)::\(kind.rawValue)::\(variantId)"
    }

    public static func sortedByDate(
        _ artifacts: [UnifiedArtifactDescriptor],
        order: ArtifactDateSortOrder = .newestFirst
    ) -> [UnifiedArtifactDescriptor] {
        let keyed = artifacts.map { descriptor in
            (
                descriptor: descriptor,
                parsedDate: DateFormatting.parseISO(descriptor.createdAt)
            )
        }
        return keyed.sorted { lhs, rhs in
            let ascending = (order == .oldestFirst)
            switch (lhs.parsedDate, rhs.parsedDate) {
            case let (lDate?, rDate?) where lDate != rDate:
                return ascending ? (lDate < rDate) : (lDate > rDate)
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                if lhs.descriptor.createdAt != rhs.descriptor.createdAt {
                    return ascending
                        ? (lhs.descriptor.createdAt < rhs.descriptor.createdAt)
                        : (lhs.descriptor.createdAt > rhs.descriptor.createdAt)
                }
                return lhs.descriptor.id < rhs.descriptor.id
            }
        }.map(\.descriptor)
    }
}

public enum ArtifactViewLayoutMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case grid
    case list

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .grid: return "Grid"
        case .list: return "List"
        }
    }

    public var iconName: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

public enum ArtifactDateSortOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case newestFirst = "newest"
    case oldestFirst = "oldest"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .newestFirst: return "Newest first"
        case .oldestFirst: return "Oldest first"
        }
    }

    public var shortLabel: String {
        switch self {
        case .newestFirst: return "Newest"
        case .oldestFirst: return "Oldest"
        }
    }
}

public struct WhitePaperVariantGenerateResponse: Codable, Sendable {
    public let report: WhitePaperReport
    public let status: String
    public let variantId: String?
    public let cached: Bool?

    public init(
        report: WhitePaperReport,
        status: String,
        variantId: String? = nil,
        cached: Bool? = nil
    ) {
        self.report = report
        self.status = status
        self.variantId = variantId
        self.cached = cached
    }
}

public struct WhitePaperVariantContentResponse: Codable, Sendable {
    public let variant: WhitePaperVariant
    public let markdown: String
    public let html: String?

    public init(
        variant: WhitePaperVariant,
        markdown: String,
        html: String? = nil
    ) {
        self.variant = variant
        self.markdown = markdown
        self.html = html
    }
}

public struct EnrichProjectResponse: Codable, Sendable {
    public let report: WhitePaperReport
    public let status: String

    public init(
        report: WhitePaperReport,
        status: String
    ) {
        self.report = report
        self.status = status
    }
}

public enum VideoAspectRatio: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case landscape
    case portrait

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .landscape: return "Landscape 16:9"
        case .portrait: return "Portrait 9:16"
        }
    }

    public var shortName: String {
        switch self {
        case .landscape: return "16:9"
        case .portrait: return "9:16"
        }
    }

    public var iconName: String {
        switch self {
        case .landscape: return "rectangle.fill"
        case .portrait: return "rectangle.portrait.fill"
        }
    }

    public var aspectRatio: Double {
        switch self {
        case .landscape: return 16.0 / 9.0
        case .portrait: return 9.0 / 16.0
        }
    }
}

public enum VideoNarrationFormat: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case twoHost = "two_host"
    case narrator

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .twoHost: return "2-Host Dialogue"
        case .narrator: return "Single Narrator"
        }
    }

    public var shortName: String {
        switch self {
        case .twoHost: return "2-Host"
        case .narrator: return "Narrator"
        }
    }

    public var iconName: String {
        switch self {
        case .twoHost: return "person.2.wave.2"
        case .narrator: return "person.wave.2"
        }
    }
}

public enum WhitePaperVideoStatus: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case queued
    case researching
    case scripting
    case illustrating
    case narrating
    case rendering
    case completed
    case failed

    public var id: String { rawValue }

    public var isInProgress: Bool {
        switch self {
        case .queued, .researching, .scripting, .illustrating, .narrating, .rendering:
            return true
        case .completed, .failed:
            return false
        }
    }
}

public enum AudioProductionFormat: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case audiobook
    case podcast
    case immersive

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .audiobook: return "Audiobook"
        case .podcast: return "2-Host Podcast"
        case .immersive: return "Immersive Podcast"
        }
    }

    public var shortName: String {
        switch self {
        case .audiobook: return "Audiobook"
        case .podcast: return "Podcast"
        case .immersive: return "Immersive"
        }
    }

    public var iconName: String {
        switch self {
        case .audiobook: return "waveform.circle.fill"
        case .podcast: return "person.2.wave.2.fill"
        case .immersive: return "waveform.and.mic"
        }
    }
}

public enum PodcastStyle: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case conversational
    case educational
    case interview
    case storytelling
    case debate
    case newscast

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .conversational: return "Conversational"
        case .educational: return "Educational"
        case .interview: return "Interview"
        case .storytelling: return "Storytelling"
        case .debate: return "Debate"
        case .newscast: return "Newscast"
        }
    }
}

public enum SlideCritiquePreset: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case counterNarrative = "counter_narrative"
    case throughline
    case beliefShift = "belief_shift"
    case coldOpen = "cold_open"
    case timing

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .counterNarrative: return "Stress-Test Objections"
        case .throughline: return "Throughline Check"
        case .beliefShift: return "Belief-Shift Map"
        case .coldOpen: return "Sharper Cold Open"
        case .timing: return "Speaking Timing"
        }
    }

    public var iconName: String {
        switch self {
        case .counterNarrative: return "shield.lefthalf.filled"
        case .throughline: return "point.topleft.down.to.point.bottomright.curvepath.fill"
        case .beliefShift: return "arrow.triangle.swap"
        case .coldOpen: return "bolt.horizontal.fill"
        case .timing: return "stopwatch.fill"
        }
    }

    public var refinementPrompt: String {
        switch self {
        case .counterNarrative:
            return "Stress-test this deck from the perspective of a skeptical audience member: sharpen weak claims, surface the biggest objection and rebut it with grounded evidence from the research, and tighten speaker notes to handle tough Q&A."
        case .throughline:
            return "Audit the narrative throughline from Slide 1 to the closing slide: eliminate any filler or tangent slides ('narrative deserts'), sharpen every slide headline so reading headlines alone tells the complete story, and improve transitions."
        case .beliefShift:
            return "Strengthen the persuasion arc: make the opening status-quo tension unmistakable, clarify the turning point, quantify the stakes, and end with concrete, memorable next steps tailored to the audience."
        case .coldOpen:
            return "Upgrade the opening two slides with a sharper cold open — lead with a surprising grounded fact or concrete tension instead of generic agenda framing, and ensure the opening speaker notes hook the room in 20 seconds."
        case .timing:
            return "Tighten word counts across every dense slide for crisp 45–60 second delivery per slide, move secondary nuances cleanly into speakerNotes, and add clear pacing cues."
        }
    }
}

public enum RequestedArtifactKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case research
    case whitepaper
    case slides
    case sheet
    case infographic
    case video
    case parallaxStory = "parallax_story"
    case tutorial
    case studyDeck = "study_deck"
    case interactiveExplainer = "interactive_explainer"
    case knowledgeMap = "knowledge_map"
    case practiceExam = "practice_exam"
    case decisionMatrix = "decision_matrix"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .research: return "Research Brief"
        case .whitepaper: return "White Paper"
        case .slides: return "Google Slides"
        case .sheet: return "Google Sheet"
        case .infographic: return "Infographic"
        case .video: return "Video Overview"
        case .parallaxStory: return "Interactive Story"
        case .tutorial: return "Tutorial Guide"
        case .studyDeck: return "Study Deck"
        case .interactiveExplainer: return "Interactive Explainer"
        case .knowledgeMap: return "Knowledge Map"
        case .practiceExam: return "Practice Exam"
        case .decisionMatrix: return "Decision Matrix"
        }
    }

    public var shortLabel: String {
        switch self {
        case .research: return "Research"
        case .whitepaper: return "Paper"
        case .slides: return "Slides"
        case .sheet: return "Sheet"
        case .infographic: return "Infographic"
        case .video: return "Video"
        case .parallaxStory: return "Story"
        case .tutorial: return "Tutorial"
        case .studyDeck: return "Cards"
        case .interactiveExplainer: return "Explainer"
        case .knowledgeMap: return "Map"
        case .practiceExam: return "Exam"
        case .decisionMatrix: return "Decision"
        }
    }

    public var iconName: String {
        switch self {
        case .research: return "magnifyingglass"
        case .whitepaper: return "doc.richtext"
        case .slides: return "rectangle.stack.fill"
        case .sheet: return "tablecells.fill"
        case .infographic: return "rectangle.3.group.fill"
        case .video: return "film.stack"
        case .parallaxStory: return "square.3.layers.3d.top.filled"
        case .tutorial: return "graduationcap.fill"
        case .studyDeck: return "rectangle.on.rectangle.angled"
        case .interactiveExplainer: return "slider.horizontal.below.square.and.square.filled"
        case .knowledgeMap: return "point.3.connected.trianglepath.dotted"
        case .practiceExam: return "timer.square"
        case .decisionMatrix: return "scale.3d"
        }
    }
}

public struct ReminderListDescriptor: Codable, Hashable, Sendable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public enum LiveSyncEvent: Sendable {
    case connected(userId: String)
    case actionUpsert(ActionItem)
    case actionDelete(itemId: String)
    case reportUpdate(WhitePaperReport)
    case sessionUpsert(MeekerSession)
    case sessionDelete(sessionId: String)
    case preferencesUpdate(UserPreferences)
}

public enum SlideDeckMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case strategy
    case executive
    case keynote
    case technical

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .strategy: return "Strategy Deck"
        case .executive: return "Executive Brief"
        case .keynote: return "Keynote Visual"
        case .technical: return "Technical Deep-Dive"
        }
    }

    public var shortName: String {
        switch self {
        case .strategy: return "Strategy"
        case .executive: return "Executive"
        case .keynote: return "Keynote"
        case .technical: return "Technical"
        }
    }

    public var slideRangeLabel: String {
        switch self {
        case .strategy: return "11–13 slides · SCQA"
        case .executive: return "8–10 slides · Boardroom"
        case .keynote: return "10–12 slides · Visual"
        case .technical: return "11–13 slides · Systems"
        }
    }

    public var iconName: String {
        switch self {
        case .strategy: return "rectangle.3.group.fill"
        case .executive: return "briefcase.fill"
        case .keynote: return "sparkles.tv.fill"
        case .technical: return "cpu.fill"
        }
    }
}

public struct WhitePaperMetric: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(label)-\(value)" }
    public var label: String
    public var value: String
    public var note: String?

    public init(label: String, value: String, note: String? = nil) {
        self.label = label
        self.value = value
        self.note = note
    }
}

public struct WhitePaperAsset: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: WhitePaperAssetKind
    public var figureNumber: Int?
    public var title: String
    public var caption: String
    public var sourceNote: String?
    public var fileName: String
    public var mimeType: String
    public var width: Int?
    public var height: Int?
    public var prompt: String?
    public var model: String?
    public var byteSize: Int?
    public var qa: VisualQaSummary?
    public var createdAt: String

    public init(
        id: String,
        kind: WhitePaperAssetKind,
        figureNumber: Int? = nil,
        title: String,
        caption: String,
        sourceNote: String? = nil,
        fileName: String,
        mimeType: String,
        width: Int? = nil,
        height: Int? = nil,
        prompt: String? = nil,
        model: String? = nil,
        byteSize: Int? = nil,
        qa: VisualQaSummary? = nil,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.kind = kind
        self.figureNumber = figureNumber
        self.title = title
        self.caption = caption
        self.sourceNote = sourceNote
        self.fileName = fileName
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.prompt = prompt
        self.model = model
        self.byteSize = byteSize
        self.qa = qa
        self.createdAt = createdAt
    }

    public var isSVG: Bool {
        mimeType.lowercased().contains("svg") || fileName.lowercased().hasSuffix(".svg")
    }
}

public enum InfographicRenderMode: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case hybridVector = "hybrid_vector"
    case illustrated = "illustrated"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .hybridVector: "Hybrid Vector"
        case .illustrated: "4K Illustrated"
        }
    }
    public var tagline: String {
        switch self {
        case .hybridVector: "Crisp selectable text & copy edit"
        case .illustrated: "Full-bleed AI poster artwork"
        }
    }
}

public enum InfographicFormat: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case portrait = "portrait"
    case landscape = "landscape"
    case carousel = "carousel"
    case printSheet = "print_sheet"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .portrait: "Portrait"
        case .landscape: "Landscape"
        case .carousel: "Carousel"
        case .printSheet: "Print Sheet"
        }
    }
    public var ratioLabel: String {
        switch self {
        case .portrait: "3:4 Poster"
        case .landscape: "16:9 Wide"
        case .carousel: "4:5 Cards (5-8)"
        case .printSheet: "US Letter 1-Pager"
        }
    }
    public var iconName: String {
        switch self {
        case .portrait: "rectangle.portrait.fill"
        case .landscape: "rectangle.fill"
        case .carousel: "square.stack.3d.forward.dottedline"
        case .printSheet: "doc.plaintext.fill"
        }
    }
}

public struct InfographicSectionPlan: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(heading)::\(stat ?? "")" }
    public var heading: String
    public var stat: String?
    public var statLabel: String?
    public var bullets: [String]

    public init(heading: String, stat: String? = nil, statLabel: String? = nil, bullets: [String] = []) {
        self.heading = heading
        self.stat = stat
        self.statLabel = statLabel
        self.bullets = bullets
    }
}

public struct InfographicPlanPayload: Codable, Hashable, Sendable {
    public var title: String
    public var subtitle: String
    public var sections: [InfographicSectionPlan]
    public var footerSourceLine: String?

    public init(title: String, subtitle: String, sections: [InfographicSectionPlan], footerSourceLine: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.sections = sections
        self.footerSourceLine = footerSourceLine
    }
}

public struct InfographicVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var assetId: String
    public var orientation: InfographicOrientation
    public var format: InfographicFormat?
    public var renderMode: InfographicRenderMode?
    public var svgAssetId: String?
    public var carouselAssetIds: [String]?
    public var planAssetId: String?
    public var style: ReportStyle
    public var visualThemeId: String
    public var visualThemeName: String
    public var title: String
    public var caption: String?
    public var driveUrl: String?
    public var qa: VisualQaSummary?
    public var createdAt: String

    public init(
        id: String,
        assetId: String,
        orientation: InfographicOrientation = .portrait,
        format: InfographicFormat? = nil,
        renderMode: InfographicRenderMode? = nil,
        svgAssetId: String? = nil,
        carouselAssetIds: [String]? = nil,
        planAssetId: String? = nil,
        style: ReportStyle = .editorial,
        visualThemeId: String,
        visualThemeName: String,
        title: String,
        caption: String? = nil,
        driveUrl: String? = nil,
        qa: VisualQaSummary? = nil,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.assetId = assetId
        self.orientation = orientation
        self.format = format
        self.renderMode = renderMode
        self.svgAssetId = svgAssetId
        self.carouselAssetIds = carouselAssetIds
        self.planAssetId = planAssetId
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.title = title
        self.caption = caption
        self.driveUrl = driveUrl
        self.qa = qa
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, assetId, orientation, format, renderMode, svgAssetId, carouselAssetIds, planAssetId
        case style, visualThemeId, visualThemeName, title, caption, driveUrl, qa, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedAssetId = (try? c.decodeIfPresent(String.self, forKey: .assetId))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAssetId = (decodedAssetId?.isEmpty == false) ? decodedAssetId! : "infographic-main"
        let decodedId = (try? c.decodeIfPresent(String.self, forKey: .id))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = (decodedId?.isEmpty == false) ? decodedId! : resolvedAssetId
        self.assetId = resolvedAssetId
        self.orientation = (try? c.decodeIfPresent(InfographicOrientation.self, forKey: .orientation)) ?? .portrait
        self.format = try? c.decodeIfPresent(InfographicFormat.self, forKey: .format)
        self.renderMode = try? c.decodeIfPresent(InfographicRenderMode.self, forKey: .renderMode)
        self.svgAssetId = try? c.decodeIfPresent(String.self, forKey: .svgAssetId)
        self.carouselAssetIds = try? c.decodeIfPresent([String].self, forKey: .carouselAssetIds)
        self.planAssetId = try? c.decodeIfPresent(String.self, forKey: .planAssetId)
        let resolvedStyle = (try? c.decodeIfPresent(ReportStyle.self, forKey: .style)) ?? .editorial
        self.style = resolvedStyle
        let rawThemeId = (try? c.decodeIfPresent(String.self, forKey: .visualThemeId))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTheme = VisualThemePreset.resolve(rawThemeId, fallbackStyle: resolvedStyle)
        self.visualThemeId = (rawThemeId?.isEmpty == false) ? rawThemeId! : resolvedTheme.id
        let rawThemeName = (try? c.decodeIfPresent(String.self, forKey: .visualThemeName))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.visualThemeName = (rawThemeName?.isEmpty == false) ? rawThemeName! : resolvedTheme.name
        let rawTitle = (try? c.decodeIfPresent(String.self, forKey: .title))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = (rawTitle?.isEmpty == false) ? rawTitle! : "Infographic"
        self.caption = try? c.decodeIfPresent(String.self, forKey: .caption)
        self.driveUrl = try? c.decodeIfPresent(String.self, forKey: .driveUrl)
        self.qa = try? c.decodeIfPresent(VisualQaSummary.self, forKey: .qa)
        self.createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? DateFormatting.isoString()
    }

    public var effectiveFormat: InfographicFormat {
        format ?? (orientation == .landscape ? .landscape : .portrait)
    }

    public var isHybridVector: Bool {
        renderMode == .hybridVector || !(svgAssetId?.isEmpty ?? true)
    }

    public var isCarousel: Bool {
        effectiveFormat == .carousel && !(carouselAssetIds ?? []).isEmpty
    }

    public var visualTheme: VisualThemePreset {
        VisualThemePreset.resolve(visualThemeId, fallbackStyle: style)
    }
}

public struct SlidesVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var slidesId: String
    public var slidesUrl: String
    public var folderUrl: String?
    public var title: String
    public var style: ReportStyle
    public var visualThemeId: String
    public var visualThemeName: String
    public var deckMode: SlideDeckMode
    public var slideCount: Int?
    public var narrativeArcName: String?
    public var storyboardAssetId: String?
    public var htmlAssetId: String?
    public var handoutAssetId: String?
    public var pptxAssetId: String?
    public var thumbnailAssetId: String?
    public var syncedToGoogleSlides: Bool?
    public var qa: VisualQaSummary?
    public var createdAt: String

    public init(
        id: String,
        slidesId: String,
        slidesUrl: String = "",
        folderUrl: String? = nil,
        title: String,
        style: ReportStyle = .editorial,
        visualThemeId: String,
        visualThemeName: String,
        deckMode: SlideDeckMode = .strategy,
        slideCount: Int? = nil,
        narrativeArcName: String? = nil,
        storyboardAssetId: String? = nil,
        htmlAssetId: String? = nil,
        handoutAssetId: String? = nil,
        pptxAssetId: String? = nil,
        thumbnailAssetId: String? = nil,
        syncedToGoogleSlides: Bool? = nil,
        qa: VisualQaSummary? = nil,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.slidesId = slidesId
        self.slidesUrl = slidesUrl
        self.folderUrl = folderUrl
        self.title = title
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.deckMode = deckMode
        self.slideCount = slideCount
        self.narrativeArcName = narrativeArcName
        self.storyboardAssetId = storyboardAssetId
        self.htmlAssetId = htmlAssetId
        self.handoutAssetId = handoutAssetId
        self.pptxAssetId = pptxAssetId
        self.thumbnailAssetId = thumbnailAssetId
        self.syncedToGoogleSlides = syncedToGoogleSlides
        self.qa = qa
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, slidesId, slidesUrl, folderUrl, title, style, visualThemeId, visualThemeName, deckMode, slideCount, narrativeArcName
        case storyboardAssetId, htmlAssetId, handoutAssetId, pptxAssetId, thumbnailAssetId, syncedToGoogleSlides
        case qa, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedSlidesId = (try? c.decodeIfPresent(String.self, forKey: .slidesId))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let decodedId = (try? c.decodeIfPresent(String.self, forKey: .id))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = (decodedId?.isEmpty == false) ? decodedId! : (decodedSlidesId.isEmpty ? UUID().uuidString : decodedSlidesId)
        self.slidesId = decodedSlidesId
        self.slidesUrl = (try? c.decodeIfPresent(String.self, forKey: .slidesUrl)) ?? ""
        self.folderUrl = try? c.decodeIfPresent(String.self, forKey: .folderUrl)
        let rawTitle = (try? c.decodeIfPresent(String.self, forKey: .title))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = (rawTitle?.isEmpty == false) ? rawTitle! : "Presentation"
        let resolvedStyle = (try? c.decodeIfPresent(ReportStyle.self, forKey: .style)) ?? .editorial
        self.style = resolvedStyle
        let rawThemeId = (try? c.decodeIfPresent(String.self, forKey: .visualThemeId))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTheme = VisualThemePreset.resolve(rawThemeId, fallbackStyle: resolvedStyle)
        self.visualThemeId = (rawThemeId?.isEmpty == false) ? rawThemeId! : resolvedTheme.id
        let rawThemeName = (try? c.decodeIfPresent(String.self, forKey: .visualThemeName))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.visualThemeName = (rawThemeName?.isEmpty == false) ? rawThemeName! : resolvedTheme.name
        self.deckMode = (try? c.decodeIfPresent(SlideDeckMode.self, forKey: .deckMode)) ?? .strategy
        self.slideCount = try? c.decodeIfPresent(Int.self, forKey: .slideCount)
        self.narrativeArcName = try? c.decodeIfPresent(String.self, forKey: .narrativeArcName)
        self.storyboardAssetId = try? c.decodeIfPresent(String.self, forKey: .storyboardAssetId)
        self.htmlAssetId = try? c.decodeIfPresent(String.self, forKey: .htmlAssetId)
        self.handoutAssetId = try? c.decodeIfPresent(String.self, forKey: .handoutAssetId)
        self.pptxAssetId = try? c.decodeIfPresent(String.self, forKey: .pptxAssetId)
        self.thumbnailAssetId = try? c.decodeIfPresent(String.self, forKey: .thumbnailAssetId)
        self.syncedToGoogleSlides = try? c.decodeIfPresent(Bool.self, forKey: .syncedToGoogleSlides)
        self.qa = try? c.decodeIfPresent(VisualQaSummary.self, forKey: .qa)
        self.createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? DateFormatting.isoString()
    }

    public var visualTheme: VisualThemePreset {
        VisualThemePreset.resolve(visualThemeId, fallbackStyle: style)
    }

    public var hasNativeSlides: Bool {
        !(htmlAssetId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    public var isSyncedToGoogleSlides: Bool {
        syncedToGoogleSlides == true || !slidesUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct SheetVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var sheetId: String?
    public var sheetUrl: String?
    public var folderUrl: String?
    public var title: String
    public var style: ReportStyle
    public var visualThemeId: String?
    public var visualThemeName: String?
    public var tabCount: Int
    public var rowCount: Int
    public var specAssetId: String?
    public var xlsxAssetId: String?
    public var htmlAssetId: String?
    public var syncedToGoogleSheets: Bool?
    public var createdAt: String

    public init(
        id: String,
        sheetId: String? = nil,
        sheetUrl: String? = nil,
        folderUrl: String? = nil,
        title: String,
        style: ReportStyle = .editorial,
        visualThemeId: String? = nil,
        visualThemeName: String? = nil,
        tabCount: Int = 1,
        rowCount: Int = 0,
        specAssetId: String? = nil,
        xlsxAssetId: String? = nil,
        htmlAssetId: String? = nil,
        syncedToGoogleSheets: Bool? = nil,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.sheetId = sheetId
        self.sheetUrl = sheetUrl
        self.folderUrl = folderUrl
        self.title = title
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.tabCount = tabCount
        self.rowCount = rowCount
        self.specAssetId = specAssetId
        self.xlsxAssetId = xlsxAssetId
        self.htmlAssetId = htmlAssetId
        self.syncedToGoogleSheets = syncedToGoogleSheets
        self.createdAt = createdAt
    }

    public var isSyncedToGoogleSheets: Bool {
        if syncedToGoogleSheets == true { return true }
        if let u = sheetUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty { return true }
        return false
    }

    public var hasNativeWorkbook: Bool {
        if let spec = specAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !spec.isEmpty { return true }
        if let xlsx = xlsxAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !xlsx.isEmpty { return true }
        return false
    }
}

public enum SheetColumnKind: String, Codable, Hashable, Sendable {
    case text
    case number
    case currency
    case percent
    case date
    case url

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self))?.lowercased() ?? "text"
        self = SheetColumnKind(rawValue: raw) ?? .text
    }

    public var isNumeric: Bool {
        self == .number || self == .currency || self == .percent
    }
}

public struct SheetColumnSpec: Codable, Hashable, Sendable, Identifiable {
    public var id: String { header }
    public var header: String
    public var kind: SheetColumnKind
    public var widthPx: Int?
    public var summaryOp: String?

    public init(header: String, kind: SheetColumnKind = .text, widthPx: Int? = nil, summaryOp: String? = nil) {
        self.header = header
        self.kind = kind
        self.widthPx = widthPx
        self.summaryOp = summaryOp
    }
}

public enum WorkbookCellValue: Codable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else {
            self = .null
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        }
    }

    public var stringValue: String {
        switch self {
        case .string(let s): return s
        case .number(let n): return n.truncatingRemainder(dividingBy: 1) == 0 ? String(Int64(n)) : String(n)
        case .bool(let b): return b ? "Yes" : "No"
        case .null: return ""
        }
    }

    public func numericValue(for kind: SheetColumnKind) -> Double? {
        switch self {
        case .number(let n):
            return n.isFinite ? n : nil
        case .string(let s):
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if kind == .percent, trimmed.hasSuffix("%") {
                let raw = trimmed.dropLast().replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
                if let n = Double(raw), n.isFinite { return n / 100.0 }
            }
            let cleaned = trimmed
                .replacingOccurrences(of: "$", with: "")
                .replacingOccurrences(of: ",", with: "")
                .trimmingCharacters(in: .whitespaces)
            if let n = Double(cleaned), n.isFinite { return n }
            return nil
        case .bool, .null:
            return nil
        }
    }
}

public struct SheetTabSpec: Codable, Hashable, Sendable, Identifiable {
    public var id: String { title }
    public var title: String
    public var subtitle: String?
    public var columns: [SheetColumnSpec]
    public var rows: [[WorkbookCellValue]]

    public init(title: String, subtitle: String? = nil, columns: [SheetColumnSpec], rows: [[WorkbookCellValue]]) {
        self.title = title
        self.subtitle = subtitle
        self.columns = columns
        self.rows = rows
    }
}

public struct WorkbookAssumption: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var value: Double
    public var unit: String?
    public var min: Double
    public var max: Double
    public var step: Double
    public var appliesToColumn: String?
    public var description: String?

    public init(
        id: String,
        label: String,
        value: Double,
        unit: String? = nil,
        min: Double,
        max: Double,
        step: Double = 1,
        appliesToColumn: String? = nil,
        description: String? = nil
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.unit = unit
        self.min = min
        self.max = max
        self.step = step
        self.appliesToColumn = appliesToColumn
        self.description = description
    }
}

public struct WorkbookSpecPayload: Codable, Hashable, Sendable {
    public var title: String
    public var subtitle: String
    public var keyTakeaways: [String]
    public var assumptions: [WorkbookAssumption]?
    public var tabs: [SheetTabSpec]
    public var sources: [GroundingSource]

    public init(
        title: String,
        subtitle: String = "",
        keyTakeaways: [String] = [],
        assumptions: [WorkbookAssumption]? = nil,
        tabs: [SheetTabSpec] = [],
        sources: [GroundingSource] = []
    ) {
        self.title = title
        self.subtitle = subtitle
        self.keyTakeaways = keyTakeaways
        self.assumptions = assumptions
        self.tabs = tabs
        self.sources = sources
    }
}

public struct WorkbookSpecResponse: Codable, Sendable {
    public var ok: Bool
    public var variant: SheetVariant
    public var spec: WorkbookSpecPayload
    public var variants: [SheetVariant]?
}

public struct WorkbookSyncResponse: Codable, Sendable {
    public var ok: Bool
    public var report: WhitePaperReport
    public var variant: SheetVariant
    public var googleSheetId: String
    public var googleSheetUrl: String
    public var googleSheetFolderUrl: String?
}

public enum DocumentTemplateKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case executiveMemo = "executive_memo"
    case prdRfc = "prd_rfc"
    case meetingBrief = "meeting_brief"
    case labReport = "lab_report"
    case literatureReview = "literature_review"
    case whitepaperExport = "whitepaper_export"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .executiveMemo: return "Executive Memo"
        case .prdRfc: return "PRD / Technical RFC"
        case .meetingBrief: return "Meeting Brief"
        case .labReport: return "Lab Report"
        case .literatureReview: return "Literature Review"
        case .whitepaperExport: return "Publication Document"
        }
    }

    public var shortName: String {
        switch self {
        case .executiveMemo: return "Exec Memo"
        case .prdRfc: return "PRD / RFC"
        case .meetingBrief: return "Meeting Brief"
        case .labReport: return "Lab Report"
        case .literatureReview: return "Lit Review"
        case .whitepaperExport: return "Full Doc"
        }
    }

    public var tagline: String {
        switch self {
        case .executiveMemo: return "1–2 page BLUF memo with stakes, evidence, risks & decision ask"
        case .prdRfc: return "Problem, goals/non-goals, proposed design, alternatives & rollout"
        case .meetingBrief: return "Decisions made, discussion highlights & owner-assigned actions"
        case .labReport: return "Abstract, hypothesis, methods, quantitative results & error analysis"
        case .literatureReview: return "Thematic synthesis, consensus vs. gaps & annotated bibliography"
        case .whitepaperExport: return "Full publication manuscript formatted for Word (.docx), PDF & Docs"
        }
    }

    public var systemImage: String {
        switch self {
        case .executiveMemo: return "doc.plaintext.fill"
        case .prdRfc: return "doc.badge.gearshape.fill"
        case .meetingBrief: return "person.2.wave.2.fill"
        case .labReport: return "flask.fill"
        case .literatureReview: return "books.vertical.fill"
        case .whitepaperExport: return "doc.richtext.fill"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self))?.lowercased() ?? "whitepaper_export"
        self = DocumentTemplateKind(rawValue: raw) ?? .whitepaperExport
    }
}

public struct DocumentContentResponse: Codable, Sendable {
    public var ok: Bool
    public var variant: GoogleDocVariant
    public var markdown: String
    public var html: String
    public var variants: [GoogleDocVariant]?
}

public struct DocumentSyncResponse: Codable, Sendable {
    public var ok: Bool
    public var report: WhitePaperReport
    public var variant: GoogleDocVariant
    public var googleDocId: String
    public var googleDocUrl: String
    public var googleDriveFolderUrl: String?
}

public struct GoogleDocVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var docId: String
    public var docUrl: String
    public var folderUrl: String?
    public var title: String
    public var style: ReportStyle
    public var visualThemeId: String
    public var visualThemeName: String
    public var templateKind: String?
    public var markdownAssetId: String?
    public var htmlAssetId: String?
    public var docxAssetId: String?
    public var wordCount: Int?
    public var syncedToGoogleDocs: Bool?
    public var createdAt: String

    public init(
        id: String,
        docId: String = "",
        docUrl: String = "",
        folderUrl: String? = nil,
        title: String,
        style: ReportStyle = .editorial,
        visualThemeId: String,
        visualThemeName: String,
        templateKind: String? = nil,
        markdownAssetId: String? = nil,
        htmlAssetId: String? = nil,
        docxAssetId: String? = nil,
        wordCount: Int? = nil,
        syncedToGoogleDocs: Bool? = nil,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.docId = docId
        self.docUrl = docUrl
        self.folderUrl = folderUrl
        self.title = title
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.templateKind = templateKind
        self.markdownAssetId = markdownAssetId
        self.htmlAssetId = htmlAssetId
        self.docxAssetId = docxAssetId
        self.wordCount = wordCount
        self.syncedToGoogleDocs = syncedToGoogleDocs
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, docId, docUrl, folderUrl, title, style, visualThemeId, visualThemeName
        case templateKind, markdownAssetId, htmlAssetId, docxAssetId, wordCount, syncedToGoogleDocs, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedDocId = (try? c.decodeIfPresent(String.self, forKey: .docId))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let decodedId = (try? c.decodeIfPresent(String.self, forKey: .id))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = (decodedId?.isEmpty == false) ? decodedId! : (decodedDocId.isEmpty ? UUID().uuidString : decodedDocId)
        self.docId = decodedDocId
        self.docUrl = (try? c.decodeIfPresent(String.self, forKey: .docUrl)) ?? ""
        self.folderUrl = try? c.decodeIfPresent(String.self, forKey: .folderUrl)
        let rawTitle = (try? c.decodeIfPresent(String.self, forKey: .title))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = (rawTitle?.isEmpty == false) ? rawTitle! : "Document"
        let resolvedStyle = (try? c.decodeIfPresent(ReportStyle.self, forKey: .style)) ?? .editorial
        self.style = resolvedStyle
        let rawThemeId = (try? c.decodeIfPresent(String.self, forKey: .visualThemeId))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTheme = VisualThemePreset.resolve(rawThemeId, fallbackStyle: resolvedStyle)
        self.visualThemeId = (rawThemeId?.isEmpty == false) ? rawThemeId! : resolvedTheme.id
        let rawThemeName = (try? c.decodeIfPresent(String.self, forKey: .visualThemeName))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.visualThemeName = (rawThemeName?.isEmpty == false) ? rawThemeName! : resolvedTheme.name
        self.templateKind = try? c.decodeIfPresent(String.self, forKey: .templateKind)
        self.markdownAssetId = try? c.decodeIfPresent(String.self, forKey: .markdownAssetId)
        self.htmlAssetId = try? c.decodeIfPresent(String.self, forKey: .htmlAssetId)
        self.docxAssetId = try? c.decodeIfPresent(String.self, forKey: .docxAssetId)
        self.wordCount = try? c.decodeIfPresent(Int.self, forKey: .wordCount)
        self.syncedToGoogleDocs = try? c.decodeIfPresent(Bool.self, forKey: .syncedToGoogleDocs)
        self.createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? DateFormatting.isoString()
    }

    public var visualTheme: VisualThemePreset {
        VisualThemePreset.resolve(visualThemeId, fallbackStyle: style)
    }

    public var parsedTemplateKind: DocumentTemplateKind {
        guard let raw = templateKind?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .whitepaperExport
        }
        return DocumentTemplateKind(rawValue: raw) ?? .whitepaperExport
    }

    public var hasNativeDocument: Bool {
        if let md = markdownAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !md.isEmpty { return true }
        if let html = htmlAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !html.isEmpty { return true }
        if let docx = docxAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !docx.isEmpty { return true }
        return false
    }

    public var isSyncedToGoogleDocs: Bool {
        if syncedToGoogleDocs == true { return true }
        return !docUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public enum UserSourceKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case url
    case youtube
    case pdf
    case image
    case text
    case markdown
    case pptx
    case docx
    case audio

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .url: return "Web Article"
        case .youtube: return "YouTube Video"
        case .pdf: return "PDF Document"
        case .image: return "Document Photo"
        case .text: return "Pasted Text"
        case .markdown: return "Markdown"
        case .pptx: return "PowerPoint Slides"
        case .docx: return "Word Document"
        case .audio: return "Lecture Audio"
        }
    }

    public var shortLabel: String {
        switch self {
        case .url: return "Web"
        case .youtube: return "YouTube"
        case .pdf: return "PDF"
        case .image: return "Image"
        case .text: return "Text"
        case .markdown: return "Markdown"
        case .pptx: return "PPTX"
        case .docx: return "DOCX"
        case .audio: return "Audio"
        }
    }

    public var iconName: String {
        switch self {
        case .url: return "globe"
        case .youtube: return "play.rectangle.fill"
        case .pdf: return "doc.richtext.fill"
        case .image: return "photo.fill"
        case .text: return "doc.text.fill"
        case .markdown: return "text.alignleft"
        case .pptx: return "rectangle.stack.fill"
        case .docx: return "doc.fill"
        case .audio: return "waveform.circle.fill"
        }
    }
}

public struct UserSourceAttachment: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: UserSourceKind
    public var title: String
    public var url: String?
    public var fileName: String?
    public var mimeType: String?
    public var summary: String
    public var keyPoints: [String]?
    public var extractedExcerpt: String
    public var wordCount: Int
    public var byteSize: Int?
    public var blobAssetId: String?
    public var addedAt: String

    public init(
        id: String = "src_\(UUID().uuidString.prefix(12).lowercased())",
        kind: UserSourceKind = .text,
        title: String,
        url: String? = nil,
        fileName: String? = nil,
        mimeType: String? = nil,
        summary: String = "",
        keyPoints: [String]? = nil,
        extractedExcerpt: String = "",
        wordCount: Int = 0,
        byteSize: Int? = nil,
        blobAssetId: String? = nil,
        addedAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.url = url
        self.fileName = fileName
        self.mimeType = mimeType
        self.summary = summary
        self.keyPoints = keyPoints
        self.extractedExcerpt = extractedExcerpt
        self.wordCount = wordCount
        self.byteSize = byteSize
        self.blobAssetId = blobAssetId
        self.addedAt = addedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, url, fileName, mimeType, summary, keyPoints, extractedExcerpt, wordCount, byteSize, blobAssetId, addedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawId = (try? c.decodeIfPresent(String.self, forKey: .id))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawId, !rawId.isEmpty {
            self.id = rawId
        } else {
            self.id = "src_\(UUID().uuidString.prefix(12).lowercased())"
        }
        if let rawKind = (try? c.decodeIfPresent(String.self, forKey: .kind))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
           let parsedKind = UserSourceKind(rawValue: rawKind) {
            self.kind = parsedKind
        } else {
            self.kind = .text
        }
        let rawTitle = (try? c.decodeIfPresent(String.self, forKey: .title))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawTitle, !rawTitle.isEmpty {
            self.title = rawTitle
        } else {
            self.title = "Untitled Source"
        }
        self.url = try? c.decodeIfPresent(String.self, forKey: .url)
        self.fileName = try? c.decodeIfPresent(String.self, forKey: .fileName)
        self.mimeType = try? c.decodeIfPresent(String.self, forKey: .mimeType)
        self.summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        self.keyPoints = try? c.decodeIfPresent([String].self, forKey: .keyPoints)
        self.extractedExcerpt = (try? c.decodeIfPresent(String.self, forKey: .extractedExcerpt)) ?? ""
        if let countInt = try? c.decodeIfPresent(Int.self, forKey: .wordCount) {
            self.wordCount = max(0, countInt)
        } else if let countDouble = try? c.decodeIfPresent(Double.self, forKey: .wordCount) {
            self.wordCount = max(0, Int(countDouble.rounded()))
        } else {
            self.wordCount = 0
        }
        if let bytesInt = try? c.decodeIfPresent(Int.self, forKey: .byteSize) {
            self.byteSize = bytesInt
        } else if let bytesDouble = try? c.decodeIfPresent(Double.self, forKey: .byteSize) {
            self.byteSize = Int(bytesDouble.rounded())
        } else {
            self.byteSize = nil
        }
        self.blobAssetId = try? c.decodeIfPresent(String.self, forKey: .blobAssetId)
        let rawAdded = (try? c.decodeIfPresent(String.self, forKey: .addedAt))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawAdded, !rawAdded.isEmpty {
            self.addedAt = rawAdded
        } else {
            self.addedAt = DateFormatting.isoString()
        }
    }
}

public struct VideoChapter: Codable, Hashable, Sendable, Identifiable {
    public var id: Int { index }
    public var index: Int
    public var title: String
    public var kicker: String?
    public var startSeconds: Double
    public var endSeconds: Double

    public init(
        index: Int,
        title: String,
        kicker: String? = nil,
        startSeconds: Double = 0,
        endSeconds: Double = 0
    ) {
        self.index = index
        self.title = title
        self.kicker = kicker
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case index, title, kicker, startSeconds, endSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let idx = try? c.decodeIfPresent(Int.self, forKey: .index) {
            self.index = idx
        } else if let idxDouble = try? c.decodeIfPresent(Double.self, forKey: .index) {
            self.index = Int(idxDouble.rounded())
        } else {
            self.index = 0
        }
        let rawTitle = (try? c.decodeIfPresent(String.self, forKey: .title))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawTitle, !rawTitle.isEmpty {
            self.title = rawTitle
        } else {
            self.title = "Chapter \(self.index + 1)"
        }
        let rawKicker = (try? c.decodeIfPresent(String.self, forKey: .kicker))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawKicker, !rawKicker.isEmpty {
            self.kicker = rawKicker
        } else {
            self.kicker = nil
        }
        if let start = try? c.decodeIfPresent(Double.self, forKey: .startSeconds) {
            self.startSeconds = max(0, start.isFinite ? start : 0)
        } else if let startInt = try? c.decodeIfPresent(Int.self, forKey: .startSeconds) {
            self.startSeconds = Double(max(0, startInt))
        } else {
            self.startSeconds = 0
        }
        if let end = try? c.decodeIfPresent(Double.self, forKey: .endSeconds) {
            self.endSeconds = max(self.startSeconds, end.isFinite ? end : self.startSeconds)
        } else if let endInt = try? c.decodeIfPresent(Int.self, forKey: .endSeconds) {
            self.endSeconds = max(self.startSeconds, Double(max(0, endInt)))
        } else {
            self.endSeconds = self.startSeconds
        }
    }

    public var formattedStart: String {
        let clamped = startSeconds.isFinite ? max(0, startSeconds) : 0
        let total = Int(clamped.rounded(.down))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

public struct VideoVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var assetId: String
    public var thumbnailAssetId: String?
    public var vttAssetId: String?
    public var mode: VideoProductionMode
    public var aspectRatio: VideoAspectRatio
    public var narrationFormat: VideoNarrationFormat
    public var burnCaptions: Bool
    public var style: ReportStyle
    public var visualThemeId: String
    public var visualThemeName: String
    public var title: String
    public var durationSeconds: Int?
    public var byteSize: Int?
    public var sceneCount: Int?
    public var chapters: [VideoChapter]?
    public var driveUrl: String?
    public var qa: VisualQaSummary?
    public var createdAt: String

    public init(
        id: String,
        assetId: String,
        thumbnailAssetId: String? = nil,
        vttAssetId: String? = nil,
        mode: VideoProductionMode = .explainer,
        aspectRatio: VideoAspectRatio = .landscape,
        narrationFormat: VideoNarrationFormat = .twoHost,
        burnCaptions: Bool = true,
        style: ReportStyle = .editorial,
        visualThemeId: String,
        visualThemeName: String,
        title: String,
        durationSeconds: Int? = nil,
        byteSize: Int? = nil,
        sceneCount: Int? = nil,
        chapters: [VideoChapter]? = nil,
        driveUrl: String? = nil,
        qa: VisualQaSummary? = nil,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.assetId = assetId
        self.thumbnailAssetId = thumbnailAssetId
        self.vttAssetId = vttAssetId
        self.mode = mode
        self.aspectRatio = aspectRatio
        self.narrationFormat = narrationFormat
        self.burnCaptions = burnCaptions
        self.style = style
        self.visualThemeId = visualThemeId
        self.visualThemeName = visualThemeName
        self.title = title
        self.durationSeconds = durationSeconds
        self.byteSize = byteSize
        self.sceneCount = sceneCount
        self.chapters = chapters
        self.driveUrl = driveUrl
        self.qa = qa
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, assetId, thumbnailAssetId, vttAssetId, mode, aspectRatio, narrationFormat, burnCaptions
        case style, visualThemeId, visualThemeName, title, durationSeconds, byteSize, sceneCount, chapters, driveUrl, qa, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedAssetId = (try? c.decodeIfPresent(String.self, forKey: .assetId))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAssetId = (decodedAssetId?.isEmpty == false) ? decodedAssetId! : "video-main"
        let decodedId = (try? c.decodeIfPresent(String.self, forKey: .id))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = (decodedId?.isEmpty == false) ? decodedId! : resolvedAssetId
        self.assetId = resolvedAssetId
        self.thumbnailAssetId = try? c.decodeIfPresent(String.self, forKey: .thumbnailAssetId)
        self.vttAssetId = try? c.decodeIfPresent(String.self, forKey: .vttAssetId)
        self.mode = (try? c.decodeIfPresent(VideoProductionMode.self, forKey: .mode)) ?? .explainer
        self.aspectRatio = (try? c.decodeIfPresent(VideoAspectRatio.self, forKey: .aspectRatio)) ?? .landscape
        self.narrationFormat = (try? c.decodeIfPresent(VideoNarrationFormat.self, forKey: .narrationFormat)) ?? .twoHost
        self.burnCaptions = (try? c.decodeIfPresent(Bool.self, forKey: .burnCaptions)) ?? true
        let resolvedStyle = (try? c.decodeIfPresent(ReportStyle.self, forKey: .style)) ?? .editorial
        self.style = resolvedStyle
        let rawThemeId = (try? c.decodeIfPresent(String.self, forKey: .visualThemeId))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTheme = VisualThemePreset.resolve(rawThemeId, fallbackStyle: resolvedStyle)
        self.visualThemeId = (rawThemeId?.isEmpty == false) ? rawThemeId! : resolvedTheme.id
        let rawThemeName = (try? c.decodeIfPresent(String.self, forKey: .visualThemeName))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.visualThemeName = (rawThemeName?.isEmpty == false) ? rawThemeName! : resolvedTheme.name
        let rawTitle = (try? c.decodeIfPresent(String.self, forKey: .title))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = (rawTitle?.isEmpty == false) ? rawTitle! : "Video Overview"
        if let secsInt = try? c.decodeIfPresent(Int.self, forKey: .durationSeconds) {
            self.durationSeconds = secsInt
        } else if let secsDouble = try? c.decodeIfPresent(Double.self, forKey: .durationSeconds) {
            self.durationSeconds = Int(secsDouble.rounded())
        } else {
            self.durationSeconds = nil
        }
        self.byteSize = try? c.decodeIfPresent(Int.self, forKey: .byteSize)
        self.sceneCount = try? c.decodeIfPresent(Int.self, forKey: .sceneCount)
        self.chapters = try? c.decodeIfPresent([VideoChapter].self, forKey: .chapters)
        self.driveUrl = try? c.decodeIfPresent(String.self, forKey: .driveUrl)
        self.qa = try? c.decodeIfPresent(VisualQaSummary.self, forKey: .qa)
        self.createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? DateFormatting.isoString()
    }

    public var visualTheme: VisualThemePreset {
        VisualThemePreset.resolve(visualThemeId, fallbackStyle: style)
    }

    public var formattedDuration: String? {
        guard let secs = durationSeconds, secs > 0 else { return nil }
        let mins = secs / 60
        let rem = secs % 60
        return String(format: "%d:%02d", mins, rem)
    }
}

public struct WhitePaperReport: Codable, Hashable, Sendable, Identifiable {
    private struct Fields: Codable, Hashable, Sendable {
        var id: String
        var userId: String
        var actionItemId: String
        var query: String
        var title: String
        var subtitle: String?
        var abstract: String
        var keyMetrics: [WhitePaperMetric]?
        var markdown: String
        var sources: [GroundingSource]
        var userSources: [UserSourceAttachment]?
        var assets: [WhitePaperAsset]
        var style: ReportStyle
        var editorialVoice: EditorialVoice?
        var citationCoverage: Double?
        var qualityScore: Int?
        var engine: String
        var status: WhitePaperJobStatus
        var stageLabel: String
        var progressPercent: Int
        var wordCount: Int
        var estimatedReadMinutes: Int
        var googleDocId: String?
        var googleDocUrl: String?
        var googleDocThemeId: String?
        var googleDocVariants: [GoogleDocVariant]?
        var googleDriveFolderUrl: String?
        var exportedToDriveAt: String?
        var googleSlidesId: String?
        var googleSlidesUrl: String?
        var googleSlidesFolderUrl: String?
        var googleSlidesTitle: String?
        var googleSlidesStyle: ReportStyle?
        var googleSlidesThemeId: String?
        var googleSlidesMode: SlideDeckMode?
        var googleSlidesCount: Int?
        var googleSlidesVisualCount: Int?
        var googleSlidesQaFixes: Int?
        var googleSlidesStatus: WhitePaperSlidesStatus?
        var googleSlidesProgress: Int?
        var googleSlidesStage: String?
        var googleSlidesError: String?
        var slidesVariants: [SlidesVariant]?
        var narrativeArcName: String?
        var narrativeArcReasoning: String?
        var editorialScoreSummary: String?
        var exportedToSlidesAt: String?
        var googleSheetId: String?
        var googleSheetUrl: String?
        var googleSheetFolderUrl: String?
        var googleSheetTitle: String?
        var googleSheetTabCount: Int?
        var googleSheetRowCount: Int?
        var googleSheetStatus: WhitePaperSheetStatus?
        var googleSheetProgress: Int?
        var googleSheetStage: String?
        var googleSheetError: String?
        var googleSheetThemeId: String?
        var googleSheetSpecAssetId: String?
        var googleSheetXlsxAssetId: String?
        var googleSheetHtmlAssetId: String?
        var sheetVariants: [SheetVariant]?
        var exportedToSheetAt: String?
        var infographicStatus: WhitePaperInfographicStatus?
        var infographicProgress: Int?
        var infographicStage: String?
        var infographicOrientation: InfographicOrientation?
        var infographicStyle: ReportStyle?
        var infographicThemeId: String?
        var infographicAssetId: String?
        var infographicTitle: String?
        var infographicCaption: String?
        var infographicDriveUrl: String?
        var infographicError: String?
        var infographicVariants: [InfographicVariant]?
        var exportedInfographicAt: String?
        var videoStatus: WhitePaperVideoStatus?
        var videoProgress: Int?
        var videoStage: String?
        var videoMode: VideoProductionMode?
        var videoAspectRatio: VideoAspectRatio?
        var videoNarrationFormat: VideoNarrationFormat?
        var videoBurnCaptions: Bool?
        var videoStyle: ReportStyle?
        var videoThemeId: String?
        var videoAssetId: String?
        var videoThumbnailAssetId: String?
        var videoVttAssetId: String?
        var videoTitle: String?
        var videoDurationSeconds: Int?
        var videoByteSize: Int?
        var videoChapters: [VideoChapter]?
        var videoDriveUrl: String?
        var videoError: String?
        var videoVariants: [VideoVariant]?
        var exportedVideoAt: String?
        var parallaxStoryStatus: String?
        var parallaxStoryProgress: Int?
        var parallaxStoryStage: String?
        var parallaxStoryStyle: String?
        var parallaxStoryThemeId: String?
        var parallaxStoryTitle: String?
        var parallaxStorySceneCount: Int?
        var parallaxStoryLayerCount: Int?
        var parallaxStoryThumbnailAssetId: String?
        var parallaxStoryActiveVariantId: String?
        var parallaxStoryError: String?
        var parallaxStoryVariants: [ParallaxStoryVariant]?
        var exportedParallaxStoryAt: String?
        var tutorialStatus: String?
        var tutorialProgress: Int?
        var tutorialStage: String?
        var tutorialStyle: String?
        var tutorialThemeId: String?
        var tutorialTitle: String?
        var tutorialLearnerName: String?
        var tutorialSubject: String?
        var tutorialCoachingMode: String?
        var tutorialProblemCount: Int?
        var tutorialPageCount: Int?
        var tutorialPdfAssetId: String?
        var tutorialHtmlAssetId: String?
        var tutorialTexAssetId: String?
        var tutorialThumbnailAssetId: String?
        var tutorialDriveUrl: String?
        var tutorialActiveVariantId: String?
        var tutorialError: String?
        var tutorialVariants: [TutorialVariant]?
        var exportedTutorialAt: String?
        var studyDeckStatus: String?
        var studyDeckProgress: Int?
        var studyDeckStage: String?
        var studyDeckTitle: String?
        var studyDeckCardCount: Int?
        var studyDeckDueCount: Int?
        var studyDeckActiveVariantId: String?
        var studyDeckError: String?
        var studyDeckVariants: [StudyDeckVariant]?
        var explainerStatus: String?
        var explainerProgress: Int?
        var explainerStage: String?
        var explainerTitle: String?
        var explainerDomain: String?
        var explainerThemeId: String?
        var explainerControlCount: Int?
        var explainerVisualCount: Int?
        var explainerThumbnailAssetId: String?
        var explainerActiveVariantId: String?
        var explainerError: String?
        var explainerVariants: [InteractiveExplainerVariant]?
        var exportedExplainerAt: String?
        var knowledgeMapStatus: String?
        var knowledgeMapProgress: Int?
        var knowledgeMapStage: String?
        var knowledgeMapTitle: String?
        var knowledgeMapMode: String?
        var knowledgeMapThemeId: String?
        var knowledgeMapNodeCount: Int?
        var knowledgeMapEdgeCount: Int?
        var knowledgeMapThumbnailAssetId: String?
        var knowledgeMapActiveVariantId: String?
        var knowledgeMapError: String?
        var knowledgeMapVariants: [KnowledgeMapVariant]?
        var practiceExamStatus: String?
        var practiceExamProgress: Int?
        var practiceExamStage: String?
        var practiceExamTitle: String?
        var practiceExamMode: String?
        var practiceExamThemeId: String?
        var practiceExamQuestionCount: Int?
        var practiceExamLastScorePercent: Int?
        var practiceExamThumbnailAssetId: String?
        var practiceExamActiveVariantId: String?
        var practiceExamError: String?
        var practiceExamVariants: [PracticeExamVariant]?
        var decisionMatrixStatus: String?
        var decisionMatrixProgress: Int?
        var decisionMatrixStage: String?
        var decisionMatrixTitle: String?
        var decisionMatrixThemeId: String?
        var decisionMatrixOptionCount: Int?
        var decisionMatrixWinnerName: String?
        var decisionMatrixThumbnailAssetId: String?
        var decisionMatrixActiveVariantId: String?
        var decisionMatrixError: String?
        var decisionMatrixVariants: [DecisionMatrixVariant]?
        var shareToken: String?
        var shareUrl: String?
        var shareExpiresAt: String?
        var shareAllowStudentSync: Bool?
        var fullAudioStatus: WhitePaperAudioStatus?
        var fullAudioProgress: Int?
        var fullAudioStage: String?
        var fullAudioAssetId: String?
        var fullAudioFileName: String?
        var fullAudioMimeType: String?
        var fullAudioDurationSeconds: Int?
        var fullAudioByteSize: Int?
        var fullAudioVoiceName: String?
        var fullAudioFormat: AudioProductionFormat?
        var fullAudioPodcastStyle: PodcastStyle?
        var fullAudioCohostVoiceName: String?
        var fullAudioImmersive: ImmersivePodcastSettings?
        var fullAudioError: String?
        var audioVariants: [AudioVariant]?
        var audioActiveVariantId: String?
        var originKind: String?
        var whitePaperVariants: [WhitePaperVariant]?
        var whitePaperActiveVariantId: String?
        var whitePaperVariantStatus: String?
        var whitePaperVariantProgress: Int?
        var whitePaperVariantStage: String?
        var whitePaperVariantError: String?
        var enrichStatus: String?
        var enrichStage: String?
        var enrichError: String?
        var error: String?
        var createdAt: String
        var updatedAt: String
    }

    private final class Box: @unchecked Sendable {
        var value: Fields
        init(_ value: Fields) { self.value = value }
    }

    private var _box: Box

    private var _fields: Fields {
        _read { yield _box.value }
        _modify {
            if !isKnownUniquelyReferenced(&_box) {
                _box = Box(_box.value)
            }
            yield &_box.value
        }
    }

    public static func == (lhs: WhitePaperReport, rhs: WhitePaperReport) -> Bool {
        lhs._box === rhs._box || lhs._box.value == rhs._box.value
    }

    public func hash(into hasher: inout Hasher) {
        _box.value.hash(into: &hasher)
    }

    public init(from decoder: Decoder) throws {
        self._box = Box(try Fields(from: decoder))
    }

    public func encode(to encoder: Encoder) throws {
        try _box.value.encode(to: encoder)
    }

    public var id: String {
        get { _box.value.id }
        set { _fields.id = newValue }
    }
    public var userId: String {
        get { _box.value.userId }
        set { _fields.userId = newValue }
    }
    public var actionItemId: String {
        get { _box.value.actionItemId }
        set { _fields.actionItemId = newValue }
    }
    public var query: String {
        get { _box.value.query }
        set { _fields.query = newValue }
    }
    public var title: String {
        get { _box.value.title }
        set { _fields.title = newValue }
    }
    public var subtitle: String? {
        get { _box.value.subtitle }
        set { _fields.subtitle = newValue }
    }
    public var abstract: String {
        get { _box.value.abstract }
        set { _fields.abstract = newValue }
    }
    public var keyMetrics: [WhitePaperMetric]? {
        get { _box.value.keyMetrics }
        set { _fields.keyMetrics = newValue }
    }
    public var markdown: String {
        get { _box.value.markdown }
        set { _fields.markdown = newValue }
    }
    public var sources: [GroundingSource] {
        get { _box.value.sources }
        set { _fields.sources = newValue }
    }
    public var userSources: [UserSourceAttachment]? {
        get { _box.value.userSources }
        set { _fields.userSources = newValue }
    }
    public var assets: [WhitePaperAsset] {
        get { _box.value.assets }
        set { _fields.assets = newValue }
    }
    public var style: ReportStyle {
        get { _box.value.style }
        set { _fields.style = newValue }
    }
    public var editorialVoice: EditorialVoice? {
        get { _box.value.editorialVoice }
        set { _fields.editorialVoice = newValue }
    }
    public var citationCoverage: Double? {
        get { _box.value.citationCoverage }
        set { _fields.citationCoverage = newValue }
    }
    public var qualityScore: Int? {
        get { _box.value.qualityScore }
        set { _fields.qualityScore = newValue }
    }
    public var engine: String {
        get { _box.value.engine }
        set { _fields.engine = newValue }
    }
    public var status: WhitePaperJobStatus {
        get { _box.value.status }
        set { _fields.status = newValue }
    }
    public var stageLabel: String {
        get { _box.value.stageLabel }
        set { _fields.stageLabel = newValue }
    }
    public var progressPercent: Int {
        get { _box.value.progressPercent }
        set { _fields.progressPercent = newValue }
    }
    public var wordCount: Int {
        get { _box.value.wordCount }
        set { _fields.wordCount = newValue }
    }
    public var estimatedReadMinutes: Int {
        get { _box.value.estimatedReadMinutes }
        set { _fields.estimatedReadMinutes = newValue }
    }
    public var googleDocId: String? {
        get { _box.value.googleDocId }
        set { _fields.googleDocId = newValue }
    }
    public var googleDocUrl: String? {
        get { _box.value.googleDocUrl }
        set { _fields.googleDocUrl = newValue }
    }
    public var googleDocThemeId: String? {
        get { _box.value.googleDocThemeId }
        set { _fields.googleDocThemeId = newValue }
    }
    public var googleDocVariants: [GoogleDocVariant]? {
        get { _box.value.googleDocVariants }
        set { _fields.googleDocVariants = newValue }
    }
    public var googleDriveFolderUrl: String? {
        get { _box.value.googleDriveFolderUrl }
        set { _fields.googleDriveFolderUrl = newValue }
    }
    public var exportedToDriveAt: String? {
        get { _box.value.exportedToDriveAt }
        set { _fields.exportedToDriveAt = newValue }
    }
    public var googleSlidesId: String? {
        get { _box.value.googleSlidesId }
        set { _fields.googleSlidesId = newValue }
    }
    public var googleSlidesUrl: String? {
        get { _box.value.googleSlidesUrl }
        set { _fields.googleSlidesUrl = newValue }
    }
    public var googleSlidesFolderUrl: String? {
        get { _box.value.googleSlidesFolderUrl }
        set { _fields.googleSlidesFolderUrl = newValue }
    }
    public var googleSlidesTitle: String? {
        get { _box.value.googleSlidesTitle }
        set { _fields.googleSlidesTitle = newValue }
    }
    public var googleSlidesStyle: ReportStyle? {
        get { _box.value.googleSlidesStyle }
        set { _fields.googleSlidesStyle = newValue }
    }
    public var googleSlidesThemeId: String? {
        get { _box.value.googleSlidesThemeId }
        set { _fields.googleSlidesThemeId = newValue }
    }
    public var googleSlidesMode: SlideDeckMode? {
        get { _box.value.googleSlidesMode }
        set { _fields.googleSlidesMode = newValue }
    }
    public var googleSlidesCount: Int? {
        get { _box.value.googleSlidesCount }
        set { _fields.googleSlidesCount = newValue }
    }
    public var googleSlidesVisualCount: Int? {
        get { _box.value.googleSlidesVisualCount }
        set { _fields.googleSlidesVisualCount = newValue }
    }
    public var googleSlidesQaFixes: Int? {
        get { _box.value.googleSlidesQaFixes }
        set { _fields.googleSlidesQaFixes = newValue }
    }
    public var googleSlidesStatus: WhitePaperSlidesStatus? {
        get { _box.value.googleSlidesStatus }
        set { _fields.googleSlidesStatus = newValue }
    }
    public var googleSlidesProgress: Int? {
        get { _box.value.googleSlidesProgress }
        set { _fields.googleSlidesProgress = newValue }
    }
    public var googleSlidesStage: String? {
        get { _box.value.googleSlidesStage }
        set { _fields.googleSlidesStage = newValue }
    }
    public var googleSlidesError: String? {
        get { _box.value.googleSlidesError }
        set { _fields.googleSlidesError = newValue }
    }
    public var slidesVariants: [SlidesVariant]? {
        get { _box.value.slidesVariants }
        set { _fields.slidesVariants = newValue }
    }
    public var narrativeArcName: String? {
        get { _box.value.narrativeArcName }
        set { _fields.narrativeArcName = newValue }
    }
    public var narrativeArcReasoning: String? {
        get { _box.value.narrativeArcReasoning }
        set { _fields.narrativeArcReasoning = newValue }
    }
    public var editorialScoreSummary: String? {
        get { _box.value.editorialScoreSummary }
        set { _fields.editorialScoreSummary = newValue }
    }
    public var exportedToSlidesAt: String? {
        get { _box.value.exportedToSlidesAt }
        set { _fields.exportedToSlidesAt = newValue }
    }
    public var googleSheetId: String? {
        get { _box.value.googleSheetId }
        set { _fields.googleSheetId = newValue }
    }
    public var googleSheetUrl: String? {
        get { _box.value.googleSheetUrl }
        set { _fields.googleSheetUrl = newValue }
    }
    public var googleSheetFolderUrl: String? {
        get { _box.value.googleSheetFolderUrl }
        set { _fields.googleSheetFolderUrl = newValue }
    }
    public var googleSheetTitle: String? {
        get { _box.value.googleSheetTitle }
        set { _fields.googleSheetTitle = newValue }
    }
    public var googleSheetTabCount: Int? {
        get { _box.value.googleSheetTabCount }
        set { _fields.googleSheetTabCount = newValue }
    }
    public var googleSheetRowCount: Int? {
        get { _box.value.googleSheetRowCount }
        set { _fields.googleSheetRowCount = newValue }
    }
    public var googleSheetStatus: WhitePaperSheetStatus? {
        get { _box.value.googleSheetStatus }
        set { _fields.googleSheetStatus = newValue }
    }
    public var googleSheetProgress: Int? {
        get { _box.value.googleSheetProgress }
        set { _fields.googleSheetProgress = newValue }
    }
    public var googleSheetStage: String? {
        get { _box.value.googleSheetStage }
        set { _fields.googleSheetStage = newValue }
    }
    public var googleSheetError: String? {
        get { _box.value.googleSheetError }
        set { _fields.googleSheetError = newValue }
    }
    public var googleSheetThemeId: String? {
        get { _box.value.googleSheetThemeId }
        set { _fields.googleSheetThemeId = newValue }
    }
    public var googleSheetSpecAssetId: String? {
        get { _box.value.googleSheetSpecAssetId }
        set { _fields.googleSheetSpecAssetId = newValue }
    }
    public var googleSheetXlsxAssetId: String? {
        get { _box.value.googleSheetXlsxAssetId }
        set { _fields.googleSheetXlsxAssetId = newValue }
    }
    public var googleSheetHtmlAssetId: String? {
        get { _box.value.googleSheetHtmlAssetId }
        set { _fields.googleSheetHtmlAssetId = newValue }
    }
    public var sheetVariants: [SheetVariant]? {
        get { _box.value.sheetVariants }
        set { _fields.sheetVariants = newValue }
    }
    public var exportedToSheetAt: String? {
        get { _box.value.exportedToSheetAt }
        set { _fields.exportedToSheetAt = newValue }
    }
    public var infographicStatus: WhitePaperInfographicStatus? {
        get { _box.value.infographicStatus }
        set { _fields.infographicStatus = newValue }
    }
    public var infographicProgress: Int? {
        get { _box.value.infographicProgress }
        set { _fields.infographicProgress = newValue }
    }
    public var infographicStage: String? {
        get { _box.value.infographicStage }
        set { _fields.infographicStage = newValue }
    }
    public var infographicOrientation: InfographicOrientation? {
        get { _box.value.infographicOrientation }
        set { _fields.infographicOrientation = newValue }
    }
    public var infographicStyle: ReportStyle? {
        get { _box.value.infographicStyle }
        set { _fields.infographicStyle = newValue }
    }
    public var infographicThemeId: String? {
        get { _box.value.infographicThemeId }
        set { _fields.infographicThemeId = newValue }
    }
    public var infographicAssetId: String? {
        get { _box.value.infographicAssetId }
        set { _fields.infographicAssetId = newValue }
    }
    public var infographicTitle: String? {
        get { _box.value.infographicTitle }
        set { _fields.infographicTitle = newValue }
    }
    public var infographicCaption: String? {
        get { _box.value.infographicCaption }
        set { _fields.infographicCaption = newValue }
    }
    public var infographicDriveUrl: String? {
        get { _box.value.infographicDriveUrl }
        set { _fields.infographicDriveUrl = newValue }
    }
    public var infographicError: String? {
        get { _box.value.infographicError }
        set { _fields.infographicError = newValue }
    }
    public var infographicVariants: [InfographicVariant]? {
        get { _box.value.infographicVariants }
        set { _fields.infographicVariants = newValue }
    }
    public var exportedInfographicAt: String? {
        get { _box.value.exportedInfographicAt }
        set { _fields.exportedInfographicAt = newValue }
    }
    public var videoStatus: WhitePaperVideoStatus? {
        get { _box.value.videoStatus }
        set { _fields.videoStatus = newValue }
    }
    public var videoProgress: Int? {
        get { _box.value.videoProgress }
        set { _fields.videoProgress = newValue }
    }
    public var videoStage: String? {
        get { _box.value.videoStage }
        set { _fields.videoStage = newValue }
    }
    public var videoMode: VideoProductionMode? {
        get { _box.value.videoMode }
        set { _fields.videoMode = newValue }
    }
    public var videoAspectRatio: VideoAspectRatio? {
        get { _box.value.videoAspectRatio }
        set { _fields.videoAspectRatio = newValue }
    }
    public var videoNarrationFormat: VideoNarrationFormat? {
        get { _box.value.videoNarrationFormat }
        set { _fields.videoNarrationFormat = newValue }
    }
    public var videoBurnCaptions: Bool? {
        get { _box.value.videoBurnCaptions }
        set { _fields.videoBurnCaptions = newValue }
    }
    public var videoStyle: ReportStyle? {
        get { _box.value.videoStyle }
        set { _fields.videoStyle = newValue }
    }
    public var videoThemeId: String? {
        get { _box.value.videoThemeId }
        set { _fields.videoThemeId = newValue }
    }
    public var videoAssetId: String? {
        get { _box.value.videoAssetId }
        set { _fields.videoAssetId = newValue }
    }
    public var videoThumbnailAssetId: String? {
        get { _box.value.videoThumbnailAssetId }
        set { _fields.videoThumbnailAssetId = newValue }
    }
    public var videoVttAssetId: String? {
        get { _box.value.videoVttAssetId }
        set { _fields.videoVttAssetId = newValue }
    }
    public var videoTitle: String? {
        get { _box.value.videoTitle }
        set { _fields.videoTitle = newValue }
    }
    public var videoDurationSeconds: Int? {
        get { _box.value.videoDurationSeconds }
        set { _fields.videoDurationSeconds = newValue }
    }
    public var videoByteSize: Int? {
        get { _box.value.videoByteSize }
        set { _fields.videoByteSize = newValue }
    }
    public var videoChapters: [VideoChapter]? {
        get { _box.value.videoChapters }
        set { _fields.videoChapters = newValue }
    }
    public var videoDriveUrl: String? {
        get { _box.value.videoDriveUrl }
        set { _fields.videoDriveUrl = newValue }
    }
    public var videoError: String? {
        get { _box.value.videoError }
        set { _fields.videoError = newValue }
    }
    public var videoVariants: [VideoVariant]? {
        get { _box.value.videoVariants }
        set { _fields.videoVariants = newValue }
    }
    public var exportedVideoAt: String? {
        get { _box.value.exportedVideoAt }
        set { _fields.exportedVideoAt = newValue }
    }
    public var parallaxStoryStatus: String? {
        get { _box.value.parallaxStoryStatus }
        set { _fields.parallaxStoryStatus = newValue }
    }
    public var parallaxStoryProgress: Int? {
        get { _box.value.parallaxStoryProgress }
        set { _fields.parallaxStoryProgress = newValue }
    }
    public var parallaxStoryStage: String? {
        get { _box.value.parallaxStoryStage }
        set { _fields.parallaxStoryStage = newValue }
    }
    public var parallaxStoryStyle: String? {
        get { _box.value.parallaxStoryStyle }
        set { _fields.parallaxStoryStyle = newValue }
    }
    public var parallaxStoryThemeId: String? {
        get { _box.value.parallaxStoryThemeId }
        set { _fields.parallaxStoryThemeId = newValue }
    }
    public var parallaxStoryTitle: String? {
        get { _box.value.parallaxStoryTitle }
        set { _fields.parallaxStoryTitle = newValue }
    }
    public var parallaxStorySceneCount: Int? {
        get { _box.value.parallaxStorySceneCount }
        set { _fields.parallaxStorySceneCount = newValue }
    }
    public var parallaxStoryLayerCount: Int? {
        get { _box.value.parallaxStoryLayerCount }
        set { _fields.parallaxStoryLayerCount = newValue }
    }
    public var parallaxStoryThumbnailAssetId: String? {
        get { _box.value.parallaxStoryThumbnailAssetId }
        set { _fields.parallaxStoryThumbnailAssetId = newValue }
    }
    public var parallaxStoryActiveVariantId: String? {
        get { _box.value.parallaxStoryActiveVariantId }
        set { _fields.parallaxStoryActiveVariantId = newValue }
    }
    public var parallaxStoryError: String? {
        get { _box.value.parallaxStoryError }
        set { _fields.parallaxStoryError = newValue }
    }
    public var parallaxStoryVariants: [ParallaxStoryVariant]? {
        get { _box.value.parallaxStoryVariants }
        set { _fields.parallaxStoryVariants = newValue }
    }
    public var exportedParallaxStoryAt: String? {
        get { _box.value.exportedParallaxStoryAt }
        set { _fields.exportedParallaxStoryAt = newValue }
    }
    public var tutorialStatus: String? {
        get { _box.value.tutorialStatus }
        set { _fields.tutorialStatus = newValue }
    }
    public var tutorialProgress: Int? {
        get { _box.value.tutorialProgress }
        set { _fields.tutorialProgress = newValue }
    }
    public var tutorialStage: String? {
        get { _box.value.tutorialStage }
        set { _fields.tutorialStage = newValue }
    }
    public var tutorialStyle: String? {
        get { _box.value.tutorialStyle }
        set { _fields.tutorialStyle = newValue }
    }
    public var tutorialThemeId: String? {
        get { _box.value.tutorialThemeId }
        set { _fields.tutorialThemeId = newValue }
    }
    public var tutorialTitle: String? {
        get { _box.value.tutorialTitle }
        set { _fields.tutorialTitle = newValue }
    }
    public var tutorialLearnerName: String? {
        get { _box.value.tutorialLearnerName }
        set { _fields.tutorialLearnerName = newValue }
    }
    public var tutorialSubject: String? {
        get { _box.value.tutorialSubject }
        set { _fields.tutorialSubject = newValue }
    }
    public var tutorialCoachingMode: String? {
        get { _box.value.tutorialCoachingMode }
        set { _fields.tutorialCoachingMode = newValue }
    }
    public var tutorialProblemCount: Int? {
        get { _box.value.tutorialProblemCount }
        set { _fields.tutorialProblemCount = newValue }
    }
    public var tutorialPageCount: Int? {
        get { _box.value.tutorialPageCount }
        set { _fields.tutorialPageCount = newValue }
    }
    public var tutorialPdfAssetId: String? {
        get { _box.value.tutorialPdfAssetId }
        set { _fields.tutorialPdfAssetId = newValue }
    }
    public var tutorialHtmlAssetId: String? {
        get { _box.value.tutorialHtmlAssetId }
        set { _fields.tutorialHtmlAssetId = newValue }
    }
    public var tutorialTexAssetId: String? {
        get { _box.value.tutorialTexAssetId }
        set { _fields.tutorialTexAssetId = newValue }
    }
    public var tutorialThumbnailAssetId: String? {
        get { _box.value.tutorialThumbnailAssetId }
        set { _fields.tutorialThumbnailAssetId = newValue }
    }
    public var tutorialDriveUrl: String? {
        get { _box.value.tutorialDriveUrl }
        set { _fields.tutorialDriveUrl = newValue }
    }
    public var tutorialActiveVariantId: String? {
        get { _box.value.tutorialActiveVariantId }
        set { _fields.tutorialActiveVariantId = newValue }
    }
    public var tutorialError: String? {
        get { _box.value.tutorialError }
        set { _fields.tutorialError = newValue }
    }
    public var tutorialVariants: [TutorialVariant]? {
        get { _box.value.tutorialVariants }
        set { _fields.tutorialVariants = newValue }
    }
    public var exportedTutorialAt: String? {
        get { _box.value.exportedTutorialAt }
        set { _fields.exportedTutorialAt = newValue }
    }
    public var studyDeckStatus: String? {
        get { _box.value.studyDeckStatus }
        set { _fields.studyDeckStatus = newValue }
    }
    public var studyDeckProgress: Int? {
        get { _box.value.studyDeckProgress }
        set { _fields.studyDeckProgress = newValue }
    }
    public var studyDeckStage: String? {
        get { _box.value.studyDeckStage }
        set { _fields.studyDeckStage = newValue }
    }
    public var studyDeckTitle: String? {
        get { _box.value.studyDeckTitle }
        set { _fields.studyDeckTitle = newValue }
    }
    public var studyDeckCardCount: Int? {
        get { _box.value.studyDeckCardCount }
        set { _fields.studyDeckCardCount = newValue }
    }
    public var studyDeckDueCount: Int? {
        get { _box.value.studyDeckDueCount }
        set { _fields.studyDeckDueCount = newValue }
    }
    public var studyDeckActiveVariantId: String? {
        get { _box.value.studyDeckActiveVariantId }
        set { _fields.studyDeckActiveVariantId = newValue }
    }
    public var studyDeckError: String? {
        get { _box.value.studyDeckError }
        set { _fields.studyDeckError = newValue }
    }
    public var studyDeckVariants: [StudyDeckVariant]? {
        get { _box.value.studyDeckVariants }
        set { _fields.studyDeckVariants = newValue }
    }
    public var explainerStatus: String? {
        get { _box.value.explainerStatus }
        set { _fields.explainerStatus = newValue }
    }
    public var explainerProgress: Int? {
        get { _box.value.explainerProgress }
        set { _fields.explainerProgress = newValue }
    }
    public var explainerStage: String? {
        get { _box.value.explainerStage }
        set { _fields.explainerStage = newValue }
    }
    public var explainerTitle: String? {
        get { _box.value.explainerTitle }
        set { _fields.explainerTitle = newValue }
    }
    public var explainerDomain: String? {
        get { _box.value.explainerDomain }
        set { _fields.explainerDomain = newValue }
    }
    public var explainerThemeId: String? {
        get { _box.value.explainerThemeId }
        set { _fields.explainerThemeId = newValue }
    }
    public var explainerControlCount: Int? {
        get { _box.value.explainerControlCount }
        set { _fields.explainerControlCount = newValue }
    }
    public var explainerVisualCount: Int? {
        get { _box.value.explainerVisualCount }
        set { _fields.explainerVisualCount = newValue }
    }
    public var explainerThumbnailAssetId: String? {
        get { _box.value.explainerThumbnailAssetId }
        set { _fields.explainerThumbnailAssetId = newValue }
    }
    public var explainerActiveVariantId: String? {
        get { _box.value.explainerActiveVariantId }
        set { _fields.explainerActiveVariantId = newValue }
    }
    public var explainerError: String? {
        get { _box.value.explainerError }
        set { _fields.explainerError = newValue }
    }
    public var explainerVariants: [InteractiveExplainerVariant]? {
        get { _box.value.explainerVariants }
        set { _fields.explainerVariants = newValue }
    }
    public var exportedExplainerAt: String? {
        get { _box.value.exportedExplainerAt }
        set { _fields.exportedExplainerAt = newValue }
    }
    public var knowledgeMapStatus: String? {
        get { _box.value.knowledgeMapStatus }
        set { _fields.knowledgeMapStatus = newValue }
    }
    public var knowledgeMapProgress: Int? {
        get { _box.value.knowledgeMapProgress }
        set { _fields.knowledgeMapProgress = newValue }
    }
    public var knowledgeMapStage: String? {
        get { _box.value.knowledgeMapStage }
        set { _fields.knowledgeMapStage = newValue }
    }
    public var knowledgeMapTitle: String? {
        get { _box.value.knowledgeMapTitle }
        set { _fields.knowledgeMapTitle = newValue }
    }
    public var knowledgeMapMode: String? {
        get { _box.value.knowledgeMapMode }
        set { _fields.knowledgeMapMode = newValue }
    }
    public var knowledgeMapThemeId: String? {
        get { _box.value.knowledgeMapThemeId }
        set { _fields.knowledgeMapThemeId = newValue }
    }
    public var knowledgeMapNodeCount: Int? {
        get { _box.value.knowledgeMapNodeCount }
        set { _fields.knowledgeMapNodeCount = newValue }
    }
    public var knowledgeMapEdgeCount: Int? {
        get { _box.value.knowledgeMapEdgeCount }
        set { _fields.knowledgeMapEdgeCount = newValue }
    }
    public var knowledgeMapThumbnailAssetId: String? {
        get { _box.value.knowledgeMapThumbnailAssetId }
        set { _fields.knowledgeMapThumbnailAssetId = newValue }
    }
    public var knowledgeMapActiveVariantId: String? {
        get { _box.value.knowledgeMapActiveVariantId }
        set { _fields.knowledgeMapActiveVariantId = newValue }
    }
    public var knowledgeMapError: String? {
        get { _box.value.knowledgeMapError }
        set { _fields.knowledgeMapError = newValue }
    }
    public var knowledgeMapVariants: [KnowledgeMapVariant]? {
        get { _box.value.knowledgeMapVariants }
        set { _fields.knowledgeMapVariants = newValue }
    }
    public var practiceExamStatus: String? {
        get { _box.value.practiceExamStatus }
        set { _fields.practiceExamStatus = newValue }
    }
    public var practiceExamProgress: Int? {
        get { _box.value.practiceExamProgress }
        set { _fields.practiceExamProgress = newValue }
    }
    public var practiceExamStage: String? {
        get { _box.value.practiceExamStage }
        set { _fields.practiceExamStage = newValue }
    }
    public var practiceExamTitle: String? {
        get { _box.value.practiceExamTitle }
        set { _fields.practiceExamTitle = newValue }
    }
    public var practiceExamMode: String? {
        get { _box.value.practiceExamMode }
        set { _fields.practiceExamMode = newValue }
    }
    public var practiceExamThemeId: String? {
        get { _box.value.practiceExamThemeId }
        set { _fields.practiceExamThemeId = newValue }
    }
    public var practiceExamQuestionCount: Int? {
        get { _box.value.practiceExamQuestionCount }
        set { _fields.practiceExamQuestionCount = newValue }
    }
    public var practiceExamLastScorePercent: Int? {
        get { _box.value.practiceExamLastScorePercent }
        set { _fields.practiceExamLastScorePercent = newValue }
    }
    public var practiceExamThumbnailAssetId: String? {
        get { _box.value.practiceExamThumbnailAssetId }
        set { _fields.practiceExamThumbnailAssetId = newValue }
    }
    public var practiceExamActiveVariantId: String? {
        get { _box.value.practiceExamActiveVariantId }
        set { _fields.practiceExamActiveVariantId = newValue }
    }
    public var practiceExamError: String? {
        get { _box.value.practiceExamError }
        set { _fields.practiceExamError = newValue }
    }
    public var practiceExamVariants: [PracticeExamVariant]? {
        get { _box.value.practiceExamVariants }
        set { _fields.practiceExamVariants = newValue }
    }
    public var decisionMatrixStatus: String? {
        get { _box.value.decisionMatrixStatus }
        set { _fields.decisionMatrixStatus = newValue }
    }
    public var decisionMatrixProgress: Int? {
        get { _box.value.decisionMatrixProgress }
        set { _fields.decisionMatrixProgress = newValue }
    }
    public var decisionMatrixStage: String? {
        get { _box.value.decisionMatrixStage }
        set { _fields.decisionMatrixStage = newValue }
    }
    public var decisionMatrixTitle: String? {
        get { _box.value.decisionMatrixTitle }
        set { _fields.decisionMatrixTitle = newValue }
    }
    public var decisionMatrixThemeId: String? {
        get { _box.value.decisionMatrixThemeId }
        set { _fields.decisionMatrixThemeId = newValue }
    }
    public var decisionMatrixOptionCount: Int? {
        get { _box.value.decisionMatrixOptionCount }
        set { _fields.decisionMatrixOptionCount = newValue }
    }
    public var decisionMatrixWinnerName: String? {
        get { _box.value.decisionMatrixWinnerName }
        set { _fields.decisionMatrixWinnerName = newValue }
    }
    public var decisionMatrixThumbnailAssetId: String? {
        get { _box.value.decisionMatrixThumbnailAssetId }
        set { _fields.decisionMatrixThumbnailAssetId = newValue }
    }
    public var decisionMatrixActiveVariantId: String? {
        get { _box.value.decisionMatrixActiveVariantId }
        set { _fields.decisionMatrixActiveVariantId = newValue }
    }
    public var decisionMatrixError: String? {
        get { _box.value.decisionMatrixError }
        set { _fields.decisionMatrixError = newValue }
    }
    public var decisionMatrixVariants: [DecisionMatrixVariant]? {
        get { _box.value.decisionMatrixVariants }
        set { _fields.decisionMatrixVariants = newValue }
    }
    public var shareToken: String? {
        get { _box.value.shareToken }
        set { _fields.shareToken = newValue }
    }
    public var shareUrl: String? {
        get { _box.value.shareUrl }
        set { _fields.shareUrl = newValue }
    }
    public var shareExpiresAt: String? {
        get { _box.value.shareExpiresAt }
        set { _fields.shareExpiresAt = newValue }
    }
    public var shareAllowStudentSync: Bool? {
        get { _box.value.shareAllowStudentSync }
        set { _fields.shareAllowStudentSync = newValue }
    }
    public var fullAudioStatus: WhitePaperAudioStatus? {
        get { _box.value.fullAudioStatus }
        set { _fields.fullAudioStatus = newValue }
    }
    public var fullAudioProgress: Int? {
        get { _box.value.fullAudioProgress }
        set { _fields.fullAudioProgress = newValue }
    }
    public var fullAudioStage: String? {
        get { _box.value.fullAudioStage }
        set { _fields.fullAudioStage = newValue }
    }
    public var fullAudioAssetId: String? {
        get { _box.value.fullAudioAssetId }
        set { _fields.fullAudioAssetId = newValue }
    }
    public var fullAudioFileName: String? {
        get { _box.value.fullAudioFileName }
        set { _fields.fullAudioFileName = newValue }
    }
    public var fullAudioMimeType: String? {
        get { _box.value.fullAudioMimeType }
        set { _fields.fullAudioMimeType = newValue }
    }
    public var fullAudioDurationSeconds: Int? {
        get { _box.value.fullAudioDurationSeconds }
        set { _fields.fullAudioDurationSeconds = newValue }
    }
    public var fullAudioByteSize: Int? {
        get { _box.value.fullAudioByteSize }
        set { _fields.fullAudioByteSize = newValue }
    }
    public var fullAudioVoiceName: String? {
        get { _box.value.fullAudioVoiceName }
        set { _fields.fullAudioVoiceName = newValue }
    }
    public var fullAudioFormat: AudioProductionFormat? {
        get { _box.value.fullAudioFormat }
        set { _fields.fullAudioFormat = newValue }
    }
    public var fullAudioPodcastStyle: PodcastStyle? {
        get { _box.value.fullAudioPodcastStyle }
        set { _fields.fullAudioPodcastStyle = newValue }
    }
    public var fullAudioCohostVoiceName: String? {
        get { _box.value.fullAudioCohostVoiceName }
        set { _fields.fullAudioCohostVoiceName = newValue }
    }
    public var fullAudioImmersive: ImmersivePodcastSettings? {
        get { _box.value.fullAudioImmersive }
        set { _fields.fullAudioImmersive = newValue }
    }
    public var fullAudioError: String? {
        get { _box.value.fullAudioError }
        set { _fields.fullAudioError = newValue }
    }
    public var audioVariants: [AudioVariant]? {
        get { _box.value.audioVariants }
        set { _fields.audioVariants = newValue }
    }
    public var audioActiveVariantId: String? {
        get { _box.value.audioActiveVariantId }
        set { _fields.audioActiveVariantId = newValue }
    }
    public var originKind: String? {
        get { _box.value.originKind }
        set { _fields.originKind = newValue }
    }
    public var whitePaperVariants: [WhitePaperVariant]? {
        get { _box.value.whitePaperVariants }
        set { _fields.whitePaperVariants = newValue }
    }
    public var whitePaperActiveVariantId: String? {
        get { _box.value.whitePaperActiveVariantId }
        set { _fields.whitePaperActiveVariantId = newValue }
    }
    public var whitePaperVariantStatus: String? {
        get { _box.value.whitePaperVariantStatus }
        set { _fields.whitePaperVariantStatus = newValue }
    }
    public var whitePaperVariantProgress: Int? {
        get { _box.value.whitePaperVariantProgress }
        set { _fields.whitePaperVariantProgress = newValue }
    }
    public var whitePaperVariantStage: String? {
        get { _box.value.whitePaperVariantStage }
        set { _fields.whitePaperVariantStage = newValue }
    }
    public var whitePaperVariantError: String? {
        get { _box.value.whitePaperVariantError }
        set { _fields.whitePaperVariantError = newValue }
    }
    public var enrichStatus: String? {
        get { _box.value.enrichStatus }
        set { _fields.enrichStatus = newValue }
    }
    public var enrichStage: String? {
        get { _box.value.enrichStage }
        set { _fields.enrichStage = newValue }
    }
    public var enrichError: String? {
        get { _box.value.enrichError }
        set { _fields.enrichError = newValue }
    }
    public var error: String? {
        get { _box.value.error }
        set { _fields.error = newValue }
    }
    public var createdAt: String {
        get { _box.value.createdAt }
        set { _fields.createdAt = newValue }
    }
    public var updatedAt: String {
        get { _box.value.updatedAt }
        set { _fields.updatedAt = newValue }
    }

    public init(
        id: String,
        userId: String = "local",
        actionItemId: String,
        query: String,
        title: String,
        subtitle: String? = nil,
        abstract: String = "",
        keyMetrics: [WhitePaperMetric]? = nil,
        markdown: String = "",
        sources: [GroundingSource] = [],
        userSources: [UserSourceAttachment]? = nil,
        assets: [WhitePaperAsset] = [],
        style: ReportStyle = .editorial,
        editorialVoice: EditorialVoice? = nil,
        citationCoverage: Double? = nil,
        qualityScore: Int? = nil,
        engine: String = "vertex-adk-multi-agent",
        status: WhitePaperJobStatus = .queued,
        stageLabel: String = "Queued...",
        progressPercent: Int = 0,
        wordCount: Int = 0,
        estimatedReadMinutes: Int = 1,
        googleDocId: String? = nil,
        googleDocUrl: String? = nil,
        googleDocThemeId: String? = nil,
        googleDocVariants: [GoogleDocVariant]? = nil,
        googleDriveFolderUrl: String? = nil,
        exportedToDriveAt: String? = nil,
        googleSlidesId: String? = nil,
        googleSlidesUrl: String? = nil,
        googleSlidesFolderUrl: String? = nil,
        googleSlidesTitle: String? = nil,
        googleSlidesStyle: ReportStyle? = nil,
        googleSlidesThemeId: String? = nil,
        googleSlidesMode: SlideDeckMode? = nil,
        googleSlidesCount: Int? = nil,
        googleSlidesVisualCount: Int? = nil,
        googleSlidesQaFixes: Int? = nil,
        googleSlidesStatus: WhitePaperSlidesStatus? = nil,
        googleSlidesProgress: Int? = nil,
        googleSlidesStage: String? = nil,
        googleSlidesError: String? = nil,
        slidesVariants: [SlidesVariant]? = nil,
        narrativeArcName: String? = nil,
        narrativeArcReasoning: String? = nil,
        editorialScoreSummary: String? = nil,
        exportedToSlidesAt: String? = nil,
        googleSheetId: String? = nil,
        googleSheetUrl: String? = nil,
        googleSheetFolderUrl: String? = nil,
        googleSheetTitle: String? = nil,
        googleSheetTabCount: Int? = nil,
        googleSheetRowCount: Int? = nil,
        googleSheetStatus: WhitePaperSheetStatus? = nil,
        googleSheetProgress: Int? = nil,
        googleSheetStage: String? = nil,
        googleSheetError: String? = nil,
        googleSheetThemeId: String? = nil,
        googleSheetSpecAssetId: String? = nil,
        googleSheetXlsxAssetId: String? = nil,
        googleSheetHtmlAssetId: String? = nil,
        sheetVariants: [SheetVariant]? = nil,
        exportedToSheetAt: String? = nil,
        infographicStatus: WhitePaperInfographicStatus? = nil,
        infographicProgress: Int? = nil,
        infographicStage: String? = nil,
        infographicOrientation: InfographicOrientation? = nil,
        infographicStyle: ReportStyle? = nil,
        infographicThemeId: String? = nil,
        infographicAssetId: String? = nil,
        infographicTitle: String? = nil,
        infographicCaption: String? = nil,
        infographicDriveUrl: String? = nil,
        infographicError: String? = nil,
        infographicVariants: [InfographicVariant]? = nil,
        exportedInfographicAt: String? = nil,
        videoStatus: WhitePaperVideoStatus? = nil,
        videoProgress: Int? = nil,
        videoStage: String? = nil,
        videoMode: VideoProductionMode? = nil,
        videoAspectRatio: VideoAspectRatio? = nil,
        videoNarrationFormat: VideoNarrationFormat? = nil,
        videoBurnCaptions: Bool? = nil,
        videoStyle: ReportStyle? = nil,
        videoThemeId: String? = nil,
        videoAssetId: String? = nil,
        videoThumbnailAssetId: String? = nil,
        videoVttAssetId: String? = nil,
        videoTitle: String? = nil,
        videoDurationSeconds: Int? = nil,
        videoByteSize: Int? = nil,
        videoChapters: [VideoChapter]? = nil,
        videoDriveUrl: String? = nil,
        videoError: String? = nil,
        videoVariants: [VideoVariant]? = nil,
        exportedVideoAt: String? = nil,
        parallaxStoryStatus: String? = nil,
        parallaxStoryProgress: Int? = nil,
        parallaxStoryStage: String? = nil,
        parallaxStoryStyle: String? = nil,
        parallaxStoryThemeId: String? = nil,
        parallaxStoryTitle: String? = nil,
        parallaxStorySceneCount: Int? = nil,
        parallaxStoryLayerCount: Int? = nil,
        parallaxStoryThumbnailAssetId: String? = nil,
        parallaxStoryActiveVariantId: String? = nil,
        parallaxStoryError: String? = nil,
        parallaxStoryVariants: [ParallaxStoryVariant]? = nil,
        exportedParallaxStoryAt: String? = nil,
        tutorialStatus: String? = nil,
        tutorialProgress: Int? = nil,
        tutorialStage: String? = nil,
        tutorialStyle: String? = nil,
        tutorialThemeId: String? = nil,
        tutorialTitle: String? = nil,
        tutorialLearnerName: String? = nil,
        tutorialSubject: String? = nil,
        tutorialCoachingMode: String? = nil,
        tutorialProblemCount: Int? = nil,
        tutorialPageCount: Int? = nil,
        tutorialPdfAssetId: String? = nil,
        tutorialHtmlAssetId: String? = nil,
        tutorialTexAssetId: String? = nil,
        tutorialThumbnailAssetId: String? = nil,
        tutorialDriveUrl: String? = nil,
        tutorialActiveVariantId: String? = nil,
        tutorialError: String? = nil,
        tutorialVariants: [TutorialVariant]? = nil,
        exportedTutorialAt: String? = nil,
        studyDeckStatus: String? = nil,
        studyDeckProgress: Int? = nil,
        studyDeckStage: String? = nil,
        studyDeckTitle: String? = nil,
        studyDeckCardCount: Int? = nil,
        studyDeckDueCount: Int? = nil,
        studyDeckActiveVariantId: String? = nil,
        studyDeckError: String? = nil,
        studyDeckVariants: [StudyDeckVariant]? = nil,
        explainerStatus: String? = nil,
        explainerProgress: Int? = nil,
        explainerStage: String? = nil,
        explainerTitle: String? = nil,
        explainerDomain: String? = nil,
        explainerThemeId: String? = nil,
        explainerControlCount: Int? = nil,
        explainerVisualCount: Int? = nil,
        explainerThumbnailAssetId: String? = nil,
        explainerActiveVariantId: String? = nil,
        explainerError: String? = nil,
        explainerVariants: [InteractiveExplainerVariant]? = nil,
        exportedExplainerAt: String? = nil,
        knowledgeMapStatus: String? = nil,
        knowledgeMapProgress: Int? = nil,
        knowledgeMapStage: String? = nil,
        knowledgeMapTitle: String? = nil,
        knowledgeMapMode: String? = nil,
        knowledgeMapThemeId: String? = nil,
        knowledgeMapNodeCount: Int? = nil,
        knowledgeMapEdgeCount: Int? = nil,
        knowledgeMapThumbnailAssetId: String? = nil,
        knowledgeMapActiveVariantId: String? = nil,
        knowledgeMapError: String? = nil,
        knowledgeMapVariants: [KnowledgeMapVariant]? = nil,
        practiceExamStatus: String? = nil,
        practiceExamProgress: Int? = nil,
        practiceExamStage: String? = nil,
        practiceExamTitle: String? = nil,
        practiceExamMode: String? = nil,
        practiceExamThemeId: String? = nil,
        practiceExamQuestionCount: Int? = nil,
        practiceExamLastScorePercent: Int? = nil,
        practiceExamThumbnailAssetId: String? = nil,
        practiceExamActiveVariantId: String? = nil,
        practiceExamError: String? = nil,
        practiceExamVariants: [PracticeExamVariant]? = nil,
        decisionMatrixStatus: String? = nil,
        decisionMatrixProgress: Int? = nil,
        decisionMatrixStage: String? = nil,
        decisionMatrixTitle: String? = nil,
        decisionMatrixThemeId: String? = nil,
        decisionMatrixOptionCount: Int? = nil,
        decisionMatrixWinnerName: String? = nil,
        decisionMatrixThumbnailAssetId: String? = nil,
        decisionMatrixActiveVariantId: String? = nil,
        decisionMatrixError: String? = nil,
        decisionMatrixVariants: [DecisionMatrixVariant]? = nil,
        shareToken: String? = nil,
        shareUrl: String? = nil,
        shareExpiresAt: String? = nil,
        shareAllowStudentSync: Bool? = nil,
        fullAudioStatus: WhitePaperAudioStatus? = nil,
        fullAudioProgress: Int? = nil,
        fullAudioStage: String? = nil,
        fullAudioAssetId: String? = nil,
        fullAudioFileName: String? = nil,
        fullAudioMimeType: String? = nil,
        fullAudioDurationSeconds: Int? = nil,
        fullAudioByteSize: Int? = nil,
        fullAudioVoiceName: String? = nil,
        fullAudioFormat: AudioProductionFormat? = nil,
        fullAudioPodcastStyle: PodcastStyle? = nil,
        fullAudioCohostVoiceName: String? = nil,
        fullAudioImmersive: ImmersivePodcastSettings? = nil,
        fullAudioError: String? = nil,
        audioVariants: [AudioVariant]? = nil,
        audioActiveVariantId: String? = nil,
        originKind: String? = nil,
        whitePaperVariants: [WhitePaperVariant]? = nil,
        whitePaperActiveVariantId: String? = nil,
        whitePaperVariantStatus: String? = nil,
        whitePaperVariantProgress: Int? = nil,
        whitePaperVariantStage: String? = nil,
        whitePaperVariantError: String? = nil,
        enrichStatus: String? = nil,
        enrichStage: String? = nil,
        enrichError: String? = nil,
        error: String? = nil,
        createdAt: String = DateFormatting.isoString(),
        updatedAt: String = DateFormatting.isoString()
    ) {
        self._box = Box(Fields(
            id: id,
            userId: userId,
            actionItemId: actionItemId,
            query: query,
            title: title,
            subtitle: subtitle,
            abstract: abstract,
            keyMetrics: keyMetrics,
            markdown: markdown,
            sources: sources,
            userSources: userSources,
            assets: assets,
            style: style,
            editorialVoice: editorialVoice,
            citationCoverage: citationCoverage,
            qualityScore: qualityScore,
            engine: engine,
            status: status,
            stageLabel: stageLabel,
            progressPercent: progressPercent,
            wordCount: wordCount,
            estimatedReadMinutes: estimatedReadMinutes,
            googleDocId: googleDocId,
            googleDocUrl: googleDocUrl,
            googleDocThemeId: googleDocThemeId,
            googleDocVariants: googleDocVariants,
            googleDriveFolderUrl: googleDriveFolderUrl,
            exportedToDriveAt: exportedToDriveAt,
            googleSlidesId: googleSlidesId,
            googleSlidesUrl: googleSlidesUrl,
            googleSlidesFolderUrl: googleSlidesFolderUrl,
            googleSlidesTitle: googleSlidesTitle,
            googleSlidesStyle: googleSlidesStyle,
            googleSlidesThemeId: googleSlidesThemeId,
            googleSlidesMode: googleSlidesMode,
            googleSlidesCount: googleSlidesCount,
            googleSlidesVisualCount: googleSlidesVisualCount,
            googleSlidesQaFixes: googleSlidesQaFixes,
            googleSlidesStatus: googleSlidesStatus,
            googleSlidesProgress: googleSlidesProgress,
            googleSlidesStage: googleSlidesStage,
            googleSlidesError: googleSlidesError,
            slidesVariants: slidesVariants,
            narrativeArcName: narrativeArcName,
            narrativeArcReasoning: narrativeArcReasoning,
            editorialScoreSummary: editorialScoreSummary,
            exportedToSlidesAt: exportedToSlidesAt,
            googleSheetId: googleSheetId,
            googleSheetUrl: googleSheetUrl,
            googleSheetFolderUrl: googleSheetFolderUrl,
            googleSheetTitle: googleSheetTitle,
            googleSheetTabCount: googleSheetTabCount,
            googleSheetRowCount: googleSheetRowCount,
            googleSheetStatus: googleSheetStatus,
            googleSheetProgress: googleSheetProgress,
            googleSheetStage: googleSheetStage,
            googleSheetError: googleSheetError,
            googleSheetThemeId: googleSheetThemeId,
            googleSheetSpecAssetId: googleSheetSpecAssetId,
            googleSheetXlsxAssetId: googleSheetXlsxAssetId,
            googleSheetHtmlAssetId: googleSheetHtmlAssetId,
            sheetVariants: sheetVariants,
            exportedToSheetAt: exportedToSheetAt,
            infographicStatus: infographicStatus,
            infographicProgress: infographicProgress,
            infographicStage: infographicStage,
            infographicOrientation: infographicOrientation,
            infographicStyle: infographicStyle,
            infographicThemeId: infographicThemeId,
            infographicAssetId: infographicAssetId,
            infographicTitle: infographicTitle,
            infographicCaption: infographicCaption,
            infographicDriveUrl: infographicDriveUrl,
            infographicError: infographicError,
            infographicVariants: infographicVariants,
            exportedInfographicAt: exportedInfographicAt,
            videoStatus: videoStatus,
            videoProgress: videoProgress,
            videoStage: videoStage,
            videoMode: videoMode,
            videoAspectRatio: videoAspectRatio,
            videoNarrationFormat: videoNarrationFormat,
            videoBurnCaptions: videoBurnCaptions,
            videoStyle: videoStyle,
            videoThemeId: videoThemeId,
            videoAssetId: videoAssetId,
            videoThumbnailAssetId: videoThumbnailAssetId,
            videoVttAssetId: videoVttAssetId,
            videoTitle: videoTitle,
            videoDurationSeconds: videoDurationSeconds,
            videoByteSize: videoByteSize,
            videoChapters: videoChapters,
            videoDriveUrl: videoDriveUrl,
            videoError: videoError,
            videoVariants: videoVariants,
            exportedVideoAt: exportedVideoAt,
            parallaxStoryStatus: parallaxStoryStatus,
            parallaxStoryProgress: parallaxStoryProgress,
            parallaxStoryStage: parallaxStoryStage,
            parallaxStoryStyle: parallaxStoryStyle,
            parallaxStoryThemeId: parallaxStoryThemeId,
            parallaxStoryTitle: parallaxStoryTitle,
            parallaxStorySceneCount: parallaxStorySceneCount,
            parallaxStoryLayerCount: parallaxStoryLayerCount,
            parallaxStoryThumbnailAssetId: parallaxStoryThumbnailAssetId,
            parallaxStoryActiveVariantId: parallaxStoryActiveVariantId,
            parallaxStoryError: parallaxStoryError,
            parallaxStoryVariants: parallaxStoryVariants,
            exportedParallaxStoryAt: exportedParallaxStoryAt,
            tutorialStatus: tutorialStatus,
            tutorialProgress: tutorialProgress,
            tutorialStage: tutorialStage,
            tutorialStyle: tutorialStyle,
            tutorialThemeId: tutorialThemeId,
            tutorialTitle: tutorialTitle,
            tutorialLearnerName: tutorialLearnerName,
            tutorialSubject: tutorialSubject,
            tutorialCoachingMode: tutorialCoachingMode,
            tutorialProblemCount: tutorialProblemCount,
            tutorialPageCount: tutorialPageCount,
            tutorialPdfAssetId: tutorialPdfAssetId,
            tutorialHtmlAssetId: tutorialHtmlAssetId,
            tutorialTexAssetId: tutorialTexAssetId,
            tutorialThumbnailAssetId: tutorialThumbnailAssetId,
            tutorialDriveUrl: tutorialDriveUrl,
            tutorialActiveVariantId: tutorialActiveVariantId,
            tutorialError: tutorialError,
            tutorialVariants: tutorialVariants,
            exportedTutorialAt: exportedTutorialAt,
            studyDeckStatus: studyDeckStatus,
            studyDeckProgress: studyDeckProgress,
            studyDeckStage: studyDeckStage,
            studyDeckTitle: studyDeckTitle,
            studyDeckCardCount: studyDeckCardCount,
            studyDeckDueCount: studyDeckDueCount,
            studyDeckActiveVariantId: studyDeckActiveVariantId,
            studyDeckError: studyDeckError,
            studyDeckVariants: studyDeckVariants,
            explainerStatus: explainerStatus,
            explainerProgress: explainerProgress,
            explainerStage: explainerStage,
            explainerTitle: explainerTitle,
            explainerDomain: explainerDomain,
            explainerThemeId: explainerThemeId,
            explainerControlCount: explainerControlCount,
            explainerVisualCount: explainerVisualCount,
            explainerThumbnailAssetId: explainerThumbnailAssetId,
            explainerActiveVariantId: explainerActiveVariantId,
            explainerError: explainerError,
            explainerVariants: explainerVariants,
            exportedExplainerAt: exportedExplainerAt,
            knowledgeMapStatus: knowledgeMapStatus,
            knowledgeMapProgress: knowledgeMapProgress,
            knowledgeMapStage: knowledgeMapStage,
            knowledgeMapTitle: knowledgeMapTitle,
            knowledgeMapMode: knowledgeMapMode,
            knowledgeMapThemeId: knowledgeMapThemeId,
            knowledgeMapNodeCount: knowledgeMapNodeCount,
            knowledgeMapEdgeCount: knowledgeMapEdgeCount,
            knowledgeMapThumbnailAssetId: knowledgeMapThumbnailAssetId,
            knowledgeMapActiveVariantId: knowledgeMapActiveVariantId,
            knowledgeMapError: knowledgeMapError,
            knowledgeMapVariants: knowledgeMapVariants,
            practiceExamStatus: practiceExamStatus,
            practiceExamProgress: practiceExamProgress,
            practiceExamStage: practiceExamStage,
            practiceExamTitle: practiceExamTitle,
            practiceExamMode: practiceExamMode,
            practiceExamThemeId: practiceExamThemeId,
            practiceExamQuestionCount: practiceExamQuestionCount,
            practiceExamLastScorePercent: practiceExamLastScorePercent,
            practiceExamThumbnailAssetId: practiceExamThumbnailAssetId,
            practiceExamActiveVariantId: practiceExamActiveVariantId,
            practiceExamError: practiceExamError,
            practiceExamVariants: practiceExamVariants,
            decisionMatrixStatus: decisionMatrixStatus,
            decisionMatrixProgress: decisionMatrixProgress,
            decisionMatrixStage: decisionMatrixStage,
            decisionMatrixTitle: decisionMatrixTitle,
            decisionMatrixThemeId: decisionMatrixThemeId,
            decisionMatrixOptionCount: decisionMatrixOptionCount,
            decisionMatrixWinnerName: decisionMatrixWinnerName,
            decisionMatrixThumbnailAssetId: decisionMatrixThumbnailAssetId,
            decisionMatrixActiveVariantId: decisionMatrixActiveVariantId,
            decisionMatrixError: decisionMatrixError,
            decisionMatrixVariants: decisionMatrixVariants,
            shareToken: shareToken,
            shareUrl: shareUrl,
            shareExpiresAt: shareExpiresAt,
            shareAllowStudentSync: shareAllowStudentSync,
            fullAudioStatus: fullAudioStatus,
            fullAudioProgress: fullAudioProgress,
            fullAudioStage: fullAudioStage,
            fullAudioAssetId: fullAudioAssetId,
            fullAudioFileName: fullAudioFileName,
            fullAudioMimeType: fullAudioMimeType,
            fullAudioDurationSeconds: fullAudioDurationSeconds,
            fullAudioByteSize: fullAudioByteSize,
            fullAudioVoiceName: fullAudioVoiceName,
            fullAudioFormat: fullAudioFormat,
            fullAudioPodcastStyle: fullAudioPodcastStyle,
            fullAudioCohostVoiceName: fullAudioCohostVoiceName,
            fullAudioImmersive: fullAudioImmersive,
            fullAudioError: fullAudioError,
            audioVariants: audioVariants,
            audioActiveVariantId: audioActiveVariantId,
            originKind: originKind,
            whitePaperVariants: whitePaperVariants,
            whitePaperActiveVariantId: whitePaperActiveVariantId,
            whitePaperVariantStatus: whitePaperVariantStatus,
            whitePaperVariantProgress: whitePaperVariantProgress,
            whitePaperVariantStage: whitePaperVariantStage,
            whitePaperVariantError: whitePaperVariantError,
            enrichStatus: enrichStatus,
            enrichStage: enrichStage,
            enrichError: enrichError,
            error: error,
            createdAt: createdAt,
            updatedAt: updatedAt
        ))
    }

    public var coverAsset: WhitePaperAsset? {
        assets.first(where: { $0.kind == .cover })
    }

    public var figureAssets: [WhitePaperAsset] {
        assets.filter { $0.kind != .cover }
    }

    public var hasCompletedFullAudio: Bool {
        if let variants = audioVariants, !variants.isEmpty { return true }
        return fullAudioStatus == .completed && (fullAudioAssetId?.isEmpty == false)
    }

    public var resolvedAudioVariants: [AudioVariant] {
        if let variants = audioVariants, !variants.isEmpty {
            return variants
        }
        guard fullAudioStatus == .completed,
              let audioAssetId = fullAudioAssetId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !audioAssetId.isEmpty else {
            return []
        }
        let format = fullAudioFormat ?? .audiobook
        return [
            AudioVariant(
                id: audioAssetId,
                title: title,
                format: format,
                podcastStyle: fullAudioPodcastStyle,
                voiceName: fullAudioVoiceName,
                cohostVoiceName: fullAudioCohostVoiceName,
                immersive: fullAudioImmersive,
                assetId: audioAssetId,
                transcriptAssetId: nil,
                fileName: fullAudioFileName,
                mimeType: fullAudioMimeType,
                durationSeconds: fullAudioDurationSeconds ?? 0,
                byteSize: fullAudioByteSize,
                chapterCount: nil,
                turnCount: nil,
                chapters: nil,
                createdAt: updatedAt,
                updatedAt: updatedAt
            )
        ]
    }

    public var isGeneratingFullAudio: Bool {
        fullAudioStatus?.isInProgress == true
    }

    public var hasCompletedGoogleSlides: Bool {
        guard googleSlidesStatus == .completed else { return false }
        if let url = googleSlidesUrl, !url.isEmpty { return true }
        if let variants = slidesVariants, !variants.isEmpty { return true }
        return false
    }

    public var isGeneratingGoogleSlides: Bool {
        googleSlidesStatus?.isInProgress == true
    }

    public var resolvedSheetVariants: [SheetVariant] {
        if let variants = sheetVariants, !variants.isEmpty {
            return variants
        }
        guard googleSheetStatus == .completed || (googleSheetUrl?.isEmpty == false) else { return [] }
        let cleanUrl = googleSheetUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSpec = googleSheetSpecAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (cleanUrl?.isEmpty == false) || (cleanSpec?.isEmpty == false) else { return [] }
        let sid = googleSheetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            SheetVariant(
                id: (sid?.isEmpty == false ? sid! : "sheet-main"),
                sheetId: sid?.isEmpty == false ? sid : nil,
                sheetUrl: cleanUrl?.isEmpty == false ? cleanUrl : nil,
                folderUrl: googleSheetFolderUrl,
                title: (googleSheetTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? googleSheetTitle! : title),
                style: style,
                visualThemeId: googleSheetThemeId,
                tabCount: max(1, googleSheetTabCount ?? 1),
                rowCount: max(0, googleSheetRowCount ?? 0),
                specAssetId: cleanSpec?.isEmpty == false ? cleanSpec : nil,
                xlsxAssetId: googleSheetXlsxAssetId,
                htmlAssetId: googleSheetHtmlAssetId,
                syncedToGoogleSheets: cleanUrl?.isEmpty == false,
                createdAt: exportedToSheetAt ?? updatedAt
            )
        ]
    }

    public var hasCompletedGoogleSheet: Bool {
        guard googleSheetStatus == .completed else { return false }
        if !resolvedSheetVariants.isEmpty { return true }
        if let url = googleSheetUrl, !url.isEmpty { return true }
        if let spec = googleSheetSpecAssetId, !spec.isEmpty { return true }
        return false
    }

    public var isGeneratingGoogleSheet: Bool {
        googleSheetStatus?.isInProgress == true
    }

    public var hasCompletedInfographic: Bool {
        guard infographicStatus == .completed else { return false }
        if let assetId = infographicAssetId, !assetId.isEmpty { return true }
        if let variants = infographicVariants, !variants.isEmpty { return true }
        return false
    }

    public var isGeneratingInfographic: Bool {
        infographicStatus?.isInProgress == true
    }

    public var hasCompletedVideo: Bool {
        guard videoStatus == .completed else { return false }
        if let id = videoAssetId, !id.isEmpty { return true }
        if let vars = videoVariants, !vars.isEmpty { return true }
        return false
    }

    public var isGeneratingVideo: Bool {
        videoStatus?.isInProgress == true
    }

    public var activeParallaxStoryVariant: ParallaxStoryVariant? {
        let variants = parallaxStoryVariants ?? []
        guard !variants.isEmpty else { return nil }
        if let activeId = parallaxStoryActiveVariantId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !activeId.isEmpty,
           let matched = variants.first(where: { $0.id == activeId }) {
            return matched
        }
        return variants.last
    }

    public var hasParallaxStory: Bool {
        let variants = parallaxStoryVariants ?? []
        if !variants.isEmpty {
            return true
        }
        return parallaxStoryStatus == WhitePaperParallaxStoryStatus.completed.rawValue
    }

    public var isParallaxStoryRunning: Bool {
        guard let raw = parallaxStoryStatus,
              let parsed = WhitePaperParallaxStoryStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var activeTutorialVariant: TutorialVariant? {
        let variants = tutorialVariants ?? []
        guard !variants.isEmpty else { return nil }
        if let activeId = tutorialActiveVariantId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !activeId.isEmpty,
           let matched = variants.first(where: { $0.id == activeId }) {
            return matched
        }
        return variants.last
    }

    public var hasTutorial: Bool {
        let variants = tutorialVariants ?? []
        if !variants.isEmpty { return true }
        return tutorialStatus == WhitePaperTutorialStatus.completed.rawValue
    }

    public var isTutorialRunning: Bool {
        guard let raw = tutorialStatus,
              let parsed = WhitePaperTutorialStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var activeStudyDeckVariant: StudyDeckVariant? {
        let variants = studyDeckVariants ?? []
        guard !variants.isEmpty else { return nil }
        if let activeId = studyDeckActiveVariantId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !activeId.isEmpty,
           let matched = variants.first(where: { $0.id == activeId }) {
            return matched
        }
        return variants.last
    }

    public var hasStudyDeck: Bool {
        let variants = studyDeckVariants ?? []
        if !variants.isEmpty { return true }
        return studyDeckStatus == WhitePaperStudyDeckStatus.completed.rawValue
    }

    public var isStudyDeckRunning: Bool {
        guard let raw = studyDeckStatus,
              let parsed = WhitePaperStudyDeckStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var activeExplainerVariant: InteractiveExplainerVariant? {
        let variants = explainerVariants ?? []
        guard !variants.isEmpty else { return nil }
        if let activeId = explainerActiveVariantId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !activeId.isEmpty,
           let matched = variants.first(where: { $0.id == activeId }) {
            return matched
        }
        return variants.last
    }

    public var hasInteractiveExplainer: Bool {
        let variants = explainerVariants ?? []
        if !variants.isEmpty { return true }
        return explainerStatus == WhitePaperExplainerStatus.completed.rawValue
    }

    public var isInteractiveExplainerRunning: Bool {
        guard let raw = explainerStatus,
              let parsed = WhitePaperExplainerStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var activeKnowledgeMapVariant: KnowledgeMapVariant? {
        let variants = knowledgeMapVariants ?? []
        guard !variants.isEmpty else { return nil }
        if let activeId = knowledgeMapActiveVariantId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !activeId.isEmpty,
           let matched = variants.first(where: { $0.id == activeId }) {
            return matched
        }
        return variants.last
    }

    public var hasKnowledgeMap: Bool {
        let variants = knowledgeMapVariants ?? []
        if !variants.isEmpty { return true }
        return knowledgeMapStatus == WhitePaperKnowledgeMapStatus.completed.rawValue
    }

    public var isKnowledgeMapRunning: Bool {
        guard let raw = knowledgeMapStatus,
              let parsed = WhitePaperKnowledgeMapStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var activePracticeExamVariant: PracticeExamVariant? {
        let variants = practiceExamVariants ?? []
        guard !variants.isEmpty else { return nil }
        if let activeId = practiceExamActiveVariantId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !activeId.isEmpty,
           let matched = variants.first(where: { $0.id == activeId }) {
            return matched
        }
        return variants.last
    }

    public var hasPracticeExam: Bool {
        let variants = practiceExamVariants ?? []
        if !variants.isEmpty { return true }
        return practiceExamStatus == WhitePaperPracticeExamStatus.completed.rawValue
    }

    public var isPracticeExamRunning: Bool {
        guard let raw = practiceExamStatus,
              let parsed = WhitePaperPracticeExamStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var activeDecisionMatrixVariant: DecisionMatrixVariant? {
        let variants = decisionMatrixVariants ?? []
        guard !variants.isEmpty else { return nil }
        if let activeId = decisionMatrixActiveVariantId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !activeId.isEmpty,
           let matched = variants.first(where: { $0.id == activeId }) {
            return matched
        }
        return variants.last
    }

    public var hasDecisionMatrix: Bool {
        let variants = decisionMatrixVariants ?? []
        if !variants.isEmpty { return true }
        return decisionMatrixStatus == WhitePaperDecisionMatrixStatus.completed.rawValue
    }

    public var isDecisionMatrixRunning: Bool {
        guard let raw = decisionMatrixStatus,
              let parsed = WhitePaperDecisionMatrixStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var resolvedVideoVariants: [VideoVariant] {
        if let variants = videoVariants, !variants.isEmpty {
            return variants
        }
        guard hasCompletedVideo else { return [] }
        let assetId: String
        if let rawId = videoAssetId, !rawId.isEmpty {
            assetId = rawId
        } else {
            assetId = "video-main"
        }
        let resolvedStyle = videoStyle ?? style
        let theme = VisualThemePreset.resolve(videoThemeId, fallbackStyle: resolvedStyle)
        let resolvedTitle: String
        if let rawTitle = videoTitle, !rawTitle.isEmpty {
            resolvedTitle = rawTitle
        } else {
            resolvedTitle = title
        }
        return [
            VideoVariant(
                id: assetId,
                assetId: assetId,
                thumbnailAssetId: videoThumbnailAssetId,
                vttAssetId: videoVttAssetId,
                mode: videoMode ?? .explainer,
                aspectRatio: videoAspectRatio ?? .landscape,
                narrationFormat: videoNarrationFormat ?? .twoHost,
                burnCaptions: videoBurnCaptions ?? true,
                style: resolvedStyle,
                visualThemeId: theme.id,
                visualThemeName: theme.name,
                title: resolvedTitle,
                durationSeconds: videoDurationSeconds,
                byteSize: videoByteSize,
                sceneCount: nil,
                chapters: videoChapters,
                driveUrl: videoDriveUrl,
                createdAt: exportedVideoAt ?? updatedAt
            )
        ]
    }

    public var formattedVideoDuration: String? {
        guard let secs = videoDurationSeconds, secs > 0 else { return nil }
        let mins = secs / 60
        let rem = secs % 60
        return String(format: "%d:%02d", mins, rem)
    }

    public static func briefVideoReportId(for actionItemId: String) -> String {
        let stripped = actionItemId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
        let safe = stripped.isEmpty ? "item" : String(stripped.prefix(64))
        return String("wp_vid_\(safe)".prefix(64))
    }

    public var resolvedInfographicVariants: [InfographicVariant] {
        if let variants = infographicVariants, !variants.isEmpty {
            return variants
        }
        guard infographicStatus == .completed else { return [] }
        let assetId = (infographicAssetId?.isEmpty == false) ? infographicAssetId! : "infographic-main"
        let resolvedStyle = infographicStyle ?? style
        let theme = VisualThemePreset.resolve(infographicThemeId, fallbackStyle: resolvedStyle)
        let resolvedTitle = (infographicTitle?.isEmpty == false) ? infographicTitle! : title
        return [
            InfographicVariant(
                id: assetId,
                assetId: assetId,
                orientation: infographicOrientation ?? .portrait,
                style: resolvedStyle,
                visualThemeId: theme.id,
                visualThemeName: theme.name,
                title: resolvedTitle,
                caption: infographicCaption,
                driveUrl: infographicDriveUrl,
                createdAt: exportedInfographicAt ?? updatedAt
            )
        ]
    }

    public var resolvedSlidesVariants: [SlidesVariant] {
        if let variants = slidesVariants, !variants.isEmpty {
            return variants
        }
        guard let url = googleSlidesUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
            return []
        }
        let slidesId = (googleSlidesId?.isEmpty == false) ? googleSlidesId! : "slides-legacy"
        let resolvedStyle = googleSlidesStyle ?? style
        let theme = VisualThemePreset.resolve(googleSlidesThemeId, fallbackStyle: resolvedStyle)
        let resolvedTitle = (googleSlidesTitle?.isEmpty == false) ? googleSlidesTitle! : title
        return [
            SlidesVariant(
                id: slidesId,
                slidesId: slidesId,
                slidesUrl: url,
                folderUrl: googleSlidesFolderUrl,
                title: resolvedTitle,
                style: resolvedStyle,
                visualThemeId: theme.id,
                visualThemeName: theme.name,
                deckMode: googleSlidesMode ?? .strategy,
                slideCount: googleSlidesCount,
                narrativeArcName: narrativeArcName,
                createdAt: exportedToSlidesAt ?? updatedAt
            )
        ]
    }

    public var resolvedGoogleDocVariants: [GoogleDocVariant] {
        if let variants = googleDocVariants, !variants.isEmpty {
            return variants
        }
        guard let url = googleDocUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
            return []
        }
        let docId = (googleDocId?.isEmpty == false) ? googleDocId! : "doc-legacy"
        let theme = VisualThemePreset.resolve(googleDocThemeId, fallbackStyle: style)
        return [
            GoogleDocVariant(
                id: docId,
                docId: docId,
                docUrl: url,
                folderUrl: googleDriveFolderUrl,
                title: title,
                style: style,
                visualThemeId: theme.id,
                visualThemeName: theme.name,
                createdAt: exportedToDriveAt ?? updatedAt
            )
        ]
    }

    public var formattedFullAudioDuration: String? {
        guard let secs = fullAudioDurationSeconds, secs > 0 else { return nil }
        let mins = secs / 60
        let rem = secs % 60
        return String(format: "%d:%02d", mins, rem)
    }

    // MARK: - Unified Project Knowledge & Peer-Artifact Studio Helpers (v2.8.0)

    public var effectiveOriginKind: ProjectOriginKind {
        if let raw = originKind?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = ProjectOriginKind(rawValue: raw) {
            return parsed
        }
        let uCount = userSources?.count ?? 0
        let wCount = sources.count
        if uCount > 0 && wCount == 0 {
            return .userSources
        }
        if uCount > 0 && wCount > 0 {
            return .hybrid
        }
        return .webResearch
    }

    public var isWhitePaperVariantRunning: Bool {
        guard let status = whitePaperVariantStatus else { return false }
        return status == "queued" || status == "writing"
    }

    public var isEnrichingResearch: Bool {
        guard let status = enrichStatus else { return false }
        return status == "queued" || status == "running"
    }

    public var effectiveWhitePaperVariants: [WhitePaperVariant] {
        let list = whitePaperVariants ?? []
        if !list.isEmpty {
            return list
        }
        if status == .completed
            && wordCount >= 120
            && engine != "byos-source-ingest"
            && effectiveOriginKind != .userSources {
            return [
                WhitePaperVariant(
                    id: "wpv_primary",
                    title: title,
                    subtitle: subtitle,
                    abstract: abstract,
                    style: style.rawValue,
                    editorialVoice: editorialVoice?.rawValue,
                    visualThemeId: style.rawValue,
                    visualThemeName: style.displayName,
                    lengthPreset: wordCount < 2000 ? "brief" : "comprehensive",
                    wordCount: wordCount,
                    estimatedReadMinutes: estimatedReadMinutes,
                    markdownAssetId: nil,
                    createdAt: createdAt
                )
            ]
        }
        return []
    }

    public var activeWhitePaperVariant: WhitePaperVariant? {
        let variants = effectiveWhitePaperVariants
        guard !variants.isEmpty else { return nil }
        if let activeId = whitePaperActiveVariantId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !activeId.isEmpty,
           let matched = variants.first(where: { $0.id == activeId }) {
            return matched
        }
        return variants.last
    }

    private static func peerKindSortOrder(_ kind: PeerArtifactKind) -> Int {
        switch kind {
        case .whitePaper: return 0
        case .tutorial: return 1
        case .studyDeck: return 2
        case .interactiveExplainer: return 3
        case .knowledgeMap: return 4
        case .practiceExam: return 5
        case .decisionMatrix: return 6
        case .video: return 7
        case .parallaxStory: return 8
        case .audio: return 9
        case .infographic: return 10
        case .slides: return 11
        case .googleDoc: return 12
        case .googleSheet: return 13
        }
    }

    public func tutorialMasterySnapshot() -> ProjectTutorialMasterySnapshot? {
        let all = tutorialVariants ?? []
        guard !all.isEmpty else { return nil }
        let studyVariants = all.filter { $0.isCramSheet != true }
        let hasCram = all.contains { $0.isCramSheet == true }
        guard !studyVariants.isEmpty else { return nil }

        var totalProblems = 0
        var mastered = 0
        var revisit = 0
        var stuck = 0
        var flaggedNotes: [StudentFlaggedProblemNote] = []

        for variant in studyVariants {
            let count = max(variant.problemCount, variant.problemProgress?.count ?? 0)
            totalProblems += count
            for (probId, entry) in (variant.problemProgress ?? [:]) {
                switch entry.status {
                case .mastered: mastered += 1
                case .revisit: revisit += 1
                case .stuck: stuck += 1
                case .unreviewed: break
                }
                if let rawNote = entry.note?.trimmingCharacters(in: .whitespacesAndNewlines), !rawNote.isEmpty {
                    flaggedNotes.append(StudentFlaggedProblemNote(
                        problemId: probId,
                        status: entry.status,
                        note: rawNote,
                        updatedAt: entry.updatedAt
                    ))
                }
            }
        }
        flaggedNotes.sort { $0.updatedAt > $1.updatedAt }
        let unreviewed = max(0, totalProblems - mastered - revisit - stuck)
        let primary = studyVariants.last ?? all.last
        return ProjectTutorialMasterySnapshot(
            tutorialCount: studyVariants.count,
            totalProblems: totalProblems,
            mastered: mastered,
            revisit: revisit,
            stuck: stuck,
            unreviewed: unreviewed,
            hasCramSheet: hasCram,
            primarySubject: primary?.parsedSubject ?? .math,
            learnerName: primary?.learnerName,
            latestVariantId: primary?.id,
            flaggedNotes: flaggedNotes
        )
    }

    public func unifiedArtifacts() -> [UnifiedArtifactDescriptor] {
        var items: [UnifiedArtifactDescriptor] = []

        // 1. White Paper variants (including synthesized legacy primary when applicable)
        let wpVariants = effectiveWhitePaperVariants
        for v in wpVariants {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? title : trimmedTitle
            let badge: String
            if let presetRaw = v.lengthPreset?.trimmingCharacters(in: .whitespacesAndNewlines),
               let preset = WhitePaperLengthPreset(rawValue: presetRaw) {
                badge = preset.displayName
            } else if v.wordCount > 0 {
                badge = "\(max(1, v.estimatedReadMinutes)) min"
            } else {
                badge = PeerArtifactKind.whitePaper.shortLabel
            }
            var subtitleParts: [String] = []
            let rawThemeName = v.visualThemeName.trimmingCharacters(in: .whitespacesAndNewlines)
            let isTufteStyle = v.style.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == ReportStyle.tufte.rawValue
            let themeName = (isTufteStyle && rawThemeName.caseInsensitiveCompare(ReportStyle.tufte.displayName) != .orderedSame)
                ? ReportStyle.tufte.displayName
                : rawThemeName
            if !themeName.isEmpty {
                subtitleParts.append(themeName)
            }
            if v.wordCount > 0 {
                subtitleParts.append("\(max(1, v.estimatedReadMinutes)) min read")
            }
            let subtitleText = subtitleParts.isEmpty
                ? PeerArtifactKind.whitePaper.displayName
                : subtitleParts.joined(separator: " · ")

            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .whitePaper, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .whitePaper,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitleText,
                    badge: badge,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: coverAsset?.id,
                    externalURL: nil,
                    createdAt: v.createdAt
                )
            )
        }

        // 1b. Tutorial variants
        let tutorials = tutorialVariants ?? []
        for v in tutorials {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? title : trimmedTitle
            let probLabel = v.problemCount == 1 ? "1 problem" : "\(v.problemCount) problems"
            let badge: String
            if v.isCramSheet == true {
                badge = v.pageCount.map { "\($0)p Cram" } ?? "Cram Sheet"
            } else if v.isWeakSpotDrill == true {
                badge = v.pageCount.map { "\($0)p Drill" } ?? "Weak-Spot Drill"
            } else if let pages = v.pageCount, pages > 0 {
                badge = "\(pages)p PDF"
            } else if v.problemCount > 0 {
                badge = "\(v.problemCount) prob"
            } else {
                badge = PeerArtifactKind.tutorial.shortLabel
            }
            var subtitleParts: [String] = []
            if let learner = v.learnerName?.trimmingCharacters(in: .whitespacesAndNewlines), !learner.isEmpty {
                subtitleParts.append("For \(learner)")
            }
            subtitleParts.append(v.parsedSubject.shortName)
            if v.problemCount > 0 {
                subtitleParts.append(probLabel)
            }
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .tutorial, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .tutorial,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitleParts.joined(separator: " · "),
                    badge: badge,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: v.thumbnailAssetId,
                    externalURL: v.driveUrl,
                    createdAt: v.createdAt
                )
            )
        }

        // 1c. Study Deck variants
        let studyDecks = studyDeckVariants ?? []
        for v in studyDecks {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? "\(title) Flashcards" : trimmedTitle
            let badge = v.dueCount > 0 ? "\(v.dueCount) due" : "\(v.cardCount) cards"
            var subtitleParts: [String] = [v.parsedSubject.shortName, "\(v.cardCount) cards"]
            if v.masteredCount > 0 {
                subtitleParts.append("\(v.masteredCount) mastered")
            }
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .studyDeck, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .studyDeck,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitleParts.joined(separator: " · "),
                    badge: badge,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: v.thumbnailAssetId,
                    externalURL: nil,
                    createdAt: v.createdAt
                )
            )
        }

        // 1d. Interactive Explainer variants
        let explainers = explainerVariants ?? []
        for v in explainers {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? "\(title) Model" : trimmedTitle
            let badge = "\(v.controlCount) levers"
            let subtitle = "\(v.parsedDomain.shortName) · \(v.controlCount) levers · \(v.visualCount) visuals"
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .interactiveExplainer, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .interactiveExplainer,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitle,
                    badge: badge,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: v.thumbnailAssetId,
                    externalURL: nil,
                    createdAt: v.createdAt
                )
            )
        }

        // 1e. Knowledge Map variants
        let knowledgeMaps = knowledgeMapVariants ?? []
        for v in knowledgeMaps {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? "\(title) Map" : trimmedTitle
            let badge = "\(v.nodeCount) nodes"
            let subtitle = "\(v.parsedMode.shortName) · \(v.nodeCount) nodes · \(v.edgeCount) links"
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .knowledgeMap, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .knowledgeMap,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitle,
                    badge: badge,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: v.thumbnailAssetId,
                    externalURL: nil,
                    createdAt: v.createdAt
                )
            )
        }

        // 1f. Practice Exam variants
        let exams = practiceExamVariants ?? []
        for v in exams {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? "\(title) Exam" : trimmedTitle
            let badge: String
            if let best = v.bestScorePercent, v.attemptCount > 0 {
                badge = "Best \(best)%"
            } else {
                badge = "\(v.timeLimitMinutes)m · \(v.questionCount)Q"
            }
            let subtitle = "\(v.parsedMode.shortName) · \(v.questionCount) questions · \(v.timeLimitMinutes) min"
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .practiceExam, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .practiceExam,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitle,
                    badge: badge,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: v.thumbnailAssetId,
                    externalURL: nil,
                    createdAt: v.createdAt
                )
            )
        }

        // 1g. Decision Matrix variants
        let matrices = decisionMatrixVariants ?? []
        for v in matrices {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? "\(title) Decision Matrix" : trimmedTitle
            let badge = v.winnerName?.isEmpty == false ? "Top: \(v.winnerName!.prefix(14))" : "\(v.optionCount) options"
            let subtitle = "\(v.optionCount) options · \(v.criterionCount) weighted criteria"
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .decisionMatrix, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .decisionMatrix,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitle,
                    badge: badge,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: v.thumbnailAssetId,
                    externalURL: nil,
                    createdAt: v.createdAt
                )
            )
        }

        // 2. Video variants (or legacy videoAssetId when completed)
        let rawVideos = videoVariants ?? []
        let videosToEmit: [VideoVariant]
        if !rawVideos.isEmpty {
            videosToEmit = rawVideos
        } else if videoStatus == .completed,
                  let rawVideoAssetId = videoAssetId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawVideoAssetId.isEmpty {
            videosToEmit = resolvedVideoVariants
        } else {
            videosToEmit = []
        }
        for v in videosToEmit {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? title : trimmedTitle
            var subtitleParts: [String] = [v.mode.shortName, v.aspectRatio.shortName]
            if let dur = v.formattedDuration {
                subtitleParts.append(dur)
            }
            let thumb: String?
            if let t = v.thumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                thumb = t
            } else if let fallbackT = videoThumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !fallbackT.isEmpty {
                thumb = fallbackT
            } else {
                thumb = nil
            }
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .video, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .video,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitleParts.joined(separator: " · "),
                    badge: v.formattedDuration ?? v.mode.shortName,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: thumb,
                    externalURL: v.driveUrl,
                    createdAt: v.createdAt
                )
            )
        }

        // 3. 2.5D Parallax Story variants
        let stories = parallaxStoryVariants ?? []
        for v in stories {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? title : trimmedTitle
            let sceneLabel = v.sceneCount == 1 ? "1 scene" : "\(v.sceneCount) scenes"
            let badge = v.sceneCount > 0 ? sceneLabel : PeerArtifactKind.parallaxStory.shortLabel
            var subtitleParts: [String] = []
            let rawThemeName = v.visualThemeName.trimmingCharacters(in: .whitespacesAndNewlines)
            let isTufteStyle = v.style.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == ReportStyle.tufte.rawValue
            let themeName = (isTufteStyle && rawThemeName.caseInsensitiveCompare(ReportStyle.tufte.displayName) != .orderedSame)
                ? ReportStyle.tufte.displayName
                : rawThemeName
            if !themeName.isEmpty {
                subtitleParts.append(themeName)
            }
            if v.sceneCount > 0 {
                subtitleParts.append(sceneLabel)
            }
            let thumb: String?
            if let t = v.thumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                thumb = t
            } else if let firstScene = v.scenes.first?.sceneAssetId.trimmingCharacters(in: .whitespacesAndNewlines), !firstScene.isEmpty {
                thumb = firstScene
            } else {
                thumb = nil
            }
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .parallaxStory, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .parallaxStory,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitleParts.isEmpty
                        ? PeerArtifactKind.parallaxStory.displayName
                        : subtitleParts.joined(separator: " · "),
                    badge: badge,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: thumb,
                    externalURL: nil,
                    createdAt: v.createdAt
                )
            )
        }

        // 4. Full Audio variants (or legacy single fullAudioAssetId)
        for v in resolvedAudioVariants {
            var subtitleParts: [String] = [v.format.displayName]
            if let style = v.podcastStyle, v.format != .audiobook {
                subtitleParts.append(style.displayName)
            }
            if let cast = v.castLabel {
                subtitleParts.append(cast)
            }
            if let dur = v.formattedDuration {
                subtitleParts.append(dur)
            }
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? title : trimmedTitle
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .audio, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .audio,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitleParts.joined(separator: " · "),
                    badge: v.formattedDuration ?? v.format.shortName,
                    visualThemeId: nil,
                    thumbnailAssetId: nil,
                    externalURL: nil,
                    createdAt: v.createdAt
                )
            )
        }

        // 5. 4K Infographic Poster variants (or legacy infographicAssetId when completed)
        let rawInfographics = infographicVariants ?? []
        let infographicsToEmit: [InfographicVariant]
        if !rawInfographics.isEmpty {
            infographicsToEmit = rawInfographics
        } else if infographicStatus == .completed,
                  let rawInfoAssetId = infographicAssetId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawInfoAssetId.isEmpty {
            infographicsToEmit = resolvedInfographicVariants
        } else {
            infographicsToEmit = []
        }
        for v in infographicsToEmit {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? title : trimmedTitle
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .infographic, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .infographic,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: "\(v.visualThemeName) · \(v.orientation.displayName)",
                    badge: v.orientation.shortName,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: v.assetId,
                    externalURL: v.driveUrl,
                    createdAt: v.createdAt
                )
            )
        }

        // 6. Google Slides variants (or legacy googleSlidesUrl when completed)
        let rawSlides = slidesVariants ?? []
        let slidesToEmit: [SlidesVariant]
        if !rawSlides.isEmpty {
            slidesToEmit = rawSlides
        } else if googleSlidesStatus == .completed,
                  let rawSlidesUrl = googleSlidesUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawSlidesUrl.isEmpty {
            slidesToEmit = resolvedSlidesVariants
        } else {
            slidesToEmit = []
        }
        for v in slidesToEmit {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? title : trimmedTitle
            let badge: String
            let subtitleText: String
            if let count = v.slideCount, count > 0 {
                let countLabel = count == 1 ? "1 slide" : "\(count) slides"
                badge = countLabel
                subtitleText = "\(v.visualThemeName) · \(countLabel)"
            } else {
                badge = v.deckMode.shortName
                subtitleText = "\(v.visualThemeName) · \(v.deckMode.shortName)"
            }
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .slides, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .slides,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitleText,
                    badge: badge,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: v.thumbnailAssetId,
                    externalURL: v.slidesUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : v.slidesUrl,
                    createdAt: v.createdAt
                )
            )
        }

        // 7. Purpose-Built Document / Google Doc variants (or legacy googleDocUrl)
        let docsToEmit = resolvedGoogleDocVariants
        for v in docsToEmit {
            let trimmedTitle = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty ? title : trimmedTitle
            let tmpl = v.parsedTemplateKind
            var subtitleParts: [String] = [tmpl.shortName]
            if let wc = v.wordCount, wc > 0 {
                subtitleParts.append("\(wc) words")
            }
            if v.hasNativeDocument {
                subtitleParts.append(v.isSyncedToGoogleDocs ? "Word + Docs" : "Native .docx")
            } else {
                subtitleParts.append(v.visualThemeName)
                subtitleParts.append("Google Docs")
            }
            let cleanDocUrl = v.docUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(
                UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .googleDoc, variantId: v.id),
                    reportId: id,
                    actionItemId: actionItemId,
                    projectTitle: title,
                    kind: .googleDoc,
                    variantId: v.id,
                    title: resolvedTitle,
                    subtitle: subtitleParts.joined(separator: " · "),
                    badge: v.hasNativeDocument ? tmpl.shortName : PeerArtifactKind.googleDoc.shortLabel,
                    visualThemeId: v.visualThemeId,
                    thumbnailAssetId: nil,
                    externalURL: cleanDocUrl.isEmpty ? nil : cleanDocUrl,
                    createdAt: v.createdAt
                )
            )
        }

        // 8. Native Data Workbook / Google Sheet variants (when completed)
        if googleSheetStatus == .completed {
            for variant in resolvedSheetVariants {
                var subtitleParts: [String] = []
                var badge = PeerArtifactKind.googleSheet.shortLabel
                if variant.tabCount > 0 {
                    let tabLabel = variant.tabCount == 1 ? "1 tab" : "\(variant.tabCount) tabs"
                    subtitleParts.append(tabLabel)
                    badge = tabLabel
                }
                if variant.rowCount > 0 {
                    subtitleParts.append("\(variant.rowCount) rows")
                }
                if variant.hasNativeWorkbook {
                    subtitleParts.append(variant.isSyncedToGoogleSheets ? "Workbook + Sheets" : "Native .xlsx")
                } else if variant.isSyncedToGoogleSheets {
                    subtitleParts.append("Google Sheets")
                }
                let subtitleText = subtitleParts.isEmpty
                    ? "Data Workbook"
                    : subtitleParts.joined(separator: " · ")

                items.append(
                    UnifiedArtifactDescriptor(
                        id: UnifiedArtifactDescriptor.makeId(reportId: id, kind: .googleSheet, variantId: variant.id),
                        reportId: id,
                        actionItemId: actionItemId,
                        projectTitle: title,
                        kind: .googleSheet,
                        variantId: variant.id,
                        title: variant.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? title : variant.title,
                        subtitle: subtitleText,
                        badge: badge,
                        visualThemeId: variant.visualThemeId,
                        thumbnailAssetId: nil,
                        externalURL: variant.sheetUrl,
                        createdAt: variant.createdAt
                    )
                )
            }
        }

        let keyed = items.map { descriptor in
            (
                descriptor: descriptor,
                parsedDate: DateFormatting.parseISO(descriptor.createdAt),
                kindOrder: Self.peerKindSortOrder(descriptor.kind)
            )
        }
        let sorted = keyed.sorted { lhs, rhs in
            switch (lhs.parsedDate, rhs.parsedDate) {
            case let (lDate?, rDate?) where lDate != rDate:
                return lDate > rDate
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                if lhs.descriptor.createdAt != rhs.descriptor.createdAt {
                    return lhs.descriptor.createdAt > rhs.descriptor.createdAt
                }
                if lhs.kindOrder != rhs.kindOrder {
                    return lhs.kindOrder < rhs.kindOrder
                }
                return lhs.descriptor.id < rhs.descriptor.id
            }
        }

        var seen = Set<String>()
        var unique: [UnifiedArtifactDescriptor] = []
        unique.reserveCapacity(sorted.count)
        for entry in sorted {
            if seen.insert(entry.descriptor.id).inserted {
                unique.append(entry.descriptor)
            }
        }
        return unique
    }
}

public enum WidgetFilterMode: String, Codable, CaseIterable, Sendable {
    case pending
    case today
    case all

    public var label: String {
        switch self {
        case .pending: return "Review"
        case .today: return "Today"
        case .all: return "All"
        }
    }

    public var next: WidgetFilterMode {
        switch self {
        case .pending: return .today
        case .today: return .all
        case .all: return .pending
        }
    }
}

// MARK: - Action Items

public enum ActionPriority: String, Codable, CaseIterable, Sendable, Comparable, Identifiable {
    case low
    case normal
    case high
    case urgent

    public var id: String { rawValue }

    public var rank: Int {
        switch self {
        case .low: return 0
        case .normal: return 1
        case .high: return 2
        case .urgent: return 3
        }
    }

    public static func < (lhs: ActionPriority, rhs: ActionPriority) -> Bool {
        lhs.rank < rhs.rank
    }

    public var displayName: String {
        switch self {
        case .low: return "Low"
        case .normal: return "Normal"
        case .high: return "High"
        case .urgent: return "Urgent"
        }
    }

    public var iconName: String {
        switch self {
        case .low: return "arrow.down"
        case .normal: return "minus"
        case .high: return "exclamationmark"
        case .urgent: return "flame.fill"
        }
    }

    /// Deterministically infers task/event urgency from natural-language phrasing.
    public static func infer(from text: String) -> ActionPriority {
        let lower = text.lowercased()
        // Ignore only the negated cue. A separate, positive cue can still raise priority.
        let remaining = lower.replacing(
            /\b(?:unimportant|nonurgent|(?:not|isn['’]t|never|non)[\s-]+(?:(?:an?|that|very)\s+)?(?:urgent(?:ly)?|important|critical|emergency|high priority|overdue|immediately|right away|right now|asap))(?: right now)?\b/,
            with: " "
        )
        if remaining.contains(/\b(?:urgent(?:ly)?|asap|immediately|critical|emergency|right away|right now|overdue)\b/) {
            return .urgent
        }
        if remaining.contains(/\b(?:important|high priority|deadlines?|must|don['’]t forget|before noon|eod|end of day)\b/) {
            return .high
        }
        if remaining != lower || lower.contains(/\b(?:someday|eventually|when i have time|no rush|low priority|maybe later)\b/) {
            return .low
        }
        return .normal
    }
}

public enum ActionItemKind: String, Codable, CaseIterable, Sendable {
    case calendarEvent
    case task
    case searchQuery

    public var displayName: String {
        switch self {
        case .calendarEvent: return "Event"
        case .task: return "Task"
        case .searchQuery: return "Research"
        }
    }

    public var iconName: String {
        switch self {
        case .calendarEvent: return "calendar"
        case .task: return "checklist"
        case .searchQuery: return "magnifyingglass"
        }
    }
}

public enum ActionItemStatus: String, Codable, CaseIterable, Sendable {
    case pending
    case scheduled
    case created
    case completed
    case failed
    case undone
    case dismissed

    public var isSettled: Bool { self != .pending }
    public var isRefinable: Bool { self == .scheduled || self == .created }
    public var isDone: Bool { self == .completed || self == .scheduled || self == .created }
}

public struct GroundingSource: Codable, Hashable, Sendable, Identifiable {
    public var id: String { uri }
    public var uri: String
    public var title: String

    public init(uri: String, title: String) {
        self.uri = uri
        self.title = title
    }
}

/// Snooze and recurrence advance calendar days from today or a later deadline.
/// Keep the clock separate so overdue and date-only reminders retain their intent.
public struct ReminderDeadline: Sendable {
    public let baseDay: Date
    private let calendar: Calendar
    private let time: DateComponents?

    public init(_ raw: String?, referenceDate: Date, calendar: Calendar) {
        self.calendar = calendar
        let today = calendar.startOfDay(for: referenceDate)
        guard let raw else {
            baseDay = today
            time = nil
            return
        }
        let parts = raw.split(separator: "T", maxSplits: 1)
        let clock = parts.count == 2 ? parts[1] : ""
        if clock.contains(where: { "Z+-".contains($0) }), let instant = DateFormatting.parseISO(raw) {
            baseDay = max(today, calendar.startOfDay(for: instant))
            time = calendar.dateComponents([.hour, .minute, .second], from: instant)
            return
        }
        let date = raw.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard date.count == 3, let day = calendar.date(from: DateComponents(year: date[0], month: date[1], day: date[2])) else {
            baseDay = today
            time = nil
            return
        }
        baseDay = max(today, day)
        let fields = clock.prefix(8).split(separator: ":").compactMap { Int($0) }
        if fields.count >= 2, (0..<24).contains(fields[0]), (0..<60).contains(fields[1]) {
            time = DateComponents(hour: fields[0], minute: fields[1], second: fields.count == 3 ? fields[2] : 0)
        } else {
            time = nil
        }
    }

    public func moved(to day: Date) -> String {
        var date = calendar.dateComponents([.year, .month, .day], from: day)
        let ymd = String(format: "%04d-%02d-%02d", date.year ?? 0, date.month ?? 0, date.day ?? 0)
        guard let time else { return ymd }
        // Construct the complete wall time so a missing spring hour advances
        // by the clock change while retaining the reminder's minutes.
        date.hour = time.hour
        date.minute = time.minute
        date.second = time.second
        let instant = calendar.date(from: date) ?? day
        let clock = calendar.dateComponents([.hour, .minute, .second], from: instant)
        return ymd + String(format: "T%02d:%02d:%02d", clock.hour ?? 0, clock.minute ?? 0, clock.second ?? 0)
    }
}

public enum RecurrenceRule: String, Codable, CaseIterable, Sendable, Identifiable {
    case daily
    case weekdays
    case weekly
    case monthly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .daily: return "Daily"
        case .weekdays: return "Weekdays"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        }
    }

    public func nextDueDate(
        after currentDueYMD: String?,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let due = ReminderDeadline(currentDueYMD, referenceDate: referenceDate, calendar: calendar)
        let baseDate = due.baseDay

        let next: Date
        switch self {
        case .daily:
            next = calendar.date(byAdding: .day, value: 1, to: baseDate) ?? baseDate
        case .weekdays:
            var candidate = calendar.date(byAdding: .day, value: 1, to: baseDate) ?? baseDate
            while calendar.isDateInWeekend(candidate) {
                candidate = calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
            }
            next = candidate
        case .weekly:
            next = calendar.date(byAdding: .day, value: 7, to: baseDate) ?? baseDate
        case .monthly:
            next = calendar.date(byAdding: .month, value: 1, to: baseDate) ?? baseDate
        }
        return due.moved(to: next)
    }

    public static func spawnNextOccurrence(
        from item: ActionItem,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> ActionItem? {
        guard item.kind == .task, let rule = item.recurrence else { return nil }
        let nextDue = rule.nextDueDate(after: item.dueDate, referenceDate: referenceDate, calendar: calendar)
        let nowISO = DateFormatting.isoString(referenceDate)
        return ActionItem(
            id: "act_rec_\(UUID().uuidString.prefix(10).lowercased())",
            userId: item.userId,
            sessionId: item.sessionId,
            kind: .task,
            title: item.title,
            notes: item.notes,
            status: .created,
            dueDate: nextDue,
            uncertain: false,
            explicitCommand: item.explicitCommand,
            sourceText: item.sourceText,
            assignee: item.assignee,
            requestedBy: item.requestedBy,
            pinned: item.pinned,
            priority: item.priority,
            tags: item.tags,
            recurrence: rule,
            createdAt: nowISO,
            updatedAt: nowISO
        )
    }

}

public struct ActionItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var userId: String
    public var sessionId: String
    public var kind: ActionItemKind
    public var title: String
    public var notes: String
    public var status: ActionItemStatus
    public var start: String?
    public var end: String?
    public var allDay: Bool?
    public var timeZone: String?
    public var dueDate: String?
    public var uncertain: Bool
    public var explicitCommand: Bool
    public var sourceText: String?
    public var speaker: String?
    public var assignee: String?
    public var requestedBy: String?
    public var externalId: String?
    public var appleEventId: String?
    public var syncedFingerprint: String?
    public var condensedAnswer: String?
    public var detailedAnswer: String?
    public var sources: [GroundingSource]?
    public var whitePaperId: String?
    public var whitePaperStatus: WhitePaperJobStatus?
    public var whitePaperStage: String?
    public var whitePaperProgress: Int?
    public var whitePaperFigureCount: Int?
    public var whitePaperWordCount: Int?
    public var googleDocUrl: String?
    public var googleSlidesUrl: String?
    public var googleSlidesStatus: WhitePaperSlidesStatus?
    public var googleSlidesProgress: Int?
    public var googleSlidesCount: Int?
    public var googleSheetUrl: String?
    public var googleSheetStatus: WhitePaperSheetStatus?
    public var googleSheetProgress: Int?
    public var googleSheetTabCount: Int?
    public var infographicStatus: WhitePaperInfographicStatus?
    public var infographicProgress: Int?
    public var infographicOrientation: InfographicOrientation?
    public var infographicDriveUrl: String?
    public var infographicVariantCount: Int?
    public var slidesVariantCount: Int?
    public var googleDocVariantCount: Int?
    public var videoStatus: WhitePaperVideoStatus?
    public var videoProgress: Int?
    public var videoMode: VideoProductionMode?
    public var videoDurationSeconds: Int?
    public var videoDriveUrl: String?
    public var videoVariantCount: Int?
    public var parallaxStoryStatus: String?
    public var parallaxStoryCount: Int?
    public var tutorialStatus: String?
    public var tutorialProgress: Int?
    public var tutorialCount: Int?
    public var tutorialProblemCount: Int?
    public var tutorialDriveUrl: String?
    public var studyDeckStatus: String?
    public var studyDeckProgress: Int?
    public var studyDeckCount: Int?
    public var studyDeckCardCount: Int?
    public var studyDeckDueCount: Int?
    public var explainerStatus: String?
    public var explainerProgress: Int?
    public var explainerCount: Int?
    public var explainerControlCount: Int?
    public var explainerVisualCount: Int?
    public var knowledgeMapStatus: String?
    public var knowledgeMapProgress: Int?
    public var knowledgeMapCount: Int?
    public var knowledgeMapNodeCount: Int?
    public var practiceExamStatus: String?
    public var practiceExamProgress: Int?
    public var practiceExamCount: Int?
    public var practiceExamQuestionCount: Int?
    public var decisionMatrixStatus: String?
    public var decisionMatrixProgress: Int?
    public var decisionMatrixCount: Int?
    public var decisionMatrixOptionCount: Int?
    public var userSourceCount: Int?
    public var requestedArtifact: RequestedArtifactKind?
    public var requestedSlideCount: Int?
    public var requestedInfographicOrientation: InfographicOrientation?
    public var deliverableAudience: String?
    public var deliverableInstructions: String?
    public var fullAudioStatus: WhitePaperAudioStatus?
    public var fullAudioProgress: Int?
    public var fullAudioDurationSeconds: Int?
    public var fullAudioFormat: AudioProductionFormat?
    public var audioVariantCount: Int?
    public var suggestedReminderListId: String?
    public var suggestedReminderListName: String?
    public var conflictWarning: String?
    public var error: String?
    public var pinned: Bool?
    public var priority: ActionPriority?
    public var tags: [String]?
    public var collectionName: String?
    public var targetDate: String?
    public var targetDateLabel: String?
    public var recurrence: RecurrenceRule?
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String = "act_\(UUID().uuidString.prefix(12).lowercased())",
        userId: String = "local",
        sessionId: String = "local",
        kind: ActionItemKind,
        title: String,
        notes: String = "",
        status: ActionItemStatus = .pending,
        start: String? = nil,
        end: String? = nil,
        allDay: Bool? = nil,
        timeZone: String? = nil,
        dueDate: String? = nil,
        uncertain: Bool = false,
        explicitCommand: Bool = false,
        sourceText: String? = nil,
        speaker: String? = nil,
        assignee: String? = nil,
        requestedBy: String? = nil,
        externalId: String? = nil,
        appleEventId: String? = nil,
        syncedFingerprint: String? = nil,
        condensedAnswer: String? = nil,
        detailedAnswer: String? = nil,
        sources: [GroundingSource]? = nil,
        whitePaperId: String? = nil,
        whitePaperStatus: WhitePaperJobStatus? = nil,
        whitePaperStage: String? = nil,
        whitePaperProgress: Int? = nil,
        whitePaperFigureCount: Int? = nil,
        whitePaperWordCount: Int? = nil,
        googleDocUrl: String? = nil,
        googleSlidesUrl: String? = nil,
        googleSlidesStatus: WhitePaperSlidesStatus? = nil,
        googleSlidesProgress: Int? = nil,
        googleSlidesCount: Int? = nil,
        googleSheetUrl: String? = nil,
        googleSheetStatus: WhitePaperSheetStatus? = nil,
        googleSheetProgress: Int? = nil,
        googleSheetTabCount: Int? = nil,
        infographicStatus: WhitePaperInfographicStatus? = nil,
        infographicProgress: Int? = nil,
        infographicOrientation: InfographicOrientation? = nil,
        infographicDriveUrl: String? = nil,
        infographicVariantCount: Int? = nil,
        slidesVariantCount: Int? = nil,
        googleDocVariantCount: Int? = nil,
        videoStatus: WhitePaperVideoStatus? = nil,
        videoProgress: Int? = nil,
        videoMode: VideoProductionMode? = nil,
        videoDurationSeconds: Int? = nil,
        videoDriveUrl: String? = nil,
        videoVariantCount: Int? = nil,
        parallaxStoryStatus: String? = nil,
        parallaxStoryCount: Int? = nil,
        tutorialStatus: String? = nil,
        tutorialProgress: Int? = nil,
        tutorialCount: Int? = nil,
        tutorialProblemCount: Int? = nil,
        tutorialDriveUrl: String? = nil,
        studyDeckStatus: String? = nil,
        studyDeckProgress: Int? = nil,
        studyDeckCount: Int? = nil,
        studyDeckCardCount: Int? = nil,
        studyDeckDueCount: Int? = nil,
        explainerStatus: String? = nil,
        explainerProgress: Int? = nil,
        explainerCount: Int? = nil,
        explainerControlCount: Int? = nil,
        explainerVisualCount: Int? = nil,
        knowledgeMapStatus: String? = nil,
        knowledgeMapProgress: Int? = nil,
        knowledgeMapCount: Int? = nil,
        knowledgeMapNodeCount: Int? = nil,
        practiceExamStatus: String? = nil,
        practiceExamProgress: Int? = nil,
        practiceExamCount: Int? = nil,
        practiceExamQuestionCount: Int? = nil,
        decisionMatrixStatus: String? = nil,
        decisionMatrixProgress: Int? = nil,
        decisionMatrixCount: Int? = nil,
        decisionMatrixOptionCount: Int? = nil,
        userSourceCount: Int? = nil,
        requestedArtifact: RequestedArtifactKind? = nil,
        requestedSlideCount: Int? = nil,
        requestedInfographicOrientation: InfographicOrientation? = nil,
        deliverableAudience: String? = nil,
        deliverableInstructions: String? = nil,
        fullAudioStatus: WhitePaperAudioStatus? = nil,
        fullAudioProgress: Int? = nil,
        fullAudioDurationSeconds: Int? = nil,
        fullAudioFormat: AudioProductionFormat? = nil,
        audioVariantCount: Int? = nil,
        suggestedReminderListId: String? = nil,
        suggestedReminderListName: String? = nil,
        conflictWarning: String? = nil,
        error: String? = nil,
        pinned: Bool? = nil,
        priority: ActionPriority? = nil,
        tags: [String]? = nil,
        collectionName: String? = nil,
        targetDate: String? = nil,
        targetDateLabel: String? = nil,
        recurrence: RecurrenceRule? = nil,
        createdAt: String = DateFormatting.isoString(),
        updatedAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.userId = userId
        self.sessionId = sessionId
        self.kind = kind
        self.title = title
        self.notes = notes
        self.status = status
        self.start = start
        self.end = end
        self.allDay = allDay
        self.timeZone = timeZone
        self.dueDate = dueDate
        self.uncertain = uncertain
        self.explicitCommand = explicitCommand
        self.sourceText = sourceText
        self.speaker = speaker
        self.assignee = assignee
        self.requestedBy = requestedBy
        self.externalId = externalId
        self.appleEventId = appleEventId
        self.syncedFingerprint = syncedFingerprint
        self.condensedAnswer = condensedAnswer
        self.detailedAnswer = detailedAnswer
        self.sources = sources
        self.whitePaperId = whitePaperId
        self.whitePaperStatus = whitePaperStatus
        self.whitePaperStage = whitePaperStage
        self.whitePaperProgress = whitePaperProgress
        self.whitePaperFigureCount = whitePaperFigureCount
        self.whitePaperWordCount = whitePaperWordCount
        self.googleDocUrl = googleDocUrl
        self.googleSlidesUrl = googleSlidesUrl
        self.googleSlidesStatus = googleSlidesStatus
        self.googleSlidesProgress = googleSlidesProgress
        self.googleSlidesCount = googleSlidesCount
        self.googleSheetUrl = googleSheetUrl
        self.googleSheetStatus = googleSheetStatus
        self.googleSheetProgress = googleSheetProgress
        self.googleSheetTabCount = googleSheetTabCount
        self.infographicStatus = infographicStatus
        self.infographicProgress = infographicProgress
        self.infographicOrientation = infographicOrientation
        self.infographicDriveUrl = infographicDriveUrl
        self.infographicVariantCount = infographicVariantCount
        self.slidesVariantCount = slidesVariantCount
        self.googleDocVariantCount = googleDocVariantCount
        self.videoStatus = videoStatus
        self.videoProgress = videoProgress
        self.videoMode = videoMode
        self.videoDurationSeconds = videoDurationSeconds
        self.videoDriveUrl = videoDriveUrl
        self.videoVariantCount = videoVariantCount
        self.parallaxStoryStatus = parallaxStoryStatus
        self.parallaxStoryCount = parallaxStoryCount
        self.tutorialStatus = tutorialStatus
        self.tutorialProgress = tutorialProgress
        self.tutorialCount = tutorialCount
        self.tutorialProblemCount = tutorialProblemCount
        self.tutorialDriveUrl = tutorialDriveUrl
        self.studyDeckStatus = studyDeckStatus
        self.studyDeckProgress = studyDeckProgress
        self.studyDeckCount = studyDeckCount
        self.studyDeckCardCount = studyDeckCardCount
        self.studyDeckDueCount = studyDeckDueCount
        self.explainerStatus = explainerStatus
        self.explainerProgress = explainerProgress
        self.explainerCount = explainerCount
        self.explainerControlCount = explainerControlCount
        self.explainerVisualCount = explainerVisualCount
        self.knowledgeMapStatus = knowledgeMapStatus
        self.knowledgeMapProgress = knowledgeMapProgress
        self.knowledgeMapCount = knowledgeMapCount
        self.knowledgeMapNodeCount = knowledgeMapNodeCount
        self.practiceExamStatus = practiceExamStatus
        self.practiceExamProgress = practiceExamProgress
        self.practiceExamCount = practiceExamCount
        self.practiceExamQuestionCount = practiceExamQuestionCount
        self.decisionMatrixStatus = decisionMatrixStatus
        self.decisionMatrixProgress = decisionMatrixProgress
        self.decisionMatrixCount = decisionMatrixCount
        self.decisionMatrixOptionCount = decisionMatrixOptionCount
        self.userSourceCount = userSourceCount
        self.requestedArtifact = requestedArtifact
        self.requestedSlideCount = requestedSlideCount
        self.requestedInfographicOrientation = requestedInfographicOrientation
        self.deliverableAudience = deliverableAudience
        self.deliverableInstructions = deliverableInstructions
        self.fullAudioStatus = fullAudioStatus
        self.fullAudioProgress = fullAudioProgress
        self.fullAudioDurationSeconds = fullAudioDurationSeconds
        self.fullAudioFormat = fullAudioFormat
        self.audioVariantCount = audioVariantCount
        self.suggestedReminderListId = suggestedReminderListId
        self.suggestedReminderListName = suggestedReminderListName
        self.conflictWarning = conflictWarning
        self.error = error
        self.pinned = pinned
        self.priority = priority
        self.tags = tags
        self.collectionName = collectionName
        self.targetDate = targetDate
        self.targetDateLabel = targetDateLabel
        self.recurrence = recurrence
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Calendar days remaining until `targetDate` (YYYY-MM-DD), or `nil` when unset/unparseable.
    public func daysUntilTargetDate(now: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard let raw = targetDate?.trimmingCharacters(in: .whitespacesAndNewlines), raw.count >= 10 else {
            return nil
        }
        let ymd = String(raw.prefix(10))
        let parts = ymd.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              let targetDay = calendar.date(from: DateComponents(year: y, month: m, day: d)) else {
            return nil
        }
        let todayStart = calendar.startOfDay(for: now)
        let targetStart = calendar.startOfDay(for: targetDay)
        return calendar.dateComponents([.day], from: todayStart, to: targetStart).day
    }

    public func targetCountdownBadge(now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let days = daysUntilTargetDate(now: now, calendar: calendar) else { return nil }
        let label = (targetDateLabel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? targetDateLabel!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "Target"
        if days < 0 { return "\(label) · Past" }
        if days == 0 { return "\(label) · Today" }
        if days == 1 { return "\(label) · Tomorrow" }
        return "\(label) · \(days)d"
    }

    public var effectivePriority: ActionPriority {
        priority ?? .normal
    }

    public var hasCompletedWhitePaper: Bool {
        whitePaperId != nil && whitePaperStatus == .completed
    }

    public var isWhitePaperGenerating: Bool {
        whitePaperId != nil && whitePaperStatus?.isInProgress == true
    }

    /// True while a grounded Live Companion / background research search is actively running on Cloud Run
    /// (distinct from full White Paper Studio generation, which sets `whitePaperId`).
    public var isBackgroundResearching: Bool {
        kind == .searchQuery
            && status != .dismissed
            && status != .undone
            && status != .completed
            && status != .failed
            && whitePaperId == nil
            && whitePaperStatus?.isInProgress == true
    }

    public var isAnyBackgroundJobActive: Bool {
        isBackgroundResearching
            || isWhitePaperGenerating
            || isGeneratingGoogleSlides
            || isGeneratingGoogleSheet
            || isGeneratingInfographic
            || isGeneratingVideo
            || isGeneratingParallaxStory
            || isGeneratingTutorial
            || isGeneratingStudyDeck
            || isGeneratingInteractiveExplainer
            || isGeneratingKnowledgeMap
            || isGeneratingPracticeExam
            || isGeneratingDecisionMatrix
            || isGeneratingFullAudio
    }

    public var hasCompletedInfographic: Bool {
        infographicStatus == .completed
    }

    public var isGeneratingInfographic: Bool {
        infographicStatus?.isInProgress == true
    }

    public var hasCompletedVideo: Bool {
        videoStatus == .completed
    }

    public var isGeneratingVideo: Bool {
        videoStatus?.isInProgress == true
    }

    public var hasCompletedParallaxStory: Bool {
        if parallaxStoryStatus == WhitePaperParallaxStoryStatus.completed.rawValue {
            return true
        }
        return (parallaxStoryCount ?? 0) > 0
    }

    public var isGeneratingParallaxStory: Bool {
        guard let raw = parallaxStoryStatus,
              let parsed = WhitePaperParallaxStoryStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedTutorial: Bool {
        if tutorialStatus == WhitePaperTutorialStatus.completed.rawValue {
            return true
        }
        return (tutorialCount ?? 0) > 0
    }

    public var isGeneratingTutorial: Bool {
        guard let raw = tutorialStatus,
              let parsed = WhitePaperTutorialStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedStudyDeck: Bool {
        if studyDeckStatus == WhitePaperStudyDeckStatus.completed.rawValue {
            return true
        }
        return (studyDeckCount ?? 0) > 0
    }

    public var isGeneratingStudyDeck: Bool {
        guard let raw = studyDeckStatus,
              let parsed = WhitePaperStudyDeckStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedInteractiveExplainer: Bool {
        if explainerStatus == WhitePaperExplainerStatus.completed.rawValue {
            return true
        }
        return (explainerCount ?? 0) > 0
    }

    public var isGeneratingInteractiveExplainer: Bool {
        guard let raw = explainerStatus,
              let parsed = WhitePaperExplainerStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedKnowledgeMap: Bool {
        if knowledgeMapStatus == WhitePaperKnowledgeMapStatus.completed.rawValue {
            return true
        }
        return (knowledgeMapCount ?? 0) > 0
    }

    public var isGeneratingKnowledgeMap: Bool {
        guard let raw = knowledgeMapStatus,
              let parsed = WhitePaperKnowledgeMapStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedPracticeExam: Bool {
        if practiceExamStatus == WhitePaperPracticeExamStatus.completed.rawValue {
            return true
        }
        return (practiceExamCount ?? 0) > 0
    }

    public var isGeneratingPracticeExam: Bool {
        guard let raw = practiceExamStatus,
              let parsed = WhitePaperPracticeExamStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedDecisionMatrix: Bool {
        if decisionMatrixStatus == WhitePaperDecisionMatrixStatus.completed.rawValue {
            return true
        }
        return (decisionMatrixCount ?? 0) > 0
    }

    public var isGeneratingDecisionMatrix: Bool {
        guard let raw = decisionMatrixStatus,
              let parsed = WhitePaperDecisionMatrixStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var formattedVideoDuration: String? {
        guard let secs = videoDurationSeconds, secs > 0 else { return nil }
        let mins = secs / 60
        let rem = secs % 60
        return String(format: "%d:%02d", mins, rem)
    }

    public var hasCompletedGoogleDoc: Bool {
        if (googleDocVariantCount ?? 0) > 0 { return true }
        guard let url = googleDocUrl?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !url.isEmpty
    }

    public var hasCompletedGoogleSlides: Bool {
        if let url = googleSlidesUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            return googleSlidesStatus == nil || googleSlidesStatus == .completed
        }
        if googleSlidesStatus == .completed || (slidesVariantCount ?? 0) > 0 {
            return true
        }
        return false
    }

    public var isGeneratingGoogleSlides: Bool {
        googleSlidesStatus?.isInProgress == true
    }

    public var hasCompletedGoogleSheet: Bool {
        if googleSheetStatus == .completed { return true }
        guard let url = googleSheetUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
            return false
        }
        return googleSheetStatus == nil
    }

    public var isGeneratingGoogleSheet: Bool {
        googleSheetStatus?.isInProgress == true
    }

    public var hasCompletedFullAudio: Bool {
        fullAudioStatus == .completed
    }

    public var isGeneratingFullAudio: Bool {
        fullAudioStatus?.isInProgress == true
    }

    public var formattedFullAudioDuration: String? {
        guard let secs = fullAudioDurationSeconds, secs > 0 else { return nil }
        let mins = secs / 60
        let rem = secs % 60
        return String(format: "%d:%02d", mins, rem)
    }

    public var hasAnyRenderedArtifacts: Bool {
        hasCompletedGoogleSlides || isGeneratingGoogleSlides
            || hasCompletedGoogleSheet || isGeneratingGoogleSheet
            || hasCompletedInfographic || isGeneratingInfographic
            || hasCompletedVideo || isGeneratingVideo
            || hasCompletedParallaxStory || isGeneratingParallaxStory
            || hasCompletedTutorial || isGeneratingTutorial
            || hasCompletedGoogleDoc
            || hasCompletedFullAudio || isGeneratingFullAudio
    }

    /// Mirrors lightweight rendered-artifact status/URLs from a `WhitePaperReport` onto this `ActionItem`
    /// so research cards can display artifact pills immediately without hydrating full report payloads.
    public mutating func applyArtifactMetadata(from report: WhitePaperReport, isStandaloneBrief: Bool = false) {
        if let slidesStatus = report.googleSlidesStatus {
            self.googleSlidesStatus = slidesStatus
            self.googleSlidesProgress = report.googleSlidesProgress
            if let url = report.googleSlidesUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                self.googleSlidesUrl = url
            }
            if let count = report.googleSlidesCount {
                self.googleSlidesCount = count
            }
        } else if let url = report.googleSlidesUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            self.googleSlidesUrl = url
            self.googleSlidesStatus = .completed
            if let count = report.googleSlidesCount {
                self.googleSlidesCount = count
            }
        }
        let slidesVarCount = report.resolvedSlidesVariants.count
        if slidesVarCount > 0 {
            self.slidesVariantCount = slidesVarCount
        }

        if let sheetStatus = report.googleSheetStatus {
            self.googleSheetStatus = sheetStatus
            self.googleSheetProgress = report.googleSheetProgress
            if let url = report.googleSheetUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                self.googleSheetUrl = url
            }
            if let tabs = report.googleSheetTabCount {
                self.googleSheetTabCount = tabs
            }
        } else if let url = report.googleSheetUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            self.googleSheetUrl = url
            self.googleSheetStatus = .completed
            if let tabs = report.googleSheetTabCount {
                self.googleSheetTabCount = tabs
            }
        }

        if let infoStatus = report.infographicStatus {
            self.infographicStatus = infoStatus
            self.infographicProgress = report.infographicProgress
            if let orient = report.infographicOrientation {
                self.infographicOrientation = orient
            }
            if let driveUrl = report.infographicDriveUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !driveUrl.isEmpty {
                self.infographicDriveUrl = driveUrl
            }
        }
        let infoVarCount = report.resolvedInfographicVariants.count
        if infoVarCount > 0 {
            self.infographicVariantCount = infoVarCount
        }

        if let vidStatus = report.videoStatus {
            self.videoStatus = vidStatus
            self.videoProgress = report.videoProgress
            if let mode = report.videoMode {
                self.videoMode = mode
            }
            if let secs = report.videoDurationSeconds {
                self.videoDurationSeconds = secs
            }
            if let driveUrl = report.videoDriveUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !driveUrl.isEmpty {
                self.videoDriveUrl = driveUrl
            }
        }
        let videoVarCount = report.resolvedVideoVariants.count
        if videoVarCount > 0 {
            self.videoVariantCount = videoVarCount
        }
        if let storyStatus = report.parallaxStoryStatus {
            self.parallaxStoryStatus = storyStatus
        }
        let storyVariants = report.parallaxStoryVariants ?? []
        if !storyVariants.isEmpty {
            self.parallaxStoryCount = storyVariants.count
        } else if report.hasParallaxStory && (self.parallaxStoryCount ?? 0) == 0 {
            self.parallaxStoryCount = 1
        }
        if let tutStatus = report.tutorialStatus {
            self.tutorialStatus = tutStatus
            self.tutorialProgress = report.tutorialProgress
        }
        let tutVariants = report.tutorialVariants ?? []
        if !tutVariants.isEmpty {
            self.tutorialCount = tutVariants.count
        } else if report.hasTutorial && (self.tutorialCount ?? 0) == 0 {
            self.tutorialCount = 1
        }
        if let probs = report.tutorialProblemCount {
            self.tutorialProblemCount = probs
        }
        if let drive = report.tutorialDriveUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !drive.isEmpty {
            self.tutorialDriveUrl = drive
        }
        if let deckStatus = report.studyDeckStatus {
            self.studyDeckStatus = deckStatus
            self.studyDeckProgress = report.studyDeckProgress
        }
        let deckVariants = report.studyDeckVariants ?? []
        if !deckVariants.isEmpty {
            self.studyDeckCount = deckVariants.count
            self.studyDeckCardCount = report.studyDeckCardCount ?? deckVariants.last?.cardCount
            self.studyDeckDueCount = report.studyDeckDueCount ?? deckVariants.reduce(0) { $0 + $1.dueCount }
        } else if report.hasStudyDeck && (self.studyDeckCount ?? 0) == 0 {
            self.studyDeckCount = 1
        }
        if let expStatus = report.explainerStatus {
            self.explainerStatus = expStatus
            self.explainerProgress = report.explainerProgress
        }
        let expVariants = report.explainerVariants ?? []
        if !expVariants.isEmpty {
            self.explainerCount = expVariants.count
            self.explainerControlCount = report.explainerControlCount ?? expVariants.last?.controlCount
            self.explainerVisualCount = report.explainerVisualCount ?? expVariants.last?.visualCount
        } else if report.hasInteractiveExplainer && (self.explainerCount ?? 0) == 0 {
            self.explainerCount = 1
        }
        if let kmStatus = report.knowledgeMapStatus {
            self.knowledgeMapStatus = kmStatus
            self.knowledgeMapProgress = report.knowledgeMapProgress
        }
        let kmVariants = report.knowledgeMapVariants ?? []
        if !kmVariants.isEmpty {
            self.knowledgeMapCount = kmVariants.count
            self.knowledgeMapNodeCount = report.knowledgeMapNodeCount ?? kmVariants.last?.nodeCount
        } else if report.hasKnowledgeMap && (self.knowledgeMapCount ?? 0) == 0 {
            self.knowledgeMapCount = 1
        }
        if let exStatus = report.practiceExamStatus {
            self.practiceExamStatus = exStatus
            self.practiceExamProgress = report.practiceExamProgress
        }
        let exVariants = report.practiceExamVariants ?? []
        if !exVariants.isEmpty {
            self.practiceExamCount = exVariants.count
            self.practiceExamQuestionCount = report.practiceExamQuestionCount ?? exVariants.last?.questionCount
        } else if report.hasPracticeExam && (self.practiceExamCount ?? 0) == 0 {
            self.practiceExamCount = 1
        }
        if let dmStatus = report.decisionMatrixStatus {
            self.decisionMatrixStatus = dmStatus
            self.decisionMatrixProgress = report.decisionMatrixProgress
        }
        let dmVariants = report.decisionMatrixVariants ?? []
        if !dmVariants.isEmpty {
            self.decisionMatrixCount = dmVariants.count
            self.decisionMatrixOptionCount = report.decisionMatrixOptionCount ?? dmVariants.last?.optionCount
        } else if report.hasDecisionMatrix && (self.decisionMatrixCount ?? 0) == 0 {
            self.decisionMatrixCount = 1
        }
        if let srcCount = report.userSources?.count, srcCount > 0 {
            self.userSourceCount = srcCount
        }

        guard !isStandaloneBrief else { return }

        if let docUrl = report.googleDocUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !docUrl.isEmpty {
            self.googleDocUrl = docUrl
        }
        let docVarCount = report.resolvedGoogleDocVariants.count
        if docVarCount > 0 {
            self.googleDocVariantCount = docVarCount
        }
        if let audioStatus = report.fullAudioStatus {
            self.fullAudioStatus = audioStatus
            self.fullAudioProgress = report.fullAudioProgress
            if let secs = report.fullAudioDurationSeconds {
                self.fullAudioDurationSeconds = secs
            }
            if let fmt = report.fullAudioFormat {
                self.fullAudioFormat = fmt
            }
        }
    }

    /// Clears all rendered research artifact metadata (used when dismissing/deleting an item).
    public mutating func clearResearchArtifacts() {
        whitePaperId = nil
        whitePaperStatus = nil
        whitePaperStage = nil
        whitePaperProgress = nil
        whitePaperFigureCount = nil
        whitePaperWordCount = nil
        googleDocUrl = nil
        googleSlidesUrl = nil
        googleSlidesStatus = nil
        googleSlidesProgress = nil
        googleSlidesCount = nil
        googleSheetUrl = nil
        googleSheetStatus = nil
        googleSheetProgress = nil
        googleSheetTabCount = nil
        infographicStatus = nil
        infographicProgress = nil
        infographicOrientation = nil
        infographicDriveUrl = nil
        infographicVariantCount = nil
        slidesVariantCount = nil
        googleDocVariantCount = nil
        videoStatus = nil
        videoProgress = nil
        videoMode = nil
        videoDurationSeconds = nil
        videoDriveUrl = nil
        videoVariantCount = nil
        parallaxStoryStatus = nil
        parallaxStoryCount = nil
        tutorialStatus = nil
        tutorialProgress = nil
        tutorialCount = nil
        tutorialProblemCount = nil
        tutorialDriveUrl = nil
        studyDeckStatus = nil
        studyDeckProgress = nil
        studyDeckCount = nil
        studyDeckCardCount = nil
        studyDeckDueCount = nil
        userSourceCount = nil
        fullAudioStatus = nil
        fullAudioProgress = nil
        fullAudioDurationSeconds = nil
        fullAudioFormat = nil
    }

    public var formattedScheduleLabel: String? {
        if kind == .calendarEvent, let start {
            if allDay == true { return String(start.prefix(10)) + " · All day" }
            if let date = DateFormatting.parseISO(start) {
                return DateFormatting.shortEventString(date)
            }
            return start
        }
        if kind == .task, let dueDate, !dueDate.isEmpty {
            return "Due \(dueDate)"
        }
        return nil
    }
}

/// Consolidated summary of rendered cloud artifacts (Google Slides, Google Docs, Full Paper Audio)
/// resolved across an `ActionItem` and any hydrated `WhitePaperReport` records.
public struct ResearchArtifactSummary: Equatable, Sendable {
    public var googleSlidesUrl: String?
    public var googleSlidesStatus: WhitePaperSlidesStatus?
    public var googleSlidesProgress: Int?
    public var googleSlidesCount: Int?
    public var slidesVariantCount: Int?
    public var googleSheetUrl: String?
    public var googleSheetStatus: WhitePaperSheetStatus?
    public var googleSheetProgress: Int?
    public var googleSheetTabCount: Int?
    public var infographicStatus: WhitePaperInfographicStatus?
    public var infographicProgress: Int?
    public var infographicOrientation: InfographicOrientation?
    public var infographicDriveUrl: String?
    public var infographicReportId: String?
    public var infographicVariantCount: Int?
    public var videoStatus: WhitePaperVideoStatus?
    public var videoProgress: Int?
    public var videoMode: VideoProductionMode?
    public var videoDurationSeconds: Int?
    public var videoDriveUrl: String?
    public var videoReportId: String?
    public var videoVariantCount: Int?
    public var parallaxStoryStatus: String?
    public var parallaxStoryCount: Int?
    public var parallaxStoryReportId: String?
    public var tutorialStatus: String?
    public var tutorialProgress: Int?
    public var tutorialCount: Int?
    public var tutorialProblemCount: Int?
    public var tutorialDriveUrl: String?
    public var tutorialReportId: String?
    public var studyDeckStatus: String?
    public var studyDeckProgress: Int?
    public var studyDeckCount: Int?
    public var studyDeckCardCount: Int?
    public var studyDeckDueCount: Int?
    public var explainerStatus: String?
    public var explainerProgress: Int?
    public var explainerCount: Int?
    public var explainerControlCount: Int?
    public var explainerVisualCount: Int?
    public var knowledgeMapStatus: String?
    public var knowledgeMapProgress: Int?
    public var knowledgeMapCount: Int?
    public var knowledgeMapNodeCount: Int?
    public var practiceExamStatus: String?
    public var practiceExamProgress: Int?
    public var practiceExamCount: Int?
    public var practiceExamQuestionCount: Int?
    public var decisionMatrixStatus: String?
    public var decisionMatrixProgress: Int?
    public var decisionMatrixCount: Int?
    public var decisionMatrixOptionCount: Int?
    public var studyDeckReportId: String?
    public var googleDocUrl: String?
    public var googleDocVariantCount: Int?
    public var fullAudioStatus: WhitePaperAudioStatus?
    public var fullAudioProgress: Int?
    public var fullAudioDurationSeconds: Int?
    public var fullAudioFormat: AudioProductionFormat?
    public var fullAudioReportId: String?

    public init(
        googleSlidesUrl: String? = nil,
        googleSlidesStatus: WhitePaperSlidesStatus? = nil,
        googleSlidesProgress: Int? = nil,
        googleSlidesCount: Int? = nil,
        slidesVariantCount: Int? = nil,
        googleSheetUrl: String? = nil,
        googleSheetStatus: WhitePaperSheetStatus? = nil,
        googleSheetProgress: Int? = nil,
        googleSheetTabCount: Int? = nil,
        infographicStatus: WhitePaperInfographicStatus? = nil,
        infographicProgress: Int? = nil,
        infographicOrientation: InfographicOrientation? = nil,
        infographicDriveUrl: String? = nil,
        infographicReportId: String? = nil,
        infographicVariantCount: Int? = nil,
        videoStatus: WhitePaperVideoStatus? = nil,
        videoProgress: Int? = nil,
        videoMode: VideoProductionMode? = nil,
        videoDurationSeconds: Int? = nil,
        videoDriveUrl: String? = nil,
        videoReportId: String? = nil,
        videoVariantCount: Int? = nil,
        parallaxStoryStatus: String? = nil,
        parallaxStoryCount: Int? = nil,
        parallaxStoryReportId: String? = nil,
        tutorialStatus: String? = nil,
        tutorialProgress: Int? = nil,
        tutorialCount: Int? = nil,
        tutorialProblemCount: Int? = nil,
        tutorialDriveUrl: String? = nil,
        tutorialReportId: String? = nil,
        studyDeckStatus: String? = nil,
        studyDeckProgress: Int? = nil,
        studyDeckCount: Int? = nil,
        studyDeckCardCount: Int? = nil,
        studyDeckDueCount: Int? = nil,
        explainerStatus: String? = nil,
        explainerProgress: Int? = nil,
        explainerCount: Int? = nil,
        explainerControlCount: Int? = nil,
        explainerVisualCount: Int? = nil,
        knowledgeMapStatus: String? = nil,
        knowledgeMapProgress: Int? = nil,
        knowledgeMapCount: Int? = nil,
        knowledgeMapNodeCount: Int? = nil,
        practiceExamStatus: String? = nil,
        practiceExamProgress: Int? = nil,
        practiceExamCount: Int? = nil,
        practiceExamQuestionCount: Int? = nil,
        decisionMatrixStatus: String? = nil,
        decisionMatrixProgress: Int? = nil,
        decisionMatrixCount: Int? = nil,
        decisionMatrixOptionCount: Int? = nil,
        studyDeckReportId: String? = nil,
        googleDocUrl: String? = nil,
        googleDocVariantCount: Int? = nil,
        fullAudioStatus: WhitePaperAudioStatus? = nil,
        fullAudioProgress: Int? = nil,
        fullAudioDurationSeconds: Int? = nil,
        fullAudioFormat: AudioProductionFormat? = nil,
        fullAudioReportId: String? = nil
    ) {
        self.googleSlidesUrl = googleSlidesUrl
        self.googleSlidesStatus = googleSlidesStatus
        self.googleSlidesProgress = googleSlidesProgress
        self.googleSlidesCount = googleSlidesCount
        self.slidesVariantCount = slidesVariantCount
        self.googleSheetUrl = googleSheetUrl
        self.googleSheetStatus = googleSheetStatus
        self.googleSheetProgress = googleSheetProgress
        self.googleSheetTabCount = googleSheetTabCount
        self.infographicStatus = infographicStatus
        self.infographicProgress = infographicProgress
        self.infographicOrientation = infographicOrientation
        self.infographicDriveUrl = infographicDriveUrl
        self.infographicReportId = infographicReportId
        self.infographicVariantCount = infographicVariantCount
        self.videoStatus = videoStatus
        self.videoProgress = videoProgress
        self.videoMode = videoMode
        self.videoDurationSeconds = videoDurationSeconds
        self.videoDriveUrl = videoDriveUrl
        self.videoReportId = videoReportId
        self.videoVariantCount = videoVariantCount
        self.parallaxStoryStatus = parallaxStoryStatus
        self.parallaxStoryCount = parallaxStoryCount
        self.parallaxStoryReportId = parallaxStoryReportId
        self.tutorialStatus = tutorialStatus
        self.tutorialProgress = tutorialProgress
        self.tutorialCount = tutorialCount
        self.tutorialProblemCount = tutorialProblemCount
        self.tutorialDriveUrl = tutorialDriveUrl
        self.tutorialReportId = tutorialReportId
        self.studyDeckStatus = studyDeckStatus
        self.studyDeckProgress = studyDeckProgress
        self.studyDeckCount = studyDeckCount
        self.studyDeckCardCount = studyDeckCardCount
        self.studyDeckDueCount = studyDeckDueCount
        self.explainerStatus = explainerStatus
        self.explainerProgress = explainerProgress
        self.explainerCount = explainerCount
        self.explainerControlCount = explainerControlCount
        self.explainerVisualCount = explainerVisualCount
        self.knowledgeMapStatus = knowledgeMapStatus
        self.knowledgeMapProgress = knowledgeMapProgress
        self.knowledgeMapCount = knowledgeMapCount
        self.knowledgeMapNodeCount = knowledgeMapNodeCount
        self.practiceExamStatus = practiceExamStatus
        self.practiceExamProgress = practiceExamProgress
        self.practiceExamCount = practiceExamCount
        self.practiceExamQuestionCount = practiceExamQuestionCount
        self.decisionMatrixStatus = decisionMatrixStatus
        self.decisionMatrixProgress = decisionMatrixProgress
        self.decisionMatrixCount = decisionMatrixCount
        self.decisionMatrixOptionCount = decisionMatrixOptionCount
        self.studyDeckReportId = studyDeckReportId
        self.googleDocUrl = googleDocUrl
        self.googleDocVariantCount = googleDocVariantCount
        self.fullAudioStatus = fullAudioStatus
        self.fullAudioProgress = fullAudioProgress
        self.fullAudioDurationSeconds = fullAudioDurationSeconds
        self.fullAudioFormat = fullAudioFormat
        self.fullAudioReportId = fullAudioReportId
    }

    public var hasCompletedSlides: Bool {
        guard let url = googleSlidesUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
            return false
        }
        return googleSlidesStatus == nil || googleSlidesStatus == .completed
    }

    public var isGeneratingSlides: Bool {
        googleSlidesStatus?.isInProgress == true
    }

    public var hasCompletedSheet: Bool {
        if googleSheetStatus == .completed { return true }
        guard let url = googleSheetUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
            return false
        }
        return googleSheetStatus == nil
    }

    public var isGeneratingSheet: Bool {
        googleSheetStatus?.isInProgress == true
    }

    public var hasCompletedInfographic: Bool {
        infographicStatus == .completed
    }

    public var isGeneratingInfographic: Bool {
        infographicStatus?.isInProgress == true
    }

    public var hasCompletedVideo: Bool {
        videoStatus == .completed
    }

    public var hasVideo: Bool {
        hasCompletedVideo
    }

    public var isGeneratingVideo: Bool {
        videoStatus?.isInProgress == true
    }

    public var isVideoInProgress: Bool {
        isGeneratingVideo
    }

    public var formattedVideoDuration: String? {
        guard let secs = videoDurationSeconds, secs > 0 else { return nil }
        let mins = secs / 60
        let rem = secs % 60
        return String(format: "%d:%02d", mins, rem)
    }

    public var hasCompletedDoc: Bool {
        if (googleDocVariantCount ?? 0) > 0 { return true }
        guard let url = googleDocUrl?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !url.isEmpty
    }

    public var hasCompletedAudio: Bool {
        fullAudioStatus == .completed
    }

    public var hasCompletedParallaxStory: Bool {
        if parallaxStoryStatus == WhitePaperParallaxStoryStatus.completed.rawValue {
            return true
        }
        return (parallaxStoryCount ?? 0) > 0
    }

    public var isGeneratingParallaxStory: Bool {
        guard let raw = parallaxStoryStatus,
              let parsed = WhitePaperParallaxStoryStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedTutorial: Bool {
        if tutorialStatus == WhitePaperTutorialStatus.completed.rawValue {
            return true
        }
        return (tutorialCount ?? 0) > 0
    }

    public var isGeneratingTutorial: Bool {
        guard let raw = tutorialStatus,
              let parsed = WhitePaperTutorialStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedStudyDeck: Bool {
        if studyDeckStatus == WhitePaperStudyDeckStatus.completed.rawValue {
            return true
        }
        return (studyDeckCount ?? 0) > 0
    }

    public var isGeneratingStudyDeck: Bool {
        guard let raw = studyDeckStatus,
              let parsed = WhitePaperStudyDeckStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedInteractiveExplainer: Bool {
        if explainerStatus == WhitePaperExplainerStatus.completed.rawValue {
            return true
        }
        return (explainerCount ?? 0) > 0
    }

    public var isGeneratingInteractiveExplainer: Bool {
        guard let raw = explainerStatus,
              let parsed = WhitePaperExplainerStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedKnowledgeMap: Bool {
        if knowledgeMapStatus == WhitePaperKnowledgeMapStatus.completed.rawValue {
            return true
        }
        return (knowledgeMapCount ?? 0) > 0
    }

    public var isGeneratingKnowledgeMap: Bool {
        guard let raw = knowledgeMapStatus,
              let parsed = WhitePaperKnowledgeMapStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedPracticeExam: Bool {
        if practiceExamStatus == WhitePaperPracticeExamStatus.completed.rawValue {
            return true
        }
        return (practiceExamCount ?? 0) > 0
    }

    public var isGeneratingPracticeExam: Bool {
        guard let raw = practiceExamStatus,
              let parsed = WhitePaperPracticeExamStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var hasCompletedDecisionMatrix: Bool {
        if decisionMatrixStatus == WhitePaperDecisionMatrixStatus.completed.rawValue {
            return true
        }
        return (decisionMatrixCount ?? 0) > 0
    }

    public var isGeneratingDecisionMatrix: Bool {
        guard let raw = decisionMatrixStatus,
              let parsed = WhitePaperDecisionMatrixStatus(rawValue: raw) else {
            return false
        }
        return parsed.isActive
    }

    public var isGeneratingAudio: Bool {
        fullAudioStatus?.isInProgress == true
    }

    public var formattedAudioDuration: String? {
        guard let secs = fullAudioDurationSeconds, secs > 0 else { return nil }
        let mins = secs / 60
        let rem = secs % 60
        return String(format: "%d:%02d", mins, rem)
    }

    public var hasAnyArtifacts: Bool {
        hasCompletedSlides || isGeneratingSlides
            || hasCompletedSheet || isGeneratingSheet
            || hasCompletedInfographic || isGeneratingInfographic
            || hasCompletedVideo || isGeneratingVideo
            || hasCompletedParallaxStory || isGeneratingParallaxStory
            || hasCompletedTutorial || isGeneratingTutorial
            || hasCompletedStudyDeck || isGeneratingStudyDeck
            || hasCompletedDoc
            || hasCompletedAudio || isGeneratingAudio
    }

    public var artifactBadgeCount: Int {
        var count = 0
        if hasCompletedSlides || isGeneratingSlides { count += 1 }
        if hasCompletedSheet || isGeneratingSheet { count += 1 }
        if hasCompletedInfographic || isGeneratingInfographic { count += 1 }
        if hasCompletedVideo || isGeneratingVideo { count += 1 }
        if hasCompletedParallaxStory || isGeneratingParallaxStory { count += 1 }
        if hasCompletedTutorial || isGeneratingTutorial { count += 1 }
        if hasCompletedStudyDeck || isGeneratingStudyDeck { count += 1 }
        if hasCompletedDoc { count += 1 }
        if hasCompletedAudio || isGeneratingAudio { count += 1 }
        return count
    }

    public func matchesSearchQuery(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        var tokens: [String] = []
        if hasCompletedSlides || isGeneratingSlides { tokens.append("slides presentation deck") }
        if hasCompletedSheet || isGeneratingSheet { tokens.append("sheet sheets spreadsheet table") }
        if hasCompletedInfographic || isGeneratingInfographic { tokens.append("infographic poster visual chart") }
        if hasCompletedVideo || isGeneratingVideo { tokens.append("video overview explainer cinematic mp4") }
        if hasCompletedParallaxStory || isGeneratingParallaxStory { tokens.append("parallax story 2.5d") }
        if hasCompletedTutorial || isGeneratingTutorial { tokens.append("tutorial tutor guide math chemistry bls film walkthrough pdf") }
        if hasCompletedStudyDeck || isGeneratingStudyDeck { tokens.append("study deck flashcards quiz cards spaced repetition drill") }
        if hasCompletedDoc { tokens.append("docs doc google") }
        if hasCompletedAudio || isGeneratingAudio {
            tokens.append("audio audiobook podcast")
            if fullAudioFormat == .immersive { tokens.append("immersive") }
        }
        let haystack = tokens.joined(separator: " ")
        let terms = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        return !terms.isEmpty && terms.allSatisfy { haystack.contains($0) }
    }

    public static func resolve(
        item: ActionItem,
        primaryReport: WhitePaperReport? = nil,
        briefSlidesReport: WhitePaperReport? = nil,
        briefSheetReport: WhitePaperReport? = nil,
        briefInfographicReport: WhitePaperReport? = nil,
        briefVideoReport: WhitePaperReport? = nil
    ) -> ResearchArtifactSummary {
        guard item.kind == .searchQuery, item.status != .dismissed, item.status != .undone else {
            return ResearchArtifactSummary()
        }

        let slidesSourceReport: WhitePaperReport? = {
            if let primary = primaryReport,
               primary.isGeneratingGoogleSlides || primary.hasCompletedGoogleSlides {
                return primary
            }
            if let brief = briefSlidesReport,
               brief.isGeneratingGoogleSlides || brief.hasCompletedGoogleSlides {
                return brief
            }
            return nil
        }()

        let slidesUrl: String?
        let slidesStatus: WhitePaperSlidesStatus?
        let slidesProgress: Int?
        let slidesCount: Int?
        let slidesVarCount: Int?
        if let src = slidesSourceReport {
            slidesUrl = src.googleSlidesUrl
            slidesStatus = src.googleSlidesStatus
            slidesProgress = src.googleSlidesProgress
            slidesCount = src.googleSlidesCount
            let resolvedCount = src.resolvedSlidesVariants.count
            slidesVarCount = resolvedCount > 0 ? resolvedCount : item.slidesVariantCount
        } else {
            slidesUrl = item.googleSlidesUrl
            slidesStatus = item.googleSlidesStatus
            slidesProgress = item.googleSlidesProgress
            slidesCount = item.googleSlidesCount
            slidesVarCount = item.slidesVariantCount
        }

        let sheetSourceReport: WhitePaperReport? = {
            if let primary = primaryReport,
               primary.isGeneratingGoogleSheet || primary.hasCompletedGoogleSheet {
                return primary
            }
            if let briefSheet = briefSheetReport,
               briefSheet.isGeneratingGoogleSheet || briefSheet.hasCompletedGoogleSheet {
                return briefSheet
            }
            return nil
        }()

        let sheetUrl: String?
        let sheetStatus: WhitePaperSheetStatus?
        let sheetProgress: Int?
        let sheetTabCount: Int?
        if let src = sheetSourceReport {
            sheetUrl = src.googleSheetUrl
            sheetStatus = src.googleSheetStatus
            sheetProgress = src.googleSheetProgress
            sheetTabCount = src.googleSheetTabCount
        } else {
            sheetUrl = item.googleSheetUrl
            sheetStatus = item.googleSheetStatus
            sheetProgress = item.googleSheetProgress
            sheetTabCount = item.googleSheetTabCount
        }

        let infographicSourceReport: WhitePaperReport? = {
            if let primary = primaryReport,
               primary.isGeneratingInfographic || primary.hasCompletedInfographic {
                return primary
            }
            if let briefInfo = briefInfographicReport,
               briefInfo.isGeneratingInfographic || briefInfo.hasCompletedInfographic {
                return briefInfo
            }
            if let briefSlides = briefSlidesReport,
               briefSlides.isGeneratingInfographic || briefSlides.hasCompletedInfographic {
                return briefSlides
            }
            return nil
        }()

        let infoStatus: WhitePaperInfographicStatus?
        let infoProgress: Int?
        let infoOrientation: InfographicOrientation?
        let infoDriveUrl: String?
        let infoReportId: String?
        let infoVarCount: Int?
        if let src = infographicSourceReport {
            infoStatus = src.infographicStatus
            infoProgress = src.infographicProgress
            infoOrientation = src.infographicOrientation
            infoDriveUrl = src.infographicDriveUrl
            infoReportId = src.id
            let resolvedCount = src.resolvedInfographicVariants.count
            infoVarCount = resolvedCount > 0 ? resolvedCount : item.infographicVariantCount
        } else if item.isGeneratingInfographic || item.hasCompletedInfographic {
            infoStatus = item.infographicStatus
            infoProgress = item.infographicProgress
            infoOrientation = item.infographicOrientation
            infoDriveUrl = item.infographicDriveUrl
            infoReportId = primaryReport?.id ?? briefInfographicReport?.id ?? item.whitePaperId
            infoVarCount = item.infographicVariantCount
        } else {
            infoStatus = nil
            infoProgress = nil
            infoOrientation = nil
            infoDriveUrl = nil
            infoReportId = nil
            infoVarCount = nil
        }

        let docUrl = [primaryReport?.googleDocUrl, briefSlidesReport?.googleDocUrl, item.googleDocUrl]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })

        let videoSourceReport: WhitePaperReport? = {
            if let primary = primaryReport,
               primary.isGeneratingVideo || primary.hasCompletedVideo {
                return primary
            }
            if let briefVid = briefVideoReport,
               briefVid.isGeneratingVideo || briefVid.hasCompletedVideo {
                return briefVid
            }
            if let briefInfo = briefInfographicReport,
               briefInfo.isGeneratingVideo || briefInfo.hasCompletedVideo {
                return briefInfo
            }
            if let briefSlides = briefSlidesReport,
               briefSlides.isGeneratingVideo || briefSlides.hasCompletedVideo {
                return briefSlides
            }
            return nil
        }()

        let vidStatus: WhitePaperVideoStatus?
        let vidProgress: Int?
        let vidMode: VideoProductionMode?
        let vidDuration: Int?
        let vidDriveUrl: String?
        let vidReportId: String?
        let vidVarCount: Int?
        if let src = videoSourceReport {
            vidStatus = src.videoStatus
            vidProgress = src.videoProgress
            vidMode = src.videoMode
            vidDuration = src.videoDurationSeconds
            vidDriveUrl = src.videoDriveUrl
            vidReportId = src.id
            let resolvedCount = src.resolvedVideoVariants.count
            vidVarCount = resolvedCount > 0 ? resolvedCount : item.videoVariantCount
        } else if item.isGeneratingVideo || item.hasCompletedVideo {
            vidStatus = item.videoStatus
            vidProgress = item.videoProgress
            vidMode = item.videoMode
            vidDuration = item.videoDurationSeconds
            vidDriveUrl = item.videoDriveUrl
            vidReportId = primaryReport?.id ?? briefVideoReport?.id ?? item.whitePaperId
            vidVarCount = item.videoVariantCount
        } else {
            vidStatus = nil
            vidProgress = nil
            vidMode = nil
            vidDuration = nil
            vidDriveUrl = nil
            vidReportId = nil
            vidVarCount = nil
        }

        let docVarCount: Int? = {
            if let c = primaryReport?.resolvedGoogleDocVariants.count, c > 0 { return c }
            if let c = briefSlidesReport?.resolvedGoogleDocVariants.count, c > 0 { return c }
            return item.googleDocVariantCount
        }()

        let audioStatus: WhitePaperAudioStatus?
        let audioProgress: Int?
        let audioDuration: Int?
        let audioFormat: AudioProductionFormat?
        let audioReportId: String?
        if let primary = primaryReport,
           primary.isGeneratingFullAudio || primary.hasCompletedFullAudio {
            audioStatus = primary.fullAudioStatus
            audioProgress = primary.fullAudioProgress
            audioDuration = primary.fullAudioDurationSeconds
            audioFormat = primary.fullAudioFormat
            audioReportId = primary.id
        } else if item.isGeneratingFullAudio || item.hasCompletedFullAudio {
            audioStatus = item.fullAudioStatus
            audioProgress = item.fullAudioProgress
            audioDuration = item.fullAudioDurationSeconds
            audioFormat = item.fullAudioFormat
            audioReportId = primaryReport?.id ?? item.whitePaperId
        } else {
            audioStatus = nil
            audioProgress = nil
            audioDuration = nil
            audioFormat = nil
            audioReportId = nil
        }

        let storyStatus: String?
        let storyCount: Int?
        let storyReportId: String?
        if let primary = primaryReport,
           primary.isParallaxStoryRunning || primary.hasParallaxStory {
            storyStatus = primary.parallaxStoryStatus ?? (primary.hasParallaxStory ? WhitePaperParallaxStoryStatus.completed.rawValue : nil)
            let variantCount = primary.parallaxStoryVariants?.count ?? 0
            storyCount = variantCount > 0 ? variantCount : (item.parallaxStoryCount ?? (primary.hasParallaxStory ? 1 : nil))
            storyReportId = primary.id
        } else if item.isGeneratingParallaxStory || item.hasCompletedParallaxStory {
            storyStatus = item.parallaxStoryStatus
            storyCount = item.parallaxStoryCount
            storyReportId = primaryReport?.id ?? item.whitePaperId
        } else {
            storyStatus = nil
            storyCount = nil
            storyReportId = nil
        }

        let tutStatus: String?
        let tutProgress: Int?
        let tutCount: Int?
        let tutProblems: Int?
        let tutDriveUrl: String?
        let tutReportId: String?
        if let primary = primaryReport,
           primary.isTutorialRunning || primary.hasTutorial {
            tutStatus = primary.tutorialStatus ?? (primary.hasTutorial ? WhitePaperTutorialStatus.completed.rawValue : nil)
            tutProgress = primary.tutorialProgress
            let variantCount = primary.tutorialVariants?.count ?? 0
            tutCount = variantCount > 0 ? variantCount : (item.tutorialCount ?? (primary.hasTutorial ? 1 : nil))
            tutProblems = primary.tutorialProblemCount ?? primary.activeTutorialVariant?.problemCount ?? item.tutorialProblemCount
            tutDriveUrl = primary.tutorialDriveUrl ?? primary.activeTutorialVariant?.driveUrl ?? item.tutorialDriveUrl
            tutReportId = primary.id
        } else if item.isGeneratingTutorial || item.hasCompletedTutorial {
            tutStatus = item.tutorialStatus
            tutProgress = item.tutorialProgress
            tutCount = item.tutorialCount
            tutProblems = item.tutorialProblemCount
            tutDriveUrl = item.tutorialDriveUrl
            tutReportId = primaryReport?.id ?? item.whitePaperId
        } else {
            tutStatus = nil
            tutProgress = nil
            tutCount = nil
            tutProblems = nil
            tutDriveUrl = nil
            tutReportId = nil
        }

        let deckStatus: String?
        let deckProgress: Int?
        let deckCount: Int?
        let deckCards: Int?
        let deckDue: Int?
        let deckReportId: String?
        if let primary = primaryReport,
           primary.isStudyDeckRunning || primary.hasStudyDeck {
            deckStatus = primary.studyDeckStatus ?? (primary.hasStudyDeck ? WhitePaperStudyDeckStatus.completed.rawValue : nil)
            deckProgress = primary.studyDeckProgress
            let variantCount = primary.studyDeckVariants?.count ?? 0
            deckCount = variantCount > 0 ? variantCount : (item.studyDeckCount ?? (primary.hasStudyDeck ? 1 : nil))
            deckCards = primary.studyDeckCardCount ?? primary.activeStudyDeckVariant?.cardCount ?? item.studyDeckCardCount
            deckDue = primary.studyDeckDueCount ?? primary.studyDeckVariants?.reduce(0) { $0 + $1.dueCount } ?? item.studyDeckDueCount
            deckReportId = primary.id
        } else if item.isGeneratingStudyDeck || item.hasCompletedStudyDeck {
            deckStatus = item.studyDeckStatus
            deckProgress = item.studyDeckProgress
            deckCount = item.studyDeckCount
            deckCards = item.studyDeckCardCount
            deckDue = item.studyDeckDueCount
            deckReportId = primaryReport?.id ?? item.whitePaperId
        } else {
            deckStatus = nil
            deckProgress = nil
            deckCount = nil
            deckCards = nil
            deckDue = nil
            deckReportId = nil
        }

        return ResearchArtifactSummary(
            googleSlidesUrl: slidesUrl,
            googleSlidesStatus: slidesStatus,
            googleSlidesProgress: slidesProgress,
            googleSlidesCount: slidesCount,
            slidesVariantCount: slidesVarCount,
            googleSheetUrl: sheetUrl,
            googleSheetStatus: sheetStatus,
            googleSheetProgress: sheetProgress,
            googleSheetTabCount: sheetTabCount,
            infographicStatus: infoStatus,
            infographicProgress: infoProgress,
            infographicOrientation: infoOrientation,
            infographicDriveUrl: infoDriveUrl,
            infographicReportId: infoReportId,
            infographicVariantCount: infoVarCount,
            videoStatus: vidStatus,
            videoProgress: vidProgress,
            videoMode: vidMode,
            videoDurationSeconds: vidDuration,
            videoDriveUrl: vidDriveUrl,
            videoReportId: vidReportId,
            videoVariantCount: vidVarCount,
            parallaxStoryStatus: storyStatus,
            parallaxStoryCount: storyCount,
            parallaxStoryReportId: storyReportId,
            tutorialStatus: tutStatus,
            tutorialProgress: tutProgress,
            tutorialCount: tutCount,
            tutorialProblemCount: tutProblems,
            tutorialDriveUrl: tutDriveUrl,
            tutorialReportId: tutReportId,
            studyDeckStatus: deckStatus,
            studyDeckProgress: deckProgress,
            studyDeckCount: deckCount,
            studyDeckCardCount: deckCards,
            studyDeckDueCount: deckDue,
            studyDeckReportId: deckReportId,
            googleDocUrl: docUrl,
            googleDocVariantCount: docVarCount,
            fullAudioStatus: audioStatus,
            fullAudioProgress: audioProgress,
            fullAudioDurationSeconds: audioDuration,
            fullAudioFormat: audioFormat,
            fullAudioReportId: audioReportId
        )
    }
}

// MARK: - Proofread & Sessions

public struct WordToken: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(start)-\(end)-\(text)" }
    public var text: String
    public var start: Int
    public var end: Int
    public var confidence: Double
    public var alternatives: [String]?

    public init(text: String, start: Int, end: Int, confidence: Double = 1.0, alternatives: [String]? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
        self.alternatives = alternatives
    }

    public var isFlagged: Bool { confidence < 0.7 }
}

public struct TranscriptCorrection: Codable, Hashable, Sendable {
    public var index: Int
    public var from: String
    public var to: String

    public init(index: Int, from: String, to: String) {
        self.index = index
        self.from = from
        self.to = to
    }

    public var isDeletion: Bool {
        to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isMeaningful: Bool {
        from.trimmingCharacters(in: .whitespacesAndNewlines) != to.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct ProofResult: Codable, Hashable, Sendable {
    public var text: String?
    public var corrected: String
    public var corrections: [TranscriptCorrection]
    public var words: [WordToken]

    public init(text: String? = nil, corrected: String, corrections: [TranscriptCorrection], words: [WordToken]) {
        self.text = text
        self.corrected = corrected
        self.corrections = corrections
        self.words = words
    }

    public var meaningfulCorrections: [TranscriptCorrection] {
        corrections.filter(\.isMeaningful)
    }

    public var canRevert: Bool {
        guard let original = text?.trimmingCharacters(in: .whitespacesAndNewlines), !original.isEmpty else {
            return false
        }
        return original != corrected.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct MeekerSession: Codable, Hashable, Sendable, Identifiable {
    // Local conversation state. Only submitted transcript text goes to the pipeline.
    public var composerDraft: String?
    public var captureAnswers: [String: String]?
    /// Only submitted text is queued. Drafts and cached answers stay on the device.
    public var pendingMemorySync: Bool?
    public var memoryEditedAt: String?

    public var memoryTranscript: String {
        if let correctedText, !correctedText.isEmpty { return correctedText }
        return rawText
    }
    public var id: String
    public var userId: String
    public var title: String
    public var rawText: String
    public var correctedText: String?
    public var liveSummary: String
    public var ideasSummary: String
    public var actionItemIds: [String]
    public var mathExpressions: [LiveMathExpression]?
    public var visuals: [SessionSavedVisual]?
    public var compactionRatio: Double?
    public var wordCount: Int
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String = "sess_\(Int(Date().timeIntervalSince1970))",
        userId: String = "local",
        title: String = "Voice Capture",
        rawText: String,
        correctedText: String? = nil,
        liveSummary: String = "",
        ideasSummary: String = "",
        actionItemIds: [String] = [],
        mathExpressions: [LiveMathExpression]? = nil,
        visuals: [SessionSavedVisual]? = nil,
        compactionRatio: Double? = nil,
        wordCount: Int = 0,
        createdAt: String = DateFormatting.isoString(),
        updatedAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.userId = userId
        self.title = title
        self.rawText = rawText
        self.correctedText = correctedText
        self.liveSummary = liveSummary
        self.ideasSummary = ideasSummary
        self.actionItemIds = actionItemIds
        self.mathExpressions = mathExpressions
        self.visuals = visuals
        self.compactionRatio = compactionRatio
        self.wordCount = wordCount > 0 ? wordCount : rawText.split(whereSeparator: \.isWhitespace).count
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct CaptureAssistantTurn: Codable, Hashable, Sendable {
    public var role: String
    public var text: String

    public init(role: String, text: String) {
        self.role = role
        self.text = text
    }
}

public struct CaptureAssistantRequest: Encodable, Sendable {
    public var sessionId: String?
    public var message: String
    public var history: [CaptureAssistantTurn]?
    public var lastMath: LiveMathExpression?
    public var projectContext: String?
    public var preferredMode: String?
    public var timeZone: String?

    public init(
        sessionId: String? = nil,
        message: String,
        history: [CaptureAssistantTurn]? = nil,
        lastMath: LiveMathExpression? = nil,
        projectContext: String? = nil,
        preferredMode: String? = nil,
        timeZone: String? = TimeZone.current.identifier
    ) {
        self.sessionId = sessionId
        self.message = message
        self.history = history
        self.lastMath = lastMath
        self.projectContext = projectContext
        self.preferredMode = preferredMode
        self.timeZone = timeZone
    }
}

public struct CaptureAssistantResponse: Decodable, Sendable {
    public let kind: String
    public let reply: String
    public let mathExpression: LiveMathExpression?
    public let image: LiveGeneratedImage?
    public let visual: SessionSavedVisual?
    public let session: MeekerSession?
}

// MARK: - Preferences, Settings, Widgets & Briefings

public enum LiveThinkingLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case minimal = "MINIMAL"
    case low = "LOW"
    case medium = "MEDIUM"
    case high = "HIGH"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .minimal: return "Instant"
        case .low: return "Balanced"
        case .medium: return "Thoughtful"
        case .high: return "Deep"
        }
    }

    public var subtitle: String {
        switch self {
        case .minimal: return "Fastest ~0.4s conversational turn-taking"
        case .low: return "Fast speech with background tool reasoning"
        case .medium: return "Deeper planning for complex schedules"
        case .high: return "Maximum multi-step reasoning"
        }
    }
}

public struct MeekerVoicePreset: Hashable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let tagline: String

    public init(name: String, tagline: String) {
        self.name = name
        self.tagline = tagline
    }

    public static let curated: [MeekerVoicePreset] = [
        MeekerVoicePreset(name: "Aoede", tagline: "Warm & clear"),
        MeekerVoicePreset(name: "Kore", tagline: "Crisp executive"),
        MeekerVoicePreset(name: "Puck", tagline: "Upbeat & quick"),
        MeekerVoicePreset(name: "Charon", tagline: "Deep & calm"),
        MeekerVoicePreset(name: "Fenrir", tagline: "Bold & direct"),
        MeekerVoicePreset(name: "Zephyr", tagline: "Light & friendly"),
    ]
}

// MARK: - Brand Kit, Share Links, Push Devices & Live Meeting Studio Models

public struct BrandKit: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var brandName: String
    public var primaryHex: String
    public var secondaryHex: String
    public var canvasHex: String?
    public var logoDataUrl: String?
    public var defaultDeckMode: SlideDeckMode?
    public var fontPreset: String?

    public init(
        enabled: Bool = false,
        brandName: String = "Meeker Research",
        primaryHex: String = "#B45309",
        secondaryHex: String = "#0F766E",
        canvasHex: String? = nil,
        logoDataUrl: String? = nil,
        defaultDeckMode: SlideDeckMode? = nil,
        fontPreset: String? = nil
    ) {
        self.enabled = enabled
        self.brandName = brandName
        self.primaryHex = primaryHex
        self.secondaryHex = secondaryHex
        self.canvasHex = canvasHex
        self.logoDataUrl = logoDataUrl
        self.defaultDeckMode = defaultDeckMode
        self.fontPreset = fontPreset
    }

    public static let presets: [(name: String, primary: String, secondary: String, fontPreset: String)] = [
        ("Meeker Amber", "#B45309", "#0F766E", "editorial"),
        ("Obsidian Executive", "#0F2942", "#0284C7", "modern"),
        ("Emerald Venture", "#065F46", "#D97706", "swiss"),
        ("Cobalt Systems", "#1D4ED8", "#0891B2", "technical"),
        ("Burgundy Press", "#881337", "#1E3A5F", "academic"),
    ]

    public static func isValidHex(_ hex: String) -> Bool {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 7, trimmed.hasPrefix("#") else { return false }
        return trimmed.dropFirst().allSatisfy { $0.isHexDigit }
    }
}

public struct ReportShareLinkInfo: Codable, Hashable, Sendable {
    public var token: String
    public var reportId: String
    public var createdAt: String
    public var expiresAt: String
    public var revoked: Bool
    public var viewCount: Int
    public var includeSlidesLink: Bool
    public var includeAudio: Bool
    public var includeVideo: Bool?
    public var includeParallaxStory: Bool?
    public var includeExplainer: Bool?
    public var includeInfographic: Bool?
    public var includeKnowledgeMap: Bool?
    public var includePracticeExam: Bool?
    public var includeDecisionMatrix: Bool?
    public var includeSheet: Bool?
    public var includeDoc: Bool?
    public var allowStudentSync: Bool?
    public var shareUrl: String?

    public init(
        token: String,
        reportId: String,
        createdAt: String,
        expiresAt: String,
        revoked: Bool = false,
        viewCount: Int = 0,
        includeSlidesLink: Bool = true,
        includeAudio: Bool = true,
        includeVideo: Bool? = nil,
        includeParallaxStory: Bool? = nil,
        includeExplainer: Bool? = nil,
        includeInfographic: Bool? = nil,
        includeKnowledgeMap: Bool? = nil,
        includePracticeExam: Bool? = nil,
        includeDecisionMatrix: Bool? = nil,
        includeSheet: Bool? = nil,
        includeDoc: Bool? = nil,
        allowStudentSync: Bool? = nil,
        shareUrl: String? = nil
    ) {
        self.token = token
        self.reportId = reportId
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.revoked = revoked
        self.viewCount = viewCount
        self.includeSlidesLink = includeSlidesLink
        self.includeAudio = includeAudio
        self.includeVideo = includeVideo
        self.includeParallaxStory = includeParallaxStory
        self.includeExplainer = includeExplainer
        self.includeInfographic = includeInfographic
        self.includeKnowledgeMap = includeKnowledgeMap
        self.includePracticeExam = includePracticeExam
        self.includeDecisionMatrix = includeDecisionMatrix
        self.includeSheet = includeSheet
        self.includeDoc = includeDoc
        self.allowStudentSync = allowStudentSync
        self.shareUrl = shareUrl
    }
}

public struct PushBriefingPreview: Codable, Hashable, Sendable {
    public var title: String
    public var subtitle: String?
    public var body: String
    public var deepLink: String
}

public struct TestBriefingPushResponse: Codable, Hashable, Sendable {
    public var ok: Bool
    public var preview: PushBriefingPreview
    public var registeredDevices: Int
    public var deliveredCount: Int
}

public struct MeetingSegment: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var chunkIndex: Int
    public var speakerId: String
    public var speakerLabel: String
    public var startSeconds: Int
    public var endSeconds: Int
    public var text: String
    public var createdAt: String

    public init(
        id: String,
        chunkIndex: Int,
        speakerId: String,
        speakerLabel: String,
        startSeconds: Int,
        endSeconds: Int,
        text: String,
        createdAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.chunkIndex = chunkIndex
        self.speakerId = speakerId
        self.speakerLabel = speakerLabel
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.text = text
        self.createdAt = createdAt
    }

    public var formattedTimestamp: String {
        let m = max(0, startSeconds) / 60
        let s = max(0, startSeconds) % 60
        return String(format: "%02d:%02d", m, s)
    }
}

public struct MeetingSession: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var userId: String
    public var title: String
    public var status: String
    public var speakerNames: [String: String]
    public var segments: [MeetingSegment]
    public var decisions: [String]
    public var openQuestions: [String]
    public var actionItemIds: [String]
    public var minutesMarkdown: String?
    public var sessionId: String?
    public var reportId: String?
    public var durationSeconds: Int
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String,
        userId: String = "local",
        title: String,
        status: String = "recording",
        speakerNames: [String: String] = [:],
        segments: [MeetingSegment] = [],
        decisions: [String] = [],
        openQuestions: [String] = [],
        actionItemIds: [String] = [],
        minutesMarkdown: String? = nil,
        sessionId: String? = nil,
        reportId: String? = nil,
        durationSeconds: Int = 0,
        createdAt: String = DateFormatting.isoString(),
        updatedAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.userId = userId
        self.title = title
        self.status = status
        self.speakerNames = speakerNames
        self.segments = segments
        self.decisions = decisions
        self.openQuestions = openQuestions
        self.actionItemIds = actionItemIds
        self.minutesMarkdown = minutesMarkdown
        self.sessionId = sessionId
        self.reportId = reportId
        self.durationSeconds = durationSeconds
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var distinctSpeakerIds: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for seg in segments {
            if seen.insert(seg.speakerId).inserted {
                ordered.append(seg.speakerId)
            }
        }
        return ordered
    }
}

public struct UserPreferences: Codable, Hashable, Sendable {
    public var autonomyMode: AutonomyMode
    public var allowUncertain: Bool
    public var enableDiarization: Bool
    public var maxSpeakers: Int
    public var syncAppleCalendar: Bool
    public var syncAppleReminders: Bool
    public var appleRemindersDefaultListId: String?
    public var showAppleRemindersInToday: Bool
    public var enableHaptics: Bool
    public var enableCompletionNotifications: Bool
    public var morningBriefingEnabled: Bool
    public var morningBriefingHour: Int
    public var morningBriefingMinute: Int
    public var brandKit: BrandKit?
    public var voiceName: String
    public var liveThinkingLevel: LiveThinkingLevel
    public var reportStyle: ReportStyle
    public var editorialVoice: EditorialVoice
    public var defaultInfographicOrientation: InfographicOrientation
    public var defaultInfographicThemeId: String?
    public var defaultSlidesThemeId: String?
    public var defaultDocThemeId: String?
    public var defaultVideoThemeId: String?
    public var defaultVideoMode: VideoProductionMode?
    public var defaultVideoAspectRatio: VideoAspectRatio?
    public var defaultVideoBurnCaptions: Bool?
    public var defaultTutorialLearnerName: String?
    public var defaultTutorialCoachingMode: TutorialCoachingMode?
    public var defaultTutorialThemeId: String?
    public var timeZone: String
    public var updatedAt: String

    public init(
        autonomyMode: AutonomyMode = .manual,
        allowUncertain: Bool = false,
        enableDiarization: Bool = false,
        maxSpeakers: Int = 2,
        syncAppleCalendar: Bool = true,
        syncAppleReminders: Bool = true,
        appleRemindersDefaultListId: String? = nil,
        showAppleRemindersInToday: Bool = true,
        enableHaptics: Bool = true,
        enableCompletionNotifications: Bool = true,
        morningBriefingEnabled: Bool = false,
        morningBriefingHour: Int = 7,
        morningBriefingMinute: Int = 30,
        brandKit: BrandKit? = nil,
        voiceName: String = "Aoede",
        liveThinkingLevel: LiveThinkingLevel = .low,
        reportStyle: ReportStyle = .editorial,
        editorialVoice: EditorialVoice = .briefer,
        defaultInfographicOrientation: InfographicOrientation = .portrait,
        defaultInfographicThemeId: String? = nil,
        defaultSlidesThemeId: String? = nil,
        defaultDocThemeId: String? = nil,
        defaultVideoThemeId: String? = nil,
        defaultVideoMode: VideoProductionMode? = nil,
        defaultVideoAspectRatio: VideoAspectRatio? = nil,
        defaultVideoBurnCaptions: Bool? = nil,
        defaultTutorialLearnerName: String? = nil,
        defaultTutorialCoachingMode: TutorialCoachingMode? = nil,
        defaultTutorialThemeId: String? = nil,
        timeZone: String = TimeZone.current.identifier,
        updatedAt: String = DateFormatting.isoString()
    ) {
        self.autonomyMode = autonomyMode
        self.allowUncertain = allowUncertain
        self.enableDiarization = enableDiarization
        self.maxSpeakers = maxSpeakers
        self.syncAppleCalendar = syncAppleCalendar
        self.syncAppleReminders = syncAppleReminders
        self.appleRemindersDefaultListId = appleRemindersDefaultListId
        self.showAppleRemindersInToday = showAppleRemindersInToday
        self.enableHaptics = enableHaptics
        self.enableCompletionNotifications = enableCompletionNotifications
        self.morningBriefingEnabled = morningBriefingEnabled
        self.morningBriefingHour = morningBriefingHour
        self.morningBriefingMinute = morningBriefingMinute
        self.brandKit = brandKit
        self.voiceName = voiceName
        self.liveThinkingLevel = liveThinkingLevel
        self.reportStyle = reportStyle
        self.editorialVoice = editorialVoice
        self.defaultInfographicOrientation = defaultInfographicOrientation
        self.defaultInfographicThemeId = defaultInfographicThemeId
        self.defaultSlidesThemeId = defaultSlidesThemeId
        self.defaultDocThemeId = defaultDocThemeId
        self.defaultVideoThemeId = defaultVideoThemeId
        self.defaultVideoMode = defaultVideoMode
        self.defaultVideoAspectRatio = defaultVideoAspectRatio
        self.defaultVideoBurnCaptions = defaultVideoBurnCaptions
        self.defaultTutorialLearnerName = defaultTutorialLearnerName
        self.defaultTutorialCoachingMode = defaultTutorialCoachingMode
        self.defaultTutorialThemeId = defaultTutorialThemeId
        self.timeZone = timeZone
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case autonomyMode, allowUncertain, enableDiarization, maxSpeakers, syncAppleCalendar, syncAppleReminders, appleRemindersDefaultListId, showAppleRemindersInToday, enableHaptics, enableCompletionNotifications, morningBriefingEnabled, morningBriefingHour, morningBriefingMinute, brandKit, voiceName, liveThinkingLevel, reportStyle, editorialVoice, defaultInfographicOrientation, defaultInfographicThemeId, defaultSlidesThemeId, defaultDocThemeId, defaultVideoThemeId, defaultVideoMode, defaultVideoAspectRatio, defaultVideoBurnCaptions, defaultTutorialLearnerName, defaultTutorialCoachingMode, defaultTutorialThemeId, timeZone, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.autonomyMode = try c.decodeIfPresent(AutonomyMode.self, forKey: .autonomyMode) ?? .consent
        self.allowUncertain = try c.decodeIfPresent(Bool.self, forKey: .allowUncertain) ?? false
        self.enableDiarization = try c.decodeIfPresent(Bool.self, forKey: .enableDiarization) ?? false
        self.maxSpeakers = try c.decodeIfPresent(Int.self, forKey: .maxSpeakers) ?? 2
        self.syncAppleCalendar = try c.decodeIfPresent(Bool.self, forKey: .syncAppleCalendar) ?? true
        self.syncAppleReminders = try c.decodeIfPresent(Bool.self, forKey: .syncAppleReminders) ?? true
        self.appleRemindersDefaultListId = try c.decodeIfPresent(String.self, forKey: .appleRemindersDefaultListId)
        self.showAppleRemindersInToday = try c.decodeIfPresent(Bool.self, forKey: .showAppleRemindersInToday) ?? true
        self.enableHaptics = try c.decodeIfPresent(Bool.self, forKey: .enableHaptics) ?? true
        self.enableCompletionNotifications = try c.decodeIfPresent(Bool.self, forKey: .enableCompletionNotifications) ?? true
        self.morningBriefingEnabled = try c.decodeIfPresent(Bool.self, forKey: .morningBriefingEnabled) ?? false
        self.morningBriefingHour = try c.decodeIfPresent(Int.self, forKey: .morningBriefingHour) ?? 7
        self.morningBriefingMinute = try c.decodeIfPresent(Int.self, forKey: .morningBriefingMinute) ?? 30
        self.brandKit = try c.decodeIfPresent(BrandKit.self, forKey: .brandKit)
        self.voiceName = try c.decodeIfPresent(String.self, forKey: .voiceName) ?? "Aoede"
        self.liveThinkingLevel = try c.decodeIfPresent(LiveThinkingLevel.self, forKey: .liveThinkingLevel) ?? .low
        self.reportStyle = try c.decodeIfPresent(ReportStyle.self, forKey: .reportStyle) ?? .editorial
        self.editorialVoice = try c.decodeIfPresent(EditorialVoice.self, forKey: .editorialVoice) ?? .briefer
        self.defaultInfographicOrientation = try c.decodeIfPresent(InfographicOrientation.self, forKey: .defaultInfographicOrientation) ?? .portrait
        self.defaultInfographicThemeId = try c.decodeIfPresent(String.self, forKey: .defaultInfographicThemeId)
        self.defaultSlidesThemeId = try c.decodeIfPresent(String.self, forKey: .defaultSlidesThemeId)
        self.defaultDocThemeId = try c.decodeIfPresent(String.self, forKey: .defaultDocThemeId)
        self.defaultVideoThemeId = try c.decodeIfPresent(String.self, forKey: .defaultVideoThemeId)
        self.defaultVideoMode = try? c.decodeIfPresent(VideoProductionMode.self, forKey: .defaultVideoMode)
        self.defaultVideoAspectRatio = try? c.decodeIfPresent(VideoAspectRatio.self, forKey: .defaultVideoAspectRatio)
        self.defaultVideoBurnCaptions = try c.decodeIfPresent(Bool.self, forKey: .defaultVideoBurnCaptions)
        self.defaultTutorialLearnerName = try? c.decodeIfPresent(String.self, forKey: .defaultTutorialLearnerName)
        self.defaultTutorialCoachingMode = try? c.decodeIfPresent(TutorialCoachingMode.self, forKey: .defaultTutorialCoachingMode)
        self.defaultTutorialThemeId = try? c.decodeIfPresent(String.self, forKey: .defaultTutorialThemeId)
        self.timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone) ?? TimeZone.current.identifier
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? DateFormatting.isoString()
    }
}

// MARK: - Apple Reminders Domain Models (EventKit-Authoritative)

public struct AppleReminderList: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var colorHex: String?
    public var isDefault: Bool
    public var openCount: Int

    public init(
        id: String,
        title: String,
        colorHex: String? = nil,
        isDefault: Bool = false,
        openCount: Int = 0
    ) {
        self.id = id
        self.title = title
        self.colorHex = colorHex
        self.isDefault = isDefault
        self.openCount = openCount
    }
}

public struct AppleReminderItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var notes: String
    public var listId: String
    public var listName: String
    public var listColorHex: String?
    public var isCompleted: Bool
    public var dueDate: String?
    public var dueTime: String?
    public var priority: ActionPriority
    public var updatedAt: String

    public init(
        id: String,
        title: String,
        notes: String = "",
        listId: String,
        listName: String,
        listColorHex: String? = nil,
        isCompleted: Bool = false,
        dueDate: String? = nil,
        dueTime: String? = nil,
        priority: ActionPriority = .normal,
        updatedAt: String = DateFormatting.isoString()
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.listId = listId
        self.listName = listName
        self.listColorHex = listColorHex
        self.isCompleted = isCompleted
        self.dueDate = dueDate
        self.dueTime = dueTime
        self.priority = priority
        self.updatedAt = updatedAt
    }

    public var formattedDueLabel: String? {
        guard let dueDate, !dueDate.isEmpty else { return nil }
        if let dueTime, !dueTime.isEmpty {
            return "Due \(dueDate) · \(dueTime)"
        }
        return "Due \(dueDate)"
    }
}

public struct CloudSettings: Codable, Hashable, Sendable {
    public var serverURL: String
    public var userId: String
    public var userEmail: String?
    public var userDisplayName: String?
    public var userPicture: String?
    public var firebaseIdToken: String?
    public var firebaseRefreshToken: String?
    public var firebaseTokenExpiresAtISO: String?
    public var googleAccessToken: String?
    public var googleRefreshToken: String?
    public var googleTokenExpiresAtISO: String?
    public var googleIosClientId: String
    public var firebaseWebApiKey: String
    public var sandboxMode: Bool
    public var lastSyncISO: String?
    public var suppressAutoCloudIdentityRestore: Bool

    public init(
        serverURL: String = "http://127.0.0.1:8080",
        userId: String = "sandbox_user",
        userEmail: String? = nil,
        userDisplayName: String? = nil,
        firebaseIdToken: String? = nil,
        firebaseRefreshToken: String? = nil,
        firebaseTokenExpiresAtISO: String? = nil,
        googleAccessToken: String? = nil,
        googleRefreshToken: String? = nil,
        googleTokenExpiresAtISO: String? = nil,
        googleIosClientId: String = "",
        firebaseWebApiKey: String = "",
        sandboxMode: Bool = true,
        lastSyncISO: String? = nil,
        suppressAutoCloudIdentityRestore: Bool = false
    ) {
        self.serverURL = serverURL
        self.userId = userId
        self.userEmail = userEmail
        self.userDisplayName = userDisplayName
        self.firebaseIdToken = firebaseIdToken
        self.firebaseRefreshToken = firebaseRefreshToken
        self.firebaseTokenExpiresAtISO = firebaseTokenExpiresAtISO
        self.googleAccessToken = googleAccessToken
        self.googleRefreshToken = googleRefreshToken
        self.googleTokenExpiresAtISO = googleTokenExpiresAtISO
        self.googleIosClientId = googleIosClientId
        self.firebaseWebApiKey = firebaseWebApiKey
        self.sandboxMode = sandboxMode
        self.lastSyncISO = lastSyncISO
        self.suppressAutoCloudIdentityRestore = suppressAutoCloudIdentityRestore
    }

    private enum CodingKeys: String, CodingKey {
        case serverURL, userId, userEmail, userDisplayName, userPicture
        case firebaseIdToken, firebaseRefreshToken, firebaseTokenExpiresAtISO
        case googleAccessToken, googleRefreshToken, googleTokenExpiresAtISO
        case googleIosClientId, firebaseWebApiKey, sandboxMode, lastSyncISO
        case suppressAutoCloudIdentityRestore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? "http://127.0.0.1:8080"
        self.userId = try c.decodeIfPresent(String.self, forKey: .userId) ?? "sandbox_user"
        self.userEmail = try c.decodeIfPresent(String.self, forKey: .userEmail)
        self.userDisplayName = try c.decodeIfPresent(String.self, forKey: .userDisplayName)
        self.userPicture = try c.decodeIfPresent(String.self, forKey: .userPicture)
        self.firebaseIdToken = try c.decodeIfPresent(String.self, forKey: .firebaseIdToken)
        self.firebaseRefreshToken = try c.decodeIfPresent(String.self, forKey: .firebaseRefreshToken)
        self.firebaseTokenExpiresAtISO = try c.decodeIfPresent(String.self, forKey: .firebaseTokenExpiresAtISO)
        self.googleAccessToken = try c.decodeIfPresent(String.self, forKey: .googleAccessToken)
        self.googleRefreshToken = try c.decodeIfPresent(String.self, forKey: .googleRefreshToken)
        self.googleTokenExpiresAtISO = try c.decodeIfPresent(String.self, forKey: .googleTokenExpiresAtISO)
        self.googleIosClientId = try c.decodeIfPresent(String.self, forKey: .googleIosClientId) ?? ""
        self.firebaseWebApiKey = try c.decodeIfPresent(String.self, forKey: .firebaseWebApiKey) ?? ""
        self.sandboxMode = try c.decodeIfPresent(Bool.self, forKey: .sandboxMode) ?? true
        self.lastSyncISO = try c.decodeIfPresent(String.self, forKey: .lastSyncISO)
        self.suppressAutoCloudIdentityRestore = try c.decodeIfPresent(Bool.self, forKey: .suppressAutoCloudIdentityRestore) ?? false
    }

    public var isGoogleConnected: Bool {
        guard let token = googleAccessToken else { return false }
        return !token.isEmpty && token != "sandbox"
    }

    /// Embedded Firebase Auth provider from the active ID token (e.g. `"google.com"` vs `"anonymous"`).
    public var firebaseSignInProvider: String? {
        guard let token = firebaseIdToken, !token.isEmpty else { return nil }
        return Self.decodeFirebaseSignInProvider(token)
    }

    /// True ONLY when this device is authenticated to a real cross-device Meeker Cloud account
    /// (never true when the active Firebase JWT belongs to a device-local anonymous guest session).
    public var isCloudAccountSignedIn: Bool {
        if let provider = firebaseSignInProvider {
            return provider != "anonymous"
        }
        let hasEmail = !(userEmail ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasFirebaseRefresh = !(firebaseRefreshToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return isGoogleConnected && hasEmail && hasFirebaseRefresh
    }

    /// True when the device is currently operating in an isolated per-device Guest / Anonymous session.
    public var isGuestSession: Bool {
        !isCloudAccountSignedIn
    }

    /// Detects legacy split-brain states where Google OAuth succeeded locally, but the Firebase JWT
    /// remained stuck on a random device-local anonymous UID.
    public var hasSplitBrainAuthMismatch: Bool {
        isGoogleConnected && firebaseSignInProvider == "anonymous"
    }

    /// Compact 8-character identifier of the active cloud account so a user can confirm two devices
    /// share the exact same Firestore bucket at a glance.
    public var shortAccountTag: String? {
        let trimmed = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "sandbox_user", trimmed != "local" else { return nil }
        return String(trimmed.prefix(8))
    }

    /// True when the cached Firebase ID token is missing or within 5 minutes of expiring
    /// (verifying BOTH the embedded JWT `exp` claim when present and the cached expiry timestamp).
    public func needsFirebaseTokenRefresh(now: Date = Date()) -> Bool {
        guard let token = firebaseIdToken, !token.isEmpty else { return true }
        if let jwtExp = Self.decodeJWTExpiration(token) {
            return jwtExp.timeIntervalSince(now) <= 300
        }
        guard let expISO = firebaseTokenExpiresAtISO,
              let expDate = DateFormatting.parseISO(expISO) else {
            return true
        }
        return expDate.timeIntervalSince(now) <= 300
    }

    /// Lightweight base64url JWT payload decoder (zero external dependencies).
    public static func decodeJWTClaims(_ jwt: String) -> [String: Any]? {
        let segments = jwt.split(separator: ".")
        guard segments.count >= 2 else { return nil }
        var base64 = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base64.count % 4
        if rem != 0 {
            base64 += String(repeating: "=", count: 4 - rem)
        }
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    /// Extracts Firebase Auth's `firebase.sign_in_provider` claim (`"google.com"`, `"anonymous"`, etc.).
    public static func decodeFirebaseSignInProvider(_ jwt: String) -> String? {
        guard let claims = decodeJWTClaims(jwt),
              let fb = claims["firebase"] as? [String: Any],
              let provider = fb["sign_in_provider"] as? String,
              !provider.isEmpty else {
            return nil
        }
        return provider
    }

    /// Extracts the canonical UID (`user_id` or `sub`) embedded in a Firebase ID token.
    public static func decodeJWTSubject(_ jwt: String) -> String? {
        guard let claims = decodeJWTClaims(jwt) else { return nil }
        if let uid = claims["user_id"] as? String, !uid.isEmpty { return uid }
        if let sub = claims["sub"] as? String, !sub.isEmpty { return sub }
        return nil
    }

    /// Lightweight base64url JWT `exp` decoder so widgets and app never send an expired Firebase ID token
    /// even if persisted metadata drifted from Keychain.
    public static func decodeJWTExpiration(_ jwt: String) -> Date? {
        guard let json = decodeJWTClaims(jwt) else { return nil }
        if let expNum = json["exp"] as? Double {
            return Date(timeIntervalSince1970: expNum)
        }
        if let expInt = json["exp"] as? Int {
            return Date(timeIntervalSince1970: Double(expInt))
        }
        return nil
    }

    /// True when a connected Google OAuth access token is within 5 minutes of expiring and can be refreshed.
    public func needsGoogleTokenRefresh(now: Date = Date()) -> Bool {
        guard let refresh = googleRefreshToken, !refresh.isEmpty else { return false }
        guard let access = googleAccessToken, !access.isEmpty, access != "sandbox" else { return true }
        guard let expISO = googleTokenExpiresAtISO,
              let expDate = DateFormatting.parseISO(expISO) else {
            return true
        }
        return expDate.timeIntervalSince(now) <= 300
    }
}

public struct WidgetSnapshot: Codable, Hashable, Sendable {
    public var generatedAt: String
    public var autonomyMode: AutonomyMode
    public var allowUncertain: Bool
    public var pendingApprovalsCount: Int
    public var openTasksCount: Int
    public var completedTodayCount: Int
    public var overdueTasksCount: Int
    public var nextEvent: ActionItem?
    public var topTasks: [ActionItem]
    public var pendingApprovals: [ActionItem]
    public var dailyHeadline: String
    public var recentSessionTitle: String?

    public init(
        generatedAt: String = DateFormatting.isoString(),
        autonomyMode: AutonomyMode = .manual,
        allowUncertain: Bool = false,
        pendingApprovalsCount: Int = 0,
        openTasksCount: Int = 0,
        completedTodayCount: Int = 0,
        overdueTasksCount: Int = 0,
        nextEvent: ActionItem? = nil,
        topTasks: [ActionItem] = [],
        pendingApprovals: [ActionItem] = [],
        dailyHeadline: String = "All clear — tap to capture a thought",
        recentSessionTitle: String? = nil
    ) {
        self.generatedAt = generatedAt
        self.autonomyMode = autonomyMode
        self.allowUncertain = allowUncertain
        self.pendingApprovalsCount = pendingApprovalsCount
        self.openTasksCount = openTasksCount
        self.completedTodayCount = completedTodayCount
        self.overdueTasksCount = overdueTasksCount
        self.nextEvent = nextEvent
        self.topTasks = topTasks
        self.pendingApprovals = pendingApprovals
        self.dailyHeadline = dailyHeadline
        self.recentSessionTitle = recentSessionTitle
    }

    private enum CodingKeys: String, CodingKey {
        case generatedAt, autonomyMode, allowUncertain, pendingApprovalsCount, openTasksCount
        case completedTodayCount, overdueTasksCount, nextEvent, topTasks, pendingApprovals
        case dailyHeadline, recentSessionTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.generatedAt = try c.decodeIfPresent(String.self, forKey: .generatedAt) ?? DateFormatting.isoString()
        self.autonomyMode = try c.decodeIfPresent(AutonomyMode.self, forKey: .autonomyMode) ?? .consent
        self.allowUncertain = try c.decodeIfPresent(Bool.self, forKey: .allowUncertain) ?? false
        self.pendingApprovalsCount = try c.decodeIfPresent(Int.self, forKey: .pendingApprovalsCount) ?? 0
        self.openTasksCount = try c.decodeIfPresent(Int.self, forKey: .openTasksCount) ?? 0
        self.completedTodayCount = try c.decodeIfPresent(Int.self, forKey: .completedTodayCount) ?? 0
        self.overdueTasksCount = try c.decodeIfPresent(Int.self, forKey: .overdueTasksCount) ?? 0
        self.nextEvent = try c.decodeIfPresent(ActionItem.self, forKey: .nextEvent)
        self.topTasks = try c.decodeIfPresent([ActionItem].self, forKey: .topTasks) ?? []
        self.pendingApprovals = try c.decodeIfPresent([ActionItem].self, forKey: .pendingApprovals) ?? []
        self.dailyHeadline = try c.decodeIfPresent(String.self, forKey: .dailyHeadline) ?? "All clear — tap to capture a thought"
        self.recentSessionTitle = try c.decodeIfPresent(String.self, forKey: .recentSessionTitle)
    }
}

public struct BriefingConflict: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(proposedTitle)-\(conflictingTitle)-\(window)" }
    public var proposedTitle: String
    public var conflictingTitle: String
    public var window: String

    public init(proposedTitle: String, conflictingTitle: String, window: String) {
        self.proposedTitle = proposedTitle
        self.conflictingTitle = conflictingTitle
        self.window = window
    }
}

public struct DailyBriefing: Codable, Hashable, Sendable {
    public var generatedAt: String
    public var greeting: String
    public var headline: String
    public var focusBullets: [String]
    public var conflicts: [BriefingConflict]
    public var upcomingEvents: [ActionItem]
    public var priorityTasks: [ActionItem]
    public var pendingApprovalsCount: Int

    public init(
        generatedAt: String = DateFormatting.isoString(),
        greeting: String = "Hello",
        headline: String = "Ready to organize your day",
        focusBullets: [String] = [],
        conflicts: [BriefingConflict] = [],
        upcomingEvents: [ActionItem] = [],
        priorityTasks: [ActionItem] = [],
        pendingApprovalsCount: Int = 0
    ) {
        self.generatedAt = generatedAt
        self.greeting = greeting
        self.headline = headline
        self.focusBullets = focusBullets
        self.conflicts = conflicts
        self.upcomingEvents = upcomingEvents
        self.priorityTasks = priorityTasks
        self.pendingApprovalsCount = pendingApprovalsCount
    }

    public func spokenScript() -> String {
        var parts: [String] = []
        parts.append("\(greeting).")
        parts.append("\(headline).")
        if !focusBullets.isEmpty {
            parts.append("Here are your key focus points:")
            for bullet in focusBullets.prefix(4) {
                parts.append("\(bullet).")
            }
        }
        if !conflicts.isEmpty {
            for conflict in conflicts.prefix(2) {
                parts.append("Heads up: \(conflict.proposedTitle) overlaps with \(conflict.conflictingTitle).")
            }
        }
        return parts.joined(separator: " ")
    }

    public func estimatedListeningMinutes(wordsPerMinute: Int = 145) -> Int {
        let rate = wordsPerMinute > 0 ? wordsPerMinute : 145
        let words = spokenScript().split(whereSeparator: \.isWhitespace).count
        return max(1, Int(ceil(Double(words) / Double(rate))))
    }
}

// MARK: - API Payloads

public struct PlanResponse: Codable, Sendable {
    public var ideasSummary: String?
    public var calendarEvents: [RawCalendarEvent]?
    public var tasks: [RawTaskItem]?
    public var searchQueries: [RawSearchQuery]?

    public struct RawCalendarEvent: Codable, Sendable {
        public var title: String
        public var description: String?
        public var start: String
        public var end: String?
        public var allDay: Bool?
        public var timeZone: String?
        public var uncertain: Bool?
        public var explicitCommand: Bool?
        public var sourceText: String?
        public var speaker: String?
        public var conflictWarning: String?
    }

    public struct RawTaskItem: Codable, Sendable {
        public var title: String
        public var notes: String?
        public var dueDate: String?
        public var uncertain: Bool?
        public var explicitCommand: Bool?
        public var sourceText: String?
        public var assignee: String?
        public var requestedBy: String?
    }

    public struct RawSearchQuery: Codable, Sendable {
        public var query: String
        public var notes: String?
        public var explicitCommand: Bool?
        public var whitePaper: Bool?
        public var requestedArtifact: RequestedArtifactKind?
        public var requestedSlideCount: Int?
        public var requestedInfographicOrientation: InfographicOrientation?
        public var audience: String?
        public var instructions: String?
        public var sourceText: String?
    }
}

public struct CompactionMetrics: Codable, Hashable, Sendable {
    public var rawTokens: Int
    public var compactedTokens: Int
    public var savedTokens: Int
    public var ratioPercent: Double
}

public struct LiveStreamFrame: Codable, Sendable {
    public var stage: String
    public var sessionId: String?
    public var summary: String?
    public var text: String?
    public var plan: PlanResponse?
    public var actionItems: [ActionItem]?
    public var compaction: CompactionMetrics?
    public var corrected: String?
    public var corrections: [TranscriptCorrection]?
    public var words: [WordToken]?
    public var error: String?
}

public struct MemoryMatch: Codable, Hashable, Sendable, Identifiable {
    public var id: String { sessionId ?? "\(timestamp)-\(text.prefix(24))" }
    public var sessionId: String?
    public var editedAt: String?
    public var text: String
    public var author: String
    public var timestamp: String

    public init(text: String, author: String, timestamp: String, sessionId: String? = nil, editedAt: String? = nil) {
        self.sessionId = sessionId
        self.editedAt = editedAt
        self.text = text
        self.author = author
        self.timestamp = timestamp
    }
}

public struct MemoryRetrieveResponse: Codable, Sendable {
    public var ok: Bool
    public var query: String
    public var answer: String?
    public var memories: [MemoryMatch]
    public var count: Int
    public var service: String?
}

public struct SearchResponse: Codable, Sendable {
    public var query: String
    public var condensed: String
    public var inDepth: String
    public var sources: [GroundingSource]
}

public struct QuickCaptureResponse: Codable, Sendable {
    public var ok: Bool
    public var sessionId: String
    public var spokenSummary: String
    public var actionItems: [ActionItem]
    public var autoExecutedCount: Int
    public var snapshot: WidgetSnapshot
}

public struct CloudConfigResponse: Codable, Sendable {
    public var conversationV1: Bool?
    public var service: String
    public var version: String?
    public var model: String
    public var liveModel: String?
    public var ttsModel: String?
    public var liveWebsocketPath: String?
    public var voices: [String]?
    public var store: String
    public var firebaseReady: Bool
    public var decisionsApiEnabled: Bool?
    public var apnsConfigured: Bool?
    public var projectId: String?
    public var location: String?
    public var agentEngineId: String?
    public var googleIosClientId: String?
    public var sandboxAuthEnabled: Bool?
}

public struct MemoryStatsResponse: Codable, Hashable, Sendable {
    public var sessionCount: Int
    public var totalWords: Int
    public var rawTokensEstimate: Int
    public var compactedTokensEstimate: Int
    public var savedTokensEstimate: Int
    public var avgCompactionPercent: Double
    public var openActionsCount: Int
    public var memoryBankConfigured: Bool

    public init(
        sessionCount: Int = 0,
        totalWords: Int = 0,
        rawTokensEstimate: Int = 0,
        compactedTokensEstimate: Int = 0,
        savedTokensEstimate: Int = 0,
        avgCompactionPercent: Double = 0,
        openActionsCount: Int = 0,
        memoryBankConfigured: Bool = false
    ) {
        self.sessionCount = sessionCount
        self.totalWords = totalWords
        self.rawTokensEstimate = rawTokensEstimate
        self.compactedTokensEstimate = compactedTokensEstimate
        self.savedTokensEstimate = savedTokensEstimate
        self.avgCompactionPercent = avgCompactionPercent
        self.openActionsCount = openActionsCount
        self.memoryBankConfigured = memoryBankConfigured
    }
}

public struct AdkEventSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var author: String?
    public var timestamp: Double?
    public var errorCode: String?
    public var summaryText: String

    enum CodingKeys: String, CodingKey {
        case id, author, timestamp, errorCode, content, actions
    }

    public init(id: String, author: String?, timestamp: Double?, errorCode: String?, summaryText: String) {
        self.id = id
        self.author = author
        self.timestamp = timestamp
        self.errorCode = errorCode
        self.summaryText = summaryText
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.author = try? c.decode(String.self, forKey: .author)
        self.timestamp = try? c.decode(Double.self, forKey: .timestamp)
        if let codeStr = try? c.decode(String.self, forKey: .errorCode) {
            self.errorCode = codeStr
        } else if let codeInt = try? c.decode(Int.self, forKey: .errorCode) {
            self.errorCode = String(codeInt)
        } else {
            self.errorCode = nil
        }

        struct ContentPayload: Decodable {
            struct Part: Decodable { let text: String? }
            let parts: [Part]?
        }
        let content = try? c.decode(ContentPayload.self, forKey: .content)
        let joined = content?.parts?.compactMap(\.text).joined(separator: " ") ?? ""
        self.summaryText = joined.isEmpty ? (author ?? "adk_event") : joined
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(author, forKey: .author)
        try c.encodeIfPresent(timestamp, forKey: .timestamp)
        try c.encodeIfPresent(errorCode, forKey: .errorCode)
    }
}

// MARK: - Date Formatting Helpers

public enum DateFormatting {
    private final class FormatterCache: @unchecked Sendable {
        static let shared = FormatterCache()
        let lock = NSLock()

        let fullISO: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()

        let standardISO: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f
        }()

        let localRFC3339: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f
        }()

        let localISO: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            return f
        }()

        let ymd: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            return f
        }()

        let shortTime: DateFormatter = {
            let f = DateFormatter()
            f.timeStyle = .short
            f.dateStyle = .none
            return f
        }()

        let shortEvent: DateFormatter = {
            let f = DateFormatter()
            f.dateFormat = "EEE, MMM d · h:mm a"
            return f
        }()

        let monthDay: DateFormatter = {
            let f = DateFormatter()
            f.dateFormat = "MMM d"
            return f
        }()

        let monthDayYear: DateFormatter = {
            let f = DateFormatter()
            f.dateFormat = "MMM d, yyyy"
            return f
        }()

        func syncTimeZone(_ fmt: DateFormatter, timeZone: TimeZone) {
            if fmt.timeZone != timeZone {
                fmt.timeZone = timeZone
            }
        }
    }

    public static func isoString(_ date: Date = Date()) -> String {
        let cache = FormatterCache.shared
        cache.lock.lock()
        defer { cache.lock.unlock() }
        return cache.standardISO.string(from: date)
    }

    /// Formats `date` as RFC 3339 (`YYYY-MM-DDTHH:mm:ss±HH:MM` or `Z` for UTC) in the requested time zone
    /// using a lock-protected cached `ISO8601DateFormatter`.
    public static func rfc3339String(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let cache = FormatterCache.shared
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if cache.localRFC3339.timeZone != timeZone {
            cache.localRFC3339.timeZone = timeZone
        }
        return cache.localRFC3339.string(from: date)
    }

    public static func parseISO(_ iso: String) -> Date? {
        guard !iso.isEmpty else { return nil }
        if let fast = fastParseISO8601WithTimeZone(iso) {
            return fast
        }

        let cache = FormatterCache.shared
        let tz = TimeZone.current
        cache.lock.lock()
        defer { cache.lock.unlock() }

        // Fast path for date-only "YYYY-MM-DD" strings.
        if iso.count == 10 {
            cache.syncTimeZone(cache.ymd, timeZone: tz)
            if let d = cache.ymd.date(from: iso) { return d }
        }

        if iso.contains(".") {
            if let d = cache.fullISO.date(from: iso) { return d }
        }

        if let d = cache.standardISO.date(from: iso) { return d }
        if !iso.contains("."), let d = cache.fullISO.date(from: iso) { return d }

        cache.syncTimeZone(cache.localISO, timeZone: tz)
        if let d = cache.localISO.date(from: iso) { return d }

        cache.syncTimeZone(cache.ymd, timeZone: tz)
        return cache.ymd.date(from: iso)
    }

    /// Lock-free, zero-ICU ASCII parser for standard RFC 3339 / ISO-8601 timestamps with an explicit
    /// timezone (`Z`, `+HH:MM`, `-HH:MM`, `+HHMM`, or `-HHMM`) and optional fractional seconds.
    /// Avoids `NSISO8601DateFormatter` / `icu::GregorianCalendar::clone()` overhead in hot merge & sort loops.
    private static func fastParseISO8601WithTimeZone(_ iso: String) -> Date? {
        let utf8 = iso.utf8
        let count = utf8.count
        // Minimum length: "YYYY-MM-DDTHH:MM:SSZ" (20 bytes)
        guard count >= 20 else { return nil }

        var idx = utf8.startIndex
        @inline(__always) func byte(at i: String.UTF8View.Index) -> UInt8 { utf8[i] }
        @inline(__always) func digit(_ b: UInt8) -> Int? {
            guard b >= 48 && b <= 57 else { return nil }
            return Int(b - 48)
        }
        @inline(__always) func read2() -> Int? {
            guard idx < utf8.endIndex, let d0 = digit(byte(at: idx)) else { return nil }
            idx = utf8.index(after: idx)
            guard idx < utf8.endIndex, let d1 = digit(byte(at: idx)) else { return nil }
            idx = utf8.index(after: idx)
            return d0 * 10 + d1
        }
        @inline(__always) func read4() -> Int? {
            guard let hi = read2(), let lo = read2() else { return nil }
            return hi * 100 + lo
        }
        @inline(__always) func expect(_ expected: UInt8) -> Bool {
            guard idx < utf8.endIndex, byte(at: idx) == expected else { return false }
            idx = utf8.index(after: idx)
            return true
        }

        guard let year = read4(), expect(45), // '-'
              let month = read2(), expect(45), // '-'
              let day = read2(),
              idx < utf8.endIndex, (byte(at: idx) == 84 || byte(at: idx) == 116) // 'T' or 't'
        else { return nil }
        idx = utf8.index(after: idx)

        guard let hour = read2(), expect(58), // ':'
              let minute = read2(), expect(58), // ':'
              let second = read2()
        else { return nil }

        guard (1...9999).contains(year),
              (1...12).contains(month),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second) else { return nil }

        let maxDay: Int
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: maxDay = 31
        case 4, 6, 9, 11: maxDay = 30
        case 2:
            let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = isLeap ? 29 : 28
        default:
            return nil
        }
        guard (1...maxDay).contains(day) else { return nil }

        var fractionalSeconds: Double = 0
        if idx < utf8.endIndex, byte(at: idx) == 46 { // '.'
            idx = utf8.index(after: idx)
            var fracDigits = 0
            var scale = 0.1
            while idx < utf8.endIndex, let d = digit(byte(at: idx)) {
                if fracDigits < 9 {
                    fractionalSeconds += Double(d) * scale
                    scale *= 0.1
                }
                fracDigits += 1
                idx = utf8.index(after: idx)
            }
            guard fracDigits > 0 else { return nil }
        }

        guard idx < utf8.endIndex else { return nil }
        let tzMarker = byte(at: idx)
        idx = utf8.index(after: idx)

        let tzOffsetSeconds: Int
        if tzMarker == 90 || tzMarker == 122 { // 'Z' or 'z'
            guard idx == utf8.endIndex else { return nil }
            tzOffsetSeconds = 0
        } else if tzMarker == 43 || tzMarker == 45 { // '+' or '-'
            let sign = (tzMarker == 43) ? 1 : -1
            guard let offHour = read2() else { return nil }
            if idx < utf8.endIndex, byte(at: idx) == 58 { // optional ':'
                idx = utf8.index(after: idx)
            }
            guard let offMinute = read2(), idx == utf8.endIndex else { return nil }
            guard (0...23).contains(offHour), (0...59).contains(offMinute) else { return nil }
            tzOffsetSeconds = sign * (offHour * 3600 + offMinute * 60)
        } else {
            return nil
        }

        // Proleptic Gregorian civil date -> days since 1970-01-01 (Howard Hinnant algorithm).
        let adjY = month <= 2 ? year - 1 : year
        let era = (adjY >= 0 ? adjY : adjY - 399) / 400
        let yoe = adjY - era * 400
        let adjM = month > 2 ? month - 3 : month + 9
        let doy = (153 * adjM + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let daysSinceEpoch = era * 146_097 + doe - 719_468

        let epochSeconds = Double(daysSinceEpoch) * 86_400.0
            + Double(hour * 3600 + minute * 60 + second - tzOffsetSeconds)
            + fractionalSeconds
        return Date(timeIntervalSince1970: epochSeconds)
    }

    public static func shortEventString(_ date: Date) -> String {
        let cal = Calendar.current
        let tz = cal.timeZone
        let locale = Locale.current
        let cache = FormatterCache.shared
        cache.lock.lock()
        defer { cache.lock.unlock() }

        if cal.isDateInToday(date) {
            cache.syncTimeZone(cache.shortTime, timeZone: tz)
            if cache.shortTime.locale != locale { cache.shortTime.locale = locale }
            return "Today, \(cache.shortTime.string(from: date))"
        }
        if cal.isDateInTomorrow(date) {
            cache.syncTimeZone(cache.shortTime, timeZone: tz)
            if cache.shortTime.locale != locale { cache.shortTime.locale = locale }
            return "Tomorrow, \(cache.shortTime.string(from: date))"
        }
        cache.syncTimeZone(cache.shortEvent, timeZone: tz)
        if cache.shortEvent.locale != locale { cache.shortEvent.locale = locale }
        return cache.shortEvent.string(from: date)
    }

    public static func localISOString(_ date: Date = Date()) -> String {
        let cache = FormatterCache.shared
        let tz = TimeZone.current
        cache.lock.lock()
        defer { cache.lock.unlock() }
        cache.syncTimeZone(cache.localISO, timeZone: tz)
        return cache.localISO.string(from: date)
    }

    public static func ymdString(_ date: Date = Date()) -> String {
        let cache = FormatterCache.shared
        let tz = TimeZone.current
        cache.lock.lock()
        defer { cache.lock.unlock() }
        cache.syncTimeZone(cache.ymd, timeZone: tz)
        return cache.ymd.string(from: date)
    }

    /// Concise human-scannable date label for artifact & project cards and list rows
    /// (e.g. "3:15 PM" today, "Yesterday", "Dec 24", or "Dec 24, 2025").
    public static func compactRelativeDate(
        _ iso: String,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        guard let date = parseISO(iso) else { return "" }
        let tz = calendar.timeZone
        let cache = FormatterCache.shared
        cache.lock.lock()
        defer { cache.lock.unlock() }

        if calendar.isDate(date, inSameDayAs: now) {
            cache.syncTimeZone(cache.shortTime, timeZone: tz)
            if cache.shortTime.locale != locale { cache.shortTime.locale = locale }
            return cache.shortTime.string(from: date)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        if sameYear {
            cache.syncTimeZone(cache.monthDay, timeZone: tz)
            if cache.monthDay.locale != locale { cache.monthDay.locale = locale }
            return cache.monthDay.string(from: date)
        }
        cache.syncTimeZone(cache.monthDayYear, timeZone: tz)
        if cache.monthDayYear.locale != locale { cache.monthDayYear.locale = locale }
        return cache.monthDayYear.string(from: date)
    }
}

/// Reusable case-insensitive whole-word regex matcher and replacer that escapes regex
/// metacharacters in search terms and template metacharacters (`$`, `\`) in replacements.
public struct WholeWordSearchMatcher: @unchecked Sendable {
    public let term: String
    private let regex: NSRegularExpression

    public init?(term rawTerm: String) {
        let trimmed = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pattern = #"(?<![\p{L}\p{M}\p{N}_])\#(NSRegularExpression.escapedPattern(for: trimmed))(?![\p{L}\p{M}\p{N}_])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        self.term = trimmed
        self.regex = regex
    }

    public func matchCount(in texts: [String]) -> Int {
        texts.reduce(0) { sum, text in
            sum + regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
        }
    }

    public func replacingMatches(in text: String, with replacement: String) -> String {
        regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
        )
    }
}
