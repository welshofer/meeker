import Foundation
import Testing
@testable import MeekerCore

@Suite("OfflineWebViewRecoveryState")
struct OfflineWebViewRecoveryStateTests {
    private let mapURL = URL(fileURLWithPath: "/tmp/meeker/knowledge-maps/rep-1/var-1/index.html")
    private let nextMapURL = URL(fileURLWithPath: "/tmp/meeker/knowledge-maps/rep-1/var-2/index.html")

    @Test("Default retry cap allows two automatic reloads, preserves counter across didFinish, and terminally gates third crash")
    func boundedCrashRecoveryAndTerminalFailureGate() {
        var state = OfflineWebViewRecoveryState(loadedIndexURL: mapURL)
        #expect(state.maxAutomaticReloads == 2)
        #expect(state.loadedIndexURL == mapURL)
        #expect(!state.isTerminallyFailed(for: mapURL))

        // Intervening updateUIView while already loaded must be a no-op.
        let duplicateStart = state.beginLoad(for: mapURL)
        #expect(!duplicateStart)

        // Crash 1 -> automatic reload attempt 1, followed by didFinish (must NOT reset retry counter).
        let crash1 = state.recordProcessTermination(for: mapURL)
        #expect(crash1 == .retry(attempt: 1))
        #expect(state.automaticReloadCount == 1)
        #expect(!state.isTerminallyFailed(for: mapURL))
        state.recordDidFinish(for: mapURL)
        #expect(state.finishedLoadCount == 1)
        #expect(state.automaticReloadCount == 1, "didFinish must not reset automaticReloadCount")

        // Crash 2 -> automatic reload attempt 2, followed by didFinish (must NOT reset retry counter).
        let crash2 = state.recordProcessTermination(for: mapURL)
        #expect(crash2 == .retry(attempt: 2))
        #expect(state.automaticReloadCount == 2)
        #expect(!state.isTerminallyFailed(for: mapURL))
        state.recordDidFinish(for: mapURL)
        #expect(state.finishedLoadCount == 2)
        #expect(state.automaticReloadCount == 2, "didFinish must not reset automaticReloadCount")

        // Crash 3 -> exhausted; URL is terminally failed without clearing loadedIndexURL.
        let crash3 = state.recordProcessTermination(for: mapURL)
        #expect(crash3 == .exhausted)
        #expect(state.isTerminallyFailed(for: mapURL))
        #expect(state.loadedIndexURL == mapURL, "loadedIndexURL must stay set on terminal failure")
        #expect(state.automaticReloadCount == 2)

        // Intervening updateUIView before unmount must be rejected on the same URL.
        let restartAttempt = state.beginLoad(for: mapURL)
        #expect(!restartAttempt)
        #expect(state.isTerminallyFailed(for: mapURL))

        // Repeated crash notifications while terminally failed stay exhausted without overflowing count.
        let crash4 = state.recordProcessTermination(for: mapURL)
        #expect(crash4 == .exhausted)
        #expect(state.automaticReloadCount == 2)
    }

    @Test("Reset and new URL requests clear terminal failure and restore full retry budget")
    func resetAndNewURLRecovery() {
        var state = OfflineWebViewRecoveryState()
        let initialStart = state.beginLoad(for: mapURL)
        #expect(initialStart)

        let firstCrash = state.recordProcessTermination(for: mapURL)
        let secondCrash = state.recordProcessTermination(for: mapURL)
        let thirdCrash = state.recordProcessTermination(for: mapURL)
        #expect(firstCrash == .retry(attempt: 1))
        #expect(secondCrash == .retry(attempt: 2))
        #expect(thirdCrash == .exhausted)
        #expect(state.isTerminallyFailed(for: mapURL))

        let sameURLRestart = state.beginLoad(for: mapURL)
        #expect(!sameURLRestart)

        // Requesting a new URL clears terminal failure and grants a fresh retry budget.
        let switchedURL = state.beginLoad(for: nextMapURL)
        #expect(switchedURL)
        #expect(state.loadedIndexURL == nextMapURL)
        #expect(!state.isTerminallyFailed(for: mapURL))
        #expect(!state.isTerminallyFailed(for: nextMapURL))
        #expect(state.automaticReloadCount == 0)
        #expect(state.finishedLoadCount == 0)

        // Late crash notification for the superseded URL is ignored without touching active URL state.
        let staleCrash = state.recordProcessTermination(for: mapURL)
        #expect(staleCrash == .ignored)
        #expect(state.automaticReloadCount == 0)

        // Exhaust new URL, then reset() (teardown) allows the same URL to load again cleanly.
        let nextCrash1 = state.recordProcessTermination(for: nextMapURL)
        let nextCrash2 = state.recordProcessTermination(for: nextMapURL)
        let nextCrash3 = state.recordProcessTermination(for: nextMapURL)
        #expect(nextCrash1 == .retry(attempt: 1))
        #expect(nextCrash2 == .retry(attempt: 2))
        #expect(nextCrash3 == .exhausted)
        #expect(state.isTerminallyFailed(for: nextMapURL))
        let blockedNextRestart = state.beginLoad(for: nextMapURL)
        #expect(!blockedNextRestart)

        state.reset()
        #expect(state.loadedIndexURL == nil)
        #expect(!state.isTerminallyFailed(for: nextMapURL))
        #expect(state.automaticReloadCount == 0)
        let crashAfterReset = state.recordProcessTermination(for: nextMapURL)
        #expect(crashAfterReset == .ignored)

        let reloadAfterReset = state.beginLoad(for: nextMapURL)
        #expect(reloadAfterReset)
        let retryAfterReset = state.recordProcessTermination(for: nextMapURL)
        #expect(retryAfterReset == .retry(attempt: 1))
    }

    @Test("Zero retry cap and manual terminal failure immediately gate intervening loads")
    func zeroRetryCapAndManualTerminalFailure() {
        var zeroCap = OfflineWebViewRecoveryState(maxAutomaticReloads: 0, loadedIndexURL: mapURL)
        let zeroCapDecision = zeroCap.recordProcessTermination(for: mapURL)
        #expect(zeroCapDecision == .exhausted)
        #expect(zeroCap.isTerminallyFailed(for: mapURL))
        let zeroCapRestart = zeroCap.beginLoad(for: mapURL)
        #expect(!zeroCapRestart)

        var negativeCap = OfflineWebViewRecoveryState(maxAutomaticReloads: -3, loadedIndexURL: mapURL)
        #expect(negativeCap.maxAutomaticReloads == 0)
        let negativeCapDecision = negativeCap.recordProcessTermination(for: mapURL)
        #expect(negativeCapDecision == .exhausted)

        // Content rule list failure calls markTerminallyFailed without clearing loadedIndexURL.
        var sandboxFailed = OfflineWebViewRecoveryState()
        let started = sandboxFailed.beginLoad(for: mapURL)
        #expect(started)
        sandboxFailed.markTerminallyFailed(for: mapURL)
        #expect(sandboxFailed.loadedIndexURL == mapURL)
        #expect(sandboxFailed.isTerminallyFailed(for: mapURL))
        let restartAfterSandboxFailure = sandboxFailed.beginLoad(for: mapURL)
        #expect(!restartAfterSandboxFailure)
    }

    @Test("Navigation error classification ignores NSURLErrorCancelled (-999) and non-active navigations while surfacing active load errors")
    func navigationErrorClassificationAndRecording() {
        // NSURLErrorDomain -999 on active navigation is ignored (e.g., stopLoading / reload).
        let cancelledError = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorCancelled,
            userInfo: [NSLocalizedDescriptionKey: "cancelled"]
        )
        #expect(
            OfflineWebViewRecoveryState.classifyNavigationError(
                cancelledError,
                isActiveNavigation: true
            ) == .ignore
        )
        #expect(
            OfflineWebViewRecoveryState.classifyNavigationError(
                URLError(.cancelled),
                isActiveNavigation: true
            ) == .ignore
        )

        // Real file-read error on a non-active / stale navigation is ignored.
        let missingFileError = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadNoSuchFileError,
            userInfo: [NSLocalizedDescriptionKey: "The file “index.html” couldn’t be opened because there is no such file."]
        )
        #expect(
            OfflineWebViewRecoveryState.classifyNavigationError(
                missingFileError,
                isActiveNavigation: false
            ) == .ignore
        )

        // Real file-read error on the active navigation is surfaced.
        #expect(
            OfflineWebViewRecoveryState.classifyNavigationError(
                missingFileError,
                isActiveNavigation: true
            ) == .surfaceError(
                message: "The file “index.html” couldn’t be opened because there is no such file."
            )
        )

        // Non-cancelled NSURLErrorDomain error (e.g. fileDoesNotExist -1100) on active navigation is surfaced.
        let urlFileMissing = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorFileDoesNotExist,
            userInfo: [NSLocalizedDescriptionKey: "The requested URL was not found on this server."]
        )
        #expect(
            OfflineWebViewRecoveryState.classifyNavigationError(
                urlFileMissing,
                isActiveNavigation: true
            ) == .surfaceError(message: "The requested URL was not found on this server.")
        )

        // Error with code -999 in a DIFFERENT domain is NOT treated as NSURLErrorCancelled.
        #expect(
            OfflineWebViewRecoveryState.classifyNavigationError(
                domain: NSCocoaErrorDomain,
                code: NSURLErrorCancelled,
                localizedDescription: "Custom domain -999 error",
                isActiveNavigation: true
            ) == .surfaceError(message: "Custom domain -999 error")
        )

        // Blank error description falls back to the supplied fallback message.
        #expect(
            OfflineWebViewRecoveryState.classifyNavigationError(
                domain: NSCocoaErrorDomain,
                code: NSFileReadUnknownError,
                localizedDescription: "   \n  ",
                isActiveNavigation: true,
                fallbackMessage: "Could not load this knowledge map."
            ) == .surfaceError(message: "Could not load this knowledge map.")
        )

        // Instance-level recording: cancelled and non-active errors do not mark terminal failure;
        // real active error surfaces and terminally gates intervening loads.
        var state = OfflineWebViewRecoveryState()
        let started = state.beginLoad(for: mapURL)
        #expect(started)

        let cancelledDecision = state.recordNavigationFailure(
            for: mapURL,
            error: cancelledError,
            isActiveNavigation: true
        )
        #expect(cancelledDecision == .ignore)
        #expect(!state.isTerminallyFailed(for: mapURL))

        let staleNavDecision = state.recordNavigationFailure(
            for: mapURL,
            error: missingFileError,
            isActiveNavigation: false
        )
        #expect(staleNavDecision == .ignore)
        #expect(!state.isTerminallyFailed(for: mapURL))

        let activeFileErrorDecision = state.recordNavigationFailure(
            for: mapURL,
            error: missingFileError,
            isActiveNavigation: true,
            fallbackMessage: "Could not load this knowledge map."
        )
        #expect(
            activeFileErrorDecision == .surfaceError(
                message: "The file “index.html” couldn’t be opened because there is no such file."
            )
        )
        #expect(state.isTerminallyFailed(for: mapURL))
        #expect(state.loadedIndexURL == mapURL)
        let restartBlocked = state.beginLoad(for: mapURL)
        #expect(!restartBlocked)

        // Subsequent failure callback on already terminally failed URL is ignored (no duplicate error flash).
        let duplicateErrorDecision = state.recordNavigationFailure(
            for: mapURL,
            error: missingFileError,
            isActiveNavigation: true
        )
        #expect(duplicateErrorDecision == .ignore)
    }

    @Test("Negative control: higher retry limit would keep retrying on third crash unlike default cap of 2")
    func negativeControlWithoutRetryCapOfTwo() {
        var bounded = OfflineWebViewRecoveryState(loadedIndexURL: mapURL)
        var looser = OfflineWebViewRecoveryState(maxAutomaticReloads: 3, loadedIndexURL: mapURL)

        for attempt in 1...2 {
            let boundedDecision = bounded.recordProcessTermination(for: mapURL)
            let looserDecision = looser.recordProcessTermination(for: mapURL)
            #expect(boundedDecision == .retry(attempt: attempt))
            #expect(looserDecision == .retry(attempt: attempt))
            bounded.recordDidFinish(for: mapURL)
            looser.recordDidFinish(for: mapURL)
        }

        // At crash 3, default cap exhausts and locks out beginLoad, whereas a higher cap still retries.
        let boundedThird = bounded.recordProcessTermination(for: mapURL)
        #expect(boundedThird == .exhausted)
        #expect(bounded.isTerminallyFailed(for: mapURL))
        let boundedRestart = bounded.beginLoad(for: mapURL)
        #expect(!boundedRestart)

        let looserThird = looser.recordProcessTermination(for: mapURL)
        #expect(looserThird == .retry(attempt: 3))
        #expect(!looser.isTerminallyFailed(for: mapURL))
    }

    @Test("Sendable conformance across concurrency boundaries")
    func sendableTransfer() async {
        var state = OfflineWebViewRecoveryState(loadedIndexURL: mapURL)
        _ = state.recordProcessTermination(for: mapURL)
        let snapshot = state
        let transferred = await Task.detached { snapshot }.value
        #expect(transferred == snapshot)
        #expect(transferred.automaticReloadCount == 1)
        #expect(transferred.loadedIndexURL == mapURL)
    }
}
