import XCTest
@testable import Tokenroom

final class UsageRouteTests: XCTestCase {
    func testUsageLinkRoundTrips() {
        XCTAssertEqual(DeepLink.usage.url.absoluteString, "tokenroom://usage")
        XCTAssertEqual(DeepLink(DeepLink.usage.url), .usage)
        XCTAssertEqual(DeepLink(URL(string: "tokenroom://usage/")!), .usage)
    }

    func testUsageLinkCarriesNoParameters() {
        for link in ["tokenroom://usage?manual=1", "tokenroom://usage?force=true", "tokenroom://usage/claude", "tokenroom://usage#refresh"] {
            XCTAssertNil(DeepLink(URL(string: link)!), link)
        }
        XCTAssertNil(DeepLink(URL(string: "https://usage")!))
    }

    func testOtherLinksStillParse() {
        for link in [DeepLink.provider("claude"), .provider(XSubscription.extraRoute), .news, .settings, .keys, .alerts, .widgets, .connect] {
            XCTAssertEqual(DeepLink(link.url), link)
            XCTAssertNotEqual(DeepLink(link.url), .usage)
        }
    }
}
