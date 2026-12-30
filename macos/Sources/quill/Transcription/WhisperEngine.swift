import Foundation

/// Whisper large-v3-turbo through `mlx-whisper`, a Python tool installed once
/// with `uv tool install mlx-whisper`. It runs as a separate process, so its
/// memory is gone as soon as a track is done.
struct WhisperEngine: TranscriptionEngine {
    enum EngineError: Error, CustomStringConvertible {
        case notInstalled
        case failed(Int32, String)

        var description: String {
            switch self {
            case .notInstalled:
                return "mlx-whisper not found: run `uv tool install mlx-whisper`, or set transcription.engine to parakeet"
            case .failed(let status, let log):
                return "whisper exited with \(status): \(log.suffix(500))"
            }
        }
    }

    let name = "whisper"
    let model = "mlx-community/whisper-large-v3-turbo"
    /// Names and terms Whisper would otherwise misspell.
    let words: [String]
    /// Language code, or nil to detect it.
    var language: String?

    func prepare() async throws {
        guard Self.python() != nil else { throw EngineError.notInstalled }
    }

    func release() async {}

    func transcribe(
        _ samples: [Float], progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> [TranscriptSegment] {
        guard let python = Self.python() else { throw EngineError.notInstalled }
        let regions = SpeechRegions.find(in: samples)
        guard !regions.isEmpty else { return [] }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("quill-whisper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        try SpeechRegions.muted(samples, outside: regions).withUnsafeBytes { Data($0) }.write(to: work.appendingPathComponent("audio.f32"))
        let job = Job(
            model: model,
            prompt: words.isEmpty ? nil : words.joined(separator: ", ") + ".",
            words: words,
            language: language,
            regions: SpeechRegions.joined(regions, limit: 28).map { [$0.start, $0.end] }
        )
        try JSONEncoder().encode(job).write(to: work.appendingPathComponent("job.json"))
        try Data(Self.script.utf8).write(to: work.appendingPathComponent("run.py"))

        let task = Process()
        task.executableURL = python
        task.arguments = [
            "-I", work.appendingPathComponent("run.py").path, work.path,
            String(ProcessInfo.processInfo.processIdentifier),
        ]
        let logURL = work.appendingPathComponent("log.txt")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        task.standardError = log
        // The script prints "done total" after each piece.
        let output = Pipe()
        task.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            if let (done, total) = Self.progress(in: String(decoding: data, as: UTF8.self)) { progress(done, total) }
        }
        defer { output.fileHandleForReading.readabilityHandler = nil }
        let status: Int32 = try await withCheckedThrowingContinuation { done in
            task.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try task.run() } catch { done.resume(throwing: error) }
        }
        try? log.close()
        guard status == 0 else {
            throw EngineError.failed(status, (try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
        }
        let result = try Data(contentsOf: work.appendingPathComponent("out.json"))
        return try JSONDecoder().decode([Span].self, from: result)
            .map { TranscriptSegment(start: $0.start, end: $0.end, text: $0.text) }
    }

    /// The last "done total" line in what the script printed.
    static func progress(in text: String) -> (done: Int, total: Int)? {
        for line in text.split(separator: "\n").reversed() {
            let numbers = line.split(separator: " ").map { Int($0) }
            if numbers.count == 2, let done = numbers[0], let total = numbers[1], total > 0 { return (done, total) }
        }
        return nil
    }

    // MARK: -

    private struct Job: Encodable {
        let model: String
        let prompt: String?
        let words: [String]
        let language: String?
        let regions: [[Double]]
    }

    private struct Span: Decodable {
        let start: Double
        let end: Double
        let text: String
    }

    /// The Python that `uv tool install` or pipx set up for mlx-whisper: it
    /// sits beside the real `mlx_whisper` command.
    static func python() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // Launched at login, PATH holds only the system folders.
        let folders =
            ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for folder in folders {
            let command = URL(fileURLWithPath: folder).appendingPathComponent("mlx_whisper")
            guard FileManager.default.isExecutableFile(atPath: command.path) else { continue }
            let python = command.resolvingSymlinksInPath().deletingLastPathComponent()
                .appendingPathComponent("python")
            if FileManager.default.isExecutableFile(atPath: python.path) { return python }
        }
        return nil
    }

    /// One call per piece, because Whisper applies the prompt only to the
    /// first 30 seconds of a call.
    private static let script = """
        import json, os, re, shutil, sys, threading, time

        # If the app quits or crashes, stop too and take the audio copy along.
        def give_up():
            shutil.rmtree(sys.argv[1], ignore_errors=True)
            os._exit(1)

        def follow_app(app):
            while os.getppid() == app:
                time.sleep(1)
            give_up()

        def report(done, total):
            try:
                print(done, total, flush=True)
            except OSError:
                give_up()  # nobody reads it any more: the app is gone

        threading.Thread(target=follow_app, args=(int(sys.argv[2]),), daemon=True).start()
        import numpy as np

        # Online only the first time, to download the model.
        os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")
        work = sys.argv[1]
        job = json.load(open(os.path.join(work, "job.json")))
        from huggingface_hub import snapshot_download
        try:
            model = snapshot_download(job["model"], local_files_only=True)
        except Exception:
            model = snapshot_download(job["model"])
        import mlx_whisper

        rate = 16000
        audio = np.fromfile(os.path.join(work, "audio.f32"), dtype=np.float32)
        language = job.get("language")
        prompt = job.get("prompt")
        listed = set(re.findall(r"\\w+", " ".join(job["words"]).lower()))

        # One retry when Whisper is unsure. Its usual five take up to ten seconds
        # a piece, and on noise they only give other nonsense.
        def run(piece, prompt):
            return mlx_whisper.transcribe(
                piece, path_or_hf_repo=model, initial_prompt=prompt,
                condition_on_previous_text=False, language=language, verbose=None,
                temperature=(0.0, 0.4),
            )["segments"]

        def loops(s):
            return s["compression_ratio"] > 2.4

        def suspicious(segments):
            # On music or noise Whisper may repeat itself, or say the list.
            said = re.findall(r"\\w+", " ".join(s["text"] for s in segments).lower())
            from_list = sum(w in listed for w in said)
            return any(loops(s) for s in segments) or (from_list >= 3 and from_list > 0.3 * len(said))

        # Pieces of at most 28 s, cut at the quietest moment near the end.
        pieces = []
        for start, end in job["regions"]:
            a, stop = int(start * rate), int(end * rate)
            while stop - a > 28 * rate:
                lo, hi = a + 20 * rate, a + 28 * rate
                frames = audio[lo:hi].reshape(-1, 1600)
                b = lo + int(np.argmin((frames ** 2).mean(axis=1))) * 1600 + 800
                pieces.append((a, b))
                a = b
            pieces.append((a, stop))

        out, failed = [], 0
        report(0, len(pieces))
        for done, (a, b) in enumerate(pieces, 1):
            # One bad piece must not cost the rest of the call.
            try:
                segments = run(audio[a:b], prompt)
                if prompt and suspicious(segments):
                    segments = run(audio[a:b], None)
                # In a snippet of a click or a breath it guesses "Thank you",
                # and its own confidence is very low.
                short = b - a < 3 * rate
                segments = [s for s in segments if not loops(s) and not (short and s["avg_logprob"] < -0.9)]
            except Exception as error:
                print("piece at", a / rate, "failed:", error, file=sys.stderr)
                failed += 1
                segments = [{"start": 0, "end": (b - a) / rate, "text": "[This part could not be transcribed.]"}]
            for s in segments:
                text = s["text"].strip()
                if text:
                    out.append({
                        "start": a / rate + s["start"],
                        "end": min(b / rate, a / rate + s["end"]),
                        "text": text,
                    })
            report(done, len(pieces))
        if pieces and failed == len(pieces):
            sys.exit(1)
        with open(os.path.join(work, "out.json"), "w") as f:
            json.dump(out, f)
        """
}
