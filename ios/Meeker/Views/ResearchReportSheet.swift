@preconcurrency import MarkdownUI
import MeekerCore
import SwiftUI
import UIKit

// MARK: - Bespoke Warm Editorial MarkdownUI Themes

extension MarkdownUI.Theme {
    // MarkdownUI scales the root text style for Dynamic Type. Size the nested
    // styles relative to that font so they scale exactly once.
    /// Full-screen White Paper reader with warm dividers and tinted quotations.
    @MainActor
    static let meekerEditorial = makeEditorialTheme()

    @MainActor
    private static func makeEditorialTheme() -> Theme {
        Theme()
            .text {
                ForegroundColor(.primary)
                FontSize(15.5)
            }
            .strong {
                FontWeight(.semibold)
                ForegroundColor(.primary)
            }
            .emphasis {
                FontStyle(.italic)
            }
            .code {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.88))
                ForegroundColor(MeekerTheme.amber)
                BackgroundColor(MeekerTheme.amber.opacity(0.11))
            }
            .link {
                ForegroundColor(MeekerTheme.amber)
                UnderlineStyle(.single)
            }
            .heading1 { configuration in
                configuration.label
                    .markdownMargin(top: 18, bottom: 10)
                    .markdownTextStyle {
                        FontWeight(.bold)
                        FontSize(.em(1.5))
                        ForegroundColor(.primary)
                    }
            }
            .heading2 { configuration in
                VStack(alignment: .leading, spacing: 6) {
                    configuration.label
                        .markdownTextStyle {
                            FontWeight(.bold)
                            FontSize(.em(1.22))
                            ForegroundColor(MeekerTheme.amber)
                        }
                    Divider()
                        .overlay(MeekerTheme.amber.opacity(0.25))
                }
                .markdownMargin(top: 20, bottom: 10)
            }
            .heading3 { configuration in
                configuration.label
                    .markdownMargin(top: 14, bottom: 6)
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.08))
                        ForegroundColor(.primary)
                    }
            }
            .paragraph { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.28))
                    .markdownMargin(top: 0, bottom: 12)
            }
            .blockquote { configuration in
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(MeekerTheme.amber)
                        .frame(width: 4)
                    configuration.label
                        .markdownTextStyle {
                            ForegroundColor(.primary.opacity(0.82))
                            FontSize(.em(0.96))
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MeekerTheme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .markdownMargin(top: 6, bottom: 14)
            }
            .codeBlock { configuration in
                ScrollView(.horizontal, showsIndicators: false) {
                    configuration.label
                        .fixedSize(horizontal: false, vertical: true)
                        .relativeLineSpacing(.em(0.22))
                        .markdownTextStyle {
                            FontFamilyVariant(.monospaced)
                            FontSize(.em(0.88))
                        }
                        .padding(12)
                }
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .markdownMargin(top: 4, bottom: 14)
            }
            .table { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownTableBorderStyle(.init(color: Color.primary.opacity(0.12)))
                    .markdownTableBackgroundStyle(
                        .alternatingRows(
                            Color.clear,
                            MeekerTheme.amber.opacity(0.05),
                            header: MeekerTheme.amber.opacity(0.14)
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .markdownMargin(top: 6, bottom: 14)
            }
            .tableCell { configuration in
                configuration.label
                    .markdownTextStyle {
                        if configuration.row == 0 {
                            FontWeight(.semibold)
                            ForegroundColor(MeekerTheme.amber)
                        }
                        FontSize(.em(0.9))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
            }
            .listItem { configuration in
                configuration.label
                    .markdownMargin(top: .em(0.25))
            }
            .thematicBreak {
                Divider()
                    .markdownMargin(top: 16, bottom: 16)
            }
    }

    /// Compact Markdown theme for inline ActionItemCard previews.
    @MainActor
    static let meekerCompact = makeCompactTheme()

    @MainActor
    private static func makeCompactTheme() -> Theme {
        Theme()
            .text {
                ForegroundColor(.primary)
                FontSize(13)
            }
            .strong {
                FontWeight(.semibold)
            }
            .code {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.88))
                ForegroundColor(MeekerTheme.amber)
                BackgroundColor(MeekerTheme.amber.opacity(0.1))
            }
            .link {
                ForegroundColor(MeekerTheme.amber)
            }
            .heading2 { configuration in
                configuration.label
                    .markdownMargin(top: 8, bottom: 4)
                    .markdownTextStyle {
                        FontWeight(.bold)
                        FontSize(.em(1.16))
                        ForegroundColor(MeekerTheme.amber)
                    }
            }
            .heading3 { configuration in
                configuration.label
                    .markdownMargin(top: 6, bottom: 3)
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.07))
                    }
            }
            .paragraph { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.2))
                    .markdownMargin(top: 0, bottom: 6)
            }
            .blockquote { configuration in
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(MeekerTheme.amber)
                        .frame(width: 3)
                    configuration.label
                        .markdownTextStyle {
                            ForegroundColor(.primary.opacity(0.82))
                            FontSize(.em(0.96))
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 8)
                }
                .background(MeekerTheme.amber.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .markdownMargin(top: 4, bottom: 8)
            }
            .table { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownTableBorderStyle(.init(color: Color.primary.opacity(0.12)))
                    .markdownTableBackgroundStyle(
                        .alternatingRows(Color.clear, MeekerTheme.amber.opacity(0.05), header: MeekerTheme.amber.opacity(0.12))
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .markdownMargin(top: 4, bottom: 8)
            }
            .tableCell { configuration in
                configuration.label
                    .markdownTextStyle {
                        if configuration.row == 0 {
                            FontWeight(.semibold)
                        }
                        FontSize(.em(0.92))
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 7)
            }
    }
}

// MARK: - Unified Project Workspace Bridge (Backward-Compatible Entry Point)

struct ResearchReportSheet: View {
    nonisolated static let infographicAccent = Color(red: 0.48, green: 0.32, blue: 0.82)

    let item: ActionItem
    let initialLaunch: ProjectWorkspaceInitialLaunch
    var onRerunResearch: ((ResearchDepth) async -> Void)? = nil

    init(
        item: ActionItem,
        initialLaunch: ProjectWorkspaceInitialLaunch = .defaultTab,
        onRerunResearch: ((ResearchDepth) async -> Void)? = nil
    ) {
        self.item = item
        self.initialLaunch = initialLaunch
        self.onRerunResearch = onRerunResearch
    }

    var body: some View {
        ProjectWorkspaceSheet(
            item: item,
            initialLaunch: initialLaunch,
            onRerunResearch: onRerunResearch
        )
    }
}

// MARK: - Shared Export, Share & Studio Refinement Helpers

struct IdentifiableURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct PDFActivityShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

enum StudioRefineTarget: Identifiable {
    case slides(WhitePaperReport)
    case sheet(WhitePaperReport)
    case infographic(WhitePaperReport)
    case whitePaper(WhitePaperReport)

    var id: String {
        switch self {
        case .slides(let r): return "slides-\(r.id)"
        case .sheet(let r): return "sheet-\(r.id)"
        case .infographic(let r): return "infographic-\(r.id)"
        case .whitePaper(let r): return "wp-\(r.id)"
        }
    }

    var title: String {
        switch self {
        case .slides: return "Refine Google Slides"
        case .sheet: return "Refine Google Sheet"
        case .infographic: return "Refine Infographic"
        case .whitePaper: return "Refine White Paper"
        }
    }

    var subtitle: String {
        switch self {
        case .slides:
            return "Describe changes to specific slides, visuals, charts, tone, or length. Meeker updates your deck in place — same Google Slides link."
        case .sheet:
            return "Ask for new columns, live formulas, forecasts, comparisons, or extra tabs. Meeker updates your spreadsheet in place — same Drive link."
        case .infographic:
            return "Adjust visual hierarchy, emphasize different KPIs, refine color mood, or switch cleanly between Portrait (3:4) and Landscape (16:9)."
        case .whitePaper:
            return "Ask to expand a section, add a quantitative chart, adjust tone, or update figures with live Google Search."
        }
    }

    var accent: Color {
        switch self {
        case .slides: return Color(red: 0.85, green: 0.54, blue: 0.06)
        case .sheet: return Color(red: 0.08, green: 0.56, blue: 0.34)
        case .infographic: return ResearchReportSheet.infographicAccent
        case .whitePaper: return MeekerTheme.amber
        }
    }

    var placeholder: String {
        switch self {
        case .slides: return "e.g., Make slide 12 more visual, add a slide on nuclear fusion, and tighten bullets."
        case .sheet: return "e.g., Add a 2027 forecast column with growth formulas and a tab comparing charging networks."
        case .infographic: return "e.g., Make the top KPI banner bolder, highlight 2026 cost comparisons, and switch to Landscape 16:9."
        case .whitePaper: return "e.g., Add a deeper section on solid-state batteries with a comparison chart."
        }
    }

    var suggestions: [String] {
        switch self {
        case .slides:
            return [
                "Make dense slides more visual with charts",
                "Simplify language & tighten speaker notes",
                "Add a quantitative comparison table slide",
                "Strengthen closing takeaways with concrete data",
            ]
        case .sheet:
            return [
                "Add a 2027 forecast column with growth %",
                "Add a second tab comparing top 5 options",
                "Add min/max/average summary formulas",
                "Include pricing & ROI breakdown columns",
            ]
        case .infographic:
            return [
                "Make headline metrics bolder & more scannable",
                "Switch to Landscape (16:9) widescreen layout",
                "Switch to Portrait (3:4) vertical poster layout",
                "Add clearer side-by-side comparison callouts",
            ]
        case .whitePaper:
            return [
                "Add a quantitative comparison chart",
                "Tighten executive abstract & key metrics",
                "Expand risks, trade-offs & mitigations",
                "Update with the latest 2026 benchmarks",
            ]
        }
    }
}
