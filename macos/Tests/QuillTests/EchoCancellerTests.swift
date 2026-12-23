import XCTest

@testable import quill

final class EchoCancellerTests: XCTestCase {
    /// Speech-like noise: bursts with pauses, different for each seed.
    private func voice(_ seconds: Int, seed: UInt64, bursts: (Int) -> Bool = { $0 % 5 != 0 }) -> [Float] {
        var state = seed
        var low: Float = 0
        return (0..<(seconds * 16000)).map { i in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Float(Int32(truncatingIfNeeded: state >> 32)) / Float(Int32.max)
            low += 0.35 * (white - low)
            return bursts(i / 8000) ? 0.3 * low : 0
        }
    }

    /// The call through a speaker and a room: late, quieter, with reflections.
    private func room(_ call: [Float], delay: Int) -> [Float] {
        call.indices.map { i in
            func at(_ d: Int) -> Float { i - delay - d >= 0 ? call[i - delay - d] : 0 }
            return 0.1 * at(0) + 0.05 * at(400) - 0.03 * at(1100)
        }
    }

    private func power(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { $0 + $1 * $1 } / Float(x.count) }

    func testSpeakersAreFoundAndTheCallIsRemoved() {
        let call = voice(40, seed: 1)
        let mic = room(call, delay: 2328)
        let found = EchoCanceller.delay(of: call, in: mic, at: 0)
        XCTAssertEqual(Double(found ?? 0), 2328, accuracy: 2)
        let result = EchoCanceller.clean(mic: mic, call: call)
        XCTAssertEqual(result.samples.count, mic.count)
        XCTAssertEqual(result.echoSeconds, 40)
        XCTAssertLessThan(power(result.samples[16000...]), 0.01 * power(mic[16000...]))
    }

    func testOurOwnVoiceSurvivesOverTheSpeakers() {
        let call = voice(40, seed: 1)
        let me = voice(40, seed: 2) { (20..<30).contains($0) }
        let mic = zip(room(call, delay: 2328), me).map { $0 + $1 }
        let clean = EchoCanceller.clean(mic: mic, call: call).samples
        // Half seconds 20 to 30 are 10 s to 15 s.
        let span = 162_000..<238_000
        let error = zip(clean[span], me[span]).map { $0 - $1 }
        XCTAssertLessThan(power(error[...]), 0.1 * power(me[span]))
    }

    func testHeadphonesLeaveTheMicrophoneUntouched() {
        let mic = voice(25, seed: 3)
        let result = EchoCanceller.clean(mic: mic, call: voice(25, seed: 4))
        XCTAssertEqual(result.echoSeconds, 0)
        XCTAssertEqual(result.samples, mic)
    }

    func testSilentCallAndEmptyTracks() {
        let mic = voice(5, seed: 5)
        XCTAssertEqual(EchoCanceller.clean(mic: mic, call: [Float](repeating: 0, count: mic.count)).samples, mic)
        XCTAssertEqual(EchoCanceller.clean(mic: [], call: mic).samples, [])
        XCTAssertEqual(EchoCanceller.clean(mic: mic, call: []).samples, mic)
    }

    func testTimelinePlacesTheCallOnTheMicrophonesClock() {
        let t = TranscriptionCoordinator.timeline([(1000, [1, 1]), (999, [5])], from: 1000, count: 4)
        XCTAssertEqual(t, [1, 1, 0, 0])
        XCTAssertEqual(TranscriptionCoordinator.timeline([(1001, [2])], from: 1000, count: 17)[16], 2)
    }
}
