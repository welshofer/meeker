import Darwin
import Foundation

/// A bounded snapshot. Validate and read the same descriptor, without mapping
/// a file that might change or waiting for a writer on a named pipe.
enum ArchiveFile {
    static let maximumBytes = 32 * 1024 * 1024

    enum Issue: LocalizedError, Equatable {
        case tooLarge, tooManyLinks, changed, symlinkNotAllowed

        var errorDescription: String? {
            switch self {
            case .tooLarge: "Choose a Meeker backup no larger than 32 MiB."
            case .tooManyLinks: "This backup has too many action links. Try a fresh export."
            case .changed: "The file changed while opening. Please try again."
            case .symlinkNotAllowed: "Symbolic links aren’t supported. Open the original backup file instead."
            }
        }
    }

    static func read(_ url: URL) throws -> Data {
        try Task.checkCancellation()
        guard url.isFileURL, ["", "localhost"].contains(url.host?.lowercased() ?? ""),
              url.pathExtension.lowercased() == "json", !url.path.utf8.contains(0) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let (fd, openErrno): (Int32, Int32) = try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return (-1, EINVAL) }
            while true {
                try Task.checkCancellation()
                let descriptor = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                if descriptor >= 0 {
                    return (descriptor, 0)
                }
                let code = errno
                if code == EINTR { continue }
                return (-1, code)
            }
        }
        guard fd >= 0 else { throw openError(for: openErrno) }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        guard info.st_size >= 0, info.st_size <= maximumBytes else { throw Issue.tooLarge }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var data = Data(capacity: Int(info.st_size))
        while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= maximumBytes - data.count else { throw Issue.tooLarge }
            data.append(chunk)
        }
        var end = stat()
        guard fstat(fd, &end) == 0, data.count == info.st_size, end.st_size == info.st_size,
              end.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
              end.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw Issue.changed }
        return data
    }

    static func openError(for code: Int32) -> Error {
        switch code {
        case ENOENT, ENOTDIR:
            CocoaError(.fileReadNoSuchFile)
        case ELOOP:
            Issue.symlinkNotAllowed
        case EACCES, EPERM:
            CocoaError(.fileReadNoPermission)
        case ENAMETOOLONG:
            CocoaError(.fileReadInvalidFileName)
        default:
            if let posix = POSIXErrorCode(rawValue: code) {
                POSIXError(posix)
            } else {
                CocoaError(.fileReadUnknown)
            }
        }
    }
}
