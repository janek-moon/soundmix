// Adapted from Fabar (https://github.com/gigaptera/fabar), MIT License,
// Copyright (c) 2024-2026 Gigaptera.
import AppKit
import CoreAudio
import Foundation

/// An app that currently holds a Core Audio client and can therefore appear in
/// the mixer.
struct DetectedAudioApp: Hashable, Sendable, Identifiable {
    var bundleIdentifier: String
    var name: String
    var isPlaying: Bool

    var id: String { bundleIdentifier }
}

/// Narrow monitor surface the mixer model depends on, faked in unit tests.
@MainActor
protocol AudioAppMonitoring: AnyObject {
    var onChange: (([DetectedAudioApp]) -> Void)? { get set }
    func start()
}

/// Watches the HAL process list plus app launch/termination and reports the
/// set of regular apps that currently hold an audio client, flagged with
/// whether they are producing output right now.
@MainActor
final class AppAudioMonitor: AudioAppMonitoring {
    static let systemSoundsBundleID = "systemsoundserverd"
    static let systemSoundsName = "System Sounds"

    private let workspace = NSWorkspace.shared
    private var timer: Timer?
    private var processListBlock: AudioObjectPropertyListenerBlock?
    private var started = false

    var onChange: (([DetectedAudioApp]) -> Void)?

    func start() {
        guard !started else { return }
        started = true
        let notificationCenter = workspace.notificationCenter
        notificationCenter.addObserver(
            self,
            selector: #selector(refresh),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: workspace
        )
        notificationCenter.addObserver(
            self,
            selector: #selector(refresh),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: workspace
        )
        // Fire immediately when an app opens or closes an audio client (e.g. a
        // YouTube tab starts playing), so it shows up without waiting for the
        // poll below.
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        processListBlock = block
        AudioObjectAddPropertyListenerBlock(.system, &address, .main, block)

        // Fallback poll: catches play/stop state changes that don't alter the
        // process list (an app that already holds an audio client just starting
        // to play). Per-process `isRunningOutput` listeners would react faster
        // but feed back into our own tap/mute activity, so we poll instead and
        // keep the worst-case latency to ~0.5s.
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        refresh()
    }

    @objc private func refresh() {
        let processes = (try? AudioObjectID.audioProcessList()) ?? []

        // Apps that currently have an audio client open — they have room to
        // play sound even if silent right now.
        let openBundleIDs = Set(
            processes.compactMap(\.processBundleID).filter { !$0.isEmpty }
        )
        // Apps currently producing audio output.
        let playingBundleIDs = Set(
            processes
                .filter { $0.isRunningAudioOutput }
                .compactMap(\.processBundleID)
                .filter { !$0.isEmpty }
        )

        var detectedApps = workspace.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> DetectedAudioApp? in
                guard
                    let bundleIdentifier = app.bundleIdentifier,
                    bundleIdentifier != Self.ownBundleID,
                    Self.owns(bundleIdentifier, anyOf: openBundleIDs)
                else {
                    return nil
                }
                return DetectedAudioApp(
                    bundleIdentifier: bundleIdentifier,
                    name: app.localizedName ?? bundleIdentifier,
                    isPlaying: Self.owns(bundleIdentifier, anyOf: playingBundleIDs)
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        if openBundleIDs.contains(Self.systemSoundsBundleID) {
            detectedApps.insert(
                DetectedAudioApp(
                    bundleIdentifier: Self.systemSoundsBundleID,
                    name: Self.systemSoundsName,
                    isPlaying: playingBundleIDs.contains(Self.systemSoundsBundleID)
                ),
                at: 0
            )
        }

        onChange?(detectedApps)
    }

    /// Our own bundle id, excluded from the mixer so SoundMix never lists or
    /// taps itself.
    private static let ownBundleID = Bundle.main.bundleIdentifier

    /// An app owns an audio process if the process belongs to it directly or
    /// is one of its helper processes (e.g. `com.google.Chrome.helper`).
    private static func owns(_ bundleIdentifier: String, anyOf processBundleIDs: Set<String>) -> Bool {
        processBundleIDs.contains {
            $0 == bundleIdentifier || $0.hasPrefix(bundleIdentifier + ".")
        }
    }
}
