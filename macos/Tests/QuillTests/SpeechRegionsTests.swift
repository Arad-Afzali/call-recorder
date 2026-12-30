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

    func testJoinsNeighboursUpToTheLimit() {
        let r = [(0.0, 2.0), (5, 7), (20, 27), (29, 31), (100, 140), (141, 142)]
            .map { SpeechRegions.Region(start: $0.0, end: $0.1) }
        XCTAssertEqual(
            SpeechRegions.joined(r, limit: 28).map { [$0.start, $0.end] },
            [[0, 27], [29, 31], [100, 140], [141, 142]])
        XCTAssertEqual(SpeechRegions.joined([], limit: 28), [])
    }

    func testMutesOutsideTheRegions() {
        let r = [SpeechRegions.Region(start: 1, end: 2), .init(start: 3, end: 9)]
        let out = SpeechRegions.muted([Float](repeating: 1, count: 4 * 16000), outside: r)
        XCTAssertEqual(out.count, 4 * 16000)
        XCTAssertEqual([0, 15999, 16000, 31999, 32000, 47999, 48000, 63999].map { out[$0] }, [0, 0, 1, 1, 0, 0, 1, 1])
    }

    func testReadsTheLastProgressLine() {
        XCTAssertEqual(WhisperEngine.progress(in: "0 64\n1 64\n2 64\n")?.done, 2)
        XCTAssertEqual(WhisperEngine.progress(in: "3 64\nsome other line\n")?.total, 64)
        XCTAssertNil(WhisperEngine.progress(in: ""))
        XCTAssertNil(WhisperEngine.progress(in: "0 0\n"))
    }

    func testTalkingWithoutPauseIsStillSpeech() {
        XCTAssertEqual(SpeechRegions.find(in: audio([(30, 0.2)])).count, 1)
    }
}
