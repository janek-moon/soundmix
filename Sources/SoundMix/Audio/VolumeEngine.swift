// Adapted from Fabar (https://github.com/gigaptera/fabar), MIT License,
// Copyright (c) 2024-2026 Gigaptera.
import AppKit
import CoreAudio
import Foundation
import OSLog

/// Narrow engine surface the mixer model depends on, faked in unit tests so
/// model logic is testable without constructing Core Audio objects.
@MainActor
protocol VolumeControlling: AnyObject {
    var onTapCreationFailed: (() -> Void)? { get set }
    var onTapCreationSucceeded: (() -> Void)? { get set }
    var onSessionFailure: ((String) -> Void)? { get set }
    func setGain(_ gain: Float, for bundleID: String)
    func reconcile()
}

/// Applies per-app gain only when an app differs from the native 100% path.
/// An app left at 100% (and never attenuated) is never tapped, so it stays on
/// the native audio path untouched.
@MainActor
final class VolumeEngine: VolumeControlling {
    private final class Session {
        let tap: ProcessTap
        let reader: TapReader
        let output: HALOutputUnit
        var gain: Float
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
    }

    /// Invoked when a process tap could not be created. The overwhelmingly
    /// common cause is the user having denied the audio-recording permission,
    /// so the UI uses this to surface a permission hint.
    var onTapCreationFailed: (() -> Void)?

    /// Invoked when a process tap is created successfully, so the UI can clear
    /// a previously shown permission hint once access is granted.
    var onTapCreationSucceeded: (() -> Void)?

    /// Invoked after a session failed AND fail-open cleanup completed — the
    /// tapped source is already back on its native path when this fires. The
    /// UI shows the message as a non-blocking, dismissible banner.
    var onSessionFailure: ((String) -> Void)?

    private let catalog: any AudioProcessCataloging = SystemAudioProcessCatalog()
    private var sessions: [String: Session] = [:]
    private var rebuildTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var terminationObserver: NSObjectProtocol?
    private let logger = Logger(subsystem: "dev.eunho.soundmix", category: "audio")

    init() {
        destroyOrphanedAggregateDevices()
        observeOutputDeviceChanges()
        observeWake()
        observeTermination()
    }

    /// Sets the effective gain (mute folded in by the caller: muted == 0) for
    /// one app, creating a tap session on first attenuation.
    func setGain(_ gain: Float, for bundleID: String) {
        // Once a session exists it is kept alive for the app's lifetime, even at
        // 100% (gain 1.0 is a transparent pass-through). This way the only
        // switch transient the user ever hears is the first attenuation: after
        // that, re-crossing 100% and any further change is a plain gain ramp on
        // an already-running tap.
        if let session = sessions[bundleID] {
            session.output.setGain(gain)
            session.gain = gain
            return
        }

        // Never attenuated yet and currently at neutral: leave it on the native
        // path rather than spinning up a tap that would do nothing.
        if abs(gain - 1.0) < 0.001 {
            return
        }

        let currentIDs = BundleIDMatcher.objectIDs(for: bundleID, in: catalog.bundleIDsByObjectID())
        guard !currentIDs.isEmpty else {
            logger.info("No audio process for \(bundleID, privacy: .public)")
            return
        }
        do {
            try startSession(for: bundleID, gain: gain, processObjectIDs: currentIDs)
        } catch {
            logger.error(
                "Tap failed for \(bundleID, privacy: .public): \(String(describing: error))"
            )
            onSessionFailure?("Could not adjust \(bundleID). Its original audio path was restored.")
        }
    }

    /// Reconciles sessions against the live HAL process list: releases
    /// sessions whose app has quit, and rebuilds sessions whose helper
    /// membership changed so audio from newly spawned helpers (e.g. browser
    /// renderers) stays under the app's volume instead of playing untapped.
    func reconcile() {
        let planner = SessionMembershipPlanner(catalog: catalog)
        for bundleID in Array(sessions.keys) {
            guard let session = sessions[bundleID] else { continue }
            switch planner.decision(for: bundleID, previous: session.processObjectIDs) {
            case .keep:
                continue
            case .teardown:
                teardown(bundleID)
            case .rebuild(let currentIDs):
                let gain = session.gain
                teardown(bundleID)
                do {
                    try startSession(for: bundleID, gain: gain, processObjectIDs: currentIDs)
                } catch {
                    logger.error(
                        "Membership rebuild failed for \(bundleID, privacy: .public): \(String(describing: error))"
                    )
                    onSessionFailure?(
                        "Could not adjust \(bundleID). Its original audio path was restored."
                    )
                }
            }
        }
    }

    private func startSession(
        for bundleID: String,
        gain: Float,
        processObjectIDs: Set<AudioObjectID>
    ) throws {
        // For browsers this taps *all* tabs + renderers + helpers as one
        // session; per-tab volume is out of scope.
        let tap: ProcessTap
        do {
            tap = try ProcessTap(processObjectIDs: Array(processObjectIDs))
        } catch {
            onTapCreationFailed?()
            throw error
        }
        var reader: TapReader?
        var output: HALOutputUnit?
        do {
            // Always route to the current system default output device. The
            // device is driven by its own HAL output unit (not nested in an
            // aggregate), so USB / Thunderbolt / Multi-Output devices work.
            let deviceID = try AudioObjectID.defaultOutputDevice()
            let ring = AudioRingBuffer()
            let newReader = try TapReader(tap: tap, ring: ring)
            reader = newReader
            let newOutput = try HALOutputUnit(
                deviceID: deviceID, ring: ring, tapSampleRate: newReader.sampleRate, gain: gain
            )
            output = newOutput
            try newReader.start()
            try newOutput.start()
            sessions[bundleID] = Session(
                tap: tap,
                reader: newReader,
                output: newOutput,
                gain: gain,
                processObjectIDs: processObjectIDs
            )
            onTapCreationSucceeded?()
        } catch {
            // Tear down partially constructed pieces in reverse order: the
            // aggregate IOProc must be stopped before the ring buffer is
            // released — a started reader writing into a freed ring is a
            // use-after-free on the realtime thread.
            output?.stop()
            reader?.stop()
            tap.destroy()
            throw error
        }
    }

    private func teardown(_ bundleID: String) {
        guard let session = sessions.removeValue(forKey: bundleID) else { return }
        session.output.stop()
        session.reader.stop()
        session.tap.destroy()
    }

    /// Releases every tap so tapped apps are un-muted cleanly on app quit,
    /// rather than relying on the OS reclaiming the taps after the process
    /// exits.
    private func teardownAll() {
        for bundleID in Array(sessions.keys) {
            teardown(bundleID)
        }
    }

    private func observeTermination() {
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            // willTerminate is delivered synchronously on the main thread;
            // tear down inline so it completes before the process exits.
            MainActor.assumeIsolated {
                self?.teardownAll()
            }
        }
    }

    private func destroyOrphanedAggregateDevices() {
        guard let devices = try? AudioObjectID.allDevices() else { return }
        var count = 0
        for device in devices where device.name == TapReader.deviceName {
            if AudioHardwareDestroyAggregateDevice(device) == noErr {
                count += 1
            }
        }
        if count > 0 {
            logger.info("Cleaned up \(count) orphaned aggregate device(s)")
        }
    }

    // MARK: - Output device / wake recovery

    private func observeOutputDeviceChanges() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        // CoreAudio invokes the listener on an arbitrary HAL thread; pin
        // delivery to the main queue so this MainActor-isolated closure does not
        // trip the Swift runtime's executor-isolation check (which traps).
        AudioObjectAddPropertyListenerBlock(.system, &address, .main) { [weak self] _, _ in
            Task { @MainActor in self?.scheduleRebuild() }
        }
    }

    private func observeWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleRebuild() }
        }
    }

    /// Coalesces rapid device/wake events into a single rebuild.
    private func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.rebuildAll()
        }
    }

    /// Recreates every active tap against the current output device. Used after
    /// the default output device changes or the machine wakes from sleep,
    /// where existing taps and aggregate devices may be stale.
    private func rebuildAll() {
        let gains = sessions.mapValues { $0.gain }
        guard !gains.isEmpty else { return }

        for bundleID in gains.keys {
            teardown(bundleID)
        }
        // Recreate every session, including those held at neutral, so the
        // keep-alive guarantee survives an output-device change. Membership is
        // recomputed because helpers may have changed while the device did.
        let mapped = catalog.bundleIDsByObjectID()
        for (bundleID, gain) in gains {
            let currentIDs = BundleIDMatcher.objectIDs(for: bundleID, in: mapped)
            guard !currentIDs.isEmpty else { continue }
            do {
                try startSession(for: bundleID, gain: gain, processObjectIDs: currentIDs)
            } catch {
                logger.error(
                    "Rebuild failed for \(bundleID, privacy: .public): \(String(describing: error))"
                )
                onSessionFailure?(
                    "Could not adjust \(bundleID). Its original audio path was restored."
                )
            }
        }
        logger.info("Rebuilt \(gains.count) tap session(s)")
    }
}
