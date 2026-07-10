import Foundation

// Pure render-callback math, kept as free functions so the realtime path
// never touches Swift reference counting and each piece is unit-testable.

enum RenderReadiness: Equatable {
    case waitForPrime
    case render
    case underrun
}

/// Decides whether the callback should keep buffering, render, or reset its
/// primed state because four-point interpolation has run out of input.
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

/// 4-point Catmull-Rom interpolation. At `t == 0` it returns `p1` exactly, so
/// integer-aligned reads are bit-perfect; for fractional positions it
/// preserves far more high frequency than linear interpolation.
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

/// Drift-correction factor for the ring-fill error, with a deadband of half
/// the target fill (no resampling near the target) and a hard ±0.5% bound.
@inline(__always)
func driftCorrection(available: Int, targetFill: Int, driftKp: Double) -> Double {
    let fillError = Double(available - targetFill)
    guard abs(fillError) > Double(targetFill) / 2 else { return 1.0 }
    return 1.0 + max(-0.005, min(0.005, fillError * driftKp))
}

/// One step of the exponential gain ramp toward `target`; never overshoots.
@inline(__always)
func smoothedGain(current: Float, target: Float, coefficient: Float) -> Float {
    current + (target - current) * coefficient
}

/// Defensive clamp at the final render boundary: gain never exceeds 1.0 but
/// source samples and interpolation overshoot may, so bound the output to the
/// valid PCM range.
@inline(__always)
func clampAudioSample(_ value: Float) -> Float {
    min(1, max(-1, value))
}
