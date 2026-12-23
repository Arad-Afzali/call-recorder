import AVFoundation
import Foundation

/// What is being recorded right now, kept next to the audio as recording.json
/// and removed at a clean stop. If the app or the Mac stops in the middle of a
/// call, this and the audio files are enough to finish the job at next launch.
struct RecordingJournal: Codable {
    static let fileName = "recording.json"

    var pid: Int32
    var meta: SessionMeta

    func write(to dir: URL) throws {
        try JSONEncoder().encode(self).write(to: dir.appendingPathComponent(Self.fileName), options: .atomic)
    }

    static func read(from dir: URL) -> RecordingJournal? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(RecordingJournal.self, from: data)
    }

    static func remove(from dir: URL) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(fileName))
    }
}

/// Turns recordings that were cut short into normal ones.
enum Recovery {
    /// Give every session folder without meta.json one, built from the audio
    /// that is there. Returns the folders it finished.
    static func run(in root: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return entries.filter { dir in
            guard !FileManager.default.fileExists(atPath: dir.appendingPathComponent("meta.json").path) else { return false }
            let journal = RecordingJournal.read(from: dir)
            if let journal, isRecording(journal.pid) { return false }
            guard let meta = rebuild(dir, journal: journal?.meta) else { return false }
            do {
                try meta.write(to: dir)
            } catch {
                FileHandle.standardError.write(Data("recovery of \(dir.lastPathComponent) failed: \(error)\n".utf8))
                return false
            }
            RecordingJournal.remove(from: dir)
            return true
        }
    }

    /// Another copy of this program that is still running owns its folder. The
    /// name is checked too, because process numbers are used again.
    private static func isRecording(_ pid: Int32) -> Bool {
        guard pid != getpid(), kill(pid, 0) == 0 else { return false }
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return String(cString: path).hasSuffix("/quill")
    }

    /// nil when there is no sound to save.
    static func rebuild(_ dir: URL, journal: SessionMeta?) -> SessionMeta? {
        var notes = journal?.notes ?? []
        var tracks: [SessionMeta.Track] = []
        for kind in TrackKind.allCases {
            let known = journal?.tracks.first { $0.kind == kind }
            var segments: [SessionMeta.Segment] = []
            for file in files(of: kind, in: dir) {
                guard let audio = try? AVAudioFile(forReading: dir.appendingPathComponent(file)), audio.length > 0 else {
                    notes.append("\(file) could not be read")
                    continue
                }
                let rate = audio.fileFormat.sampleRate
                let length = Int(Double(audio.length) / rate * 1000)
                // Without a journal the best guess is one file after another.
                let start = known?.segments.first { $0.file == file }?.start_offset_ms ?? segments.last?.end_offset_ms ?? 0
                segments.append(
                    SessionMeta.Segment(
                        file: file, start_offset_ms: start, end_offset_ms: start + length, frames_written: audio.length,
                        sample_rate_hz: Int(rate), channels: Int(audio.fileFormat.channelCount)))
            }
            tracks.append(
                SessionMeta.Track(
                    kind: kind, speaker: kind.speaker, status: .incomplete, segments: segments,
                    interruptions: known?.interruptions ?? [], warnings: known?.warnings ?? [], silences: known?.silences))
        }
        let end = tracks.flatMap(\.segments).map(\.end_offset_ms).max() ?? 0
        guard end >= 1000 else { return nil }
        notes.append("the recording was cut short at \(Transcript.clock(end))")

        let iso = ISO8601DateFormatter()
        let created = try? FileManager.default.attributesOfItem(atPath: dir.path)[.creationDate] as? Date
        let started = journal.flatMap { iso.date(from: $0.started) } ?? created ?? Date()
        return SessionMeta(
            schema_version: 2, started: iso.string(from: started),
            ended: iso.string(from: started.addingTimeInterval(Double(end) / 1000)), duration_seconds: end / 1000,
            status: .incomplete, tracks: tracks, notes: notes)
    }

    /// "mic.aac", "mic-002.aac", … in the order they were recorded.
    private static func files(of kind: TrackKind, in dir: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { name in
            let stem = (name as NSString).deletingPathExtension
            return ["aac", "caf"].contains((name as NSString).pathExtension)
                && (stem == kind.rawValue || stem.hasPrefix(kind.rawValue + "-"))
        }
        .sorted { ($0 as NSString).deletingPathExtension < ($1 as NSString).deletingPathExtension }
    }
}
