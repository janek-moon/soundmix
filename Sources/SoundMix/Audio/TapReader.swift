// Adapted from Fabar (https://github.com/gigaptera/fabar), MIT License,
// Copyright (c) 2024-2026 Gigaptera.
import CoreAudio
import Foundation

/// Reads a process tap's audio into a ring buffer using a *tap-only* private
/// aggregate device. The output device is **not** nested as a sub-device, so
/// external interfaces (USB, Thunderbolt), Multi-Output and aggregate devices
/// are never reconfigured — that nesting is what produces distortion.
/// Playback is handled separately by `HALOutputUnit`.
final class TapReader {
    static let deviceName = ".SoundMix-TapReader"

    private let aggregateID: AudioObjectID
    private var ioProcID: AudioDeviceIOProcID?
    private let ring: AudioRingBuffer
    private var running = false
    private var stopped = false

    /// Sample rate of the tapped stereo stream.
    let sampleRate: Double

    /// Scratch interleaved-stereo buffer the IOProc fills before publishing to
    /// the ring, so the hot path never allocates.
    private let scratch: UnsafeMutablePointer<Float>
    private let scratchCapacityFrames = 8192

    init(tap: ProcessTap, ring: AudioRingBuffer) throws {
        self.ring = ring
        self.scratch = .allocate(capacity: scratchCapacityFrames * 2)

        var tapFormat = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(tap.tapID, &formatAddress, 0, nil, &formatSize, &tapFormat)
        self.sampleRate = tapFormat.mSampleRate > 0 ? tapFormat.mSampleRate : 48_000

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: Self.deviceName,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tap.uuid.uuidString,
                ]
            ],
        ]

        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
        guard status == noErr, aggregateID != kAudioObjectUnknown else {
            scratch.deallocate()
            throw CoreAudioError.osStatus(status)
        }
        self.aggregateID = aggregateID

        let storage = ring.storage
        let indices = ring.indices
        let mask = ring.mask
        let capacity = ring.capacityFrames
        let scratch = self.scratch
        let scratchCap = scratchCapacityFrames

        var procID: AudioDeviceIOProcID?
        let block: AudioDeviceIOBlock = { _, inInputData, _, _, _ in
            guard let layout = BufferLayout(UnsafeMutableAudioBufferListPointer(
                UnsafeMutablePointer(mutating: inInputData)
            )) else { return }

            let frames = min(layout.frameCount, scratchCap)
            guard frames > 0 else { return }

            for frame in 0..<frames {
                scratch[frame * 2] = layout.read(frame: frame, channel: 0)
                scratch[frame * 2 + 1] = layout.read(frame: frame, channel: layout.channelCount > 1 ? 1 : 0)
            }
            ringWrite(storage: storage, indices: indices, mask: mask,
                      capacityFrames: capacity, src: scratch, count: frames)
        }
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil, block)
        guard procStatus == noErr, let procID else {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            scratch.deallocate()
            throw CoreAudioError.osStatus(procStatus)
        }
        self.ioProcID = procID
    }

    func start() throws {
        guard !running, let ioProcID else { return }
        let status = AudioDeviceStart(aggregateID, ioProcID)
        guard status == noErr else { throw CoreAudioError.osStatus(status) }
        running = true
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if let ioProcID {
            if running {
                AudioDeviceStop(aggregateID, ioProcID)
                running = false
            }
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            self.ioProcID = nil
        }
        AudioHardwareDestroyAggregateDevice(aggregateID)
        scratch.deallocate()
    }
}

/// A realtime-safe view over an `AudioBufferList` that resolves a logical
/// (frame, channel) sample regardless of interleaving. Built without allocation
/// so it is safe to construct inside an IO callback.
struct BufferLayout {
    private let list: UnsafeMutableAudioBufferListPointer
    let channelCount: Int
    let frameCount: Int
    private let interleaved: Bool

    init?(_ list: UnsafeMutableAudioBufferListPointer) {
        guard list.count > 0, list[0].mData != nil else { return nil }

        if list.count == 1 {
            let channels = Int(list[0].mNumberChannels)
            guard channels > 0 else { return nil }
            self.channelCount = channels
            self.frameCount = Int(list[0].mDataByteSize) / (MemoryLayout<Float>.size * channels)
            self.interleaved = channels > 1
        } else {
            for index in 0..<list.count where list[index].mData == nil { return nil }
            self.channelCount = list.count
            self.frameCount = Int(list[0].mDataByteSize) / MemoryLayout<Float>.size
            self.interleaved = false
        }
        self.list = list
    }

    @inline(__always)
    func read(frame: Int, channel: Int) -> Float {
        if interleaved {
            return list[0].mData!.assumingMemoryBound(to: Float.self)[frame * channelCount + channel]
        }
        return list[channel].mData!.assumingMemoryBound(to: Float.self)[frame]
    }
}
