import Foundation
import Observation

/// An editor keeps its own draft until its write succeeds.
@MainActor @Observable
public final class ReminderSaveState {
    public private(set) var saving = false
    public var failure: String?

    public init() {}

    /// A successful write stays locked until the sheet disappears.
    public func submit(_ write: () async throws -> Void) async -> Bool {
        guard !saving else { return false }
        saving = true
        failure = nil
        do {
            try await write()
            return true
        } catch {
            failure = error.localizedDescription
            saving = false
            return false
        }
    }
}
