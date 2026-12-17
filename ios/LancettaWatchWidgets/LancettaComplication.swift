import SwiftUI
import WidgetKit

/// On the watch face: while a trip runs (on the iPhone, mirrored, or on the watch's own
/// GPS) the gauge, speed, how you're travelling and your train's next stop; otherwise a
/// shortcut into Lancetta. The watch app writes the state into the App Group they share
/// (ComplicationStore); watchOS rations reloads, so the speed is as of the last one (at
/// most a minute old while the app runs) and goes to "--" after two minutes without news.
@main
struct LancettaComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ComplicationStore.kind, provider: Provider()) { entry in
            ComplicationView(entry: entry)
        }
        .configurationDisplayName("Lancetta")
        .description("Speed, how you're travelling and your next stop.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

struct Entry: TimelineEntry {
    let date: Date
    /// Nil: no trip running, show the shortcut.
    let trip: ComplicationState?
    var stale = false
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, trip: nil) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(current(at: .now).first ?? Entry(date: .now, trip: nil))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: current(at: .now), policy: .never))
    }

    /// The live entry now, then the same with "--" once it's too old to trust, then the
    /// shortcut if the trip seems to have ended without word (after 10 minutes).
    private func current(at now: Date) -> [Entry] {
        guard let s = ComplicationStore.load(), s.running,
              now.timeIntervalSince(s.updated) < 600 else { return [Entry(date: now, trip: nil)] }
        let staleAt = s.updated.addingTimeInterval(ComplicationStore.freshFor)
        if now >= staleAt {
            return [Entry(date: now, trip: s, stale: true), Entry(date: s.updated.addingTimeInterval(600), trip: nil)]
        }
        return [Entry(date: now, trip: s),
                Entry(date: staleAt, trip: s, stale: true),
                Entry(date: s.updated.addingTimeInterval(600), trip: nil)]
    }
}

struct ComplicationView: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let trip = entry.trip {
                live(trip, IslandModel(s: trip.state, stale: entry.stale))
            } else {
                launcher
            }
        }
        .containerBackground(for: .widget) { Color.clear }
    }

    @ViewBuilder private func live(_ t: ComplicationState, _ m: IslandModel) -> some View {
        switch family {
        case .accessoryCircular:
            SpeedArc(model: m, lineWidth: 4) {
                VStack(spacing: -2) {
                    Text(m.speedText).italic(m.estimated).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                        .minimumScaleFactor(0.6)
                    Text(t.state.unit).font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            .padding(2)
        case .accessoryCorner:
            Text(m.speedText).italic(m.estimated).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                .widgetLabel {
                    Text(t.state.unit + (t.travelLabel.map { " · \($0)" } ?? ""))
                }
        case .accessoryInline:
            Label("\(m.speedText) \(t.state.unit)" + (t.travelLabel.map { " · \($0)" } ?? ""),
                  systemImage: t.travelSymbol)
        default:
            HStack(spacing: 8) {
                SpeedArc(model: m, lineWidth: 3) {
                    Image(systemName: t.travelSymbol).font(.system(size: 11)).widgetAccentable()
                }
                .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(m.speedText).italic(m.estimated).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                            .widgetAccentable()
                        Text(t.state.unit).font(.caption2).foregroundStyle(.secondary)
                    }
                    if let label = t.state.flightLabel {
                        Text(label).font(.caption2).lineLimit(1)
                        if !t.state.flightRemaining.isEmpty {
                            Text(t.state.flightRemaining).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } else {
                        Text(t.travelLabel ?? "Lancetta").font(.caption2).lineLimit(1)
                        Text("Max \(t.state.maxText) · \(t.state.distanceText) \(t.state.distanceUnit)")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var launcher: some View {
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
}
