import XCTest

@testable import quill

final class UserSettingsTests: XCTestCase {
    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testDefaultsWithoutAFile() {
        let s = UserSettings(json: [:])
        XCTAssertEqual(s, UserSettings())
        XCTAssertTrue(s.transcribe)
        XCTAssertEqual(s.engine, "whisper")
        XCTAssertNil(s.language)
    }

    func testRoundTrip() throws {
        var s = UserSettings()
        s.transcribe = false
        s.engine = "parakeet"
        s.language = "it"
        s.words = ["Grafana", "Kubernetes"]
        s.recordingsDir = "~/Music/Calls"
        s.echoCancellation = true
        XCTAssertEqual(UserSettings(json: try json(s.merged(into: nil))), s)
    }

    func testSavingKeepsUnknownKeysAndClearsTheLanguage() throws {
        let old = Data(#"{"on_stop": "my-hook", "transcription": {"language": "it", "extra": 1}}"#.utf8)
        let new = try json(UserSettings().merged(into: old))
        XCTAssertEqual(new["on_stop"] as? String, "my-hook")
        let transcription = try XCTUnwrap(new["transcription"] as? [String: Any])
        XCTAssertEqual(transcription["extra"] as? Int, 1)
        XCTAssertNil(transcription["language"])
    }

    func testABrokenFileIsNeverOverwritten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{ broken".utf8).write(to: url)
        XCTAssertThrowsError(try UserSettings().save(to: url))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{ broken")
    }

    func testWordsFromText() {
        XCTAssertEqual(UserSettings.words(from: "Grafana\n Ada Lovelace , K8s\n\n"), ["Grafana", "Ada Lovelace", "K8s"])
    }
}
