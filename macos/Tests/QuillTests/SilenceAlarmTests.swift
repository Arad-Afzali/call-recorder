import XCTest

@testable import quill

final class SilenceAlarmTests: XCTestCase {
    private func track(zeroRunMs: Int = 0, lastSpeechMs: Int? = nil) -> TelemetrySnapshot {
        var t = TelemetrySnapshot()
        t.lastWriteMs = 1
        t.zeroRunMs = zeroRunMs
        t.lastSpeechMs = lastSpeechMs
        return t
    }

    func testCallGoingSilentWhileUserTalksAlertsOnce() {
        var a = SilenceAlarm(policy: .production)
        XCTAssertEqual(
            a.tick(nowMs: 1_500_000, mic: track(lastSpeechMs: 1_499_000), system: track(zeroRunMs: 44_000)), [])
        XCTAssertEqual(
            a.tick(nowMs: 1_501_000, mic: track(lastSpeechMs: 1_500_000), system: track(zeroRunMs: 45_000)), [.system])
        XCTAssertEqual(a.silentTrack, .system)
        XCTAssertEqual(
            a.tick(nowMs: 1_502_000, mic: track(lastSpeechMs: 1_500_000), system: track(zeroRunMs: 46_000)), [])
        XCTAssertEqual(a.episodes.map(\.summary), ["no sound from the call from 24:16 to the end"])
    }

    func testNobodyTalkingIsNotAnAlarm() {
        var a = SilenceAlarm(policy: .production)
        XCTAssertEqual(a.tick(nowMs: 600_000, mic: track(lastSpeechMs: 100_000), system: track(zeroRunMs: 300_000)), [])
        XCTAssertEqual(a.tick(nowMs: 600_000, mic: track(), system: track(zeroRunMs: 300_000)), [])
        XCTAssertNil(a.silentTrack)
    }

    func testSoundComingBackClosesTheEpisode() {
        var a = SilenceAlarm(policy: .production)
        _ = a.tick(nowMs: 60_000, mic: track(lastSpeechMs: 59_000), system: track(zeroRunMs: 50_000))
        // A fresh segment that has written nothing yet proves nothing.
        _ = a.tick(nowMs: 61_000, mic: track(), system: TelemetrySnapshot())
        XCTAssertEqual(a.silentTrack, .system)
        _ = a.tick(nowMs: 70_000, mic: track(), system: track())
        XCTAssertNil(a.silentTrack)
        XCTAssertEqual(a.episodes.map(\.summary), ["no sound from the call from 0:10 to 1:10"])
    }

    func testDeadMicrophoneAlertsOnItsOwn() {
        var a = SilenceAlarm(policy: .production)
        XCTAssertEqual(a.tick(nowMs: 16_000, mic: track(zeroRunMs: 15_000), system: track()), [.mic])
        XCTAssertEqual(a.silentTrack, .mic)
    }

    func testTelemetryTracksLevelSpeechAndZeros() {
        let t = TrackTelemetry()
        t.recordWrite(nowMs: 100, bufferEndMs: 100, frames: 1, durationMs: 100, peak: 0.5)
        XCTAssertEqual(t.snapshot().lastSpeechMs, 100)
        t.recordWrite(nowMs: 400, bufferEndMs: 400, frames: 1, durationMs: 300, peak: 0)
        XCTAssertEqual(t.snapshot().level, 0.25, accuracy: 0.001)
        XCTAssertEqual(t.snapshot().zeroRunMs, 300)
        t.recordWrite(nowMs: 500, bufferEndMs: 500, frames: 1, durationMs: 100, peak: 0.001)
        XCTAssertEqual(t.snapshot().zeroRunMs, 0)
        XCTAssertEqual(t.snapshot().lastSpeechMs, 100)
    }

    @MainActor
    func testMeter() {
        XCTAssertEqual(AppModel.meter(0), 0)
        XCTAssertEqual(AppModel.meter(0.001), 0)
        XCTAssertEqual(AppModel.meter(1), 1)
        XCTAssertEqual(AppModel.meter(0.0631), 0.5, accuracy: 0.01)
    }
}
