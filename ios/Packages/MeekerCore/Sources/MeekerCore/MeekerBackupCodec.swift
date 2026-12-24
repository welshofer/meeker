import Foundation

/// Portable, versioned Meeker data backup envelope.
/// By construction, excludes `CloudSettings` so OAuth tokens, Firebase refresh tokens,
/// OAuth client IDs, and API keys can never be exported in cleartext.
public struct MeekerBackupDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let exportedAt: String
    public let app: String
    public let sessions: [MeekerSession]
    public let actionItems: [ActionItem]
    public let preferences: UserPreferences

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAt: String = ISO8601DateFormatter().string(from: Date()),
        app: String = "Meeker",
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        preferences: UserPreferences
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.app = app
        self.sessions = sessions
        self.actionItems = actionItems
        self.preferences = preferences
    }
}

public enum MeekerBackupError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case invalidPayload(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let v):
            return "Unsupported Meeker backup version (\(v))."
        case .invalidPayload(let detail):
            return "Invalid Meeker backup JSON: \(detail)"
        }
    }
}

public enum MeekerBackupCodec {
    public static func encode(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        preferences: UserPreferences,
        exportedAt: Date = Date()
    ) throws -> Data {
        let doc = MeekerBackupDocument(
            schemaVersion: MeekerBackupDocument.currentSchemaVersion,
            exportedAt: ISO8601DateFormatter().string(from: exportedAt),
            app: "Meeker",
            // Drafts and cached answers belong to local session storage only.
            sessions: sessions.map { session in
                var copy = session
                copy.composerDraft = nil
                copy.liveSummary = session.shareableSummary
                copy.captureAnswers = nil
                return copy
            },
            actionItems: actionItems,
            preferences: preferences
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(doc)
    }

    public static func decode(_ data: Data) throws -> MeekerBackupDocument {
        struct VersionProbe: Decodable {
            let schemaVersion: Int
        }
        let probe: VersionProbe
        do {
            probe = try JSONDecoder().decode(VersionProbe.self, from: data)
        } catch {
            throw MeekerBackupError.invalidPayload(error.localizedDescription)
        }
        guard probe.schemaVersion == MeekerBackupDocument.currentSchemaVersion else {
            throw MeekerBackupError.unsupportedSchemaVersion(probe.schemaVersion)
        }
        do {
            return try JSONDecoder().decode(MeekerBackupDocument.self, from: data)
        } catch {
            throw MeekerBackupError.invalidPayload(error.localizedDescription)
        }
    }

    public static var backupsRootDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MeekerBackups", isDirectory: true)
    }

    public static func writeTemporaryBackupFile(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        preferences: UserPreferences,
        exportedAt: Date = Date(),
        directory: URL? = nil
    ) throws -> URL {
        let data = try encode(
            sessions: sessions,
            actionItems: actionItems,
            preferences: preferences,
            exportedAt: exportedAt
        )
        let usingDefaultDir = (directory == nil)
        let baseDir = directory ?? backupsRootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let fileURL = baseDir.appendingPathComponent("Meeker-Backup-\(DateFormatting.ymdString(exportedAt)).json")
        do {
            try data.write(to: fileURL, options: AppleDataProtection.cacheWriteOptions)
            AppleDataProtection.applyProtection(to: fileURL, excludeFromBackup: true)
            return fileURL
        } catch {
            if usingDefaultDir {
                try? FileManager.default.removeItem(at: baseDir)
            }
            throw error
        }
    }
}

public extension MeekerSession {
    /// Older Capture records also stored the last recall reply as live notes.
    /// Keep the reply in the local conversation without forwarding it as a summary.
    var shareableSummary: String {
        captureAnswers?.values.contains(liveSummary) == true ? "" : liveSummary
    }
}
