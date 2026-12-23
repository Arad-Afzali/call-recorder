import Foundation

/// Notices when one side of a call has gone quiet although it should not be.
/// A process tap can keep delivering correctly timed zeros after the call app's
/// sound stops reaching it, so transport health alone never sees the loss.
///
/// The microphone always carries some room noise, so exact digital silence on
/// it is a fault by itself. The call's side is legitimately silent when nobody
/// talks, so it only counts while the microphone hears speech.
///
/// Pure and clock-free like `TrackHealthMachine`: the session feeds it both
/// tracks once a second.
struct SilenceAlarm: Sendable {
    /// One stretch of missing sound, on the session clock. `endMs` is nil while
    /// it lasts, or when it lasted until the recording stopped.
    struct Episode: Equatable, Sendable {
        let kind: TrackKind
        let startMs: Int
        var endMs: Int?

        var summary: String {
            let end = endMs.map(Self.clock) ?? "the end"
            return "no sound from the \(kind == .mic ? "microphone" : "call") from \(Self.clock(startMs)) to \(end)"
        }

        private static func clock(_ ms: Int) -> String {
            let s = ms / 1000
            return s >= 3600
                ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
                : String(format: "%d:%02d", s / 60, s % 60)
        }
    }

    let policy: CapturePolicy
    private(set) var episodes: [Episode] = []

    init(policy: CapturePolicy) {
        self.policy = policy
    }

    /// The side that is silent right now, microphone first.
    var silentTrack: TrackKind? {
        TrackKind.allCases.first { open($0) != nil }
    }

    /// Returns the tracks whose alarm was raised by this tick.
    mutating func tick(nowMs now: Int, mic: TelemetrySnapshot, system: TelemetrySnapshot) -> [TrackKind] {
        var raised: [TrackKind] = []
        if update(.mic, nowMs: now, track: mic, raise: mic.zeroRunMs >= policy.micSilenceAlarmMs) {
            raised.append(.mic)
        }
        // Speech on our side since the call went quiet.
        let spokeMeanwhile = mic.lastSpeechMs.map { now - $0 <= system.zeroRunMs } ?? false
        if update(
            .system, nowMs: now, track: system,
            raise: system.zeroRunMs >= policy.callSilenceAlarmMs && spokeMeanwhile
        ) {
            raised.append(.system)
        }
        return raised
    }

    private func open(_ kind: TrackKind) -> Int? {
        episodes.lastIndex { $0.kind == kind && $0.endMs == nil }
    }

    private mutating func update(_ kind: TrackKind, nowMs now: Int, track: TelemetrySnapshot, raise: Bool) -> Bool {
        if let i = open(kind) {
            // A fresh segment also counts zero until its first buffer, so
            // sound is back only once something was written.
            if track.zeroRunMs == 0, track.lastWriteMs != nil { episodes[i].endMs = now }
            return false
        }
        guard raise else { return false }
        episodes.append(Episode(kind: kind, startMs: max(0, now - track.zeroRunMs), endMs: nil))
        return true
    }
}
