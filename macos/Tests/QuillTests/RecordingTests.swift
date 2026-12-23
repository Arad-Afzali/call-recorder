import AVFoundation
import XCTest

@testable import quill

final class RecordingTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("quill-list-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testAddedFileIsListedAndReadyForTheQueue() throws {
        let file = root.appendingPathComponent("Phone call.caf")
        try writeAudio(file, seconds: 2)
        let calls = root.appendingPathComponent("calls")
        let dir = try Recording.add([file], to: calls)

        let listed = Recording.all(in: calls)
        XCTAssertEqual(listed.map(\.id), [dir.lastPathComponent])
        XCTAssertEqual(listed[0].importedName, "Phone call.caf")
        XCTAssertEqual(listed[0].seconds, 2)
        XCTAssertNil(listed[0].transcribedAt)
        let inputs = try SessionMeta.readInputs(from: dir).inputs
        XCTAssertEqual(inputs, [SessionMeta.TrackInput(file: "Phone call.caf", speaker: "", offsetMs: 0)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    private func writeAudio(_ file: URL, seconds: Int) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let audio = try AVAudioFile(forWriting: file, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(16000 * seconds)))
        buffer.frameLength = buffer.frameCapacity
        try audio.write(from: buffer)
    }

    func testSeveralFilesBecomeOneRecordingInTheGivenOrder() throws {
        let files = ["b/voice.caf", "a/voice.caf", "a/end.caf"].map { root.appendingPathComponent($0) }
        for (i, file) in files.enumerated() { try writeAudio(file, seconds: i + 1) }
        let calls = root.appendingPathComponent("calls")
        let dir = try Recording.add(files, to: calls)

        let listed = Recording.all(in: calls)
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed[0].seconds, 6)
        XCTAssertEqual(listed[0].title, "voice.caf + 2 more")
        XCTAssertEqual(
            try SessionMeta.readInputs(from: dir).inputs,
            [("voice.caf", 0), ("voice 2.caf", 1000), ("end.caf", 3000)].map {
                SessionMeta.TrackInput(file: $0, speaker: "", offsetMs: $1)
            })
        XCTAssertEqual(try AVAudioFile(forReading: dir.appendingPathComponent("voice 2.caf")).length, 32000)
    }

    func testOneBadFileAmongSeveralLeavesNothingBehind() throws {
        let good = root.appendingPathComponent("good.caf"), bad = root.appendingPathComponent("bad.m4a")
        try writeAudio(good, seconds: 1)
        try Data("hello".utf8).write(to: bad)
        XCTAssertNil(VoiceFile(bad))
        let calls = root.appendingPathComponent("calls")
        XCTAssertThrowsError(try Recording.add([good, bad], to: calls))
        XCTAssertFalse(FileManager.default.fileExists(atPath: calls.path))
    }

    func testFilesAreSortedLikeInFinder() {
        let urls = ["Part 10.m4a", "Part 2.m4a", "part 1.m4a"].map { URL(fileURLWithPath: "/\($0)") }
        XCTAssertEqual(VoiceFile.sorted(urls).map(\.lastPathComponent), ["part 1.m4a", "Part 2.m4a", "Part 10.m4a"])
    }

    @MainActor
    func testEachFileHasItsNameInTheText() {
        let t = Transcript(
            engine: "e", model: "m", created_at: "",
            segments: [("a.m4a", 0), ("a.m4a", 1000), ("b.m4a", 2000)].map {
                .init(speaker: "", start_ms: $1, end_ms: $1, text: "x", file: $0)
            })
        XCTAssertEqual(t.plain(), "a.m4a\n[0:00] x\n[0:01] x\n\nb.m4a\n[0:02] x")
        XCTAssertEqual(String(TranscriptView.styled(t.segments).characters), "a.m4a\n0:00  x\n0:01  x\n\nb.m4a\n0:02  x")
        XCTAssertTrue(t.rendered(title: "t").contains("## b.m4a\n\n**[0:02]** x"))
    }

    func testAFileThatIsNotAudioLeavesNothingBehind() throws {
        let file = root.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: file)
        let calls = root.appendingPathComponent("calls")
        XCTAssertThrowsError(try Recording.add([file], to: calls))
        XCTAssertEqual(Recording.all(in: calls), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: calls.path))
    }

    func testPlainText() {
        let t = Transcript(
            engine: "e", model: "m", created_at: "",
            segments: [
                .init(speaker: "me", start_ms: 1000, end_ms: 2000, text: "Hello."),
                .init(speaker: "", start_ms: 65000, end_ms: 66000, text: "Yes."),
            ])
        XCTAssertEqual(t.plain(), "[0:01] Me: Hello.\n[1:05] Yes.")
    }

    @MainActor
    func testStyledTextNamesASpeakerOnlyWhenItChanges() {
        let segments = ["me", "me", "them"].enumerated().map {
            Transcript.Segment(speaker: $1, start_ms: $0 * 1000, end_ms: $0 * 1000, text: "x")
        }
        XCTAssertEqual(
            String(TranscriptView.styled(segments).characters), "Me\n0:00  x\n0:01  x\n\nThem\n0:02  x")
    }
}
