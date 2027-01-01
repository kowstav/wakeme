import SwiftUI
import WakeMeCore
import WidgetKit

/// The next wake-up set on this phone, on the Home Screen, Lock Screen and in StandBy. It shows what
/// the app wrote to the app group; tapping it opens the app. It never claims an alarm that isn't armed.
@main
struct WakeMeWidgets: WidgetBundle {
    var body: some Widget { NextWakeUpWidget() }
}

struct NextWakeUpEntry: TimelineEntry {
    let date: Date
    let item: UpcomingAlarms.Item?
}

struct NextWakeUpProvider: TimelineProvider {
    private func stored() -> UpcomingAlarms { .load(UserDefaults(suiteName: UpcomingAlarms.appGroup)) }

    func placeholder(in context: Context) -> NextWakeUpEntry {
        let morning = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 7, minute: 0), matchingPolicy: .nextTime)
        return NextWakeUpEntry(date: Date(), item: morning.map { .init(fireAt: $0, label: "") })
    }

    func getSnapshot(in context: Context, completion: @escaping (NextWakeUpEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : NextWakeUpEntry(date: Date(), item: stored().next(after: Date())))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NextWakeUpEntry>) -> Void) {
        let alarms = stored()
        let entries = alarms.changes(from: Date()).map { NextWakeUpEntry(date: $0, item: alarms.next(after: $0)) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

struct NextWakeUpWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.wakeme.next", provider: NextWakeUpProvider()) { NextWakeUpView(entry: $0) }
            .configurationDisplayName("Next wake-up")
            .description("The next alarm Wake Me has set on this phone.")
            .supportedFamilies([.systemSmall, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct NextWakeUpView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NextWakeUpEntry

    var body: some View {
        content.containerBackground(for: .widget) { family == .systemSmall ? Color("WidgetBackground") : Color.clear }
    }

    @ViewBuilder private var content: some View {
        if let item = entry.item {
            let time = Text(item.fireAt, format: .dateTime.hour().minute())
            let day = dayWord(item.fireAt, now: entry.date)
            switch family {
            case .accessoryInline:
                Label { Text("\(day) \(time)") } icon: { Image(systemName: "alarm") }
            case .accessoryCircular:
                VStack(spacing: 0) {
                    Image(systemName: "alarm").font(.caption2).accessibilityHidden(true)
                    time.font(.headline).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Next wake-up \(day) \(time)"))
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 0) {
                    Label(day, systemImage: "alarm").font(.caption)
                    time.font(.title2.bold()).monospacedDigit()
                    if !item.label.isEmpty { Text(item.label).font(.caption).lineLimit(1).privacySensitive() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            default:
                VStack(alignment: .leading, spacing: 4) {
                    Label(day, systemImage: "alarm").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    time.font(.system(size: 40, weight: .bold)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                    Text(item.label.isEmpty ? "Wake-up" : item.label).font(.subheadline).lineLimit(1).privacySensitive()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        } else {
            switch family {
            case .accessoryInline: Label("No wake-up", systemImage: "alarm")
            case .accessoryCircular: Image(systemName: "alarm").font(.title2).foregroundStyle(.secondary).accessibilityLabel("No wake-up set")
            default:
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: "alarm").font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("No wake-up set").font(.headline)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }
}
