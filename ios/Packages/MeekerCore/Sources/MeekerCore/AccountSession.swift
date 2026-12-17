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
