import Foundation

/// Each share sheet keeps a distinct file, even when the suggested names match.
public enum TemporaryExport {
    public static var exportsRootDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-exports", isDirectory: true)
    }

    private static func validatedFilename(_ filename: String) throws -> String {
        let ext = (filename as NSString).pathExtension
        guard !filename.contains("/"),
              !filename.contains("\\"),
              !filename.contains("\0"),
              !ext.isEmpty,
              ext.utf8.count < 32 else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        var stem = ""
        let budget = 200 - ext.utf8.count - 1
        for character in (filename as NSString).deletingPathExtension {
            guard stem.utf8.count + character.utf8.count <= budget else { break }
            stem.append(character)
        }
        guard !stem.isEmpty,
              !stem.trimmingCharacters(in: CharacterSet(charactersIn: ".")).isEmpty else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return stem + "." + ext
    }

    public static func write(_ data: Data, filename: String) throws -> URL {
        let safeName = try validatedFilename(filename)
        let files = FileManager.default
        let directory = exportsRootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let url = directory.appendingPathComponent(safeName, isDirectory: false)
            try data.write(to: url, options: AppleDataProtection.cacheWriteOptions)
            AppleDataProtection.applyProtection(to: url, excludeFromBackup: true)
            return url
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    /// Isolates a file-backed share (such as an MP4 video) in its own UUID export directory
    /// using filesystem copy semantics rather than loading the entire asset into memory.
    public static func copy(from sourceURL: URL, filename: String) throws -> URL {
        let safeName = try validatedFilename(filename)
        let files = FileManager.default
        let directory = exportsRootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let url = directory.appendingPathComponent(safeName, isDirectory: false)
            try files.copyItem(at: sourceURL, to: url)
            AppleDataProtection.applyProtection(to: url, excludeFromBackup: true)
            return url
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }
}
