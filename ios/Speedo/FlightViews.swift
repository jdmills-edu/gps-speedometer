import SwiftUI

/// Takes the acceleration panel's place while flying (a g-meter isn't much use at cruise).
struct FlightCard: View {
    @EnvironmentObject private var flights: FlightFinder
    @State private var showDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch flights.state {
            case .found:
                if let f = flights.flight { found(f) }
            case .searching, .off:
                status("Looking for your flight…", icon: "airplane", spinning: true)
            case .offline:
                status("Connect to the plane's Wi-Fi to identify your flight.", icon: "wifi.slash")
            case .notFound:
                status("Couldn't tell which flight this is yet. Still trying.", icon: "airplane")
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
        .onTapGesture { if flights.flight != nil { showDetail = true } }
        .sheet(isPresented: $showDetail) {
            FlightDetailView().environmentObject(flights)
        }
    }

    @ViewBuilder private func found(_ f: FlightInfo) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label("Looks like \(f.flightNumber)", systemImage: "airplane")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 6)
            if let route = f.route {
                Text(route).font(.subheadline.weight(.bold)).monospacedDigit()
            }
        }
        if let p = flights.progress {
            ProgressView(value: p.fraction)
                .tint(.speedoRed)
            HStack {
                Text([p.remainingTimeText.map { "\($0) to go" },
                      p.arrivalText(in: f.destination?.timeZone).map { "arrives \($0) local" }]
                    .compactMap { $0 }.joined(separator: " · "))
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        } else {
            HStack {
                Text([f.airline, f.aircraft].compactMap { $0 }.joined(separator: " · "))
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }

    private func status(_ text: String, icon: String, spinning: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(text).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
            if spinning { ProgressView().controlSize(.small) }
        }
        .frame(minHeight: 44)
    }
}

/// Everything known about the flight, with credits and a "Not my flight" escape hatch.
struct FlightDetailView: View {
    @EnvironmentObject private var flights: FlightFinder
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let f = flights.flight {
                    if let photo = f.photo {
                        Section {
                            Link(destination: photo.link) {
                                AsyncImage(url: photo.thumbnail) { image in
                                    image.resizable().scaledToFit()
                                } placeholder: {
                                    Color(.tertiarySystemFill).frame(height: 180)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        } footer: {
                            Text("Photo © \(photo.photographer) · Planespotters.net")
                        }
                    }

                    Section("Flight") {
                        row("Flight", f.flightNumber)
                        if let a = f.airline { row("Airline", a) }
                        if f.callsign != f.flightNumber.replacingOccurrences(of: " ", with: "") {
                            row("Callsign", f.callsign)
                        }
                        if let t = f.aircraft { row("Aircraft", t) }
                        if let r = f.registration { row("Registration", r) }
                    }

                    if let o = f.origin, let d = f.destination {
                        Section {
                            row("From", "\(o.city) (\(o.iata))")
                            row("To", "\(d.city) (\(d.iata))")
                            if let p = flights.progress {
                                row("Remaining", AheadItem.distanceText(p.remaining, unit: unitForDistance))
                                if let t = p.remainingTimeText { row("Time to go", t) }
                                if let a = p.arrivalText(in: d.timeZone) { row("Arrives (local)", a) }
                            }
                        } header: {
                            Text("Route")
                        } footer: {
                            Text(f.routeChecked
                                 ? "Route from a crowd-sourced database; arrival is estimated from your current speed."
                                 : "Route from a crowd-sourced database and not confirmed for this position: it may be wrong.")
                        }
                    }

                    Section {
                        if let url = f.adsbURL {
                            Link("Live track on adsb.lol", destination: url)
                        }
                        Button("Not my flight", role: .destructive) {
                            flights.reject()
                            dismiss()
                        }
                    } footer: {
                        Text("Matched by comparing your phone's GPS with public ADS-B broadcasts. Aircraft data: adsb.lol (ODbL). Airlines: OpenFlights (ODbL).")
                    }
                }
            }
            .navigationTitle(flights.flight?.flightNumber ?? "Flight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    @AppStorage("unit") private var unitRaw = SpeedUnit.mph.rawValue
    private var unitForDistance: SpeedUnit { SpeedUnit(rawValue: unitRaw) ?? .mph }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label, value: value)
    }
}
