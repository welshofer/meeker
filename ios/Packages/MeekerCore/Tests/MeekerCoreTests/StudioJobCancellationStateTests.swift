import Foundation
import Testing
@testable import MeekerCore

struct StudioJobCancellationStateTests {
    private enum MockCancelError: Error {
        case networkTimeout
    }

    @Test func beginFinishAllowsRetryAfterFailedOrNonRemovingCancel() async {
        let jobId = "wp_123-video"
        var state = StudioJobCancellationState()
        #expect(!state.isCancelling(jobId))

        var attemptCount = 0

        func runCancel(shouldThrow: Bool) async {
            guard state.begin(jobId) else { return }
            defer { state.finish(jobId) }

            // While the cancel request is in flight, state reports cancelling and suppresses duplicates.
            #expect(state.isCancelling(jobId))
            let duplicateStarted = state.begin(jobId)
            #expect(!duplicateStarted)

            attemptCount += 1
            await Task.yield()

            if shouldThrow {
                _ = Result<Void, MockCancelError>.failure(.networkTimeout)
                return
            }
        }

        // First attempt fails (e.g., network error / offline / unresolvable reportId) and returns without removing job.
        await runCancel(shouldThrow: true)
        #expect(attemptCount == 1)
        #expect(!state.isCancelling(jobId))

        // Retrying cancel on the same job must succeed because defer called finish(_:).
        await runCancel(shouldThrow: false)
        #expect(attemptCount == 2)
        #expect(!state.isCancelling(jobId))
    }

    @Test func omittingFinishLeavesJobStuckAndBlocksRetry() {
        let jobId = "wp_123-infographic"
        var state = StudioJobCancellationState()

        let firstAttempt = state.begin(jobId)
        #expect(firstAttempt)
        #expect(state.isCancelling(jobId))

        // Negative control: without finish(_:), the job remains locked out of subsequent cancel attempts.
        let retryWithoutFinish = state.begin(jobId)
        #expect(!retryWithoutFinish)
        #expect(state.isCancelling(jobId))

        // Calling finish(_:) immediately unlocks retry.
        state.finish(jobId)
        #expect(!state.isCancelling(jobId))
        let retryAfterFinish = state.begin(jobId)
        #expect(retryAfterFinish)
    }

    @Test func duplicateTapSuppressionAndPruneAcrossDeterministicIdRetry() {
        let jobA = "wp_456-video"
        let jobB = "wp_456-slides"
        var state = StudioJobCancellationState()

        // First tap on A acquires the in-flight slot; rapid second tap is suppressed.
        let firstTapA = state.begin(jobA)
        #expect(firstTapA)
        #expect(state.isCancelling(jobA))
        let duplicateTapA = state.begin(jobA)
        #expect(!duplicateTapA)

        // Independent job B can still begin cancelling without interfering with A.
        let firstTapB = state.begin(jobB)
        #expect(firstTapB)
        #expect(state.isCancelling(jobB))
        let duplicateTapB = state.begin(jobB)
        #expect(!duplicateTapB)

        // Job A disappears from active jobs while B keeps the strip mounted.
        state.prune(activeJobIds: [jobB])
        #expect(!state.isCancelling(jobA))
        #expect(state.isCancelling(jobB))

        // Job A reappears via Retry with the same deterministic ID; Cancel must be immediately usable.
        #expect(!state.isCancelling(jobA))
        let retryTapA = state.begin(jobA)
        #expect(retryTapA)
        #expect(state.isCancelling(jobA))

        // When all jobs leave the strip, prune clears all remaining IDs.
        state.prune(activeJobIds: [])
        #expect(state.cancellingJobIds.isEmpty)
        #expect(!state.isCancelling(jobA))
        #expect(!state.isCancelling(jobB))
    }

    @Test func edgeCasesEmptyIdsUnknownFinishAndNoOpPrune() async {
        var state = StudioJobCancellationState(cancellingJobIds: ["", "job-1"])
        #expect(state.cancellingJobIds == ["job-1"])
        let emptyStarted = state.begin("")
        #expect(!emptyStarted)
        #expect(!state.isCancelling(""))

        // Finishing an unknown job ID does not affect tracked jobs.
        state.finish("nonexistent")
        #expect(state.isCancelling("job-1"))

        // Pruning when all tracked jobs remain active keeps them intact.
        state.prune(activeJobIds: ["job-1", "job-2"])
        #expect(state.isCancelling("job-1"))

        // Finishing the tracked job clears it; pruning an empty state is a safe no-op.
        state.finish("job-1")
        #expect(!state.isCancelling("job-1"))
        state.prune(activeJobIds: ["job-2"])
        #expect(state.cancellingJobIds.isEmpty)

        // Verify Sendable conformance across concurrency boundaries.
        let snapshot = StudioJobCancellationState(cancellingJobIds: ["job-sendable"])
        let transferred = await Task.detached { snapshot }.value
        #expect(transferred == snapshot)
        #expect(transferred.isCancelling("job-sendable"))
    }
}
