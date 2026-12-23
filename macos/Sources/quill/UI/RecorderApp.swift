import SwiftUI

/// The app itself: one main window and the Settings window.
struct RecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        let model = AppModel.shared
        Window("Call Recorder", id: "main") {
            MainView(model: model)
                .frame(minWidth: 700, minHeight: 420)
        }
        .defaultSize(width: 920, height: 600)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(model.phase == .recording ? "Stop Recording" : "Start Recording") { model.toggle() }
                    .keyboardShortcut("r")
                    .disabled(model.phase == .starting)
                Button("Transcribe a File…") { model.chooseFile() }
                    .keyboardShortcut("o")
                Divider()
                Button("Show Recordings in Finder") {
                    try? FileManager.default.createDirectory(at: model.root, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(model.root)
                }
            }
            CommandGroup(replacing: .help) {}
        }

        Settings {
            SettingsView(model: model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        Notifier.shared.prepare()
        AppModel.shared.launch()
    }

    func applicationWillTerminate(_ notification: Notification) { AppModel.shared.leaveMenuBar() }

    /// Closing the window must never end a recording.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        guard model.phase == .recording else { return .terminateNow }
        // Logging out or shutting down does not wait for an answer.
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: kAEQuitReason)
        if reason != nil {
            model.stop()
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = "A call is being recorded"
        alert.informativeText = "If you quit, the recording stops here. The text is written the next time you open the app."
        alert.addButton(withTitle: "Keep Recording")
        alert.addButton(withTitle: "Stop and Quit")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        model.stop()
        return .terminateNow
    }
}
