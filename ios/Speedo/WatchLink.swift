import Foundation
import WatchConnectivity

/// The iPhone end of the Apple Watch link. Sends the trip's state to the watch app and runs
/// the watch's Start, Stop, Reset and unit buttons.
///
/// Two channels:
///   - a live message about once a second while the watch app is open (`sendMessage`
///     only reaches it then);
///   - the application context, which the watch reads whenever it next opens, refreshed
///     at most every 15 s plus at once when a trip starts or stops.
final class WatchLink: NSObject, WCSessionDelegate {
    /// Runs a watch command on the main queue.
    var onCommand: ((WatchCommand) -> Void)?
    /// The current state, asked for on the main queue.
    var snapshot: (() -> WatchSnapshot)?

    private var lastMessage: WatchSnapshot?
    private var lastMessageTime = Date.distantPast
    private var lastContext: WatchSnapshot?
    private var lastContextTime = Date.distantPast

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private var session: WCSession? {
        guard WCSession.isSupported() else { return nil }
        let s = WCSession.default
        guard s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else { return nil }
        return s
    }

    /// Call on the main queue whenever the display may have changed. Cheap when there's no
    /// watch or nothing changed.
    func publish(force: Bool = false) {
        guard let s = session, let snap = snapshot?() else { return }
        let now = Date()

        // Live: at most once a second, only on change, plus a heartbeat every 5 s so the
        // watch knows the phone is still there.
        let changed = !snap.sameContent(as: lastMessage)
        let since = now.timeIntervalSince(lastMessageTime)
        if s.isReachable, (changed && (force || since >= 1)) || since >= 5, let msg = snap.encoded() {
            lastMessage = snap
            lastMessageTime = now
            s.sendMessage(msg, replyHandler: nil, errorHandler: nil)
        }

        // Context: what the watch shows when it next opens.
        let runningChanged = snap.running != lastContext?.running
        let ctxChanged = !snap.sameContent(as: lastContext)
        if runningChanged || force && ctxChanged || ctxChanged && now.timeIntervalSince(lastContextTime) >= 15,
           let ctx = snap.encoded() {
            lastContext = snap
            lastContextTime = now
            try? s.updateApplicationContext(ctx)
        }
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async { self.publish(force: true) }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // Switched to another watch: activate again for the new one.
        session.activate()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async {
            self.lastMessage = nil // the watch app just opened: send it everything
            self.publish(force: true)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handle(message, reply: nil)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        handle(message, reply: replyHandler)
    }

    private func handle(_ message: [String: Any], reply: (([String: Any]) -> Void)?) {
        let cmd = (message[WatchCommand.key] as? String).flatMap(WatchCommand.init(rawValue:))
        DispatchQueue.main.async {
            if let cmd, cmd != .hello { self.onCommand?(cmd) }
            let snap = self.snapshot?()
            if let snap { self.lastMessage = snap; self.lastMessageTime = Date() }
            reply?(snap?.encoded() ?? [:])
        }
    }
}
