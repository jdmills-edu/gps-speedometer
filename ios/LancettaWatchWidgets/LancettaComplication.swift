import SwiftUI
import WidgetKit

/// A watch-face shortcut into Lancetta. It doesn't show live speed: while a trip runs on the
/// iPhone, its Live Activity already appears in the watch's Smart Stack (watchOS 11).
@main
struct LancettaComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LancettaLauncher", provider: Provider()) { _ in
            LauncherView()
        }
        .configurationDisplayName("Lancetta")
        .description("Open Lancetta: speed, your train and landmarks ahead.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

struct Entry: TimelineEntry { let date: Date }

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: .now)], policy: .never))
    }
}

struct LauncherView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCorner:
                Image(systemName: "gauge.with.needle.fill")
                    .font(.title2)
                    .widgetLabel("Lancetta")
            case .accessoryInline:
                Label("Lancetta", systemImage: "gauge.with.needle.fill")
            case .accessoryRectangular:
                HStack(spacing: 6) {
                    Image(systemName: "gauge.with.needle.fill").font(.title2).widgetAccentable()
                    VStack(alignment: .leading) {
                        Text("Lancetta").font(.headline).widgetAccentable()
                        Text("Speed · stops · landmarks").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "gauge.with.needle.fill").font(.title3).widgetAccentable()
                }
            }
        }
        .containerBackground(for: .widget) { Color.clear }
    }
}
