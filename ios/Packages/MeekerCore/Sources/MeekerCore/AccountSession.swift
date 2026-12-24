import Foundation

/// Tracks identity transitions without retaining tokens. Signing back in as
/// the same user still starts a new session.
public struct AccountSession: Sendable {
    public struct Request: Equatable, Sendable {
        fileprivate let generation: UUID
        fileprivate let userID: String
        fileprivate let server: String
    }

    public private(set) var generation = UUID()
    public init() {}

    public mutating func invalidate() { generation = UUID() }

    public func request(for settings: CloudSettings) -> Request {
        Request(generation: generation, userID: settings.userId, server: settings.serverURL)
    }

    public func accepts(_ request: Request, in settings: CloudSettings) -> Bool {
        !Task.isCancelled && request == self.request(for: settings)
    }
}

extension CloudSettings {
    var explicitlySignedOut: Bool {
        suppressAutoCloudIdentityRestore && userId == "sandbox_user"
    }

    mutating func clearLocalTokens() {
        firebaseIdToken = nil
        firebaseRefreshToken = nil
        googleAccessToken = nil
        googleRefreshToken = nil
    }
}

/// Deterministic privacy cleanup helpers executed at account sign-out and direct account-switch boundaries.
public enum AccountBoundaryCleanup {
    public static let transientAudioPrefixes: [String] = [
        "meeker_capture_",
        "meeker_mtg_chunk_",
    ]

    /// Sign-out must only wipe local Spotlight, Notification Center, and cache surfaces once the
    /// persisted state mutation actually committed (not when storage is a read-only snapshot).
    public static func shouldPurgeAccountSurfaces(isReadOnlySnapshot: Bool) -> Bool {
        !isReadOnlySnapshot
    }

    /// Removes orphaned capture and meeting audio WAV files created by Meeker inside `directory`
    /// while leaving unrelated files, symlinks, and directories untouched.
    ///
    /// When `olderThanSeconds` is provided, only files modified strictly before `now - olderThanSeconds`
    /// are removed (failing safe when modification timestamps are unavailable so active recordings
    /// are never touched). Pass `nil` at sign-out/account-switch boundaries to purge immediately.
    @discardableResult
    public static func purgeTransientAudioFiles(
        in directory: URL = FileManager.default.temporaryDirectory,
        olderThanSeconds: TimeInterval? = nil,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) -> Int {
        let cutoffDate: Date?
        if let olderThanSeconds {
            guard olderThanSeconds.isFinite, olderThanSeconds >= 0 else { return 0 }
            cutoffDate = now.addingTimeInterval(-olderThanSeconds)
        } else {
            cutoffDate = nil
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants]
        ) else {
            return 0
        }
        var removed = 0
        for url in entries {
            let name = url.lastPathComponent
            guard name.lowercased().hasSuffix(".wav"),
                  transientAudioPrefixes.contains(where: { name.hasPrefix($0) }) else {
                continue
            }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            if let cutoffDate {
                guard let modified = values?.contentModificationDate, modified < cutoffDate else {
                    continue
                }
            }
            if (try? fileManager.removeItem(at: url)) != nil {
                removed += 1
            }
        }
        return removed
    }
}
