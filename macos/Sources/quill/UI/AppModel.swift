import AVFoundation
import AppKit
import Observation

/// Owns the current recording, the transcription queue and the list of
/// recordings. The windows only read from it and call its actions.
@MainActor
@Observable
final class AppModel {
    enum Phase { case idle, starting, recording }

    /// `quill run --out`, set before the app starts.
    static var folderOverride: String?
    static let shared = AppModel()

    private(set) var phase = Phase.idle
    private(set) var elapsed = 0
    private(set) var capture = RecordingSession.CaptureStatus.allHealthy
    private(set) var micLevel = 0.0
    private(set) var callLevel = 0.0

    private(set) var recordings: [Recording] = []
    private(set) var transcribing: String?
    private(set) var failed: Set<String> = []
    var selection: String?
    /// Shown in an alert until dismissed.
    var problem: String?

    @ObservationIgnored private let transcription = TranscriptionCoordinator()
    @ObservationIgnored private var session: RecordingSession?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var activity: NSObjectProtocol?

    /// Read each time, so a folder changed in Settings is used at once.
    var root: URL { Config.resolveRoot(cliOverride: Self.folderOverride) }

    /// Load the list and pick up recordings that still have no transcript.
    func launch() {
        reload()
        selection = recordings.first?.id
        Task { [transcription, root] in
            await transcription.setStatusHandler { status in
                Task { @MainActor [weak self] in self?.show(status) }
            }
            await transcription.resumePending(root: root)
        }
    }

    func reload() {
        recordings = Recording.all(in: root)
        if let selection, !recordings.contains(where: { $0.id == selection }) { self.selection = nil }
    }

    // MARK: - Recording

    func toggle() {
        switch phase {
        case .idle: Task { await start() }
        case .starting: break
        case .recording: stop()
        }
    }

    private func start() async {
        guard phase == .idle else { return }
        phase = .starting
        // Asked before capture starts: until it is answered, macOS delivers
        // silence, and the beginning of the call would be lost.
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            phase = .idle
            problem =
                "Call Recorder may not use the microphone. Allow it in System Settings, Privacy & Security, Microphone."
            return
        }
        do {
            let new = try RecordingSession(root: root)
            new.onStatus = { [weak self] in self?.capture = $0 }
            new.onDegraded = { kind in
                notifyUser(
                    title: "The \(kind.label) was lost",
                    body: "It could not be restarted. The recording will be marked incomplete.")
                NSApp.requestUserAttention(.informationalRequest)
            }
            new.onSilent = { kind in
                notifyUser(
                    title: "No sound from the \(kind == .mic ? "microphone" : "call")",
                    body: kind == .mic
                        ? "Check that the microphone is not muted."
                        : "If the others are talking, stop and start the recording again.")
                NSApp.requestUserAttention(.informationalRequest)
            }
            try new.start()
            session = new
        } catch {
            phase = .idle
            problem = "The recording did not start: \(error)"
            return
        }
        capture = .allHealthy
        elapsed = 0
        phase = .recording
        // Without this macOS slows down the timers of an app in the
        // background, and may put the Mac to sleep in the middle of a call.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Recording a call")
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        tick()
    }

    func stop() {
        guard let session else { return }
        let result = session.stop()
        self.session = nil
        ticker?.invalidate()
        ticker = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        phase = .idle
        capture = .allHealthy
        micLevel = 0
        callLevel = 0
        NSApp.dockTile.badgeLabel = nil

        if result.status == .incomplete {
            notifyUser(title: "The recording is incomplete", body: "Part of the call was not captured.")
        }
        reload()
        selection = result.dir.lastPathComponent
        Task { [transcription] in await transcription.enqueue(result.dir) }
    }

    private func tick() {
        guard let session else { return }
        micLevel = Self.meter(session.level(.mic))
        callLevel = Self.meter(session.level(.system))
        let seconds = Int(Date().timeIntervalSince(session.startedAt))
        if seconds != elapsed { elapsed = seconds }
        let badge = capture == .allHealthy || (capture.display == .healthy && capture.silentTrack == nil) ? "REC" : "!"
        if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
    }

    /// Loudness as a share of the bar: -48 dBFS is empty, 0 dBFS is full.
    static func meter(_ level: Float) -> Double {
        guard level > 0 else { return 0 }
        return min(1, max(0, (20 * log10(Double(level)) + 48) / 48))
    }

    // MARK: - Transcripts

    /// Transcribe again, for example after adding words or changing language.
    func transcribe(_ recording: Recording) {
        failed.remove(recording.id)
        Task { [transcription] in await transcription.enqueue(recording.dir, evenIfDisabled: true) }
    }

    func add(_ file: URL) {
        let root = root
        Task {
            do {
                let dir = try await Task.detached { try Recording.add(file, to: root) }.value
                reload()
                selection = dir.lastPathComponent
                await transcription.enqueue(dir, evenIfDisabled: true)
            } catch {
                problem = "\(file.lastPathComponent) could not be read as audio."
            }
        }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose a recording to transcribe"
        panel.prompt = "Transcribe"
        if panel.runModal() == .OK, let url = panel.url { add(url) }
    }

    private func show(_ status: TranscriptionCoordinator.Status) {
        switch status {
        case .idle:
            transcribing = nil
        case .transcribing(let name, _):
            transcribing = name
            failed.remove(name)
        case .failed(let name):
            transcribing = nil
            failed.insert(name)
        }
        reload()
    }
}
