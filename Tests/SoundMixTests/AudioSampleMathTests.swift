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
