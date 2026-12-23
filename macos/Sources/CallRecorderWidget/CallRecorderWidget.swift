import ActivityKit
import CallActivity
import SwiftUI
import WidgetKit

@main
struct CallRecorderWidgets: WidgetBundle {
    var body: some Widget {
        if #available(macOS 27.3, *) {
            CallActivityWidget()
        }
    }
}

@available(macOS 27.3, *)
struct CallActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CallActivity.self) { context in
            HStack(spacing: 12) {
                Symbol(context: context).font(.title2)
                Label(context: context)
                Spacer()
                Clock(context: context).font(.title3)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Symbol(context: context).font(.title2) }
                DynamicIslandExpandedRegion(.center) { Label(context: context) }
                DynamicIslandExpandedRegion(.trailing) { Clock(context: context).font(.title3) }
            } compactLeading: {
                Symbol(context: context)
            } compactTrailing: {
                Clock(context: context, width: 44)
            } minimal: {
                Symbol(context: context)
            }
        }
    }
}

/// Every view gets the context, because an activity whose app is gone is
/// stale, and must not claim that the call is still being recorded.
@available(macOS 27.3, *)
private struct Symbol: View {
    let context: ActivityViewContext<CallActivity>

    var body: some View {
        if context.isStale || context.state.warning != nil {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        } else if context.state.phase == .recording {
            Image(systemName: "record.circle").foregroundStyle(.red)
        } else {
            Image(systemName: "text.bubble").foregroundStyle(.blue)
        }
    }
}

@available(macOS 27.3, *)
private struct Label: View {
    let context: ActivityViewContext<CallActivity>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var title: String {
        if context.isStale { return "Call Recorder stopped" }
        return context.state.phase == .recording ? "Recording" : "Writing the text"
    }

    private var detail: String {
        if context.isStale { return "Open the app to finish." }
        return context.state.warning ?? "Call Recorder"
    }
}

@available(macOS 27.3, *)
private struct Clock: View {
    let context: ActivityViewContext<CallActivity>
    /// The text would take all the room it can get.
    var width: CGFloat = 80

    var body: some View {
        if !context.isStale {
            Text(timerInterval: context.state.since...context.state.since.addingTimeInterval(86400), countsDown: false)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: width)
        }
    }
}
