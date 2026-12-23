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
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        do {
            let audio = try AVAudioFile(forWriting: file, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32000))
            buffer.frameLength = 32000
            try audio.write(from: buffer)
        }
        let calls = root.appendingPathComponent("calls")
        let dir = try Recording.add(file, to: calls)

        let listed = Recording.all(in: calls)
        XCTAssertEqual(listed.map(\.id), [dir.lastPathComponent])
        XCTAssertEqual(listed[0].importedName, "Phone call.caf")
        XCTAssertEqual(listed[0].seconds, 2)
        XCTAssertNil(listed[0].transcribedAt)
        let inputs = try SessionMeta.readInputs(from: dir).inputs
        XCTAssertEqual(inputs, [SessionMeta.TrackInput(file: "Phone call.caf", speaker: "", offsetMs: 0)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testAFileThatIsNotAudioLeavesNothingBehind() throws {
        let file = root.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: file)
        let calls = root.appendingPathComponent("calls")
        XCTAssertThrowsError(try Recording.add(file, to: calls))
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
