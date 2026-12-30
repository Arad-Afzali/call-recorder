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
    private(set) var progress: TranscriptionCoordinator.Progress?
    private(set) var failed: Set<String> = []
    var selection: String?
    /// Several files waiting for an order, shown in a sheet.
    var batch: FileBatch?
    /// Shown in an alert until dismissed.
    var problem: String?

    @ObservationIgnored private let transcription = TranscriptionCoordinator()
    @ObservationIgnored private var session: RecordingSession?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private let menuBar = MenuBarActivity()
    @ObservationIgnored private var crashGuard: CrashGuard?
    @ObservationIgnored private var transcribingSince = Date()
    @ObservationIgnored private var menuBarTimer: Timer?

    /// Read each time, so a folder changed in Settings is used at once.
    var root: URL { Config.resolveRoot(cliOverride: Self.folderOverride) }

    /// Load the list and pick up recordings that still have no transcript.
    func launch() {
        reload()
        selection = recordings.first?.id
        menuBar.hide()
        // Keeps the activity fresh during a long transcription.
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMenuBar() }
        }
        RunLoop.main.add(timer, forMode: .common)
        menuBarTimer = timer
        Task { [transcription, root] in
            await transcription.setStatusHandler { status in
                Task { @MainActor [weak self] in self?.show(status) }
            }
            // A recording that a crash cut short becomes a normal one first.
            let recovered = await Task.detached { Recovery.run(in: root) }.value
            if let newest = recovered.map(\.lastPathComponent).max() {
                reload()
                selection = newest
                notifyUser(
                    title: "A recording was saved",
                    body: "The app stopped in the middle of a call. Everything up to then is there. If the call is still going, start a new recording.")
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
            crashGuard = CrashGuard(
                watching: new.dir.appendingPathComponent(RecordingJournal.fileName),
                arguments: Self.folderOverride.map { ["run", "--out", $0] } ?? [])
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
        crashGuard?.stop()
        crashGuard = nil
        ticker?.invalidate()
        ticker = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        phase = .idle
        capture = .allHealthy
        micLevel = 0
        callLevel = 0
        NSApp.dockTile.badgeLabel = nil
        // The text comes next. Saying so now keeps one activity on screen
        // instead of a new one, which macOS refuses in the background.
        if transcribing == nil, Config.transcriptionEnabled() {
            transcribing = result.dir.lastPathComponent
            transcribingSince = Date()
        }
        updateMenuBar()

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
        updateMenuBar()
    }

    /// What is wrong with the recording right now.
    var warning: String? {
        switch capture.display {
        case .recovering(let kind): return "Restarting the \(kind.label)"
        case .degraded(let kind): return "The \(kind.label) was lost"
        case .healthy: break
        }
        return capture.silentTrack.map { "No sound from the \($0 == .mic ? "microphone" : "call")" }
    }

    private func updateMenuBar() {
        if let session {
            menuBar.show(.recording, since: session.startedAt, warning: warning)
        } else if transcribing != nil {
            menuBar.show(.transcribing, since: transcribingSince)
        } else {
            menuBar.hide()
        }
    }

    /// Before the app quits.
    func leaveMenuBar() { menuBar.hideAndWait() }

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

    /// Chosen or dropped files. One is transcribed at once; several first get
    /// an order in a sheet.
    func offer(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            let read = await Task.detached { VoiceFile.sorted(urls).map { ($0, VoiceFile($0)) } }.value
            let files = read.compactMap(\.1)
            let unreadable = read.filter { $0.1 == nil }.map(\.0.lastPathComponent)
            if batch != nil {
                batch?.files += files
                batch?.unreadable += unreadable
            } else if files.isEmpty {
                problem = "\(unreadable.joined(separator: ", ")) could not be read as audio."
            } else if urls.count == 1 {
                add([files.map(\.url)])
            } else {
                batch = FileBatch(files: files, unreadable: unreadable)
            }
        }
    }

    /// The sheet's Transcribe button.
    func addBatch() {
        guard let batch else { return }
        self.batch = nil
        let urls = batch.files.map(\.url)
        add(batch.joined ? [urls] : urls.map { [$0] })
    }

    /// Each group of files becomes one recording, transcribed in this order.
    private func add(_ groups: [[URL]]) {
        let root = root
        Task {
            var first: String?
            for files in groups {
                do {
                    let dir = try await Task.detached { try Recording.add(files, to: root) }.value
                    reload()
                    if first == nil {
                        first = dir.lastPathComponent
                        selection = first
                    }
                    await transcription.enqueue(dir, evenIfDisabled: true)
                } catch {
                    problem = "\(files.map(\.lastPathComponent).joined(separator: ", ")) could not be added: \(error.localizedDescription)"
                }
            }
        }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        panel.message = "Choose one or more voice files"
        panel.prompt = "Add"
        if panel.runModal() == .OK { offer(panel.urls) }
    }

    private func show(_ status: TranscriptionCoordinator.Status) {
        if case .progress(let now) = status {
            if transcribing != nil { progress = now }
            return
        }
        progress = nil
        switch status {
        case .idle:
            transcribing = nil
        case .transcribing(let name, _):
            if transcribing != name { transcribingSince = Date() }
            transcribing = name
            failed.remove(name)
        case .failed(let name):
            transcribing = nil
            failed.insert(name)
        case .progress:
            break
        }
        updateMenuBar()
        reload()
    }
}
