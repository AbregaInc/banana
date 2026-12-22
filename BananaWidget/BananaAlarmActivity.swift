import ActivityKit
import AlarmKit
import SwiftUI
import WidgetKit

struct BananaAlarmActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BananaAlarmAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: "alarm.fill")
                    .font(.title2)
                    .foregroundStyle(context.attributes.tintColor)
                    .accessibilityLabel("Alarm")
                Text(context.attributes.presentation.alert.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .padding()
            .activityBackgroundTint(.black.opacity(0.6))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "alarm.fill")
                        .foregroundStyle(context.attributes.tintColor)
                        .accessibilityLabel("Alarm")
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.presentation.alert.title)
                        .font(.headline)
                }
            } compactLeading: {
                Image(systemName: "alarm.fill")
                    .foregroundStyle(context.attributes.tintColor)
                    .accessibilityLabel("Alarm")
            } compactTrailing: {
                Text(context.attributes.presentation.alert.title)
                    .font(.caption2)
            } minimal: {
                Image(systemName: "alarm.fill")
                    .foregroundStyle(context.attributes.tintColor)
                    .accessibilityLabel(Text(context.attributes.presentation.alert.title))
            }
        }
    }
}
