import AppKit
import Foundation
import SwiftUI

/// UI-facing state for the mixer panel: the list of audio apps plus each app's
/// volume/mute, restored from and persisted to the injected store, and wired
/// to the tap engine underneath.
@MainActor
final class MixerModel: ObservableObject {
    @Published private(set) var apps: [DetectedAudioApp] = []
    @Published private(set) var volumes: [String: Double]
    @Published private(set) var mutedApps: Set<String>
    @Published var showPermissionHint = false
    @Published private(set) var engineErrorMessage: String?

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
        resolvedEngine.onSessionFailure = { [weak self] message in
            self?.engineErrorMessage = message
        }
        resolvedMonitor.onChange = { [weak self] detected in
            guard let self else { return }
            self.apps = detected
            self.engine.reconcile()
            // Re-apply stored settings so an app that quit and relaunched (or
            // whose session was dropped during a device-change rebuild) gets
            // its tap back. Without this the row keeps showing an attenuation
            // or mute that is no longer enforced.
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

    func dismissEngineError() {
        engineErrorMessage = nil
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
