import AVFoundation
import XCTest

@testable import quill

final class RecoveryTests: XCTestCase {
    private var root: URL!
    private var dir: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("quill-recovery-\(UUID().uuidString)")
        dir = root.appendingPathComponent("2026.01.02-0930")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Write a tone the way the recorders do, then cut the file off in the
    /// middle of a packet, as a crash would.
    private func cutRecording(_ name: String, seconds: Double, channels: AVAudioChannelCount = 1, keep: Double = 0.5) throws {
        let url = dir.appendingPathComponent(name)
        let format = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: channels, interleaved: false))
        do {
            let file = try AVAudioFile(
                forWriting: url,
                settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000.0, AVNumberOfChannelsKey: channels],
                commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 48000)))
            buffer.frameLength = buffer.frameCapacity
            for c in 0..<Int(channels) {
                for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![c][i] = 0.3 * sin(Float(i) * 0.05) }
            }
            try file.write(from: buffer)
        }
        let data = try Data(contentsOf: url)
        try data.prefix(Int(Double(data.count) * keep) + 7).write(to: url)
    }

    private func journal(pid: Int32, micStart: Int) throws {
        func track(_ kind: TrackKind, _ start: Int) -> SessionMeta.Track {
            SessionMeta.Track(
                kind: kind, speaker: kind.speaker, status: .incomplete,
                segments: [
                    .init(
                        file: kind.segmentFile(index: 1), start_offset_ms: start, end_offset_ms: start, frames_written: 0,
                        sample_rate_hz: 0, channels: 0)
                ], interruptions: [], warnings: [])
        }
        try RecordingJournal(
            pid: pid,
            meta: SessionMeta(
                schema_version: 2, started: "2026-01-02T09:30:00Z", ended: "2026-01-02T09:30:00Z", duration_seconds: 0,
                status: .incomplete, tracks: [track(.mic, micStart), track(.system, 50)])
        ).write(to: dir)
    }

    func testACutRecordingIsSavedWithItsTiming() throws {
        try cutRecording("mic.aac", seconds: 20)
        try cutRecording("system.aac", seconds: 20, channels: 2)
        try journal(pid: 999_999, micStart: 200)

        XCTAssertEqual(Recovery.run(in: root).map(\.lastPathComponent), ["2026.01.02-0930"])

        let listed = try XCTUnwrap(Recording.all(in: root).first)
        XCTAssertEqual(listed.status, .incomplete)
        XCTAssertEqual(Double(listed.seconds), 10, accuracy: 2)
        XCTAssertEqual(listed.started, ISO8601DateFormatter().date(from: "2026-01-02T09:30:00Z"))
        XCTAssertEqual(try SessionMeta.readInputs(from: dir).inputs.map(\.offsetMs), [200, 50])
        XCTAssertTrue(try XCTUnwrap(SessionMeta.notes(in: dir).first).hasPrefix("the recording was cut short at 0:"))
        XCTAssertGreaterThan(try SpeechRegions.load(dir.appendingPathComponent("mic.aac")).count, 8 * 16000)
        XCTAssertNil(RecordingJournal.read(from: dir))
        XCTAssertEqual(Recovery.run(in: root), [])
    }

    func testWorksWithoutAJournalAndWithOneBrokenTrack() throws {
        try cutRecording("mic.aac", seconds: 4, keep: 1)
        try cutRecording("mic-002.aac", seconds: 4, keep: 1)
        try Data("not audio".utf8).write(to: dir.appendingPathComponent("system.aac"))
        XCTAssertEqual(Recovery.run(in: root).count, 1)
        let inputs = try SessionMeta.readInputs(from: dir).inputs
        XCTAssertEqual(inputs.map(\.file), ["mic.aac", "mic-002.aac"])
        XCTAssertEqual(Double(inputs[1].offsetMs), 4000, accuracy: 100)
        XCTAssertTrue(SessionMeta.notes(in: dir).contains("system.aac could not be read"))
    }

    func testAFolderWithoutSoundIsLeftAlone() throws {
        try Data().write(to: dir.appendingPathComponent("mic.aac"))
        XCTAssertEqual(Recovery.run(in: root), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("meta.json").path))
    }

    @MainActor
    func testARunningRecordingKeepsAJournalUntilItStops() throws {
        let mic = FakeRecorder(kind: .mic)
        let session = try RecordingSession(root: root, recorders: [FakeRecorder(kind: .system), mic], nowMs: { 6000 })
        try session.start()
        mic.writes(first: 180, last: 5900)
        session.tick()
        let saved = try XCTUnwrap(RecordingJournal.read(from: session.dir))
        XCTAssertEqual(saved.pid, getpid())
        XCTAssertEqual(saved.meta.tracks.first { $0.kind == .mic }?.segments.first?.start_offset_ms, 180)
        _ = session.stop()
        XCTAssertNil(RecordingJournal.read(from: session.dir))
    }
}
