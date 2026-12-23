import AVFoundation
import Foundation

/// One row in the window: a finished session folder.
struct Recording: Identifiable, Equatable, Sendable {
    let dir: URL
    let started: Date
    let seconds: Int
    let status: TrackStatus
    /// Name of the original file, for audio that was added and not recorded.
    let importedName: String?
    /// How many files were added as one recording.
    let importedCount: Int
    /// When the transcript was written; nil while there is none.
    let transcribedAt: Date?

    var id: String { dir.lastPathComponent }

    init?(dir: URL) {
        let meta = dir.appendingPathComponent("meta.json")
        guard let data = try? Data(contentsOf: meta),
            let session = try? JSONDecoder().decode(SessionMeta.self, from: data),
            let started = ISO8601DateFormatter().date(from: session.started)
        else { return nil }
        self.dir = dir
        self.started = started
        seconds = session.duration_seconds
        status = session.status
        let imported = session.tracks.first { $0.speaker.isEmpty }?.segments ?? []
        importedName = imported.first?.file
        importedCount = imported.count
        let transcript = dir.appendingPathComponent("transcript.json").path
        transcribedAt = try? FileManager.default.attributesOfItem(atPath: transcript)[.modificationDate] as? Date
    }

    /// Every finished recording in the folder, newest first.
    static func all(in root: URL) -> [Recording] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return entries.compactMap(Recording.init(dir:)).sorted { ($0.started, $0.id) > ($1.started, $1.id) }
    }

    /// Copy audio files into one session folder, so that they go through the
    /// same queue and list as a call. They have no speaker. Several files are
    /// parts of one recording: each starts where the one before it ends.
    static func add(_ files: [URL], to root: URL) throws -> URL {
        let parts = try files.map { file in
            let audio = try AVAudioFile(forReading: file)
            return (file: file, frames: audio.length, format: audio.processingFormat)
        }
        let now = Date()
        let dir = try RecordingSession.makeFolder(in: root, at: now)
        do {
            var segments: [SessionMeta.Segment] = []
            var seconds = 0.0
            for (file, frames, format) in parts {
                let name = freeName(file.lastPathComponent, in: dir)
                try FileManager.default.copyItem(at: file, to: dir.appendingPathComponent(name))
                let start = seconds
                seconds += Double(frames) / format.sampleRate
                segments.append(
                    SessionMeta.Segment(
                        file: name, start_offset_ms: Int(start * 1000), end_offset_ms: Int(seconds * 1000),
                        frames_written: frames, sample_rate_hz: Int(format.sampleRate),
                        channels: Int(format.channelCount)))
            }
            let iso = ISO8601DateFormatter().string(from: now)
            // Last, because meta.json marks the session as finished.
            try SessionMeta(
                schema_version: 2, started: iso, ended: iso, duration_seconds: Int(seconds), status: .complete,
                tracks: [
                    SessionMeta.Track(
                        kind: .mic, speaker: "", status: .complete, segments: segments, interruptions: [],
                        warnings: [])
                ]
            ).write(to: dir)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return dir
    }

    /// Two files from different folders can have the same name.
    private static func freeName(_ name: String, in dir: URL) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = name
        var n = 2
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            n += 1
        }
        return candidate
    }
}

/// An audio file the user wants to add.
struct VoiceFile: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let seconds: Int

    var name: String { url.lastPathComponent }

    /// Nil when macOS cannot read it as audio.
    init?(_ url: URL) {
        guard let audio = try? AVAudioFile(forReading: url), audio.length > 0 else { return nil }
        self.url = url
        seconds = Int(Double(audio.length) / audio.processingFormat.sampleRate)
    }

    /// The way Finder sorts: "Part 2" comes before "Part 10".
    static func sorted(_ urls: [URL]) -> [URL] {
        urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
