import Foundation
import Testing
@testable import MeekerCore

struct AppleCommandRouteTests {
    @Test func everyRouteRoundTripsThroughCanonicalMeekerURL() {
        for route in AppleCommandRoute.allCases {
            #expect(route.url.scheme == "meeker")
            #expect(!route.menuTitle.isEmpty)
            #expect(AppleCommandRoute.parse(route.url) == route)
        }
    }

    @Test func itemSpecificOrForeignURLsDoNotHijackCommandRoutes() {
        #expect(AppleCommandRoute.parse(URL(string: "https://example.com/capture")!) == nil)
        #expect(AppleCommandRoute.parse(URL(string: "meeker://today?id=act_123")!) == nil)
        #expect(AppleCommandRoute.parse(URL(string: "meeker://projects?id=proj_1")!) == nil)
        #expect(AppleCommandRoute.parse(URL(string: "meeker://capture?bucket=review")!) == nil)
        #expect(AppleCommandRoute.parse(URL(string: "meeker://capture?autostart=true")!) == .openCapture)
    }

    @Test func memorySessionURLRoundTripsAndRejectsEmptyIdentifiers() throws {
        let url = try #require(AppleCommandRoute.memorySessionURL(id: "sess_live_42"))
        #expect(url.absoluteString == "meeker://memory?id=sess_live_42")
        #expect(AppleCommandRoute.memorySessionID(from: url) == "sess_live_42")
        #expect(AppleCommandRoute.memorySessionURL(id: "   ") == nil)
        #expect(AppleCommandRoute.memorySessionID(from: URL(string: "meeker://today?id=sess_1")!) == nil)
    }
}
