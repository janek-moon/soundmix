import XCTest
@testable import SoundMix

final class AudioRingBufferTests: XCTestCase {
    func testWritePublishesInterleavedFramesAndAvailability() {
        let ring = AudioRingBuffer(capacityFrames: 8)
        let samples: [Float] = [0.1, -0.1, 0.2, -0.2]

        samples.withUnsafeBufferPointer { buffer in
            ringWrite(
                storage: ring.storage,
                indices: ring.indices,
                mask: ring.mask,
                capacityFrames: ring.capacityFrames,
                src: buffer.baseAddress!,
                count: 2
            )
        }

        XCTAssertEqual(ringFramesAvailable(ring.indices), 2)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: ring.storage, count: 4)), samples)
    }

    func testWriteWrapsWithoutOverwritingUnreadHistoryFrame() {
        let ring = AudioRingBuffer(capacityFrames: 8)
        ring.indices[0] = 6
        ring.indices[1] = 4
        let samples: [Float] = [1, 10, 2, 20, 3, 30, 4, 40]

        samples.withUnsafeBufferPointer { buffer in
            ringWrite(
                storage: ring.storage,
                indices: ring.indices,
                mask: ring.mask,
                capacityFrames: ring.capacityFrames,
                src: buffer.baseAddress!,
                count: 4
            )
        }

        XCTAssertEqual(ring.indices[0], 10)
        XCTAssertEqual(ring.storage[12], 1)
        XCTAssertEqual(ring.storage[14], 2)
        XCTAssertEqual(ring.storage[0], 3)
        XCTAssertEqual(ring.storage[2], 4)
    }

    func testFullBufferDropsNewFramesAndKeepsOneHistoryFrame() {
        let ring = AudioRingBuffer(capacityFrames: 8)
        ring.indices[0] = 7
        ring.indices[1] = 0
        let samples: [Float] = [0.5, -0.5]

        samples.withUnsafeBufferPointer { buffer in
            ringWrite(
                storage: ring.storage,
                indices: ring.indices,
                mask: ring.mask,
                capacityFrames: ring.capacityFrames,
                src: buffer.baseAddress!,
                count: 1
            )
        }

        XCTAssertEqual(ring.indices[0], 7)
        XCTAssertEqual(ringFramesAvailable(ring.indices), 7)
    }
}
