// Adapted from Fabar (https://github.com/gigaptera/fabar), MIT License,
// Copyright (c) 2024-2026 Gigaptera.
import Darwin
import Foundation

/// Lock-free single-producer / single-consumer ring buffer of interleaved
/// stereo `Float` frames. Bridges the tap reader's IOProc (producer) and the
/// HAL output unit's render callback (consumer), which run on separate realtime
/// threads with independent clocks.
///
/// The producer only advances `write`; the consumer only advances `read`. A
/// stale read of the other side's index is always conservative (the producer
/// sees less free space, the consumer sees fewer available frames), so no lock
/// is needed. `OSMemoryBarrier()` orders the data writes before the index
/// publish on the producer side.
///
/// Both hot paths access `storage` / `indices` through the raw pointers exposed
/// here rather than through methods, so the realtime threads never touch Swift
/// reference counting.
final class AudioRingBuffer: @unchecked Sendable {
    let capacityFrames: Int
    let mask: Int

    /// Interleaved stereo: `[L, R, L, R, ...]`, length `capacityFrames * 2`.
    let storage: UnsafeMutablePointer<Float>

    /// `indices[0]` = write cursor, `indices[1]` = read cursor (monotonic frame
    /// counts, masked on access).
    let indices: UnsafeMutablePointer<UInt64>

    init(capacityFrames: Int = 16384) {
        precondition(
            capacityFrames > 0 && (capacityFrames & (capacityFrames - 1)) == 0,
            "capacityFrames must be a power of two"
        )
        self.capacityFrames = capacityFrames
        self.mask = capacityFrames - 1
        self.storage = .allocate(capacity: capacityFrames * 2)
        self.storage.initialize(repeating: 0, count: capacityFrames * 2)
        self.indices = .allocate(capacity: 2)
        self.indices.initialize(repeating: 0, count: 2)
    }

    deinit {
        storage.deallocate()
        indices.deallocate()
    }
}

// MARK: - Realtime helpers (free functions; no ARC, safe inside IO callbacks)

/// Frames currently available to the consumer.
@inline(__always)
func ringFramesAvailable(_ indices: UnsafeMutablePointer<UInt64>) -> Int {
    Int(indices[0] &- indices[1])
}

/// Producer: append `count` interleaved stereo frames from `src`. Drops frames
/// that would overflow the buffer (the consumer is behind) rather than
/// overwriting unread data.
@inline(__always)
func ringWrite(
    storage: UnsafeMutablePointer<Float>,
    indices: UnsafeMutablePointer<UInt64>,
    mask: Int,
    capacityFrames: Int,
    src: UnsafePointer<Float>,
    count: Int
) {
    let write = indices[0]
    let read = indices[1]
    // One frame of headroom: the consumer's Catmull-Rom interpolation reads
    // the slot one frame behind its read cursor as history (p0), so that slot
    // must never be overwritten while it is still readable.
    let free = (capacityFrames - 1) - Int(write &- read)
    let n = min(count, free)
    guard n > 0 else { return }

    for i in 0..<n {
        let frame = Int((write &+ UInt64(i)) & UInt64(mask))
        storage[frame * 2] = src[i * 2]
        storage[frame * 2 + 1] = src[i * 2 + 1]
    }
    OSMemoryBarrier()
    indices[0] = write &+ UInt64(n)
}
