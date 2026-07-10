import CoreAudio
import XCTest
@testable import SoundMix

private struct FakeAudioProcessCatalog: AudioProcessCataloging {
    let processes: [AudioObjectID: String]

    func bundleIDsByObjectID() -> [AudioObjectID: String] {
        processes
    }
}

final class BundleIDMatcherTests: XCTestCase {
    func testMatchesExactBundleAndDotSeparatedHelpersOnly() {
        XCTAssertTrue(BundleIDMatcher.matches(
            processBundleID: "com.google.Chrome", appBundleID: "com.google.Chrome"
        ))
        XCTAssertTrue(BundleIDMatcher.matches(
            processBundleID: "com.google.Chrome.helper.renderer", appBundleID: "com.google.Chrome"
        ))
        XCTAssertFalse(BundleIDMatcher.matches(
            processBundleID: "com.google.Chromecast", appBundleID: "com.google.Chrome"
        ))
    }

    func testSelectsAllCurrentObjectIDsForOneApp() {
        let processes: [AudioObjectID: String] = [
            10: "com.google.Chrome",
            11: "com.google.Chrome.helper.renderer",
            12: "com.apple.Music",
        ]

        XCTAssertEqual(
            BundleIDMatcher.objectIDs(for: "com.google.Chrome", in: processes),
            Set([10, 11])
        )
    }

    func testMembershipChangeDetectsNewOrRemovedHelpers() {
        XCTAssertFalse(BundleIDMatcher.membershipChanged(previous: Set([10, 11]), current: Set([11, 10])))
        XCTAssertTrue(BundleIDMatcher.membershipChanged(previous: Set([10]), current: Set([10, 11])))
        XCTAssertTrue(BundleIDMatcher.membershipChanged(previous: Set([10, 11]), current: Set([10])))
    }

    func testReconciliationDecisionUsesInjectedProcessCatalog() {
        let changed = SessionMembershipPlanner(catalog: FakeAudioProcessCatalog(processes: [
            10: "com.google.Chrome",
            11: "com.google.Chrome.helper.renderer",
        ]))
        XCTAssertEqual(
            changed.decision(for: "com.google.Chrome", previous: Set([10])),
            .rebuild(Set([10, 11]))
        )

        let exited = SessionMembershipPlanner(
            catalog: FakeAudioProcessCatalog(processes: [12: "com.apple.Music"])
        )
        XCTAssertEqual(
            exited.decision(for: "com.google.Chrome", previous: Set([10, 11])),
            .teardown
        )
    }
}
