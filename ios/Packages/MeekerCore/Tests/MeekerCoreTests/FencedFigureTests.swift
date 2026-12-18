import Testing
@testable import MeekerCore

struct FencedFigureTests {
    private let asset = WhitePaperAsset(id: "fig", kind: .chart, title: "Oak", caption: "Tree",
                                        fileName: "oak.svg", mimeType: "image/svg+xml")
    private let image = "![Oak](assets/oak.svg)"

    private func blocks(_ markdown: String) -> [WhitePaperContentBlock] {
        ResearchMarkdownHTMLConverter.splitSectionContentBlocks(markdown, assets: [asset], sectionId: "s")
    }

    @Test func realAssetInsideAnExampleStaysLiteral() {
        let example = "```markdown\n\(image)\n*Example caption*\n```"
        let result = blocks(example + "\n\n" + image + "\n*Real caption*")
        #expect(result == [
            .markdown(id: "s-md-0", text: example),
            .figure(id: "s-fig-fig-1", asset: asset, captionOverride: "Real caption")
        ])
    }

    @Test func shorterFenceAndHeadingsInsideRemainCode() {
        let example = "## Example\n````md\n```\n## Literal\n\(image)\n*Caption*\n`````"
        let parts = ResearchMarkdownHTMLConverter.splitSections(example + "\n## Charts\n" + image)
        #expect(parts.map(\.heading) == ["Example", "Charts"])
        #expect(blocks(example) == [.markdown(id: "s-md-0", text: example)])
        #expect(blocks(example + "\n" + image).count == 2)
    }

    @Test func unfinishedFenceKeepsImageAndCaption() {
        let example = "```\n```more\n\(image)\n*Caption*"
        #expect(blocks(example) == [.markdown(id: "s-md-0", text: example)])
    }
}
