import Foundation
import Testing
@testable import MeekerCore

@Suite("Native Data Workbook & What-If Model")
struct DataWorkbookTests {
    @Test("WorkbookSpecPayload decodes heterogeneous cells and What-If assumptions")
    func decodeWorkbookSpecPayload() throws {
        let json = """
        {
          "title": "2026 EV SUV Comparison",
          "subtitle": "Pricing, range, and sensitivity model",
          "keyTakeaways": ["Rivian R1S leads range"],
          "assumptions": [
            {
              "id": "price_idx",
              "label": "Pricing Index",
              "value": 100,
              "unit": "%",
              "min": 80,
              "max": 120,
              "step": 5,
              "appliesToColumn": "Starting Price ($)"
            }
          ],
          "tabs": [
            {
              "title": "Comparison Matrix",
              "columns": [
                { "header": "Model", "kind": "text", "summaryOp": "none" },
                { "header": "Starting Price ($)", "kind": "currency", "summaryOp": "average" },
                { "header": "YoY Growth", "kind": "percent", "summaryOp": "average" },
                { "header": "AWD", "kind": "text", "summaryOp": "none" }
              ],
              "rows": [
                ["Rivian R1S", 75900, "18.5%", true],
                ["Kia EV9", "$54,900", 0.242, null]
              ]
            }
          ],
          "sources": [{ "title": "EPA", "uri": "https://fueleconomy.gov" }]
        }
        """
        let spec = try JSONDecoder().decode(WorkbookSpecPayload.self, from: Data(json.utf8))
        #expect(spec.title == "2026 EV SUV Comparison")
        #expect(spec.assumptions?.count == 1)
        #expect(spec.assumptions?.first?.appliesToColumn == "Starting Price ($)")
        #expect(spec.tabs.count == 1)
        let tab = spec.tabs[0]
        #expect(tab.rows.count == 2)
        #expect(tab.rows[0][1].numericValue(for: .currency) == 75900)
        #expect(tab.rows[0][2].numericValue(for: .percent) == 0.185)
        #expect(tab.rows[0][3].stringValue == "Yes")
        #expect(tab.rows[1][1].numericValue(for: .currency) == 54900)
        #expect(tab.rows[1][3].stringValue == "")
    }

    @Test("WhitePaperReport supports native zero-OAuth SheetVariant without googleSheetUrl")
    func nativeSheetVariantWithoutGoogleUrl() {
        let variant = SheetVariant(
            id: "sht_native1",
            title: "Cloud Spend Forecast",
            style: .consulting,
            visualThemeId: "consulting_clean",
            visualThemeName: "Boardroom",
            tabCount: 4,
            rowCount: 18,
            specAssetId: "sheet-sht_native1-spec",
            xlsxAssetId: "sheet-sht_native1-xlsx",
            htmlAssetId: "sheet-sht_native1-html",
            syncedToGoogleSheets: false,
            createdAt: "2026-12-31T00:00:00Z"
        )
        let report = WhitePaperReport(
            id: "wp_sheet_native",
            userId: "u1",
            actionItemId: "act1",
            query: "Cloud Spend",
            title: "Cloud Spend Analysis",
            abstract: "Summary",
            markdown: "# Spend",
            status: .completed,
            googleSheetStatus: .completed,
            googleSheetSpecAssetId: "sheet-sht_native1-spec",
            sheetVariants: [variant]
        )

        #expect(report.hasCompletedGoogleSheet == true)
        #expect(report.resolvedSheetVariants.count == 1)
        #expect(variant.hasNativeWorkbook == true)
        #expect(variant.isSyncedToGoogleSheets == false)

        let descriptors = report.unifiedArtifacts().filter { $0.kind == .googleSheet }
        #expect(descriptors.count == 1)
        #expect(descriptors[0].variantId == "sht_native1")
        #expect(descriptors[0].externalURL == nil)
        #expect(descriptors[0].subtitle.contains("Native .xlsx"))
    }

    @Test("ReportShareLinkInfo round-trips includeSheet")
    func shareLinkIncludeSheetRoundTrip() throws {
        let link = ReportShareLinkInfo(
            token: "tok",
            reportId: "wp1",
            createdAt: "2026-12-31T00:00:00Z",
            expiresAt: "2027-01-14T00:00:00Z",
            includeSheet: true
        )
        let data = try JSONEncoder().encode(link)
        let decoded = try JSONDecoder().decode(ReportShareLinkInfo.self, from: data)
        #expect(decoded.includeSheet == true)
    }
}
