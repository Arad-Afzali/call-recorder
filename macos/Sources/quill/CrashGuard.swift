import Foundation

/// Opens the app again if it dies in the middle of a recording. The new start
/// saves the cut recording, and clears the menu bar, which would otherwise go
/// on showing a recording that is no longer running.
final class CrashGuard {
    private let shell = Process()
    private let alive = Pipe()

    /// `file` exists as long as the recording is not finished properly.
    init?(watching file: URL, app: URL = Bundle.main.bundleURL, arguments: [String] = []) {
        guard app.pathExtension == "app" else { return nil }
        // The pipe closes when this process ends, however it ends.
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = [
            "-c", "read -r _; [ -e \"$1\" ] || exit 0; app=$2; shift 2; sleep 1; exec /usr/bin/open \"$app\" --args \"$@\"",
            "sh", file.path, app.path,
        ] + arguments
        shell.standardInput = alive
        do { try shell.run() } catch { return nil }
    }

    var isWatching: Bool { shell.isRunning }

    /// Call it when the recording has been saved.
    func stop() {
        shell.terminate()
        try? alive.fileHandleForWriting.close()
    }
}
