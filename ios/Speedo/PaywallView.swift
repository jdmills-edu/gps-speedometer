import SwiftUI

/// Explains Pro, and (as Apple requires before a trial starts) how long the trial lasts,
/// what stops working when it ends, and what it costs to keep it.
struct PaywallView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image("PaywallIcon")
                    .resizable()
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(.top, 8)

                Text("Lancetta Pro").font(.largeTitle.bold())
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                VStack(alignment: .leading, spacing: 14) {
                    Feature(icon: "platter.filled.top.iphone", title: "Speed in the Dynamic Island",
                            detail: "And on the Lock Screen, while you use Maps or anything else.")
                    Feature(icon: "location.fill", title: "Keeps tracking in the background",
                            detail: "Your trip keeps counting when you leave the app.")
                    Feature(icon: "chart.bar.fill", title: "Trip stats",
                            detail: "Max speed, moving average and distance.")
                    Feature(icon: "airplane", title: "Your flight, identified",
                            detail: "On board with Wi-Fi: flight number, aircraft, route and time to landing.")
                    Feature(icon: "train.side.front.car", title: "Your train, tram or bus, identified",
                            detail: "Across much of Europe and North America: the line you're on, the next stop, live delays and platforms.")
                    Feature(icon: "binoculars.fill", title: "Landmarks ahead",
                            detail: "What's coming up on your left and right, read out as you pass. In flight: mountains, lakes, rivers and cities from the window, offline.")
                }
                .padding(.vertical, 6)

                buttons

                if let e = store.errorMessage {
                    Text(e).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }

                Text(fineprint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button("Restore purchase") { Task { await store.restore() } }
                    .font(.subheadline)
                    .tint(.secondary)
                    .disabled(store.busy)
            }
            .padding(24)
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
            }
            .padding()
            .accessibilityLabel("Close")
        }
        .onChange(of: store.access) { _, access in
            if access == .pro { dismiss() }
            if case .trial = access { dismiss() }
        }
    }

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 10) {
            if store.access == .trialAvailable {
                Button { Task { await store.startTrial() } } label: {
                    Text("Start 7-day free trial").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.speedoRed)

                Button { Task { await store.buyPro() } } label: {
                    Text("Buy now · \(store.priceText)").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.primary)
            } else {
                Button { Task { await store.buyPro() } } label: {
                    Text("Unlock Pro · \(store.priceText)").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.speedoRed)
            }
        }
        .controlSize(.large)
        .font(.headline)
        .disabled(store.busy)
        .overlay { if store.busy { ProgressView() } }
    }

    private var subtitle: String {
        switch store.access {
        case .trialEnded: return "Your free trial has ended. Unlock Pro to keep these features."
        case .trial(let end): return "Your free trial ends \(end.formatted(.relative(presentation: .named)))."
        default: return "Try everything free for 7 days."
        }
    }

    private var fineprint: String {
        let price = store.priceText
        if store.access == .trialAvailable {
            return "The trial is free and lasts 7 days. After that, the features above lock until you buy Lancetta Pro for \(price), a one-time purchase. The speedometer itself stays free. Nothing is charged automatically."
        }
        return "\(price), one time. Not a subscription. Works on all your devices signed in with this Apple ID."
    }
}

private struct Feature: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Color.speedoRed)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
