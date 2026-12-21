import ActivityKit
import SwiftUI
import WidgetKit

@main
struct BetagsActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MatchAttributes.self) { context in
            VStack(spacing: 10) {
                HStack {
                    Text("BETAGS").font(.caption.bold()).foregroundStyle(Color(red: 0.35, green: 0.96, blue: 0.81))
                    Spacer()
                    Text(context.isStale ? "Sin actualizar" : context.state.label)
                        .font(.caption.bold()).foregroundStyle(context.isStale ? Color.orange : Color.white)
                }
                HStack {
                    Text(context.attributes.home).font(.subheadline.weight(.semibold))
                        .lineLimit(2).frame(maxWidth: .infinity)
                    Text(context.state.score).font(.system(size: 31, weight: .bold, design: .rounded))
                        .monospacedDigit().fixedSize()
                    Text(context.attributes.away).font(.subheadline.weight(.semibold))
                        .lineLimit(2).frame(maxWidth: .infinity)
                }
            }
            .foregroundStyle(.white).padding(16)
            .activityBackgroundTint(Color(red: 0.035, green: 0.10, blue: 0.14))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.attributes.home).font(.caption).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.away).font(.caption).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.score).font(.title2.bold()).monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.isStale ? "BETAGS · Sin actualizar" : "BETAGS · " + context.state.label)
                        .font(.caption)
                }
            } compactLeading: {
                Image(systemName: "soccerball").foregroundStyle(.mint)
            } compactTrailing: {
                Text(context.state.score).font(.caption.bold()).monospacedDigit()
            } minimal: {
                Image(systemName: "soccerball").foregroundStyle(.mint)
            }
        }
    }
}
