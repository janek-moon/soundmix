import Foundation
import XCTest
@testable import SoundMix

final class AppVolumeStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "SoundMixTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testRoundTripPreservesPerBundleSettings() {
        let store = AppVolumeStore(defaults: defaults)
        let expected = [
            "com.apple.Music": AppVolumeSettings(volume: 0.35, isMuted: false),
            "com.apple.Safari": AppVolumeSettings(volume: 0.8, isMuted: true),
        ]

        store.save(expected)

        XCTAssertEqual(store.load(), expected)
    }

    func testLoadClampsOutOfRangeVolume() {
        let raw = #"{"version":1,"apps":{"com.example.Player":{"volume":1.8,"isMuted":true}}}"#
        defaults.set(Data(raw.utf8), forKey: AppVolumeStore.defaultKey)

        let loaded = AppVolumeStore(defaults: defaults).load()

        XCTAssertEqual(loaded["com.example.Player"]?.volume, 1.0)
        XCTAssertEqual(loaded["com.example.Player"]?.isMuted, true)
    }

    func testUnknownFieldsAreIgnoredWithinSupportedVersion() {
        let raw = #"{"version":1,"futureEnvelopeField":"ignored","apps":{"com.example.Player":{"volume":0.4,"isMuted":false,"futureAppField":42}}}"#
        defaults.set(Data(raw.utf8), forKey: AppVolumeStore.defaultKey)

        XCTAssertEqual(
            AppVolumeStore(defaults: defaults).load()["com.example.Player"],
            AppVolumeSettings(volume: 0.4, isMuted: false)
        )
    }

    func testUnsupportedEnvelopeVersionReturnsEmptySettings() {
        let raw = #"{"version":2,"apps":{"com.example.Player":{"volume":0.4,"isMuted":false}}}"#
        defaults.set(Data(raw.utf8), forKey: AppVolumeStore.defaultKey)

        XCTAssertEqual(AppVolumeStore(defaults: defaults).load(), [:])
    }
}
