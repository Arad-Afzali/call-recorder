import AppKit
import ArgumentParser
import Foundation

@main
struct Quill: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "quill",
        abstract: "Local meeting recorder + transcriber. Records mic and system audio as two tracks, then transcribes on-device.",
        subcommands: [Run.self, TranscribeFile.self, Doctor.self],
        defaultSubcommand: Run.self
    )
}

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Open the app (default)."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    func run() throws {
        // ArgumentParser invokes run() on the main thread; promote that fact
        // to the type system so AppKit calls are cleanly isolated.
        MainActor.assumeIsolated { runMain() }
    }

    @MainActor
    private func runMain() {
        AppModel.folderOverride = out

        // ^C from a terminal and a plain `kill` quit like the menu does, so a
        // recording is finished properly.
        let signals = [SIGINT, SIGTERM].map { number in
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    AppModel.shared.stop()
                    NSApp.terminate(nil)
                }
            }
            source.resume()
            signal(number, SIG_IGN)
            return source
        }
        defer { withExtendedLifetime(signals) {} }

        // AppKit would take `run --out` for files to open, and show no window.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
        RecorderApp.main()
    }
}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check microphone, system audio, and recordings folder."
    )

    func run() throws {
        let checks = DoctorReport.run(recordingsRoot: Config.resolveRoot(cliOverride: nil))
        DoctorReport.print(checks)
        if !DoctorReport.allOK(checks) {
            throw ExitCode(1)
        }
    }
}

/// For recordings made elsewhere, such as a phone in a meeting room: the text
/// goes next to the audio, without speakers. A quill session folder works too.
struct TranscribeFile: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe an audio file, or a session folder again."
    )

    @Argument(help: "Audio file or session folder.", completion: .file())
    var path: String

    /// Blocks until done: an async root command would take `run` off the main
    /// thread, which AppKit needs.
    func run() throws {
        let done = DispatchSemaphore(value: 0)
        let failure = Failure()
        Task.detached {
            do { try await transcribe() } catch { failure.error = error }
            done.signal()
        }
        done.wait()
        if let error = failure.error { throw error }
    }

    /// Written before the semaphore is signalled, read after.
    private final class Failure: @unchecked Sendable {
        var error: Error?
    }

    private func transcribe() async throws {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
            throw ValidationError("no such file: \(url.path)")
        }
        if isFolder.boolValue {
            try await TranscriptionCoordinator().transcribe(url)
            print(url.appendingPathComponent("transcript.md").path)
            return
        }
        let engine = try TranscriptionCoordinator.configuredEngine()
        try await engine.prepare()
        let segments = try await engine.transcribe(SpeechRegions.load(url)) { _, _ in }
        await engine.release()
        let text = Transcript(
            engine: engine.name, model: engine.model,
            created_at: ISO8601DateFormatter().string(from: Date()),
            segments: Transcript.shifted(segments, speaker: "", offsetMs: 0)
        ).rendered(title: url.deletingPathExtension().lastPathComponent)
        let out = url.deletingPathExtension().appendingPathExtension("md")
        guard !FileManager.default.fileExists(atPath: out.path) else {
            throw ValidationError("\(out.path) already exists")
        }
        try Data(text.utf8).write(to: out, options: .atomic)
        print(out.path)
    }
}
