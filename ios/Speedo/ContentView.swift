import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var t: SpeedTracker

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        VStack(spacing: 10) {
            header

            VStack(spacing: 10) {
                Text(t.speedText)
                    .font(.system(size: 220, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: t.speedText)
                Button(t.unit.rawValue) { t.unit = t.unit.next }
                    .font(.title3.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                    .accessibilityLabel("Units: \(t.unit.rawValue). Tap to switch.")
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Panel())

            LazyVGrid(columns: columns, spacing: 8) {
                Stat(label: "Max", value: t.maxText)
                Stat(label: "Average", value: t.averageText)
                Stat(label: "Distance", value: t.distanceText)
                Stat(label: "Accuracy", value: t.accuracyText)
                Stat(label: "Heading", value: t.headingText)
                Stat(label: "Source", value: t.source)
            }

            HStack(spacing: 10) {
                Button(action: t.toggle) {
                    Text(t.isRunning ? "Stop" : "Start").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.speedoRed)

                Button(action: t.reset) {
                    Text("Reset trip").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.primary)
            }
            .controlSize(.large)
            .font(.headline)

            if let m = t.message {
                Text(m)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private var header: some View {
        HStack {
            Text("GPS speedometer").font(.headline)
            Spacer()
            Circle().fill(t.status.color).frame(width: 10, height: 10)
            Text(t.status.label).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

private struct Stat: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Panel(radius: 14))
    }
}

private struct Panel: View {
    var radius: CGFloat = 22
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color(.separator)))
    }
}

#Preview {
    ContentView().environmentObject(SpeedTracker())
}
