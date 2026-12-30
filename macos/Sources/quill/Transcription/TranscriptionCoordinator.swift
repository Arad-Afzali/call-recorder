import Foundation

/// Post-recording pipeline: a serial queue of session folders to transcribe.
/// mic.caf → "me", system.caf → "them"; each track's segments are shifted by
/// its start offset, merged by timestamp, and written as transcript.json
/// (canonical) plus transcript.md (readable). The filesystem is the queue —
/// `resumePending()` rescans at launch, so a crash or quit mid-transcription
/// just retries on next run. Failures append to the session's transcribe.log
/// and never block later jobs.
actor TranscriptionCoordinator {
    enum Status: Sendable {
        case idle
        case transcribing(session: String, queued: Int)
        case progress(Progress)
        case failed(session: String)
    }

    /// How far the current recording is. Every track starts at piece 0 again.
    struct Progress: Equatable, Sendable {
        var track: Int
        var tracks: Int
        var done: Int
        var pieces: Int

        var label: String {
            let piece = "Piece \(done) of \(pieces)"
            return tracks > 1 ? "Track \(track) of \(tracks) · \(piece)" : piece
        }
    }

    private var queue: [URL] = []
    private var draining = false
    private var engine: TranscriptionEngine?
    private var lastFailure: String?
    private var statusHandler: (@Sendable (Status) -> Void)?

    func setStatusHandler(_ handler: @escaping @Sendable (Status) -> Void) {
        statusHandler = handler
    }

    /// Queue a finished session. With transcription disabled in config, the
    /// on_stop hook still fires — it just gets an untranscribed folder.
    /// `evenIfDisabled` is for a transcript the user asked for by hand.
    func enqueue(_ sessionDir: URL, evenIfDisabled: Bool = false) {
        guard evenIfDisabled || Config.transcriptionEnabled() else {
            runHook(for: sessionDir)
            return
        }
        if !queue.contains(sessionDir) { queue.append(sessionDir) }
        drainIfIdle()
    }

    /// Scan the recordings root for sessions that finished (meta.json exists)
    /// but were never transcribed. Folder names sort chronologically, so
    /// oldest-first is a name sort.
    func resumePending(root: URL) {
        guard Config.transcriptionEnabled() else { return }
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil
            )
        else { return }

        let fm = FileManager.default
        let pending =
            entries
            .filter {
                fm.fileExists(atPath: $0.appendingPathComponent("meta.json").path)
                    && !fm.fileExists(atPath: $0.appendingPathComponent("transcript.json").path)
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for dir in pending where !queue.contains(dir) {
            queue.append(dir)
        }
        if !pending.isEmpty {
            FileHandle.standardError.write(
                Data(
                    "resuming \(pending.count) untranscribed session(s)\n".utf8
                ))
        }
        drainIfIdle()
    }

    // MARK: -

    private func drainIfIdle() {
        guard !draining, !queue.isEmpty else { return }
        draining = true
        lastFailure = nil
        Task { await drain() }
    }

    private func drain() async {
        while !queue.isEmpty {
            let dir = queue.removeFirst()
            publish(.transcribing(session: dir.lastPathComponent, queued: queue.count))
            do {
                try await transcribe(dir)
                notifyUser(title: "The text is ready", body: dir.lastPathComponent)
                runHook(for: dir)
            } catch {
                log(dir, "transcription failed: \(error)")
                lastFailure = dir.lastPathComponent
                notifyUser(
                    title: "The transcription failed",
                    body: "\(dir.lastPathComponent) — see transcribe.log"
                )
            }
        }
        await engine?.release()
        engine = nil
        publish(lastFailure.map { .failed(session: $0) } ?? .idle)
        draining = false
        // An enqueue that landed between the loop exiting and the release
        // finishing would otherwise sit until the next enqueue.
        drainIfIdle()
    }

    func transcribe(_ dir: URL) async throws {
        // Both metadata schemas normalize to ordered (file, speaker, offset)
        // inputs — one per segment under v2, one per track under v1. Each
        // segment transcribes independently and shifts onto the session
        // clock, so timing gaps around a capture recovery stay visible.
        let (inputs, captureStatus) = try SessionMeta.readInputs(from: dir)
        let engine = try await preparedEngine()

        // One bad file must not cost us the rest: note it and keep going.
        var notes = SessionMeta.notes(in: dir)
        var unread: [SessionMeta.TrackInput] = []
        var tracks: [(input: SessionMeta.TrackInput, samples: [Float])] = []
        for input in inputs {
            do {
                tracks.append((input, try SpeechRegions.load(dir.appendingPathComponent(input.file))))
            } catch {
                log(dir, "skipping \(input.file): \(error)")
                notes.append("\(input.file) could not be read")
                unread.append(input)
            }
        }
        let calls = tracks.filter { $0.input.speaker == TrackKind.system.speaker }

        // Several added files are parts of one text, each under its own name.
        let parts = inputs.count > 1 && inputs.allSatisfy(\.speaker.isEmpty)

        var merged: [Transcript.Segment] = []
        var failure: Error?
        var done = 0
        for (number, (input, original)) in tracks.enumerated() {
            var samples = original
            if input.speaker == TrackKind.mic.speaker, !calls.isEmpty {
                let call = Self.timeline(calls.map { ($0.input.offsetMs, $0.samples) }, from: input.offsetMs, count: samples.count)
                let result = EchoCanceller.clean(mic: samples, call: call)
                samples = result.samples
                if result.echoSeconds > 0 {
                    log(dir, "speakers in use: removed the call's sound from \(Int(result.echoSeconds))s of \(input.file)")
                }
            }
            log(dir, "transcribing \(input.file) (\(engine.name))")
            do {
                let status = statusHandler
                let count = tracks.count
                let segments = try await engine.transcribe(samples) { done, pieces in
                    status?(.progress(Progress(track: number + 1, tracks: count, done: done, pieces: pieces)))
                }
                merged += Transcript.shifted(
                    segments, speaker: input.speaker, offsetMs: input.offsetMs, file: parts ? input.file : nil)
                if parts, segments.isEmpty { merged.append(.note("No speech found in this file.", for: input)) }
                done += 1
            } catch {
                log(dir, "skipping \(input.file): \(error)")
                notes.append("\(input.file) could not be transcribed")
                if parts { merged.append(.note("This file could not be transcribed.", for: input)) }
                failure = error
            }
        }
        // Nothing worked, so this is not a finished transcript: it is tried
        // again at next launch or by hand.
        if done == 0, let failure { throw failure }
        if parts {
            // Whole files stay together, whatever times the engine gives.
            merged += unread.map { .note("This file could not be read.", for: $0) }
            let order = Dictionary(inputs.enumerated().map { ($1.file, $0) }, uniquingKeysWith: { a, _ in a })
            let place = { (s: Transcript.Segment) in (s.file.flatMap { order[$0] } ?? 0, s.start_ms) }
            merged.sort { place($0) < place($1) }
        } else {
            merged.sort { $0.start_ms < $1.start_ms }
        }

        let transcript = Transcript(
            engine: engine.name,
            model: engine.model,
            created_at: ISO8601DateFormatter().string(from: Date()),
            segments: merged
        )
        try transcript.write(to: dir, captureStatus: captureStatus, notes: notes)
        log(dir, "done — \(merged.count) segments")
    }

    /// The call's sound over the span of one microphone file, with silence
    /// where nothing was captured.
    static func timeline(_ pieces: [(offsetMs: Int, samples: [Float])], from startMs: Int, count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        for piece in pieces {
            let shift = (piece.offsetMs - startMs) * Int(SpeechRegions.sampleRate) / 1000
            let from = max(0, shift)
            let to = min(count, shift + piece.samples.count)
            if from < to { out.replaceSubrange(from..<to, with: piece.samples[(from - shift)..<(to - shift)]) }
        }
        return out
    }

    private func preparedEngine() async throws -> TranscriptionEngine {
        if let engine { return engine }
        let engine = try Self.configuredEngine()
        try await engine.prepare()
        self.engine = engine
        return engine
    }

    enum EngineError: Error, CustomStringConvertible {
        case unknown(String)
        var description: String {
            switch self { case .unknown(let name): return "unknown transcription engine \"\(name)\"" }
        }
    }

    static func configuredEngine() throws -> TranscriptionEngine {
        switch Config.transcriptionEngine() {
        case "whisper": return WhisperEngine(words: Config.transcriptionWords(), language: Config.transcriptionLanguage())
        case "parakeet": return ParakeetEngine()
        case let name: throw EngineError.unknown(name)
        }
    }

    /// Fires the configured on_stop shell command with the session directory
    /// as its sole argument, after the transcript exists (or immediately after
    /// recording when transcription is disabled).
    private func runHook(for dir: URL) {
        guard let cmd = Config.onStop() else { return }
        let task = Process()
        task.launchPath = "/bin/sh"
        task.arguments = ["-c", "\(cmd) \"$0\"", dir.path]
        do {
            try task.run()
        } catch {
            log(dir, "on_stop hook failed to launch: \(error)")
        }
    }

    private func log(_ dir: URL, _ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let url = dir.appendingPathComponent("transcribe.log")
        if let handle = FileHandle(forWritingAtPath: url.path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private func publish(_ status: Status) {
        statusHandler?(status)
    }
}

/// Canonical transcript. Property names are the JSON schema — this struct
/// exists to be serialized. Internal (not private) so the offset-preserving
/// merge math is unit-testable.
struct Transcript: Codable {
    struct Segment: Codable, Equatable {
        let speaker: String
        let start_ms: Int
        let end_ms: Int
        let text: String
        /// The added file it comes from, when there are several.
        var file: String?

        static func note(_ text: String, for input: SessionMeta.TrackInput) -> Segment {
            Segment(
                speaker: input.speaker, start_ms: input.offsetMs, end_ms: input.offsetMs, text: "[\(text)]",
                file: input.file)
        }
    }

    let engine: String
    let model: String
    let created_at: String
    let segments: [Segment]

    /// Shift one audio file's transcript segments onto the session clock by
    /// the file's start offset. Segments are never collapsed against a
    /// previous file's end — a capture gap stays visible as a timestamp gap.
    static func shifted(
        _ segments: [TranscriptSegment], speaker: String, offsetMs: Int, file: String? = nil
    ) -> [Segment] {
        segments.map {
            Segment(
                speaker: speaker,
                start_ms: Int($0.start * 1000) + offsetMs,
                end_ms: Int($0.end * 1000) + offsetMs,
                text: $0.text,
                file: file
            )
        }
    }

    /// Write transcript.json and render transcript.md. Both writes are atomic
    /// (temp file + rename), so a partially written transcript never exists on
    /// disk — resumePending treats presence of transcript.json as "done".
    /// `captureStatus` (v2 sessions only) is persisted in the readable header
    /// so an incomplete recording stays visibly incomplete after the
    /// transient notification disappears.
    func write(to dir: URL, captureStatus: TrackStatus? = nil, notes: [String] = []) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self)
            .write(to: dir.appendingPathComponent("transcript.json"), options: .atomic)
        try Data(rendered(title: dir.lastPathComponent, captureStatus: captureStatus, notes: notes).utf8)
            .write(to: dir.appendingPathComponent("transcript.md"), options: .atomic)
    }

    func rendered(title: String, captureStatus: TrackStatus? = nil, notes: [String] = []) -> String {
        var lines = ["# \(title)", "", "engine: \(engine) (\(model))"]
        if let captureStatus, captureStatus != .complete {
            lines.append("capture: \(captureStatus.rawValue)")
        }
        lines += notes.map { "warning: \($0)" }
        lines.append("")
        var file: String?
        for seg in segments {
            if let name = seg.file, name != file {
                file = name
                lines += ["## \(name)", ""]
            }
            let speaker = seg.speaker.isEmpty ? "" : " \(seg.speaker):"
            lines.append("**[\(Self.clock(seg.start_ms))]\(speaker)** \(seg.text)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// The finished transcript of a session folder, if there is one.
    static func read(from dir: URL) -> Transcript? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("transcript.json")) else { return nil }
        return try? JSONDecoder().decode(Transcript.self, from: data)
    }

    /// Plain text for the clipboard.
    func plain() -> String {
        var file: String?
        return segments.map { segment in
            let speaker = segment.speaker.isEmpty ? "" : " \(Self.name(segment.speaker)):"
            let line = "[\(Self.clock(segment.start_ms))]\(speaker) \(segment.text)"
            guard let name = segment.file, name != file else { return line }
            defer { file = name }
            return (file == nil ? "" : "\n") + "\(name)\n\(line)"
        }
        .joined(separator: "\n")
    }

    /// Speaker label as shown to the user: "Me", "Them".
    static func name(_ speaker: String) -> String {
        speaker.prefix(1).uppercased() + speaker.dropFirst()
    }

    static func clock(_ ms: Int) -> String {
        let total = ms / 1000
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}
