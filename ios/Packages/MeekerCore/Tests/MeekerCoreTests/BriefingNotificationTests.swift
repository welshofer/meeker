import Foundation
import Testing
@testable import MeekerCore

struct BriefingNotificationTests {
    @Test func categoryMatchesRemotePayloadAndActionsOpenToday() {
        let links = BriefingAction.allCases.map {
            BriefingAction.destination(category: "MEEKER_BRIEFING", action: $0.rawValue,
                                       defaultLink: "meeker://today")?.absoluteString
        }
        #expect(links == ["meeker://today?bucket=brief", "meeker://today?bucket=schedule",
                          "meeker://today?bucket=reminders"])
    }

    @Test func preserveDefaultTapsAndIgnoreMismatchedResponses() {
        let link = "meeker://research?id=abc"
        #expect(BriefingAction.destination(category: "MEEKER_VIDEO", action: nil, defaultLink: link)?.absoluteString == link)
        #expect(BriefingAction.destination(category: "MEEKER_VIDEO", action: BriefingAction.schedule.rawValue,
                                          defaultLink: link) == nil)
        #expect(BriefingAction.destination(category: BriefingAction.category, action: "dismiss",
                                          defaultLink: "meeker://today") == nil)
        #expect(BriefingAction.destination(category: "", action: nil, defaultLink: "https://example.org") == nil)
    }
}
