// Adapted from Fabar (https://github.com/gigaptera/fabar), MIT License,
// Copyright (c) 2024-2026 Gigaptera.
import AudioToolbox
import CoreAudio
import Foundation
import OSLog

/// Shared realtime state for the AUHAL render callback. Accessed from the
/// callback via an unretained pointer, so it is never touched by ARC on the
/// audio thread.
final class RenderContext: @unchecked Sendable {
    let storage: UnsafeMutablePointer<Float>
    let indices: UnsafeMutablePointer<UInt64>
    let mask: Int

    /// Resample ratio: tapSampleRate / deviceSampleRate (≈ 1). The fractional
    /// read position advances by this each output frame, plus a small drift
    /// correction that keeps the buffer near `targetFill`.
    let nominalRatio: Double
    let targetFill: Int
    let driftKp: Double

    var phase: Double = 0
    /// False until the ring has buffered `targetFill` frames; gates playback so
    /// the cushion can build before the consumer starts draining.
    var primed = false

    // Gain ramp (shared with the main actor, which writes `targetGain`).
    // The render callback reads targetGain without synchronization; a stale read
    // may cause a brief gain discontinuity, but the exponential ramp quickly
    // converges and the transient is inaudible on Apple hardware.
    var targetGain: Float
    var currentGain: Float
    let rampCoefficient: Float

    init(ring: AudioRingBuffer, tapSampleRate: Double, deviceSampleRate: Double, gain: Float) {
        self.storage = ring.storage
        self.indices = ring.indices
        self.mask = ring.mask
        self.nominalRatio = tapSampleRate / deviceSampleRate
        // Keep ~30 ms buffered; correct drift by up to ±0.5% sample rate.
        self.targetFill = max(256, Int(deviceSampleRate * 0.030))
        self.driftKp = 0.005 / Double(max(256, Int(deviceSampleRate * 0.030)))
        self.targetGain = gain
        self.currentGain = gain
        self.rampCoefficient = 1 - exp(-1 / Float(deviceSampleRate * 0.030))
    }
}

/// 4-point Catmull-Rom interpolation. At `t == 0` it returns `p1` exactly, so
/// integer-aligned reads are bit-perfect; for fractional positions it preserves
/// far more high frequency than linear interpolation (no audible dulling).
@inline(__always)
private func catmullRom(_ p0: Float, _ p1: Float, _ p2: Float, _ p3: Float, _ t: Float) -> Float {
    let t2 = t * t
    let t3 = t2 * t
    return 0.5 * (2 * p1
        + (-p0 + p2) * t
        + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
        + (-p0 + 3 * p1 - 3 * p2 + p3) * t3)
}

private let soundMixRenderCallback: AURenderCallback = { inRefCon, _, _, _, inNumberFrames, ioData in
    guard let ioData else { return noErr }
    let ctx = Unmanaged<RenderContext>.fromOpaque(inRefCon).takeUnretainedValue()
    let abl = UnsafeMutableAudioBufferListPointer(ioData)
    let channels = abl.count
    let outFrames = Int(inNumberFrames)

    let indices = ctx.indices
    let storage = ctx.storage
    let mask = ctx.mask
    let available = ringFramesAvailable(indices)
    // Pair the producer's publish barrier: order the index load before the
    // sample loads (arm64 does not order loads after a control dependency, so
    // a frame the index reports as available could otherwise be read before
    // its data stores are visible).
    OSMemoryBarrier()

    // Pre-roll: build the target cushion before playing (and rebuild it after a
    // dropout). The tap delivers audio in bursts; without a cushion the greedy
    // consumer drains the ring to empty every callback and underruns
    // continuously. Output silence until `targetFill` frames are buffered.
    if !ctx.primed {
        if available < ctx.targetFill {
            for ch in 0..<channels {
                let buffer = abl[ch].mData!.assumingMemoryBound(to: Float.self)
                for frame in 0..<outFrames { buffer[frame] = 0 }
            }
            return noErr
        }
        ctx.primed = true
    }

    // Drift correction with a deadband: within a comfortable band around the
    // target fill, run at the exact nominal rate and do not resample. With a
    // matching device rate `increment` is then exactly 1.0, so reads are
    // integer-aligned and playback is bit-perfect; the resampler only engages
    // when the tap and device clocks genuinely drift apart.
    let fillError = Double(available - ctx.targetFill)
    let correction: Double
    if abs(fillError) <= Double(ctx.targetFill) / 2 {
        correction = 1.0
    } else {
        correction = 1.0 + max(-0.005, min(0.005, fillError * ctx.driftKp))
    }
    let increment = ctx.nominalRatio * correction

    let readBase = indices[1]
    var cursor = ctx.phase
    // Integer-align when running at the nominal rate, so a same-rate device is
    // passed through untouched (Catmull-Rom at t == 0 returns the exact sample).
    if increment == 1.0 { cursor = cursor.rounded() }
    var gain = ctx.currentGain
    let targetGain = ctx.targetGain
    let coef = ctx.rampCoefficient

    var frame = 0
    while frame < outFrames {
        let i0 = Int(cursor)
        if i0 + 2 >= available {           // need 4 points; underrun otherwise
            ctx.primed = false             // rebuild the cushion before resuming
            break
        }
        let t = Float(cursor - Double(i0))
        let im1 = Int((readBase &+ UInt64(bitPattern: Int64(i0 - 1))) & UInt64(mask))
        let i0i = Int((readBase &+ UInt64(i0)) & UInt64(mask))
        let ip1 = Int((readBase &+ UInt64(i0 + 1)) & UInt64(mask))
        let ip2 = Int((readBase &+ UInt64(i0 + 2)) & UInt64(mask))
        let l = catmullRom(storage[im1 * 2], storage[i0i * 2], storage[ip1 * 2], storage[ip2 * 2], t)
        let r = catmullRom(storage[im1 * 2 + 1], storage[i0i * 2 + 1], storage[ip1 * 2 + 1], storage[ip2 * 2 + 1], t)

        gain += (targetGain - gain) * coef
        let lg = l * gain
        let rg = r * gain

        if channels == 1 {
            abl[0].mData!.assumingMemoryBound(to: Float.self)[frame] = (lg + rg) * 0.5
        } else {
            for ch in 0..<channels {
                abl[ch].mData!.assumingMemoryBound(to: Float.self)[frame] = (ch % 2 == 0) ? lg : rg
            }
        }
        cursor += increment
        frame += 1
    }

    // Silence any frames we could not fill (startup priming or underrun).
    while frame < outFrames {
        for ch in 0..<channels {
            abl[ch].mData!.assumingMemoryBound(to: Float.self)[frame] = 0
        }
        frame += 1
    }

    // Clamp: with a large resample ratio (tap rate >> device rate) the final
    // `cursor += increment` can overshoot `available`; committing that would
    // move the read cursor past the write cursor and wrap the unsigned
    // availability math on the next callback (fatal trap). The clamped
    // remainder is carried in `phase`.
    let consumed = min(Int(cursor), available)
    if consumed > 0 {
        OSMemoryBarrier()
        indices[1] = readBase &+ UInt64(consumed)
    }
    ctx.phase = cursor - Double(consumed)
    ctx.currentGain = gain
    return noErr
}

/// Plays the tapped audio (read from a ring buffer) to an arbitrary output
/// device at an adjusted gain, using a HAL Output AudioUnit. The device is
/// driven by its own clock and is never nested inside an aggregate, so USB,
/// Thunderbolt, Multi-Output and aggregate devices all work.
final class HALOutputUnit {
    private let unit: AudioUnit
    private let context: RenderContext
    private var running = false
    private var stopped = false
    private let logger = Logger(subsystem: "dev.eunho.soundmix", category: "audio")

    init(deviceID: AudioObjectID, ring: AudioRingBuffer, tapSampleRate: Double, gain: Float) throws {
        let deviceSampleRate = (try? deviceID.readScalar(
            kAudioDevicePropertyNominalSampleRate, default: Float64(48_000)
        )) ?? 48_000
        let channels = max(1, deviceID.outputChannelCount())

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw CoreAudioError.missingValue
        }
        var unitOptional: AudioUnit?
        var status = AudioComponentInstanceNew(component, &unitOptional)
        guard status == noErr, let unit = unitOptional else { throw CoreAudioError.osStatus(status) }
        self.unit = unit

        // Output enabled (bus 0), input disabled (bus 1).
        var enable: UInt32 = 1
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0,
                             &enable, UInt32(MemoryLayout<UInt32>.size))
        var disable: UInt32 = 0
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1,
                             &disable, UInt32(MemoryLayout<UInt32>.size))

        var device = deviceID
        status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                      &device, UInt32(MemoryLayout<AudioObjectID>.size))
        guard status == noErr else {
            AudioComponentInstanceDispose(unit)
            throw CoreAudioError.osStatus(status)
        }

        // Format we render into the unit: non-interleaved Float32 at the device
        // rate. The unit converts to the hardware format.
        var asbd = AudioStreamBasicDescription(
            mSampleRate: deviceSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        status = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                      &asbd, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        guard status == noErr else {
            AudioComponentInstanceDispose(unit)
            throw CoreAudioError.osStatus(status)
        }

        let context = RenderContext(
            ring: ring, tapSampleRate: tapSampleRate, deviceSampleRate: deviceSampleRate, gain: gain
        )
        self.context = context

        var callback = AURenderCallbackStruct(
            inputProc: soundMixRenderCallback,
            inputProcRefCon: Unmanaged.passUnretained(context).toOpaque()
        )
        AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                             &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size))

        status = AudioUnitInitialize(unit)
        guard status == noErr else {
            AudioComponentInstanceDispose(unit)
            throw CoreAudioError.osStatus(status)
        }

        let summary = "output session: device=\(deviceID.name ?? "?") "
            + "devRate=\(deviceSampleRate) ch=\(channels) tapRate=\(tapSampleRate)"
        logger.notice("\(summary, privacy: .public)")
    }

    func setGain(_ gain: Float) {
        context.targetGain = gain
    }

    func start() throws {
        guard !running else { return }
        let status = AudioOutputUnitStart(unit)
        guard status == noErr else { throw CoreAudioError.osStatus(status) }
        running = true
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if running {
            AudioOutputUnitStop(unit)
            running = false
        }
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }
}
