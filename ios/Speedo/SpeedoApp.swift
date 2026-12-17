import SwiftUI

@main
struct SpeedoApp: App {
    @StateObject private var tracker = SpeedTracker()
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Files made for sharing in an earlier run are no longer needed.
        ShareFiles.clearAll()
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if IslandGallery.requested {
                IslandGalleryView()
            } else {
                ContentView()
                    .environmentObject(tracker)
                    .environmentObject(tracker.landmarks)
                    .environmentObject(tracker.flights)
                    .environmentObject(tracker.transit)
                    .environmentObject(tracker.trips)
                    .environmentObject(store)
                    .onAppear { DemoDrive.startIfRequested(tracker) }
                    .onChange(of: store.access, initial: true) { _, _ in
                        tracker.proEnabled = store.hasPro
                    }
            }
            #else
            ContentView()
                .environmentObject(tracker)
                .environmentObject(tracker.landmarks)
                .environmentObject(tracker.flights)
                .environmentObject(tracker.transit)
                    .environmentObject(tracker.trips)
                .environmentObject(store)
                .onChange(of: store.access, initial: true) { _, _ in
                    tracker.proEnabled = store.hasPro
                }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            // Catch a trial that ended, or a purchase made on another device, while away.
            if phase == .active { Task { await store.refresh() } }
        }
    }
}
