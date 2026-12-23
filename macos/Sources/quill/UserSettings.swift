import Foundation

/// What the Settings window shows, read from and written to config.json.
struct UserSettings: Equatable, Sendable {
    var transcribe = true
    var engine = "whisper"
    /// Whisper language code, or nil to detect it.
    var language: String?
    var words: [String] = []
    var recordingsDir = "~/Recordings"
    var echoCancellation = false

    enum SaveError: Error, CustomStringConvertible {
        case brokenFile(String)

        var description: String {
            switch self {
            case .brokenFile(let path):
                return "\(path) is not valid JSON. Fix or remove it, then change the setting again."
            }
        }
    }

    init() {}

    init(json: [String: Any]) {
        let transcription = json["transcription"] as? [String: Any] ?? [:]
        transcribe = transcription["enabled"] as? Bool ?? transcribe
        engine = transcription["engine"] as? String ?? engine
        language = transcription["language"] as? String
        words = transcription["words"] as? [String] ?? words
        if let dir = json["recordings_dir"] as? String, !dir.isEmpty { recordingsDir = dir }
        echoCancellation = json["mic_voice_processing"] as? Bool ?? echoCancellation
    }

    /// These settings merged into the existing file, so that keys the window
    /// does not know, such as `on_stop`, survive.
    func merged(into existing: Data?, path: String = "config.json") throws -> Data {
        var json: [String: Any] = [:]
        if let existing, !existing.isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw SaveError.brokenFile(path)
            }
            json = parsed
        }
        var transcription = json["transcription"] as? [String: Any] ?? [:]
        transcription["enabled"] = transcribe
        transcription["engine"] = engine
        transcription["language"] = language
        transcription["words"] = words
        json["transcription"] = transcription
        json["recordings_dir"] = recordingsDir
        json["mic_voice_processing"] = echoCancellation
        return try JSONSerialization.data(
            withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    func save(to url: URL = Config.path) throws {
        let existing = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        let data = try merged(into: existing, path: url.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// One name or term per line, or separated by commas.
    static func words(from text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
