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
        importedName = session.tracks.first { $0.speaker.isEmpty }?.segments.first?.file
        let transcript = dir.appendingPathComponent("transcript.json").path
        transcribedAt = try? FileManager.default.attributesOfItem(atPath: transcript)[.modificationDate] as? Date
    }

    /// Every finished recording in the folder, newest first.
    static func all(in root: URL) -> [Recording] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return entries.compactMap(Recording.init(dir:)).sorted { ($0.started, $0.id) > ($1.started, $1.id) }
    }

    /// Copy an audio file into its own session folder, so that it goes through
    /// the same queue and list as a call. It has no speaker.
    static func add(_ file: URL, to root: URL) throws -> URL {
        let audio = try AVAudioFile(forReading: file)
        let rate = audio.processingFormat.sampleRate
        let seconds = Double(audio.length) / rate
        let now = Date()
        let dir = try RecordingSession.makeFolder(in: root, at: now)
        do {
            try FileManager.default.copyItem(at: file, to: dir.appendingPathComponent(file.lastPathComponent))
            let iso = ISO8601DateFormatter().string(from: now)
            let segment = SessionMeta.Segment(
                file: file.lastPathComponent, start_offset_ms: 0, end_offset_ms: Int(seconds * 1000),
                frames_written: audio.length, sample_rate_hz: Int(rate),
                channels: Int(audio.processingFormat.channelCount))
            // Last, because meta.json marks the session as finished.
            try SessionMeta(
                schema_version: 2, started: iso, ended: iso, duration_seconds: Int(seconds), status: .complete,
                tracks: [
                    SessionMeta.Track(
                        kind: .mic, speaker: "", status: .complete, segments: [segment], interruptions: [],
                        warnings: [])
                ]
            ).write(to: dir)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return dir
    }
}
