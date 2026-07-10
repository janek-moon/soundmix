# SoundMix MVP Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the existing Core Audio process-tap prototype into a tested, fail-open, settings-persistent universal macOS app with a locally installable private Homebrew Cask.

**Architecture:** Preserve the existing native-path-at-100% design: one private process tap, tap-only aggregate device, ring buffer, and HAL output unit per adjusted bundle identifier. Add pure testable boundaries around settings, bundle matching, and DSP math; keep Core Audio ownership inside `VolumeEngine`; package one universal `.app` without a virtual driver or third-party build tool.

**Tech Stack:** Swift 6, SwiftUI/AppKit, Core Audio, AudioToolbox/AUHAL, Swift Package Manager, XCTest, Bash, Homebrew Cask.

---

## Baseline Evidence

- Repository baseline: `ca95941` (prototype `b30b18d` plus the user-authored README coverage guide), with only this plan untracked when the baseline was refreshed.
- `swift test` compiles the executable target but exits with `error: no tests found`.
- `./build.sh` produces an ad-hoc-signed `build/SoundMix.app`.
- `codesign --verify --deep --strict build/SoundMix.app` passes.
- `plutil -lint build/SoundMix.app/Contents/Info.plist` passes.
- `swift build -c release --arch arm64 --arch x86_64` succeeds and creates a universal binary at `.build/apple/Products/Release/SoundMix`.

## File Structure

### New source files

- `Sources/SoundMix/AppVolumeStore.swift` — versioned per-bundle volume/mute persistence.
- `Sources/SoundMix/BundleIDMatcher.swift` — pure parent/helper bundle matching and process-object selection.
- `Sources/SoundMix/Audio/AudioSampleMath.swift` — pure interpolation, drift, gain-ramp, and sample-clamp functions used by the render callback.

### New tests

- `Tests/SoundMixTests/AppVolumeStoreTests.swift` — persistence round-trip, clamping, and version behavior.
- `Tests/SoundMixTests/MixerModelTests.swift` — model wiring, restoration, writes, and engine-error presentation.
- `Tests/SoundMixTests/BundleIDMatcherTests.swift` — exact/helper matching and session-membership decisions.
- `Tests/SoundMixTests/AudioSampleMathTests.swift` — interpolation, drift bounds, smoothing, clipping, and render underflow/priming decisions.
- `Tests/SoundMixTests/AudioRingBufferTests.swift` — availability, wraparound, overflow, and headroom characterization.
- `Tests/Packaging/package_release_test.sh` — deterministic release archive, checksum, and generated Cask verification.
- `Tests/Packaging/local_cask_install_test.sh` — isolated local-tap audit, install, upgrade, reinstall, and uninstall verification.

### Modified files

- `Package.swift:4-15` — expose the executable product and add the XCTest target.
- `Sources/SoundMix/MixerModel.swift:7-76` — inject dependencies, restore/persist settings, and expose engine errors.
- `Sources/SoundMix/AppAudioMonitor.swift:7-134` — add a monitor protocol and use shared bundle matching.
- `Sources/SoundMix/Audio/VolumeEngine.swift:11-247` — add an engine protocol, track tapped process membership, rebuild on helper churn, and report failures.
- `Sources/SoundMix/Audio/HALOutputUnit.swift:50-168` — use tested sample math and clamp rendered PCM.
- `Sources/SoundMix/SoundPanelView.swift:8-52` — display a dismissible fail-open engine warning.
- `build.sh:1-22` — build a versioned universal app, embed license notices, and verify the result.
- `.gitignore:1-5` — ignore generated release and Homebrew test artifacts.
- `README.md` — preserve the user-authored source coverage guide while documenting persisted settings, universal builds, privacy, and Cask installation.
- `LICENSE:1-25` — retain the project/Fabar MIT license unchanged.
- `THIRD_PARTY_NOTICES.md` — reproduce the applicable Fabar and AudioCap attribution.

### Generated, untracked artifacts

- `build/SoundMix.app`
- `dist/SoundMix-0.1.0.zip`
- `dist/SoundMix-0.1.0.zip.sha256`
- `dist/Casks/soundmix.rb`

---

### Task 1: Add the XCTest target and versioned settings store

**Files:**
- Modify: `Package.swift:4-15`
- Create: `Sources/SoundMix/AppVolumeStore.swift`
- Create: `Tests/SoundMixTests/AppVolumeStoreTests.swift`

- [x] **Step 1: Add the test target to `Package.swift`**

Replace the package declaration with:

```swift
let package = Package(
    name: "SoundMix",
    platforms: [
        .macOS("14.4"),
    ],
    products: [
        .executable(name: "SoundMix", targets: ["SoundMix"]),
    ],
    targets: [
        .executableTarget(
            name: "SoundMix",
            path: "Sources/SoundMix"
        ),
        .testTarget(
            name: "SoundMixTests",
            dependencies: ["SoundMix"],
            path: "Tests/SoundMixTests"
        ),
    ]
)
```

- [x] **Step 2: Write failing persistence tests**

Create `Tests/SoundMixTests/AppVolumeStoreTests.swift`:

```swift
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
```

- [x] **Step 3: Run the tests and confirm the new types are missing**

Run:

```bash
swift test --filter AppVolumeStoreTests
```

Expected: FAIL to compile because `AppVolumeStore` and `AppVolumeSettings` do not exist.

- [x] **Step 4: Implement the settings value and versioned store**

Create `Sources/SoundMix/AppVolumeStore.swift`:

```swift
import Foundation

struct AppVolumeSettings: Codable, Equatable, Sendable {
    static let neutral = AppVolumeSettings(volume: 1.0, isMuted: false)

    let volume: Double
    let isMuted: Bool

    init(volume: Double, isMuted: Bool) {
        self.volume = min(max(volume, 0), 1)
        self.isMuted = isMuted
    }

    private enum CodingKeys: String, CodingKey {
        case volume
        case isMuted
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            volume: try container.decode(Double.self, forKey: .volume),
            isMuted: try container.decode(Bool.self, forKey: .isMuted)
        )
    }
}

protocol AppVolumeStoring: AnyObject {
    func load() -> [String: AppVolumeSettings]
    func save(_ settings: [String: AppVolumeSettings])
}

final class AppVolumeStore: AppVolumeStoring {
    static let defaultKey = "soundmix.app-volume-settings.v1"

    private struct Envelope: Codable {
        let version: Int
        let apps: [String: AppVolumeSettings]
    }

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    func load() -> [String: AppVolumeSettings] {
        guard
            let data = defaults.data(forKey: key),
            let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
            envelope.version == 1
        else {
            return [:]
        }
        return envelope.apps.mapValues {
            AppVolumeSettings(volume: $0.volume, isMuted: $0.isMuted)
        }
    }

    func save(_ settings: [String: AppVolumeSettings]) {
        let envelope = Envelope(version: 1, apps: settings)
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        defaults.set(data, forKey: key)
    }
}
```

- [x] **Step 5: Run the focused and complete tests**

Run:

```bash
swift test --filter AppVolumeStoreTests
swift test
```

Expected: both commands PASS with 4 tests.

- [x] **Step 6: Commit with Lore trailers**

```bash
git add Package.swift Sources/SoundMix/AppVolumeStore.swift Tests/SoundMixTests/AppVolumeStoreTests.swift
git commit -m 'Keep app volume choices across launches' -m $'Constraint: Persist only bundle-scoped volume and mute state in the MVP\nRejected: Property-list model objects | a versioned Codable envelope is smaller and testable\nConfidence: high\nScope-risk: narrow\nDirective: Clamp decoded volume before exposing it to the audio engine\nTested: swift test --filter AppVolumeStoreTests; swift test'
```

---

### Task 2: Make `MixerModel` testable and wire persistence

**Files:**
- Modify: `Sources/SoundMix/AppAudioMonitor.swift:7-32`
- Modify: `Sources/SoundMix/Audio/VolumeEngine.swift:11-35`
- Modify: `Sources/SoundMix/MixerModel.swift:7-76`
- Create: `Tests/SoundMixTests/MixerModelTests.swift`

- [x] **Step 1: Write failing model tests with fake dependencies**

Create `Tests/SoundMixTests/MixerModelTests.swift`:

```swift
import XCTest
@testable import SoundMix

@MainActor
private final class FakeVolumeEngine: VolumeControlling {
    var onTapCreationFailed: (() -> Void)?
    var onTapCreationSucceeded: (() -> Void)?
    private(set) var gains: [(Float, String)] = []
    private(set) var reconcileCount = 0

    func setGain(_ gain: Float, for bundleID: String) {
        gains.append((gain, bundleID))
    }

    func reconcile() {
        reconcileCount += 1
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
}
```

- [x] **Step 2: Run the tests and confirm dependency protocols/initializer are missing**

Run:

```bash
swift test --filter MixerModelTests
```

Expected: FAIL to compile because `VolumeControlling`, `AudioAppMonitoring`, and the injectable `MixerModel` initializer do not exist.

- [x] **Step 3: Add narrow engine and monitor protocols**

Add before `VolumeEngine` in `Sources/SoundMix/Audio/VolumeEngine.swift`:

```swift
@MainActor
protocol VolumeControlling: AnyObject {
    var onTapCreationFailed: (() -> Void)? { get set }
    var onTapCreationSucceeded: (() -> Void)? { get set }
    func setGain(_ gain: Float, for bundleID: String)
    func reconcile()
}
```

Change the class declaration to:

```swift
final class VolumeEngine: VolumeControlling {
```

Add after `DetectedAudioApp` in `Sources/SoundMix/AppAudioMonitor.swift`:

```swift
@MainActor
protocol AudioAppMonitoring: AnyObject {
    var onChange: (([DetectedAudioApp]) -> Void)? { get set }
    func start()
}
```

Change the class declaration to:

```swift
final class AppAudioMonitor: AudioAppMonitoring {
```

- [x] **Step 4: Replace `MixerModel` state wiring with injected, persisted state**

Use these stored properties and initializer in `Sources/SoundMix/MixerModel.swift`:

```swift
@MainActor
final class MixerModel: ObservableObject {
    @Published private(set) var apps: [DetectedAudioApp] = []
    @Published private(set) var volumes: [String: Double]
    @Published private(set) var mutedApps: Set<String>
    @Published var showPermissionHint = false

    private let engine: any VolumeControlling
    private let monitor: any AudioAppMonitoring
    private let store: any AppVolumeStoring
    private var settings: [String: AppVolumeSettings]

    init(
        engine: (any VolumeControlling)? = nil,
        monitor: (any AudioAppMonitoring)? = nil,
        store: any AppVolumeStoring = AppVolumeStore()
    ) {
        let resolvedEngine = engine ?? VolumeEngine()
        let resolvedMonitor = monitor ?? AppAudioMonitor()
        let restored = store.load()

        self.engine = resolvedEngine
        self.monitor = resolvedMonitor
        self.store = store
        self.settings = restored
        self.volumes = restored.mapValues(\.volume)
        self.mutedApps = Set(restored.compactMap { key, value in value.isMuted ? key : nil })

        resolvedEngine.onTapCreationFailed = { [weak self] in
            self?.showPermissionHint = true
        }
        resolvedEngine.onTapCreationSucceeded = { [weak self] in
            self?.showPermissionHint = false
        }
        resolvedMonitor.onChange = { [weak self] detected in
            guard let self else { return }
            self.apps = detected
            self.engine.reconcile()
            for app in detected {
                let bundleID = app.bundleIdentifier
                if self.mutedApps.contains(bundleID)
                    || abs(self.volume(for: bundleID) - 1.0) > 0.001 {
                    self.applyGain(for: bundleID)
                }
            }
        }
        resolvedMonitor.start()
    }

    func volume(for bundleID: String) -> Double {
        volumes[bundleID] ?? 1.0
    }

    func isMuted(_ bundleID: String) -> Bool {
        mutedApps.contains(bundleID)
    }

    func setVolume(_ volume: Double, for bundleID: String) {
        let clamped = min(max(volume, 0), 1)
        volumes[bundleID] = clamped
        settings[bundleID] = AppVolumeSettings(
            volume: clamped,
            isMuted: mutedApps.contains(bundleID)
        )
        store.save(settings)
        applyGain(for: bundleID)
    }

    func toggleMute(_ bundleID: String) {
        if mutedApps.contains(bundleID) {
            mutedApps.remove(bundleID)
        } else {
            mutedApps.insert(bundleID)
        }
        settings[bundleID] = AppVolumeSettings(
            volume: volume(for: bundleID),
            isMuted: mutedApps.contains(bundleID)
        )
        store.save(settings)
        applyGain(for: bundleID)
    }

    func openPrivacySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func applyGain(for bundleID: String) {
        let gain = mutedApps.contains(bundleID) ? 0 : Float(volume(for: bundleID))
        engine.setGain(gain, for: bundleID)
    }
}
```

- [x] **Step 5: Run model and full tests**

Run:

```bash
swift test --filter MixerModelTests
swift test
```

Expected: PASS with 7 total tests.

- [x] **Step 6: Commit with Lore trailers**

```bash
git add Sources/SoundMix/AppAudioMonitor.swift Sources/SoundMix/Audio/VolumeEngine.swift Sources/SoundMix/MixerModel.swift Tests/SoundMixTests/MixerModelTests.swift
git commit -m 'Make saved volume state drive the live mixer' -m $'Constraint: Restore settings without constructing Core Audio objects in unit tests\nRejected: Global singleton overrides | injected narrow protocols keep production defaults intact\nConfidence: high\nScope-risk: moderate\nDirective: Keep persistence writes outside real-time callbacks\nTested: swift test --filter MixerModelTests; swift test'
```

---

### Task 3: Rebuild sessions when browser/helper process membership changes

**Files:**
- Create: `Sources/SoundMix/BundleIDMatcher.swift`
- Create: `Tests/SoundMixTests/BundleIDMatcherTests.swift`
- Modify: `Sources/SoundMix/AppAudioMonitor.swift:91-132`
- Modify: `Sources/SoundMix/Audio/VolumeEngine.swift:13-143`

- [x] **Step 1: Write failing pure bundle-matching tests**

Create `Tests/SoundMixTests/BundleIDMatcherTests.swift`:

```swift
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
        XCTAssertFalse(BundleIDMatcher.membershipChanged(
            previous: Set([10, 11]), current: Set([11, 10])
        ))
        XCTAssertTrue(BundleIDMatcher.membershipChanged(
            previous: Set([10]), current: Set([10, 11])
        ))
        XCTAssertTrue(BundleIDMatcher.membershipChanged(
            previous: Set([10, 11]), current: Set([10])
        ))
    }

    func testReconciliationDecisionsUseInjectedProcessCatalog() {
        let changed = SessionMembershipPlanner(catalog: FakeAudioProcessCatalog(processes: [
            10: "com.google.Chrome",
            11: "com.google.Chrome.helper.renderer",
        ]))
        XCTAssertEqual(
            changed.decision(for: "com.google.Chrome", previous: Set([10])),
            .rebuild(Set([10, 11]))
        )
        XCTAssertEqual(
            changed.decision(for: "com.google.Chrome", previous: Set([11, 10])),
            .keep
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
```

- [x] **Step 2: Run the test and confirm `BundleIDMatcher` is missing**

Run:

```bash
swift test --filter BundleIDMatcherTests
```

Expected: FAIL to compile because `BundleIDMatcher` does not exist.

- [x] **Step 3: Implement the pure matcher**

Create `Sources/SoundMix/BundleIDMatcher.swift`:

```swift
import CoreAudio
import Foundation

enum BundleIDMatcher {
    static func matches(processBundleID: String, appBundleID: String) -> Bool {
        processBundleID == appBundleID
            || processBundleID.hasPrefix(appBundleID + ".")
    }

    static func ownsAny(_ appBundleID: String, in processBundleIDs: Set<String>) -> Bool {
        processBundleIDs.contains {
            matches(processBundleID: $0, appBundleID: appBundleID)
        }
    }

    static func objectIDs(
        for appBundleID: String,
        in processBundleIDsByObjectID: [AudioObjectID: String]
    ) -> Set<AudioObjectID> {
        Set(processBundleIDsByObjectID.compactMap { objectID, processBundleID in
            matches(processBundleID: processBundleID, appBundleID: appBundleID)
                ? objectID
                : nil
        })
    }

    static func membershipChanged(
        previous: Set<AudioObjectID>,
        current: Set<AudioObjectID>
    ) -> Bool {
        previous != current
    }

}

protocol AudioProcessCataloging {
    func bundleIDsByObjectID() -> [AudioObjectID: String]
}

struct CoreAudioProcessCatalog: AudioProcessCataloging {
    func bundleIDsByObjectID() -> [AudioObjectID: String] {
        let objects = (try? AudioObjectID.audioProcessList()) ?? []
        return Dictionary(uniqueKeysWithValues: objects.compactMap { objectID in
            objectID.processBundleID.map { (objectID, $0) }
        })
    }
}

enum SessionMembershipDecision: Equatable {
    case keep
    case teardown
    case rebuild(Set<AudioObjectID>)
}

struct SessionMembershipPlanner {
    let catalog: any AudioProcessCataloging

    func decision(
        for appBundleID: String,
        previous: Set<AudioObjectID>
    ) -> SessionMembershipDecision {
        let current = BundleIDMatcher.objectIDs(
            for: appBundleID,
            in: catalog.bundleIDsByObjectID()
        )
        guard !current.isEmpty else { return .teardown }
        guard current != previous else { return .keep }
        return .rebuild(current)
    }
}
```

- [x] **Step 4: Use the matcher in app discovery**

Replace both `Self.owns` calls in `AppAudioMonitor.refresh()` with:

```swift
BundleIDMatcher.ownsAny(bundleIdentifier, in: openBundleIDs)
```

and:

```swift
isPlaying: BundleIDMatcher.ownsAny(bundleIdentifier, in: playingBundleIDs)
```

Delete the private `owns` method at `AppAudioMonitor.swift:127-133`.

- [x] **Step 5: Track and reconcile exact tapped process membership**

Add `processObjectIDs` to `VolumeEngine.Session`:

```swift
let processObjectIDs: Set<AudioObjectID>

init(
    tap: ProcessTap,
    reader: TapReader,
    output: HALOutputUnit,
    gain: Float,
    processObjectIDs: Set<AudioObjectID>
) {
    self.tap = tap
    self.reader = reader
    self.output = output
    self.gain = gain
    self.processObjectIDs = processObjectIDs
}
```

Add the catalog dependency to `VolumeEngine` and initialize it before the existing startup work:

```swift
private let processCatalog: any AudioProcessCataloging

init(processCatalog: any AudioProcessCataloging = CoreAudioProcessCatalog()) {
    self.processCatalog = processCatalog
    destroyOrphanedAggregateDevices()
    observeOutputDeviceChanges()
    observeWake()
    observeTermination()
}
```

Change new-session creation to compute one current set and call:

```swift
let currentIDs = BundleIDMatcher.objectIDs(
    for: bundleID,
    in: processCatalog.bundleIDsByObjectID()
)
guard !currentIDs.isEmpty else { return }
try startSession(for: bundleID, gain: gain, processObjectIDs: currentIDs)
```

Replace `reconcile()` with:

```swift
func reconcile() {
    let planner = SessionMembershipPlanner(catalog: processCatalog)

    for bundleID in Array(sessions.keys) {
        guard let session = sessions[bundleID] else { continue }
        switch planner.decision(for: bundleID, previous: session.processObjectIDs) {
        case .keep:
            continue
        case .teardown:
            teardown(bundleID)
        case let .rebuild(currentIDs):
            let gain = session.gain
            teardown(bundleID)
            do {
                try startSession(for: bundleID, gain: gain, processObjectIDs: currentIDs)
            } catch {
                logger.error(
                    "Membership rebuild failed for \(bundleID, privacy: .public): \(String(describing: error))"
                )
            }
        }
    }
}
```

Change `startSession` to accept `processObjectIDs: Set<AudioObjectID>`, construct `ProcessTap` with `Array(processObjectIDs)`, and store the set in `Session`.

In `rebuildAll()`, recompute the current set before each call to `startSession`; skip bundle IDs with no current process IDs.

- [x] **Step 6: Run the focused and complete tests**

Run:

```bash
swift test --filter BundleIDMatcherTests
swift test
```

Expected: PASS with 11 total tests, including reconciliation decisions driven by the fake process catalog.

- [x] **Step 7: Commit with Lore trailers**

```bash
git add Sources/SoundMix/BundleIDMatcher.swift Sources/SoundMix/AppAudioMonitor.swift Sources/SoundMix/Audio/VolumeEngine.swift Tests/SoundMixTests/BundleIDMatcherTests.swift
git commit -m 'Keep browser volume attached as helper processes change' -m $'Constraint: Process taps capture an explicit object-ID set at creation time\nRejected: Treating a bundle session as permanently complete | browsers replace renderer helpers during normal use\nConfidence: high\nScope-risk: moderate\nDirective: Tear down before rebuilding so failed refreshes restore native audio\nTested: swift test --filter BundleIDMatcherTests; swift test'
```

---

### Task 4: Extract and test render math, including defensive PCM clamping

**Files:**
- Create: `Sources/SoundMix/Audio/AudioSampleMath.swift`
- Create: `Tests/SoundMixTests/AudioSampleMathTests.swift`
- Modify: `Sources/SoundMix/Audio/HALOutputUnit.swift:50-142`

- [x] **Step 1: Write failing DSP tests**

Create `Tests/SoundMixTests/AudioSampleMathTests.swift`:

```swift
import XCTest
@testable import SoundMix

final class AudioSampleMathTests: XCTestCase {
    func testCatmullRomReturnsCenterSampleAtIntegerPosition() {
        XCTAssertEqual(catmullRomSample(-0.5, 0.25, 0.75, 0.1, t: 0), 0.25)
    }

    func testDriftCorrectionUsesDeadbandAndHalfPercentBounds() {
        XCTAssertEqual(driftCorrection(available: 125, targetFill: 100, driftKp: 0.00005), 1.0)
        XCTAssertEqual(driftCorrection(available: 300, targetFill: 100, driftKp: 0.00005), 1.005)
        XCTAssertEqual(driftCorrection(available: 0, targetFill: 100, driftKp: 0.00005), 0.995)
    }

    func testGainSmoothingMovesTowardTargetWithoutOvershoot() {
        XCTAssertEqual(smoothedGain(current: 0, target: 1, coefficient: 0.25), 0.25)
        XCTAssertEqual(smoothedGain(current: 1, target: 0, coefficient: 0.25), 0.75)
    }

    func testAudioSampleClampBoundsInterpolationOvershoot() {
        XCTAssertEqual(clampAudioSample(1.2), 1.0)
        XCTAssertEqual(clampAudioSample(-1.2), -1.0)
        XCTAssertEqual(clampAudioSample(0.4), 0.4)
    }

    func testRenderReadinessWaitsUntilTargetFillBeforePriming() {
        XCTAssertEqual(
            renderReadiness(isPrimed: false, available: 99, targetFill: 100, cursor: 0),
            .waitForPrime
        )
        XCTAssertEqual(
            renderReadiness(isPrimed: false, available: 100, targetFill: 100, cursor: 0),
            .render
        )
    }

    func testRenderReadinessSignalsUnderrunWhenInterpolationNeedsMoreFrames() {
        XCTAssertEqual(
            renderReadiness(isPrimed: true, available: 2, targetFill: 100, cursor: 0),
            .underrun
        )
        XCTAssertEqual(
            renderReadiness(isPrimed: true, available: 3, targetFill: 100, cursor: 0),
            .render
        )
    }
}
```

- [x] **Step 2: Run the test and confirm the pure functions are missing**

Run:

```bash
swift test --filter AudioSampleMathTests
```

Expected: FAIL to compile because the sample-math functions and `RenderReadiness` do not exist.

- [x] **Step 3: Implement the tested render helpers**

Create `Sources/SoundMix/Audio/AudioSampleMath.swift`:

```swift
import Foundation

enum RenderReadiness: Equatable {
    case waitForPrime
    case render
    case underrun
}

@inline(__always)
func renderReadiness(
    isPrimed: Bool,
    available: Int,
    targetFill: Int,
    cursor: Double
) -> RenderReadiness {
    if !isPrimed {
        return available < targetFill ? .waitForPrime : .render
    }
    return Int(cursor) + 2 >= available ? .underrun : .render
}

@inline(__always)
func catmullRomSample(
    _ p0: Float,
    _ p1: Float,
    _ p2: Float,
    _ p3: Float,
    t: Float
) -> Float {
    let t2 = t * t
    let t3 = t2 * t
    return 0.5 * (2 * p1
        + (-p0 + p2) * t
        + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
        + (-p0 + 3 * p1 - 3 * p2 + p3) * t3)
}

@inline(__always)
func driftCorrection(available: Int, targetFill: Int, driftKp: Double) -> Double {
    let fillError = Double(available - targetFill)
    guard abs(fillError) > Double(targetFill) / 2 else { return 1.0 }
    return 1.0 + max(-0.005, min(0.005, fillError * driftKp))
}

@inline(__always)
func smoothedGain(current: Float, target: Float, coefficient: Float) -> Float {
    current + (target - current) * coefficient
}

@inline(__always)
func clampAudioSample(_ value: Float) -> Float {
    min(1, max(-1, value))
}
```

- [x] **Step 4: Replace inline private math in the render callback**

Delete the private `catmullRom` function from `HALOutputUnit.swift`.

Use `renderReadiness` for both priming and the interpolation guard. On `.waitForPrime`, write silence and return. Before each interpolated frame, treat `.underrun` as the existing reset path (`ctx.primed = false; break`). `.render` continues normally. This keeps the callback behavior unchanged while making underflow/reset decisions unit-testable.

Replace the drift block with:

```swift
let correction = driftCorrection(
    available: available,
    targetFill: ctx.targetFill,
    driftKp: ctx.driftKp
)
let increment = ctx.nominalRatio * correction
```

Replace interpolation, ramping, and gain application with:

```swift
let l = catmullRomSample(
    storage[im1 * 2], storage[i0i * 2], storage[ip1 * 2], storage[ip2 * 2], t: t
)
let r = catmullRomSample(
    storage[im1 * 2 + 1], storage[i0i * 2 + 1],
    storage[ip1 * 2 + 1], storage[ip2 * 2 + 1], t: t
)

gain = smoothedGain(current: gain, target: targetGain, coefficient: coef)
let lg = clampAudioSample(l * gain)
let rg = clampAudioSample(r * gain)
```

- [x] **Step 5: Run focused, complete, and release builds**

Run:

```bash
swift test --filter AudioSampleMathTests
swift test
swift build -c release --arch arm64 --arch x86_64
```

Expected: all 17 tests PASS and the universal release build succeeds.

- [x] **Step 6: Commit with Lore trailers**

```bash
git add Sources/SoundMix/Audio/AudioSampleMath.swift Sources/SoundMix/Audio/HALOutputUnit.swift Tests/SoundMixTests/AudioSampleMathTests.swift
git commit -m 'Bound render output with tested sample math' -m $'Constraint: Real-time callbacks cannot allocate or call blocking helpers\nRejected: Adding a limiter | attenuation-only MVP needs only defensive sample clamping\nConfidence: high\nScope-risk: moderate\nDirective: Keep these helpers free functions suitable for the render callback\nTested: swift test --filter AudioSampleMathTests; swift test; universal release build'
```

---

### Task 5: Lock ring-buffer behavior with characterization tests

**Files:**
- Create: `Tests/SoundMixTests/AudioRingBufferTests.swift`
- Verify without changing: `Sources/SoundMix/Audio/AudioRingBuffer.swift:1-86`

- [x] **Step 1: Add ring-buffer characterization tests**

Create `Tests/SoundMixTests/AudioRingBufferTests.swift`:

```swift
import XCTest
@testable import SoundMix

final class AudioRingBufferTests: XCTestCase {
    func testWritePublishesInterleavedFramesAndAvailability() {
        let ring = AudioRingBuffer(capacityFrames: 8)
        let samples: [Float] = [0.1, -0.1, 0.2, -0.2]

        samples.withUnsafeBufferPointer { buffer in
            ringWrite(
                storage: ring.storage,
                indices: ring.indices,
                mask: ring.mask,
                capacityFrames: ring.capacityFrames,
                src: buffer.baseAddress!,
                count: 2
            )
        }

        XCTAssertEqual(ringFramesAvailable(ring.indices), 2)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: ring.storage, count: 4)), samples)
    }

    func testWriteWrapsWithoutOverwritingUnreadHistoryFrame() {
        let ring = AudioRingBuffer(capacityFrames: 8)
        ring.indices[0] = 6
        ring.indices[1] = 4
        let samples: [Float] = [1, 10, 2, 20, 3, 30, 4, 40]

        samples.withUnsafeBufferPointer { buffer in
            ringWrite(
                storage: ring.storage,
                indices: ring.indices,
                mask: ring.mask,
                capacityFrames: ring.capacityFrames,
                src: buffer.baseAddress!,
                count: 4
            )
        }

        XCTAssertEqual(ring.indices[0], 10)
        XCTAssertEqual(ring.storage[12], 1)
        XCTAssertEqual(ring.storage[14], 2)
        XCTAssertEqual(ring.storage[0], 3)
        XCTAssertEqual(ring.storage[2], 4)
    }

    func testFullBufferDropsNewFramesAndKeepsOneHistoryFrame() {
        let ring = AudioRingBuffer(capacityFrames: 8)
        ring.indices[0] = 7
        ring.indices[1] = 0
        let samples: [Float] = [0.5, -0.5]

        samples.withUnsafeBufferPointer { buffer in
            ringWrite(
                storage: ring.storage,
                indices: ring.indices,
                mask: ring.mask,
                capacityFrames: ring.capacityFrames,
                src: buffer.baseAddress!,
                count: 1
            )
        }

        XCTAssertEqual(ring.indices[0], 7)
        XCTAssertEqual(ringFramesAvailable(ring.indices), 7)
    }
}
```

- [x] **Step 2: Run the characterization tests**

Run:

```bash
swift test --filter AudioRingBufferTests
```

Expected: PASS with 3 tests. If a test fails, stop and diagnose the existing real-time invariant before changing production code.

- [x] **Step 3: Run the complete suite**

Run:

```bash
swift test
```

Expected: PASS with 20 total tests.

- [x] **Step 4: Commit the behavior lock**

```bash
git add Tests/SoundMixTests/AudioRingBufferTests.swift
git commit -m 'Lock the ring-buffer real-time invariants' -m $'Constraint: Existing producer and consumer callbacks depend on one-frame interpolation headroom\nConfidence: high\nScope-risk: narrow\nDirective: Update these tests before changing cursor or overflow semantics\nTested: swift test --filter AudioRingBufferTests; swift test'
```

---

### Task 6: Surface fail-open engine errors without blocking audio recovery

**Files:**
- Modify: `Sources/SoundMix/Audio/VolumeEngine.swift:27-35,69-75,227-245`
- Modify: `Sources/SoundMix/MixerModel.swift`
- Modify: `Sources/SoundMix/SoundPanelView.swift:8-52`
- Modify: `Tests/SoundMixTests/MixerModelTests.swift`

- [x] **Step 1: Extend the fake engine and write a failing presentation test**

Add to `FakeVolumeEngine` in `MixerModelTests.swift`:

```swift
var onSessionFailure: ((String) -> Void)?

func fail(with message: String) {
    onSessionFailure?(message)
}
```

Add this test:

```swift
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
```

- [x] **Step 2: Run the test and confirm the failure callback/UI state is missing**

Run:

```bash
swift test --filter MixerModelTests/testEngineFailureIsPresentedAndDismissible
```

Expected: FAIL to compile because `onSessionFailure`, `engineErrorMessage`, and `dismissEngineError()` do not exist.

- [x] **Step 3: Add the engine failure callback and invoke it after fail-open cleanup**

Add to `VolumeControlling` and `VolumeEngine`:

```swift
var onSessionFailure: ((String) -> Void)? { get set }
```

After the existing logger call in `setGain`'s catch block, call:

```swift
onSessionFailure?("Could not adjust \(bundleID). Its original audio path was restored.")
```

Call the same callback after membership-rebuild and device/wake-rebuild failures. Do not call it until `teardown` or partial-construction cleanup has completed.

- [x] **Step 4: Store and dismiss the non-blocking message in `MixerModel`**

Add:

```swift
@Published private(set) var engineErrorMessage: String?
```

Wire the callback during initialization:

```swift
resolvedEngine.onSessionFailure = { [weak self] message in
    self?.engineErrorMessage = message
}
```

Add:

```swift
func dismissEngineError() {
    engineErrorMessage = nil
}
```

- [x] **Step 5: Render a dismissible error banner**

Immediately after the permission hint in `SoundPanelView.body`, add:

```swift
if let message = model.engineErrorMessage {
    HStack(alignment: .top, spacing: 8) {
        Label(message, systemImage: "waveform.badge.exclamationmark")
            .font(.caption)
            .foregroundStyle(.red)
        Spacer(minLength: 4)
        Button {
            model.dismissEngineError()
        } label: {
            Image(systemName: "xmark")
        }
        .buttonStyle(.plain)
        .help("Dismiss")
    }
    .padding(8)
    .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
}
```

- [x] **Step 6: Run model, full, and release checks**

Run:

```bash
swift test --filter MixerModelTests
swift test
swift build -c release --arch arm64 --arch x86_64
```

Expected: all commands PASS with 21 total tests.

- [x] **Step 7: Commit with Lore trailers**

```bash
git add Sources/SoundMix/Audio/VolumeEngine.swift Sources/SoundMix/MixerModel.swift Sources/SoundMix/SoundPanelView.swift Tests/SoundMixTests/MixerModelTests.swift
git commit -m 'Explain audio recovery when a session fails' -m $'Constraint: Error reporting must happen after the tapped source is restored\nRejected: Modal alerts | they interrupt a menu-bar audio control and do not aid recovery\nConfidence: high\nScope-risk: narrow\nDirective: Never surface an error instead of performing teardown\nTested: MixerModelTests; swift test; universal release build'
```

---

### Task 7: Build a versioned universal app and generate a local Homebrew Cask

**Files:**
- Modify: `build.sh:1-22`
- Modify: `.gitignore:1-5`
- Create: `scripts/package-release.sh`
- Create: `Tests/Packaging/package_release_test.sh`
- Create: `Tests/Packaging/local_cask_install_test.sh`

- [x] **Step 1: Write the failing packaging test**

Create executable `Tests/Packaging/package_release_test.sh`:

```bash
#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FAKE_APP="$TMP/SoundMix.app"
mkdir -p "$FAKE_APP/Contents/MacOS"
printf 'fake-binary' > "$FAKE_APP/Contents/MacOS/SoundMix"
printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
    '<plist version="1.0"><dict><key>CFBundleName</key><string>SoundMix</string></dict></plist>' \
    > "$FAKE_APP/Contents/Info.plist"

DIST_DIR="$TMP/dist" "$ROOT/scripts/package-release.sh" 0.1.0 "$FAKE_APP"

test -f "$TMP/dist/SoundMix-0.1.0.zip"
test -f "$TMP/dist/SoundMix-0.1.0.zip.sha256"
test -f "$TMP/dist/Casks/soundmix.rb"
(cd "$TMP/dist" && shasum -a 256 -c SoundMix-0.1.0.zip.sha256)
grep -F 'version "0.1.0"' "$TMP/dist/Casks/soundmix.rb"
grep -F 'app "SoundMix.app"' "$TMP/dist/Casks/soundmix.rb"
grep -F 'url "file://' "$TMP/dist/Casks/soundmix.rb"
grep -F '#{version}' "$TMP/dist/Casks/soundmix.rb"

cp "$TMP/dist/SoundMix-0.1.0.zip" "$TMP/first.zip"
DIST_DIR="$TMP/dist" "$ROOT/scripts/package-release.sh" 0.1.0 "$FAKE_APP"
cmp "$TMP/first.zip" "$TMP/dist/SoundMix-0.1.0.zip"

grep -F 'desc "Per-application volume and mute controls"' "$TMP/dist/Casks/soundmix.rb"
grep -F 'depends_on macos: :sonoma' "$TMP/dist/Casks/soundmix.rb"
```

- [x] **Step 2: Run the packaging test and universal-app assertion**

Run:

```bash
bash Tests/Packaging/package_release_test.sh
./build.sh
lipo -archs build/SoundMix.app/Contents/MacOS/SoundMix | rg 'arm64.*x86_64|x86_64.*arm64'
```

Expected: the packaging test FAILS because `scripts/package-release.sh` is absent, and the architecture assertion FAILS because the current `build.sh` copies the native-only binary.

- [x] **Step 3: Replace `build.sh` with a universal, versioned bundle build**

Use:

```bash
#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
APP="build/SoundMix.app"
BINARY=".build/apple/Products/Release/SoundMix"

swift build -c release --arch arm64 --arch x86_64

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/SoundMix"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"

codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
plutil -lint "$APP/Contents/Info.plist"
lipo -archs "$APP/Contents/MacOS/SoundMix"

echo "Built $APP ($VERSION, build $BUILD_NUMBER)"
echo "Run with: open $APP"
```

- [x] **Step 4: Implement release archive, checksum, and Cask generation**

Create executable `scripts/package-release.sh`:

```bash
#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?usage: package-release.sh VERSION [APP_PATH]}"
APP_PATH="${2:-$ROOT/build/SoundMix.app}"
DIST_DIR="${DIST_DIR:-$ROOT/dist}"
ARCHIVE_NAME="SoundMix-$VERSION.zip"
ARCHIVE="$DIST_DIR/$ARCHIVE_NAME"
CASK_DIR="$DIST_DIR/Casks"
CASK="$CASK_DIR/soundmix.rb"
HOMEPAGE="${SOUNDMIX_HOMEPAGE:-https://github.com/janek-moon/soundmix}"

test -d "$APP_PATH"
mkdir -p "$DIST_DIR" "$CASK_DIR"
rm -f "$ARCHIVE" "$ARCHIVE.sha256"
(cd "$(dirname "$APP_PATH")" && zip -rqX "$ARCHIVE" "$(basename "$APP_PATH")")

SHA256="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
printf '%s  %s\n' "$SHA256" "$ARCHIVE_NAME" > "$ARCHIVE.sha256"

if [[ -n "${SOUNDMIX_RELEASE_URL:-}" ]]; then
    RELEASE_URL="$SOUNDMIX_RELEASE_URL"
else
    RELEASE_URL="file://$DIST_DIR/SoundMix-#{version}.zip"
fi

printf '%s\n' \
    'cask "soundmix" do' \
    "  version \"$VERSION\"" \
    "  sha256 \"$SHA256\"" \
    '' \
    "  url \"$RELEASE_URL\"" \
    '  name "SoundMix"' \
    '  desc "Per-application volume and mute controls"' \
    "  homepage \"$HOMEPAGE\"" \
    '' \
    '  depends_on macos: :sonoma' \
    '' \
    '  app "SoundMix.app"' \
    '' \
    '  caveats "Requires macOS 14.4 or later. This MVP is ad-hoc signed."' \
    'end' \
    > "$CASK"

echo "Created $ARCHIVE"
echo "Created $ARCHIVE.sha256"
echo "Created $CASK"
```

- [x] **Step 5: Ignore generated artifacts and make scripts executable**

Append to `.gitignore`:

```gitignore
dist/
.homebrew-cache/
.homebrew-tmp/
```

Run:

```bash
chmod +x scripts/package-release.sh Tests/Packaging/package_release_test.sh Tests/Packaging/local_cask_install_test.sh
```

- [x] **Step 6: Run packaging and bundle verification**

Run:

```bash
bash Tests/Packaging/package_release_test.sh
VERSION=0.1.0 BUILD_NUMBER=1 ./build.sh
./scripts/package-release.sh 0.1.0
codesign --verify --deep --strict --verbose=2 build/SoundMix.app
plutil -lint build/SoundMix.app/Contents/Info.plist
lipo -archs build/SoundMix.app/Contents/MacOS/SoundMix
mkdir -p .homebrew-cache .homebrew-tmp
HOMEBREW_CACHE="$PWD/.homebrew-cache" HOMEBREW_TEMP="$PWD/.homebrew-tmp" brew style dist/Casks/soundmix.rb
```

Expected: package test PASS; app signature and plist PASS; `lipo` reports both `arm64` and `x86_64`; Cask style PASS.

- [x] **Step 7: Add and run an isolated local-tap lifecycle test**

Create executable `Tests/Packaging/local_cask_install_test.sh`. It uses a unique temporary tap and `--appdir`, so it never replaces an existing `/Applications/SoundMix.app`:

```bash
#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TEST_ROOT="$(mktemp -d)"
APP_DIR="$TEST_ROOT/Applications"
UPGRADE_DIST="$TEST_ROOT/upgrade-dist"
TEST_TAP="soundmix-mvp-test/local-$$"
CASK_TOKEN="$TEST_TAP/soundmix"

cleanup() {
    brew uninstall --cask "$CASK_TOKEN" >/dev/null 2>&1 || true
    brew untap "$TEST_TAP" >/dev/null 2>&1 || true
    rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

test -f "$ROOT/dist/Casks/soundmix.rb"
mkdir -p "$APP_DIR"
brew tap-new --no-git "$TEST_TAP"
TAP_ROOT="$(brew --repository "$TEST_TAP")"
mkdir -p "$TAP_ROOT/Casks"
cp "$ROOT/dist/Casks/soundmix.rb" "$TAP_ROOT/Casks/soundmix.rb"

brew audit --cask --strict "$CASK_TOKEN"
brew install --cask --require-sha --appdir="$APP_DIR" "$CASK_TOKEN"
test -d "$APP_DIR/SoundMix.app"

DIST_DIR="$UPGRADE_DIST" "$ROOT/scripts/package-release.sh" 0.1.1 "$ROOT/build/SoundMix.app"
cp "$UPGRADE_DIST/Casks/soundmix.rb" "$TAP_ROOT/Casks/soundmix.rb"
brew upgrade --cask --require-sha --appdir="$APP_DIR" "$CASK_TOKEN"
brew reinstall --cask --require-sha --appdir="$APP_DIR" "$CASK_TOKEN"
test -d "$APP_DIR/SoundMix.app"

brew uninstall --cask "$CASK_TOKEN"
test ! -e "$APP_DIR/SoundMix.app"
brew untap "$TEST_TAP"
trap - EXIT
rm -rf "$TEST_ROOT"
```

This test writes to Homebrew's tap and Caskroom locations, so request the normal external-write approval before running:

```bash
HOMEBREW_CACHE="$PWD/.homebrew-cache" HOMEBREW_TEMP="$PWD/.homebrew-tmp" \
    bash Tests/Packaging/local_cask_install_test.sh
```

Expected: strict audit, install, local version upgrade, reinstall, uninstall, and tap cleanup all succeed without touching `/Applications`. Do not publish a GitHub tap or release until valid GitHub authentication and explicit external-publication authority are available.

- [x] **Step 8: Commit with Lore trailers**

```bash
git add .gitignore build.sh scripts/package-release.sh Tests/Packaging/package_release_test.sh Tests/Packaging/local_cask_install_test.sh
git commit -m 'Make the MVP installable as one universal app' -m $'Constraint: Initial distribution uses a private Cask and ad-hoc signature\nRejected: Architecture-specific archives | SwiftPM already produces one verified universal binary\nConfidence: high\nScope-risk: moderate\nDirective: Regenerate the checksum and Cask for every release artifact\nTested: deterministic packaging test; universal build; codesign; plutil; brew style/audit; isolated Cask install/upgrade/reinstall/uninstall'
```

---

### Task 8: Align documentation and third-party notices with the delivered MVP

**Files:**
- Modify: `README.md`
- Modify: `build.sh`
- Create: `THIRD_PARTY_NOTICES.md`

- [x] **Step 1: Update README build, install, privacy, and limitations**

Merge these exact user-facing facts into the current README. Preserve the user-authored usage instructions, source-coverage table, Core Audio explanation, and credits already present at baseline `ca95941`:

````markdown
## 빌드 및 설치

```bash
./build.sh
open build/SoundMix.app

./scripts/package-release.sh 0.1.0
```

`build/SoundMix.app`은 arm64와 x86_64를 모두 포함한다. 로컬 Homebrew tap에서는 생성된 `dist/Casks/soundmix.rb`를 설치할 수 있다. 원격 `brew install --cask janek-moon/soundmix/soundmix` 배포는 GitHub Release와 인증된 `janek-moon/homebrew-soundmix` 저장소를 만든 뒤 활성화한다.

앱 번들 ID별 음량과 음소거 설정은 `UserDefaults`에 저장되며, 앱 또는 SoundMix를 다시 실행하면 복원된다.

## 개인정보 보호

SoundMix는 시스템 오디오 녹음 권한을 사용하지만 오디오를 파일로 저장하거나 분석·전송하지 않는다. 캡처된 PCM은 메모리의 제한된 링버퍼를 거쳐 현재 출력 장치로 즉시 재생된다.

## MVP 제한

- macOS 14.4 이상이 필요하다.
- 최초 조절 시 시스템 오디오 녹음 권한이 필요하다.
- ad-hoc 서명 빌드는 Gatekeeper 경고 또는 TCC 재승인을 요구할 수 있다.
- 출력 장치 변경과 절전 복귀 시 활성 세션을 재구성하므로 짧은 끊김이 발생할 수 있다.
- 브라우저의 렌더러·헬퍼는 하나의 앱 행으로 묶인다.
- 100% 초과 증폭, EQ, 앱별 출력 장치 선택은 제공하지 않는다.
````

Remove the obsolete statement that volume resets on relaunch.

- [x] **Step 2: Add exact third-party notices**

Create `THIRD_PARTY_NOTICES.md`:

```markdown
# Third-Party Notices

## Fabar

Portions of SoundMix's Core Audio engine and application monitor are adapted from [Fabar](https://github.com/gigaptera/fabar).

Copyright (c) 2024-2026 Gigaptera.

Fabar is distributed under the MIT License. The applicable MIT terms are reproduced in this repository's `LICENSE` file.

## AudioCap

SoundMix's process-tap setup follows patterns documented by [AudioCap](https://github.com/insidegui/AudioCap).

Copyright (c) 2024 Guilherme Rambo

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

- Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
- Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

- [x] **Step 3: Embed license and third-party notices in the app bundle**

After the existing `LICENSE.txt` copy in `build.sh`, add:

```bash
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"
```

The release ZIP contains the app bundle, so this places both required notices inside every binary artifact.

- [x] **Step 4: Verify documentation and bundle-resource consistency**

Run:

```bash
rg -n '14\.4|Homebrew|ad-hoc|UserDefaults|AudioCap|Fabar' README.md THIRD_PARTY_NOTICES.md docs/superpowers/specs/2026-07-10-soundmix-mvp-design.md
rg -n '영속화 미구현|볼륨은 앱 재시작 시 초기화' README.md
VERSION=0.1.0 BUILD_NUMBER=1 ./build.sh
test -f build/SoundMix.app/Contents/Resources/LICENSE.txt
test -f build/SoundMix.app/Contents/Resources/THIRD_PARTY_NOTICES.md
```

Expected: the first command finds every required topic; the obsolete-copy search returns no matches; the universal app rebuild succeeds with both notices embedded.

- [x] **Step 5: Commit with Lore trailers**

```bash
git add README.md THIRD_PARTY_NOTICES.md build.sh
git commit -m 'Set honest expectations for installing and using SoundMix' -m $'Constraint: The first Cask is ad-hoc signed and locally distributed\nRejected: Hiding Gatekeeper and TCC caveats | users need accurate installation expectations\nConfidence: high\nScope-risk: narrow\nDirective: Keep third-party notices with every binary distribution\nTested: documentation consistency scans; universal app contains both license resources'
```

---

### Task 9: Run full verification and manual audio smoke tests

**Files:**
- Verify: all tracked source, test, script, bundle, and Cask files
- Modify only if a verification failure identifies a concrete defect

- [x] **Step 1: Run all automated tests and builds from a clean checkout state**

Run:

```bash
swift test -Xswiftc -warnings-as-errors
swift build -c release --arch arm64 --arch x86_64 -Xswiftc -warnings-as-errors
VERSION=0.1.0 BUILD_NUMBER=1 ./build.sh
bash Tests/Packaging/package_release_test.sh
./scripts/package-release.sh 0.1.0
mkdir -p .homebrew-cache .homebrew-tmp
HOMEBREW_CACHE="$PWD/.homebrew-cache" HOMEBREW_TEMP="$PWD/.homebrew-tmp" \
    brew style dist/Casks/soundmix.rb
```

Expected: every command exits 0.

- [x] **Step 2: Validate the produced app and archive**

Run:

```bash
codesign --verify --deep --strict --verbose=2 build/SoundMix.app
plutil -lint build/SoundMix.app/Contents/Info.plist
lipo -archs build/SoundMix.app/Contents/MacOS/SoundMix
(cd dist && shasum -a 256 -c SoundMix-0.1.0.zip.sha256)
RELEASE_CHECK="$(mktemp -d)"
trap 'rm -rf "$RELEASE_CHECK"' EXIT
ditto -x -k dist/SoundMix-0.1.0.zip "$RELEASE_CHECK"
test -d "$RELEASE_CHECK/SoundMix.app"
test -f "$RELEASE_CHECK/SoundMix.app/Contents/Resources/LICENSE.txt"
test -f "$RELEASE_CHECK/SoundMix.app/Contents/Resources/THIRD_PARTY_NOTICES.md"
rm -rf "$RELEASE_CHECK"
trap - EXIT
```

Expected: signature and plist PASS, both architectures are present, checksum PASS, and the archive extracts to one app bundle containing both license resources.

- [ ] **Step 3: Launch and verify fail-open behavior** *(manual — left for the human operator; see Execution Notes)*

Run:

```bash
open build/SoundMix.app
```

Then verify on the local Mac:

1. Play audio in Music and a browser simultaneously.
2. Confirm both applications appear as separate rows.
3. Move Music to 40%; confirm the browser remains unchanged.
4. Mute/unmute the browser; confirm Music remains audible.
5. Return Music to 100%; confirm no second native/tap path switch occurs.
6. Quit the browser while muted; confirm its session disappears without affecting Music.
7. Quit and then force-quit SoundMix while Music is attenuated; confirm Music immediately returns to native volume in both cases.
8. Relaunch SoundMix; confirm stored volume and mute settings are shown and reapplied when each app becomes available.
9. Switch among built-in and each available USB, Bluetooth, or multi-output device; confirm either session recovery or an error banner with native audio restored.
10. Sleep and wake with a session active; confirm the session rebuilds or fails open with a visible error.
11. Deny permission on a fresh TCC state when practical; confirm the source remains audible and the Privacy & Security action appears. Grant permission and confirm the next adjustment succeeds.

- [x] **Step 4: Verify Homebrew install lifecycle**

Run the isolated lifecycle test from Task 7 again against the final archive:

```bash
HOMEBREW_CACHE="$PWD/.homebrew-cache" HOMEBREW_TEMP="$PWD/.homebrew-tmp" \
    bash Tests/Packaging/local_cask_install_test.sh
```

Expected: strict audit, install, upgrade, reinstall, uninstall, and tap cleanup succeed. Gatekeeper/TCC warnings may appear when launching the ad-hoc-signed app outside this isolated lifecycle check; record them as the documented limitation, not as a silent test pass.

- [x] **Step 5: Confirm repository completion state**

Run:

```bash
git status --short
git log --oneline --decorate -10
```

Expected: no unintended tracked changes; each task has a focused Lore commit. If verification required a fix, commit that fix with a reason, exact validation, and any remaining untested device class in Lore trailers.

## Execution Notes (2026-07-10)

- Executed on `master`, commits `8db79e6..e3417ed`, on top of baseline `b30b18d` (+ README commit `ca95941`). Plan revisions, packaging/bundle assets (`package_release_test.sh` hardening, `local_cask_install_test.sh`, `build_bundle_test.sh`, `build.sh` notice embedding, cask `#{version}` url), and explicit render-readiness coverage were contributed live by the planning session and folded into focused commits.
- **Plan gap filled:** Task 3's tests reference `SessionMembershipPlanner` and `AudioProcessCataloging`, which no implementation step defined. Both live in `Sources/SoundMix/BundleIDMatcher.swift` following the API the tests specify; `VolumeEngine.reconcile()` consumes the planner through a live `SystemAudioProcessCatalog`.
- **Archive format deviation:** `ditto -c -k` embeds access times, so repeated runs produced different bytes and failed the determinism check; switched to `zip -rqX`.
- **Cask style:** `brew style` autocorrect requires `depends_on macos: :sonoma` (symbol form) and a platform-free `desc`; empirically verified on macOS 26 that the symbol form still allows newer macOS installs.
- **Extra fix beyond plan scope:** duplicate rows for multiple instances of the same app (user-reported) collapsed to one row in `AppAudioMonitor` (commit `6f208dd`).
- **Task 9 Step 3 (manual audio matrix) remains for the human operator** — automated coverage ends at unit (21 green, warnings-as-errors), packaging (determinism + brew style), bundle-content, signature (`--deep --strict`), universal-arch, checksum, isolated cask lifecycle (audit --strict / install --require-sha / upgrade / reinstall / uninstall / untap), and a 3-second launch smoke test.

## Stop Condition

Stop when automated tests/build/package checks pass, the app demonstrates independent volume and mute for two real sources, failure/quit paths restore native audio, settings survive relaunch, and the isolated local Homebrew Cask completes audit/install/upgrade/reinstall/uninstall. Remote GitHub publication, Developer ID signing, and notarization remain explicitly outside this plan until credentials and external-publication authority are available.
