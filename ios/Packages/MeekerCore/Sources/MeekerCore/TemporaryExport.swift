import Foundation

/// Each share sheet keeps a distinct file, even when the suggested names match.
public enum TemporaryExport {
    public static func write(_ data: Data, filename: String) throws -> URL {
        let ext = (filename as NSString).pathExtension
        guard !filename.contains("/"), !filename.contains("\0"), !ext.isEmpty, ext.utf8.count < 32 else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        var stem = ""
        let budget = 200 - ext.utf8.count - 1
        for character in (filename as NSString).deletingPathExtension {
            guard stem.utf8.count + character.utf8.count <= budget else { break }
            stem.append(character)
        }
        guard !stem.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }

        let files = FileManager.default
        let directory = files.temporaryDirectory
            .appendingPathComponent("meeker-exports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let url = directory.appendingPathComponent(stem + "." + ext)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }
}
