import SwiftUI

@main
struct SpeedoApp: App {
    @StateObject private var tracker = SpeedTracker()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(tracker)
            #if DEBUG
                .onAppear { DemoDrive.startIfRequested(tracker) }
            #endif
        }
    }
}
