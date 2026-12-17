#if DEBUG
import SwiftUI

/// Debug builds only: draws the Live Activity's views (Shared/IslandViews.swift) in
/// island-shaped mock-ups for a range of driving moments, and saves each as a PNG in the
/// app's Documents/island-gallery folder. The real Dynamic Island can't be screenshotted
/// in the Simulator, so this is how the design gets checked without a phone.
///
///   SIMCTL_CHILD_SPEEDO_ISLAND_GALLERY=1 xcrun simctl launch <sim> <bundle id>
///   open "$(xcrun simctl get_app_container <sim> <bundle id> data)/Documents/island-gallery"
///
/// The mock-ups only approximate the system's own spacing; the real thing is the phone.
enum IslandGallery {
    static var requested: Bool { ProcessInfo.processInfo.environment["SPEEDO_ISLAND_GALLERY"] == "1" }

    struct Sample: Identifiable {
        let id: String
        let title: String
        let state: IslandState
        var stale = false
    }

    static let samples: [Sample] = {
        func s(_ speed: Int, g: Int, hasG: Bool = true, phase: LaunchPhase = .off,
               launchText: String = "", best: String = "", newBest: Bool = false,
               running: Double = 0) -> IslandState {
            let level = SpeedUnit.mph.gaugeLevel(Double(speed) / SpeedUnit.mph.factor)
            let maxSpeed = max(speed, 71)
            return IslandState(
                speedText: "\(speed)", maxText: "\(maxSpeed)", distanceText: "12.34", unit: "mph",
                distanceUnit: "mi", goodFix: true, speedLevel: level,
                maxLevel: SpeedUnit.mph.gaugeLevel(Double(maxSpeed) / SpeedUnit.mph.factor),
                gLevel: g, hasG: hasG, tripStart: .now.addingTimeInterval(-1395),
                launchPhase: phase, launchStart: .now.addingTimeInterval(-running),
                launchText: launchText, launchBest: best, launchLabel: "0–60", newBest: newBest)
        }
        return [
            Sample(id: "01-parked", title: "Parked", state: s(0, g: 0)),
            Sample(id: "02-city", title: "Pulling away in town, +0.15 g", state: s(28, g: 3)),
            Sample(id: "03-cruise", title: "Highway cruise", state: s(64, g: 0)),
            Sample(id: "04-brake", title: "Hard braking, −0.55 g", state: s(47, g: -11)),
            Sample(id: "05-fast", title: "Fast: 92 mph", state: s(92, g: 2)),
            Sample(id: "06-armed", title: "0–60 armed (stopped)",
                   state: s(0, g: 0, phase: .ready, best: "7.8 s")),
            Sample(id: "07-running", title: "0–60 running, +0.40 g",
                   state: s(41, g: 8, phase: .running, best: "7.8 s", running: 4.2)),
            Sample(id: "08-done", title: "0–60 done: new best",
                   state: s(61, g: 4, phase: .done, launchText: "7.6 s", best: "7.6 s", newBest: true)),
            Sample(id: "09-stale", title: "GPS lost", state: s(38, g: 0), stale: true),
            Sample(id: "10-est-timetable", title: "In a tunnel: speed from the timetable", state: {
                var e = s(54, g: 0, hasG: false)
                e.goodFix = false
                e.estimate = .timetable
                e.flightLabel = "S1 → Herrenberg"
                e.tripIcon = "lightrail.fill"
                e.flightRemaining = "Vaihingen ~14:32"
                e.flightProgress = 40
                return e
            }()),
            Sample(id: "11-est-motion", title: "In a tunnel: speed from motion sensors", state: {
                var e = s(47, g: 0, hasG: false)
                e.goodFix = false
                e.estimate = .motion
                return e
            }()),
        ]
    }()

    @MainActor
    static func saveAll() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("island-gallery")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for sample in samples {
            let r = ImageRenderer(content: GalleryCard(sample: sample).environment(\.colorScheme, .dark))
            r.scale = 3
            if let data = r.uiImage?.pngData() {
                try? data.write(to: dir.appendingPathComponent(sample.id + ".png"))
            }
        }
        print("island gallery: \(samples.count) images in \(dir.path)")
    }
}

/// One moment: compact, minimal, expanded and Lock Screen, on a dark backdrop.
struct GalleryCard: View {
    let sample: IslandGallery.Sample

    var body: some View {
        let m = IslandModel(s: sample.state, stale: sample.stale)
        VStack(alignment: .leading, spacing: 14) {
            Text(sample.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
            HStack(spacing: 14) {
                // Compact: leading | camera | trailing.
                HStack(spacing: 0) {
                    IslandCompactLeading(model: m).frame(width: 44, alignment: .leading)
                    Spacer().frame(width: 118)
                    IslandCompactTrailing(model: m).frame(minWidth: 44, alignment: .trailing)
                }
                .padding(.horizontal, 9)
                .frame(height: 37)
                .background(Capsule().fill(.black))
                .overlay(Capsule().stroke(m.live ? m.speedColor.opacity(0.35) : .clear, lineWidth: 1))
                // Minimal: shown when another app also has a Live Activity.
                IslandMinimal(model: m)
                    .padding(5)
                    .frame(width: 37, height: 37)
                    .background(Circle().fill(.black))
            }
            // Expanded (long-press, or a 0–60 finish).
            VStack(spacing: 8) {
                // Leading and trailing get about 110 pt each beside the camera.
                HStack(alignment: .top, spacing: 0) {
                    IslandExpandedLeading(model: m).frame(width: 112, alignment: .leading)
                    Spacer(minLength: 115)
                    IslandExpandedTrailing(model: m).frame(width: 112, alignment: .trailing)
                }
                IslandExpandedBottom(model: m)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 16)
            .frame(width: 371)
            .background(RoundedRectangle(cornerRadius: 44, style: .continuous).fill(.black))
            .overlay(alignment: .top) {
                Capsule().fill(Color(white: 0.09)).frame(width: 110, height: 34).padding(.top, 9)
            }
            // Lock Screen banner.
            LockScreenBanner(model: m)
                .frame(width: 371)
                .background(RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(IslandColor.background(m.level, live: m.live)))
        }
        .padding(18)
        .frame(width: 407, alignment: .leading)
        .background(LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.32),
                                            Color(red: 0.32, green: 0.26, blue: 0.42)],
                                   startPoint: .top, endPoint: .bottom))
    }
}

/// On screen too, for scrolling through in the Simulator.
struct IslandGalleryView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(IslandGallery.samples) { GalleryCard(sample: $0) }
            }
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .task { IslandGallery.saveAll() }
    }
}
#endif
