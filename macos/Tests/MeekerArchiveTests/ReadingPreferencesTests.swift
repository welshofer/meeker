import SwiftUI
import Foundation
import Testing
@testable import MeekerArchive

@MainActor
struct ReadingPreferencesTests {
    private func isolated(_ verify: (UserDefaults) throws -> Void) throws {
        let name = "reading-tests-\(UUID().uuidString)"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        try verify(suite)
    }

    @Test func defaultAppearanceAndBoundedKeyboardSteps() throws {
        try isolated { suite in
            let prefs = ReadingPreferences(defaults: suite)
            #expect(prefs.isDefault)
            #expect(prefs.pointSize == 16 && prefs.leading == 6)
            #expect(prefs.width.points == 680)
            #expect(prefs.paper.scheme == nil)
            prefs.setSize(prefs.pointSize + 1)
            #expect(prefs.pointSize == 17)
            prefs.setSize(Int.max)
            #expect(prefs.pointSize == 28 && !prefs.canIncrease && prefs.canDecrease)
            prefs.setSize(Int.min)
            #expect(prefs.pointSize == 13 && prefs.canIncrease && !prefs.canDecrease)
            prefs.setSize(ReadingPreferences.defaultSize)
            #expect(prefs.isDefault)
        }
    }

    @Test func changesSurviveReopeningAndResetLeavesOtherPreferencesIntact() throws {
        try isolated { suite in
            suite.set("untouched", forKey: "other")
            let prefs = ReadingPreferences(defaults: suite)
            for face in ReadingPreferences.Face.allCases {
                prefs.face = face
                #expect(ReadingPreferences(defaults: suite).face == face)
            }
            prefs.paper = .midnight
            prefs.face = .serif
            prefs.width = .wide
            prefs.setSize(23)
            let reopened = ReadingPreferences(defaults: suite)
            #expect(reopened.face == .serif)
            #expect(reopened.paper == .midnight)
            #expect(reopened.width == .wide && reopened.width.points > 680)
            #expect(reopened.pointSize == 23)
            reopened.restoreDefaults()
            #expect(ReadingPreferences(defaults: suite).isDefault)
            #expect(suite.string(forKey: "other") == "untouched")
        }
    }

    @Test func unknownPreferencesUseLegibleDefaults() throws {
        try isolated { suite in
            for key in ["reading.page", "reading.face", "reading.width"] {
                suite.set("unknown", forKey: key)
            }
            suite.set(900, forKey: "reading.size")
            let prefs = ReadingPreferences(defaults: suite)
            #expect(prefs.isDefault)
            prefs.paper = .paper
            prefs.width = .compact
            #expect(prefs.width.points < 680)
            #expect(prefs.paper.scheme == .light)
            #expect(ReadingPreferences.Paper.midnight.scheme == .dark)
        }
    }
}
