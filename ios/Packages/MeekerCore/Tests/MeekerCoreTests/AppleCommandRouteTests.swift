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
}
