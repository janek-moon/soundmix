import XCTest
@testable import SoundMix

@MainActor
private final class FakeVolumeEngine: VolumeControlling {
    var onTapCreationFailed: (() -> Void)?
    var onTapCreationSucceeded: (() -> Void)?
    var onSessionFailure: ((String) -> Void)?
    private(set) var gains: [(Float, String)] = []
    private(set) var reconcileCount = 0

    func setGain(_ gain: Float, for bundleID: String) {
        gains.append((gain, bundleID))
    }

    func reconcile() {
        reconcileCount += 1
    }

    func fail(with message: String) {
        onSessionFailure?(message)
    }
}

@MainActor
private final class FakeAudioMonitor: AudioAppMonitoring {
    var onChange: (([DetectedAudioApp]) -> Void)?
    private(set) var startCount = 0

    func start() {
        startCount += 1
    }

    func emit(_ apps: [DetectedAudioApp]) {
        onChange?(apps)
    }
}

private final class FakeVolumeStore: AppVolumeStoring {
    var loaded: [String: AppVolumeSettings]
    private(set) var saves: [[String: AppVolumeSettings]] = []

    init(loaded: [String: AppVolumeSettings] = [:]) {
        self.loaded = loaded
    }

    func load() -> [String: AppVolumeSettings] {
        loaded
    }

    func save(_ settings: [String: AppVolumeSettings]) {
        loaded = settings
        saves.append(settings)
    }
}

@MainActor
final class MixerModelTests: XCTestCase {
    func testRestoresStoredSettingsAndReappliesThemWhenAppAppears() {
        let bundleID = "com.example.Player"
        let engine = FakeVolumeEngine()
        let monitor = FakeAudioMonitor()
        let store = FakeVolumeStore(loaded: [
            bundleID: AppVolumeSettings(volume: 0.35, isMuted: true),
        ])
        let model = MixerModel(engine: engine, monitor: monitor, store: store)

        monitor.emit([
            DetectedAudioApp(bundleIdentifier: bundleID, name: "Player", isPlaying: true),
        ])

        XCTAssertEqual(model.volume(for: bundleID), 0.35)
        XCTAssertTrue(model.isMuted(bundleID))
        XCTAssertEqual(engine.gains.count, 1)
        XCTAssertEqual(engine.gains[0].0, 0)
        XCTAssertEqual(engine.gains[0].1, bundleID)
    }

    func testVolumeAndMuteChangesArePersisted() {
        let bundleID = "com.example.Player"
        let engine = FakeVolumeEngine()
        let monitor = FakeAudioMonitor()
        let store = FakeVolumeStore()
        let model = MixerModel(engine: engine, monitor: monitor, store: store)

        model.setVolume(0.4, for: bundleID)
        model.toggleMute(bundleID)

        XCTAssertEqual(store.saves.last?[bundleID], AppVolumeSettings(volume: 0.4, isMuted: true))
        XCTAssertEqual(engine.gains.last?.0, 0)
    }

    func testVolumeIsClampedAndUnmutingRestoresTheClampedGain() {
        let bundleID = "com.example.Player"
        let engine = FakeVolumeEngine()
        let model = MixerModel(
            engine: engine,
            monitor: FakeAudioMonitor(),
            store: FakeVolumeStore()
        )

        model.setVolume(1.8, for: bundleID)
        model.toggleMute(bundleID)
        model.toggleMute(bundleID)

        XCTAssertEqual(model.volume(for: bundleID), 1.0)
        XCTAssertEqual(engine.gains.map(\.0), [1.0, 0.0, 1.0])
    }

    func testEngineFailureIsPresentedAndDismissible() {
        let engine = FakeVolumeEngine()
        let model = MixerModel(
            engine: engine,
            monitor: FakeAudioMonitor(),
            store: FakeVolumeStore()
        )

        engine.fail(with: "Original audio was restored.")

        XCTAssertEqual(model.engineErrorMessage, "Original audio was restored.")
        model.dismissEngineError()
        XCTAssertNil(model.engineErrorMessage)
    }
}
