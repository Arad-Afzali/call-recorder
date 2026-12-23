import XCTest

@testable import quill

final class SpeechRegionsTests: XCTestCase {
    /// Seconds of a 200 Hz tone at `amplitude` over quiet noise.
    private func audio(_ parts: [(seconds: Double, amplitude: Float)], noise: Float = 0.0005) -> [Float] {
        var out: [Float] = []
        var seed: UInt32 = 1
        for part in parts {
            for i in 0..<Int(part.seconds * SpeechRegions.sampleRate) {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let n = (Float(seed) / Float(UInt32.max) * 2 - 1) * noise
                out.append(part.amplitude * sin(Float(i) * 2 * .pi * 200 / 16000) + n)
            }
        }
        return out
    }

    func testFindsSpeechBetweenSilences() {
        let r = SpeechRegions.find(in: audio([(10, 0), (3, 0.2), (20, 0), (4, 0.2), (5, 0)]))
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r[0].start, 9.7, accuracy: 0.05)
        XCTAssertEqual(r[0].end, 13.3, accuracy: 0.05)
        XCTAssertEqual(r[1].start, 32.7, accuracy: 0.05)
    }

    func testShortPauseStaysInOneRegion() {
        XCTAssertEqual(SpeechRegions.find(in: audio([(5, 0), (2, 0.2), (1.5, 0), (2, 0.2), (5, 0)])).count, 1)
    }

    func testSilenceHasNoRegions() {
        XCTAssertEqual(SpeechRegions.find(in: audio([(10, 0)], noise: 0)), [])
        XCTAssertEqual(SpeechRegions.find(in: audio([(10, 0)])), [])
        XCTAssertEqual(SpeechRegions.find(in: []), [])
    }

    func testTalkingWithoutPauseIsStillSpeech() {
        XCTAssertEqual(SpeechRegions.find(in: audio([(30, 0.2)])).count, 1)
    }
}
