import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct SessionActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionActivityAttributes.self) { context in
            SessionLockScreenView(attributes: context.attributes, state: context.state.shown(isStale: context.isStale))
                .widgetURL(DeepLink.provider(context.attributes.usageRoute).url)
        } dynamicIsland: { context in
            let attributes = context.attributes
            let state = context.state.shown(isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    SessionIslandExpandedLeading(attributes: attributes, isStale: state.isStale)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SessionIslandExpandedTrailing(state: state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    SessionIslandExpandedBottom(attributes: attributes, state: state)
                }
            } compactLeading: {
                SessionIslandCompactLeading(attributes: attributes, state: state)
            } compactTrailing: {
                SessionIslandCompactTrailing(state: state)
            } minimal: {
                SessionIslandMinimal(attributes: attributes, state: state)
            }
            .widgetURL(DeepLink.provider(attributes.usageRoute).url)
            .keylineTint(SessionActivityIslandStyle.keylineColor(attributes: attributes, state: state))
        }
        .supplementalActivityFamilies([.small])
    }
}

struct FollowUsageControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.tokenroom.follow") {
            ControlWidgetButton(action: FollowUsageIntent()) {
                Label("Follow Usage", systemImage: "gauge.with.dots.needle.67percent")
            }
        }
        .displayName("Follow Usage")
        .description("Shows your most urgent limit on the Lock Screen until it resets.")
    }
}
