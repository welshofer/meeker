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

    @Test func defaultTapIsNavigationOnly() throws {
        func route(_ link: String) -> URL? {
            BriefingAction.destination(category: "", action: nil, defaultLink: link)
        }
        #expect(route("meeker://today")?.absoluteString == "meeker://today")
        for link in [
            "meeker://capture?autostart=true", "meeker://capture?action=stop", "meeker://settings",
            "meeker://today?bucket=research", "meeker://research", "meeker://research?id=%20",
            "meeker://research?id=abc&action=stop", "meeker://research?id=abc&id=def",
            "meeker://research?id=abc#x", "meeker://research?id=%0A", "meeker://research@host?id=x"
        ] {
            #expect(route(link) == nil)
        }
        let id = "report & follow-up#42/é?x=1+2"
        let link = try #require(BriefingAction.researchDestination(id: id))
        let valid = try #require(route(link.absoluteString))
        let query = URLComponents(url: valid, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query == [URLQueryItem(name: "id", value: id)])
        #expect(route("meeker://research?id=a%26b")?.absoluteString == "meeker://research?id=a%26b")
    }

    @Test @MainActor func launchTapIsDeliveredOnceWhenReady() throws {
        let navigation = NotificationNavigation()
        var opened: [URL] = []
        let first = try #require(URL(string: "meeker://today"))
        let last = try #require(BriefingAction.destination(category: BriefingAction.category,
            action: BriefingAction.schedule.rawValue, defaultLink: nil))
        navigation.receive(first)
        navigation.receive(last)
        navigation.bind { opened.append($0) }
        navigation.bind { opened.append($0) }
        #expect(opened == [last])
        navigation.receive(first)
        #expect(opened == [last, first])
    }

    @Test @MainActor func disablingWaitsForAnAlreadySubmittedAdd() async {
        let schedule = BriefingSchedule()
        var order: [String] = []
        var finishAdd: CheckedContinuation<Void, Never>?
        let (started, signal) = AsyncStream<Void>.makeStream()
        let add = schedule.replace {
            // Model an OS request that does not observe Task cancellation.
            await withCheckedContinuation { resume in
                finishAdd = resume
                signal.yield()
                signal.finish()
            }
            order.append("added")
            return true
        }
        for await _ in started { break }
        let obsolete = schedule.replace { order.append("obsolete"); return true }
        let disable = schedule.replace { order.append("removed"); return true }
        finishAdd?.resume()
        let disabled = await disable.value
        let superseded = await obsolete.value
        let replaced = await add.value
        #expect(disabled && !superseded && !replaced)
        #expect(order == ["added", "removed"])
    }
}
