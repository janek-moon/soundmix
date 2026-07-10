import AppKit
import Foundation
import SwiftUI

/// UI-facing state for the mixer panel: the list of audio apps plus each app's
/// volume/mute, wired to the tap engine underneath.
@MainActor
final class MixerModel: ObservableObject {
    @Published private(set) var apps: [DetectedAudioApp] = []
    @Published private(set) var volumes: [String: Double] = [:]
    @Published private(set) var mutedApps: Set<String> = []
    @Published var showPermissionHint = false

    private let engine = VolumeEngine()
    private let monitor = AppAudioMonitor()

    init() {
        engine.onTapCreationFailed = { [weak self] in
            self?.showPermissionHint = true
        }
        engine.onTapCreationSucceeded = { [weak self] in
            self?.showPermissionHint = false
        }
        monitor.onChange = { [weak self] detected in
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
        monitor.start()
    }

    func volume(for bundleID: String) -> Double {
        volumes[bundleID] ?? 1.0
    }

    func isMuted(_ bundleID: String) -> Bool {
        mutedApps.contains(bundleID)
    }

    func setVolume(_ volume: Double, for bundleID: String) {
        volumes[bundleID] = min(max(volume, 0), 1)
        applyGain(for: bundleID)
    }

    func toggleMute(_ bundleID: String) {
        if mutedApps.contains(bundleID) {
            mutedApps.remove(bundleID)
        } else {
            mutedApps.insert(bundleID)
        }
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
