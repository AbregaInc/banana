import WidgetKit
import SwiftUI

@main
struct BananaWidgetBundle: WidgetBundle {
    var body: some Widget {
        BananaAlarmActivity()
        NextMeetingWidget()
        DayGridWidget()
    }
}
