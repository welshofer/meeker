import Foundation
import Testing
@testable import MeekerCore

struct ExportIsolationTests {
    @Test func schedulesWithTheSameNameKeepTheirOwnBytes() throws {
        let name = UUID().uuidString
        func write(_ title: String) throws -> URL {
            try ICSExporter.writeTemporaryICSFile(events: [
                ActionItem(kind: .calendarEvent, title: title, status: .scheduled, start: "2026-04-12T12:00:00Z")
            ], filenameStem: name)
        }
        let first = try write("Original")
        defer { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
        let original = try Data(contentsOf: first)
        let second = try write("Replacement")
        defer { try? FileManager.default.removeItem(at: second.deletingLastPathComponent()) }
        #expect(first != second)
        #expect(try Data(contentsOf: first) == original)
        #expect(try Data(contentsOf: second) != original)
        #expect(first.lastPathComponent == name + ".ics")
    }

    @Test(arguments: ["md", "pdf", "zip"])
    func sameNameDoesNotReplaceAnActiveShare(ext: String) throws {
        let filename = "Original." + ext
        let first = try TemporaryExport.write(Data([1]), filename: filename)
        defer { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
        let second = try TemporaryExport.write(Data([2]), filename: filename)
        defer { try? FileManager.default.removeItem(at: second.deletingLastPathComponent()) }
        #expect(first.lastPathComponent == filename)
        #expect(second.lastPathComponent == filename)
        #expect(try Data(contentsOf: first) == Data([1]))
        #expect(try Data(contentsOf: second) == Data([2]))
    }

    @Test func veryLongNamesKeepExtensions() throws {
        let url = try ICSExporter.writeTemporaryICSFile(events: [], filenameStem: String(repeating: "x", count: 900))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(url.pathExtension == "ics")
        #expect(url.lastPathComponent.utf8.count <= 200)
        let pdf = try TemporaryExport.write(Data([1]), filename: String(repeating: "猫", count: 250) + ".pdf")
        defer { try? FileManager.default.removeItem(at: pdf.deletingLastPathComponent()) }
        #expect(pdf.pathExtension == "pdf")
        #expect(pdf.lastPathComponent.utf8.count <= 200)
        #expect(throws: CocoaError.self) { try TemporaryExport.write(Data(), filename: "../breakout.md") }
        // Negative controls: dot-only stems and backslash traversal are rejected cleanly.
        #expect(throws: CocoaError.self) { try TemporaryExport.write(Data([1]), filename: "..pdf") }
        #expect(throws: CocoaError.self) { try TemporaryExport.write(Data([1]), filename: "...png") }
        #expect(throws: CocoaError.self) { try TemporaryExport.write(Data([1]), filename: ".png") }
        #expect(throws: CocoaError.self) { try TemporaryExport.write(Data([1]), filename: "..\\evil.md") }
    }

    @Test func copyIsolatesConcurrentSharesAndExcludesFromBackup() throws {
        let srcDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: srcDir) }

        let srcA = srcDir.appendingPathComponent("a.mp4")
        let srcB = srcDir.appendingPathComponent("b.mp4")
        try Data([0x00, 0x01, 0x02]).write(to: srcA)
        try Data([0x09, 0x08, 0x07]).write(to: srcB)

        let first = try TemporaryExport.copy(from: srcA, filename: "overview-video.mp4")
        defer { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
        let second = try TemporaryExport.copy(from: srcB, filename: "overview-video.mp4")
        defer { try? FileManager.default.removeItem(at: second.deletingLastPathComponent()) }

        #expect(first != second)
        #expect(first.lastPathComponent == "overview-video.mp4")
        #expect(second.lastPathComponent == "overview-video.mp4")
        #expect(try Data(contentsOf: first) == Data([0x00, 0x01, 0x02]))
        #expect(try Data(contentsOf: second) == Data([0x09, 0x08, 0x07]))

        let firstValues = try first.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(firstValues.isExcludedFromBackup == true)

        let written = try TemporaryExport.write(Data("chart".utf8), filename: "figure.svg")
        defer { try? FileManager.default.removeItem(at: written.deletingLastPathComponent()) }
        let writtenValues = try written.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(writtenValues.isExcludedFromBackup == true)

        // Negative controls for copy: traversal and dot-only names fail with CocoaError.
        #expect(throws: CocoaError.self) { try TemporaryExport.copy(from: srcA, filename: "../escape.mp4") }
        #expect(throws: CocoaError.self) { try TemporaryExport.copy(from: srcA, filename: "..mp4") }
    }
}
