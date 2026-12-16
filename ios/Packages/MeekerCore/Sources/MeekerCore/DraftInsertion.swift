import CoreTransferable
import Foundation

/// A drop only prepares text for review. Never open a resource or read a file.
public struct DraftInsertion: Transferable, Sendable {
    private let text: String?

    public init(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = trimmed.isEmpty || trimmed.lowercased().hasPrefix("file:") ? nil : text
    }

    public init(link: URL) {
        guard let scheme = link.scheme?.lowercased(), ["http", "https"].contains(scheme),
              link.host != nil, link.user == nil, link.password == nil else {
            text = nil
            return
        }
        text = link.absoluteString
    }

    public static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in Self(link: url) })
        ProxyRepresentation(importing: { (text: String) in Self(text: text) })
    }

    public static func appending(_ items: [Self], to draft: String) -> String? {
        let parts = items.compactMap(\.text)
        guard !parts.isEmpty else { return nil }
        return parts.reduce(into: draft) { result, part in
            if !result.isEmpty && !result.hasSuffix("\n") && !part.hasPrefix("\n") {
                result.append("\n")
            }
            result.append(part)
        }
    }
}
