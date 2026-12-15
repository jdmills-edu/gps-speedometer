import SwiftUI

@main
struct SpeedoApp: App {
    @StateObject private var tracker = SpeedTracker()

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if IslandGallery.requested {
                IslandGalleryView()
            } else {
                ContentView()
                    .environmentObject(tracker)
                    .onAppear { DemoDrive.startIfRequested(tracker) }
            }
            #else
            ContentView()
                .environmentObject(tracker)
            #endif
        }
    }
}
