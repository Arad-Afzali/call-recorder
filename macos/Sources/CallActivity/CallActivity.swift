import ActivityKit
import Foundation

/// What the Live Activity in the menu bar shows. The app starts and updates
/// it; the widget extension draws it.
@available(macOS 27.3, *)
public struct CallActivity: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public enum Phase: String, Codable, Sendable { case recording, transcribing }

        public var phase: Phase
        /// When this phase began. The time on screen counts by itself from here.
        public var since: Date
        /// Something to look at, such as a side without sound.
        public var warning: String?

        public init(phase: Phase, since: Date, warning: String? = nil) {
            self.phase = phase
            self.since = since
            self.warning = warning
        }
    }

    public init() {}
}
