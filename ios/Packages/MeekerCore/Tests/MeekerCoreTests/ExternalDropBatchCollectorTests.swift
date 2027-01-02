import Foundation
import Testing
@testable import MeekerCore

struct ExternalDropBatchCollectorTests {
    @Test func outOfOrderSixSlotMixedDropEmitsOnceInProviderOrder() {
        let maxCount = CaptureStagedAttachment.maxAttachments
        #expect(maxCount == 6)

        let urls: [URL] = [
            URL(fileURLWithPath: "/tmp/0-lecture.pdf"),
            URL(string: "https://example.com/1-article")!,
            URL(fileURLWithPath: "/tmp/meeker-drop-aaaaaaaa-2-diagram.png"),
            URL(fileURLWithPath: "/tmp/3-slides.pptx"),
            URL(string: "https://example.com/4-notes")!,
            URL(fileURLWithPath: "/tmp/meeker-drop-bbbbbbbb-5-audio.m4a"),
        ]
        #expect(urls.count == maxCount)

        var collector = ExternalDropBatchCollector(totalCount: urls.count)
        #expect(collector.totalCount == 6)
        #expect(collector.remainingCount == 6)
        #expect(!collector.hasCompleted)

        // Resolve out of order: 5, 2, 0, 4, 1, then finally 3.
        #expect(collector.resolve(index: 5, url: urls[5]) == nil)
        #expect(collector.remainingCount == 5)

        #expect(collector.resolve(index: 2, url: urls[2]) == nil)
        #expect(collector.remainingCount == 4)

        // Duplicate settlement for an already-settled index (with another URL or nil) must be ignored.
        #expect(collector.resolve(index: 2, url: URL(string: "https://example.com/overwrite")!) == nil)
        #expect(collector.resolve(index: 2, url: nil) == nil)
        #expect(collector.remainingCount == 4)

        // Out-of-range indices must be ignored without altering pending count.
        #expect(collector.resolve(index: -1, url: urls[0]) == nil)
        #expect(collector.resolve(index: 6, url: urls[0]) == nil)
        #expect(collector.resolve(index: 99, url: nil) == nil)
        #expect(collector.remainingCount == 4)

        #expect(collector.resolve(index: 0, url: urls[0]) == nil)
        #expect(collector.resolve(index: 4, url: urls[4]) == nil)
        #expect(collector.resolve(index: 1, url: urls[1]) == nil)
        #expect(collector.remainingCount == 1)
        #expect(!collector.hasCompleted)

        // 6th unique valid slot completes the batch and emits all 6 URLs in provider order [0...5].
        let batch = collector.resolve(index: 3, url: urls[3])
        #expect(batch == urls)
        #expect(collector.remainingCount == 0)
        #expect(collector.hasCompleted)

        // Subsequent resolutions after completion must be ignored (single emission guarantee).
        #expect(collector.resolve(index: 3, url: urls[3]) == nil)
        #expect(collector.resolve(index: 0, url: nil) == nil)
        #expect(collector.remainingCount == 0)

        // Negative control: truncating at 4 (old MeekerDropReceiver prefix(4)) drops slots 4 & 5,
        // and completion order [5, 2, 0, 4, 1, 3] differs from original provider order [0...5].
        #expect(batch?.count != 4)
        #expect(batch != [urls[5], urls[2], urls[0], urls[4], urls[1], urls[3]])
    }

    @Test func partialFailureEmitsSurvivingURLsInProviderOrderAndPreventsStall() {
        let validPDF = URL(fileURLWithPath: "/tmp/valid.pdf")
        let validWeb = URL(string: "https://example.com/study-guide")!
        let validTyped = URL(fileURLWithPath: "/tmp/meeker-drop-12345678-photo.png")

        // Case 1: valid provider finishes last after two failed providers settled with nil.
        var collector = ExternalDropBatchCollector(totalCount: 5)
        #expect(collector.resolve(index: 1, url: nil) == nil)
        #expect(collector.resolve(index: 4, url: validTyped) == nil)
        #expect(collector.resolve(index: 3, url: nil) == nil)
        #expect(collector.resolve(index: 2, url: validWeb) == nil)
        let batch1 = collector.resolve(index: 0, url: validPDF)
        #expect(batch1 == [validPDF, validWeb, validTyped])
        #expect(collector.hasCompleted)

        // Case 2: failed provider is the final slot to settle (negative control for early-return bug).
        var stallCheck = ExternalDropBatchCollector(totalCount: 2)
        #expect(stallCheck.resolve(index: 0, url: validPDF) == nil)

        // Negative control: without settling the failed slot with nil, remainingCount stays > 0
        // and the valid PDF is never emitted.
        #expect(stallCheck.remainingCount == 1)
        #expect(!stallCheck.hasCompleted)

        // Settling the failed slot with nil finishes the batch and emits the surviving valid PDF.
        let batch2 = stallCheck.resolve(index: 1, url: nil)
        #expect(batch2 == [validPDF])
        #expect(stallCheck.remainingCount == 0)
        #expect(stallCheck.hasCompleted)
    }

    @Test func allFailureBatchSettlesWithEmptyArrayAndSuppressesEmission() {
        var collector = ExternalDropBatchCollector(totalCount: 3)
        var emittedBatches: [[URL]] = []

        func handle(_ index: Int, url: URL?) {
            if let batch = collector.resolve(index: index, url: url), !batch.isEmpty {
                emittedBatches.append(batch)
            }
        }

        handle(2, url: nil)
        #expect(!collector.hasCompleted)
        #expect(collector.remainingCount == 2)

        handle(0, url: nil)
        #expect(!collector.hasCompleted)
        #expect(collector.remainingCount == 1)

        // Final failed slot settles with [] (non-nil empty array) so caller skips onURLs and doesn't stall.
        let finalBatch = collector.resolve(index: 1, url: nil)
        #expect(finalBatch == [])
        #expect(collector.hasCompleted)
        #expect(collector.remainingCount == 0)
        #expect(emittedBatches.isEmpty)

        // Subsequent call after all-failure completion still returns nil.
        #expect(collector.resolve(index: 1, url: URL(fileURLWithPath: "/tmp/late.pdf")) == nil)
    }

    @Test func singleSlotAndBoundaryCountsPreserveExpectedBehavior() async {
        let singleURL = URL(fileURLWithPath: "/tmp/only.pdf")

        // Single-slot success emits once immediately on index 0.
        var singleSuccess = ExternalDropBatchCollector(totalCount: 1)
        #expect(singleSuccess.resolve(index: 0, url: singleURL) == [singleURL])
        #expect(singleSuccess.hasCompleted)
        #expect(singleSuccess.resolve(index: 0, url: singleURL) == nil)

        // Single-slot failure settles with [].
        var singleFailure = ExternalDropBatchCollector(totalCount: 1)
        #expect(singleFailure.resolve(index: 0, url: nil) == [])
        #expect(singleFailure.hasCompleted)

        // Zero and negative counts clamp safely to 0 and start completed.
        var empty = ExternalDropBatchCollector(totalCount: 0)
        #expect(empty.totalCount == 0)
        #expect(empty.remainingCount == 0)
        #expect(empty.hasCompleted)
        #expect(empty.resolve(index: 0, url: singleURL) == nil)

        var negative = ExternalDropBatchCollector(totalCount: -4)
        #expect(negative.totalCount == 0)
        #expect(negative.remainingCount == 0)
        #expect(negative.hasCompleted)
        #expect(negative.resolve(index: 0, url: singleURL) == nil)

        // Duplicate URLs across distinct provider slots are preserved in provider order.
        var dupURLs = ExternalDropBatchCollector(totalCount: 2)
        #expect(dupURLs.resolve(index: 1, url: singleURL) == nil)
        #expect(dupURLs.resolve(index: 0, url: singleURL) == [singleURL, singleURL])

        // Verify Sendable and Equatable conformance across concurrency boundaries.
        let snapshot = ExternalDropBatchCollector(totalCount: 2)
        let transferred = await Task.detached { snapshot }.value
        #expect(transferred == snapshot)
        #expect(transferred.remainingCount == 2)
    }
}
