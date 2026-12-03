import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct ProbeWidgets: WidgetBundle {
    var body: some Widget {
        ProbeLiveActivity()
    }
}

struct ProbeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ProbeAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: "arrow.turn.up.right").font(.title2)
                VStack(alignment: .leading) {
                    Text(context.attributes.name).font(.headline)
                    Text(context.state.label).font(.subheadline)
                }
                Spacer()
                Text("step \(context.state.step)").monospacedDigit()
                Button(intent: ProbeToggleIntent()) {
                    Image(systemName: context.state.playing ? "pause.fill" : "play.fill")
                }
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.7))
            .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "arrow.turn.up.right")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.step)").monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.state.label)
                        Spacer()
                        Button(intent: ProbeStepIntent()) { Text("Step") }
                        Button(intent: ProbeToggleIntent()) {
                            Image(systemName: context.state.playing ? "pause.fill" : "play.fill")
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: "arrow.turn.up.right")
            } compactTrailing: {
                Text("S\(context.state.step)").monospacedDigit()
            } minimal: {
                Text("\(context.state.step)")
            }
        }
    }
}
