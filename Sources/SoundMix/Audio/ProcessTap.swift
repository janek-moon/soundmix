// Adapted from Fabar (https://github.com/gigaptera/fabar), MIT License,
// Copyright (c) 2024-2026 Gigaptera.
import CoreAudio
import Foundation

/// Wraps a single Core Audio process tap for one app's audio output.
/// The tap mutes the target process at the hardware while it is being read,
/// so the captured audio can be re-rendered at an adjusted gain.
final class ProcessTap {
    let tapID: AudioObjectID
    let uuid: UUID
    private var destroyed = false

    init(processObjectIDs: [AudioObjectID]) throws {
        let id = UUID()
        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.uuid = id
        description.name = "SoundMix"
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr, tapID != kAudioObjectUnknown else {
            throw CoreAudioError.osStatus(status)
        }
        self.tapID = tapID
        self.uuid = id
    }

    func destroy() {
        guard !destroyed else { return }
        destroyed = true
        AudioHardwareDestroyProcessTap(tapID)
    }
}
