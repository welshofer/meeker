import Foundation

/// Pure state machine governing bounded `WKWebView` WebContent crash recovery,
/// terminal-failure gating across SwiftUI `updateUIView` re-renders, and active
/// navigation error classification for offline HTML readers.
public struct OfflineWebViewRecoveryState: Equatable, Sendable {
    public static let defaultMaxAutomaticReloads = 2

    public enum ProcessTerminationDecision: Equatable, Sendable {
        case retry(attempt: Int)
        case exhausted
        case ignored
    }

    public enum NavigationErrorDecision: Equatable, Sendable {
        case ignore
        case surfaceError(message: String)
    }

    public let maxAutomaticReloads: Int
    public private(set) var loadedIndexURL: URL?
    public private(set) var automaticReloadCount: Int
    public private(set) var finishedLoadCount: Int
    public private(set) var terminallyFailedURL: URL?

    public init(
        maxAutomaticReloads: Int = defaultMaxAutomaticReloads,
        loadedIndexURL: URL? = nil
    ) {
        self.maxAutomaticReloads = max(0, maxAutomaticReloads)
        self.loadedIndexURL = loadedIndexURL
        self.automaticReloadCount = 0
        self.finishedLoadCount = 0
        self.terminallyFailedURL = nil
    }

    /// Returns `true` when `url` has entered a terminal failure state (crash-retry
    /// budget exhausted, content rule-list sandbox failure, or unrecoverable navigation
    /// load failure) and must not automatically restart loading.
    public func isTerminallyFailed(for url: URL) -> Bool {
        terminallyFailedURL == url
    }

    /// Attempts to begin loading `url`.
    ///
    /// - Returns `false` when `url` is already the active `loadedIndexURL` (including
    ///   while recovering or after terminal failure) so intervening SwiftUI `updateUIView`
    ///   passes cannot restart loading or reset the crash-retry counter.
    /// - Returns `true` when starting the initial load or switching to a new URL,
    ///   resetting per-URL retry and terminal-failure state.
    @discardableResult
    public mutating func beginLoad(for url: URL) -> Bool {
        if terminallyFailedURL == url || loadedIndexURL == url {
            return false
        }
        loadedIndexURL = url
        automaticReloadCount = 0
        finishedLoadCount = 0
        terminallyFailedURL = nil
        return true
    }

    /// Records a completed navigation (`webView(_:didFinish:)`) for `url`.
    ///
    /// Intentionally preserves `automaticReloadCount` so bundles that finish loading
    /// and immediately crash again (e.g., post-load OOM or JS crash loops) still hit
    /// `maxAutomaticReloads` and terminate cleanly.
    public mutating func recordDidFinish(for url: URL) {
        guard loadedIndexURL == url, !isTerminallyFailed(for: url) else { return }
        finishedLoadCount += 1
    }

    /// Evaluates a WebContent process termination (`webViewWebContentProcessDidTerminate`)
    /// for `url`.
    ///
    /// - Performs at most `maxAutomaticReloads` automatic reloads per loaded URL.
    /// - Once exhausted, marks `url` terminally failed while keeping `loadedIndexURL`
    ///   set so an intervening `updateUIView` before unmount cannot restart loading.
    public mutating func recordProcessTermination(for url: URL) -> ProcessTerminationDecision {
        guard loadedIndexURL == url else { return .ignored }
        if isTerminallyFailed(for: url) {
            return .exhausted
        }
        if automaticReloadCount < maxAutomaticReloads {
            automaticReloadCount += 1
            return .retry(attempt: automaticReloadCount)
        }
        terminallyFailedURL = url
        return .exhausted
    }

    /// Marks `url` terminally failed without clearing `loadedIndexURL` (e.g., when
    /// `WKContentRuleList` compilation fails).
    public mutating func markTerminallyFailed(for url: URL) {
        guard loadedIndexURL == url else { return }
        terminallyFailedURL = url
    }

    /// Clears all tracked URL, retry, and terminal-failure state (e.g., on coordinator
    /// teardown so a future session or retry begins cleanly).
    public mutating func reset() {
        loadedIndexURL = nil
        automaticReloadCount = 0
        finishedLoadCount = 0
        terminallyFailedURL = nil
    }

    /// Classifies a `WKNavigationDelegate` error (`didFail` / `didFailProvisionalNavigation`).
    ///
    /// Ignores non-active navigations and `NSURLErrorDomain` `-999` (`NSURLErrorCancelled`),
    /// while surfacing real load errors on the active navigation.
    public static func classifyNavigationError(
        domain: String,
        code: Int,
        localizedDescription: String,
        isActiveNavigation: Bool,
        fallbackMessage: String = "Could not load offline content."
    ) -> NavigationErrorDecision {
        guard isActiveNavigation else { return .ignore }
        if domain == NSURLErrorDomain && code == NSURLErrorCancelled {
            return .ignore
        }
        let trimmed = localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return .surfaceError(message: trimmed.isEmpty ? fallbackMessage : trimmed)
    }

    /// Convenience overload bridging any Swift `Error` to `NSError` domain/code.
    public static func classifyNavigationError(
        _ error: any Error,
        isActiveNavigation: Bool,
        fallbackMessage: String = "Could not load offline content."
    ) -> NavigationErrorDecision {
        let nsError = error as NSError
        return classifyNavigationError(
            domain: nsError.domain,
            code: nsError.code,
            localizedDescription: error.localizedDescription,
            isActiveNavigation: isActiveNavigation,
            fallbackMessage: fallbackMessage
        )
    }

    /// Classifies a navigation failure for `url` and, when surfaced, marks `url`
    /// terminally failed without clearing `loadedIndexURL`.
    public mutating func recordNavigationFailure(
        for url: URL,
        domain: String,
        code: Int,
        localizedDescription: String,
        isActiveNavigation: Bool,
        fallbackMessage: String = "Could not load offline content."
    ) -> NavigationErrorDecision {
        guard loadedIndexURL == url, !isTerminallyFailed(for: url) else {
            return .ignore
        }
        let decision = Self.classifyNavigationError(
            domain: domain,
            code: code,
            localizedDescription: localizedDescription,
            isActiveNavigation: isActiveNavigation,
            fallbackMessage: fallbackMessage
        )
        if case .surfaceError = decision {
            terminallyFailedURL = url
        }
        return decision
    }

    /// Convenience overload bridging any Swift `Error` to `NSError` domain/code.
    public mutating func recordNavigationFailure(
        for url: URL,
        error: any Error,
        isActiveNavigation: Bool,
        fallbackMessage: String = "Could not load offline content."
    ) -> NavigationErrorDecision {
        let nsError = error as NSError
        return recordNavigationFailure(
            for: url,
            domain: nsError.domain,
            code: nsError.code,
            localizedDescription: error.localizedDescription,
            isActiveNavigation: isActiveNavigation,
            fallbackMessage: fallbackMessage
        )
    }
}
