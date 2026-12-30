import XCTest
@testable import TokenroomMobile

@MainActor
final class ConnectMacGuidanceTests: XCTestCase {
    func testUnavailableRelayExplainsWhyMacReadingsCannotArriveInsteadOfOfferingSetup() {
        for reason in ["This build can't use iCloud.", "Tokenroom can't access iCloud."] {
            for includesSignInPlans in [false, true] {
                let guidance = ConnectView.macGuidance(for: .unavailable, unavailableText: reason, includesSignInPlans: includesSignInPlans)
                XCTAssertFalse(guidance.offersSetup)
                XCTAssertTrue(guidance.footer.contains(reason))
                XCTAssertTrue(guidance.footer.contains("can't receive readings from your Mac"))
                XCTAssertFalse(guidance.footer.contains("Install Tokenroom"))
            }
        }
    }

    func testOtherRelayPhasesKeepMacSetupForBothKindsOfPlan() {
        let phases: [MobileStore.RelayPhase] = [.idle, .loading, .ready, .noAccount, .failed("Offline")]
        for phase in phases {
            for includesSignInPlans in [false, true] {
                let guidance = ConnectView.macGuidance(for: phase, unavailableText: "Unavailable", includesSignInPlans: includesSignInPlans)
                XCTAssertTrue(guidance.offersSetup)
                XCTAssertTrue(guidance.footer.contains("Install Tokenroom on a Mac with the same Apple Account"))
                XCTAssertEqual(guidance.footer.contains("can't keep a sign-in"), includesSignInPlans)
            }
        }
    }
}
