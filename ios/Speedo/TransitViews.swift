import SwiftUI

/// Takes the acceleration panel's place on a train, tram, bus or ferry.
struct TransitCard: View {
    @EnvironmentObject private var transit: TransitFinder
    @State private var showDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if transit.state == .found, let trip = transit.trip {
                found(trip)
            } else if let guess = transit.guess {
                HStack(spacing: 8) {
                    Image(systemName: guess.symbol).foregroundStyle(.secondary)
                    Text("Probably \(guess.title) → \(guess.direction)")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 4)
                    // You know which train you're on: say so instead of waiting.
                    Button("No") { transit.rejectGuess() }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("No, not \(guess.title)")
                    Button("Yes") { transit.confirmGuess() }
                        .buttonStyle(.borderedProminent)
                        .tint(.speedoRed)
                        .accessibilityLabel("Yes, I'm on \(guess.title)")
                }
                .controlSize(.small)
                .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(.separator)))
        )
        .contentShape(Rectangle())
        .onTapGesture { if transit.trip != nil { showDetail = true } }
        .sheet(isPresented: $showDetail) {
            TransitDetailView().environmentObject(transit)
        }
    }

    @ViewBuilder private func found(_ trip: TransitTrip) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label("\(trip.title) → \(trip.direction)", systemImage: trip.symbol)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        if let p = transit.progress {
            ProgressView(value: p)
                .tint(.speedoRed)
        }
        HStack {
            if let next = transit.next {
                Text("Next: \(next.stop.name)" + (next.timeText.map { " · \($0)" } ?? "")
                     + (next.platform.map { " · Pl. \($0)" } ?? ""))
            } else if transit.progress != nil {
                Text("Last stop")
            } else {
                Text("Finding your place on the route…")
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// Every stop on the route, with live times, delays and platforms.
struct TransitDetailView: View {
    @EnvironmentObject private var transit: TransitFinder
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let trip = transit.trip {
                    Section {
                        ForEach(Array(trip.stopovers.enumerated()), id: \.offset) { i, s in
                            row(s, passed: (transit.nextIndex ?? trip.stopovers.count) > i,
                                next: transit.nextIndex == i)
                        }
                    } header: {
                        Label("\(trip.title) → \(trip.direction)", systemImage: trip.symbol)
                    }
                    Section {
                        Button("Not this one", role: .destructive) {
                            transit.reject()
                            dismiss()
                        }
                    } footer: {
                        Text("Matched by comparing your GPS with where each vehicle nearby should be, from live timetables. "
                             + (trip.agency.map { "Operator: \($0). " } ?? "")
                             + "Data: Transitous (transitous.org), from operators' open data. Times are live where the operator publishes them; delays in minutes.")
                    }
                }
            }
            .navigationTitle("Your trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func row(_ s: Stopover, passed: Bool, next: Bool) -> some View {
        HStack {
            Image(systemName: next ? "circle.circle.fill" : passed ? "circle.fill" : "circle")
                .font(.caption)
                .foregroundStyle(next ? Color.speedoRed : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.stop.name)
                    .fontWeight(next ? .semibold : .regular)
                    .strikethrough(s.cancelled)
                if let p = s.platform {
                    Text("Platform \(p)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let t = s.timeText {
                Text(t)
                    .monospacedDigit()
                    .foregroundStyle((s.delay ?? 0) >= 300 ? Color.orange : .secondary)
            }
        }
        .foregroundStyle(passed ? Color.secondary : Color.primary)
    }
}
