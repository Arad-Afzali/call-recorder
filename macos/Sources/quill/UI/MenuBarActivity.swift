import ActivityKit
import CallActivity
import Foundation

/// The Live Activity in the menu bar, there only while the app records or
/// writes a text. Needs macOS 27.3; on older versions nothing is shown.
@MainActor
final class MenuBarActivity {
    enum Phase { case recording, transcribing }

    private struct Shown: Equatable {
        var phase: Phase
        var since: Date
        var warning: String?
    }

    /// Without news for this long, macOS marks the activity as stale and the
    /// widget says that the app stopped.
    private static let staleAfter: TimeInterval = 90

    private var shown: Shown?
    private var renewed = Date.distantPast
    /// Updates run one after another, or an old one could arrive last.
    private var last: Task<Void, Never>?

    /// Called often; it only does something on a change, or to stay fresh.
    func show(_ phase: Phase, since: Date, warning: String? = nil) {
        guard #available(macOS 27.3, *), Bundle.main.bundleURL.pathExtension == "app" else { return }
        let new = Shown(phase: phase, since: since, warning: warning)
        guard new != shown || Date().timeIntervalSince(renewed) > Self.staleAfter / 3 else { return }
        shown = new
        renewed = Date()
        let state = CallActivity.ContentState(
            phase: phase == .recording ? .recording : .transcribing, since: since, warning: warning)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter))
        enqueue {
            if let activity = Activity<CallActivity>.activities.first(where: { $0.activityState != .ended && $0.activityState != .dismissed }) {
                await activity.update(content)
                return
            }
            do {
                _ = try Activity.request(attributes: CallActivity(), content: content)
            } catch {
                FileHandle.standardError.write(Data("no Live Activity: \(error)\n".utf8))
            }
        }
    }

    /// Also clears one that a crash left behind.
    func hide() {
        guard #available(macOS 27.3, *), Bundle.main.bundleURL.pathExtension == "app" else { return }
        shown = nil
        enqueue {
            for activity in Activity<CallActivity>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Before the app quits: wait a moment, or the activity would stay.
    func hideAndWait() {
        hide()
        guard let last else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await last.value
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        last = Task.detached { [last] in
            await last?.value
            await work()
        }
    }
}
