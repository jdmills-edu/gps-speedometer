import CoreMotion
import Foundation

/// The accelerometer for speed estimates without GPS (Estimates.swift): device motion at
/// 25 Hz while a trip is running, with gravity separated out, delivered on the main queue.
/// Times are seconds since 1970, like the GPS fixes they're calibrated against.
final class MotionFeed {
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.name = "Lancetta motion"
        return q
    }()
    var onSample: ((MotionSample) -> Void)?

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 25
        // Motion timestamps count from boot; GPS times are wall-clock.
        let bootOffset = Date().timeIntervalSince1970 - ProcessInfo.processInfo.systemUptime
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] m, _ in
            guard let m, let self else { return }
            let g = m.gravity, a = m.userAcceleration, r = m.rotationRate
            var down = SIMD3(g.x, g.y, g.z)
            let len = (down * down).sum().squareRoot()
            guard len > 0.5 else { return }
            down /= len
            let sample = MotionSample(t: m.timestamp + bootOffset,
                                      accel: SIMD3(a.x, a.y, a.z) * 9.80665,
                                      gravity: down,
                                      rotation: (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot())
            DispatchQueue.main.async { self.onSample?(sample) }
        }
    }

    func stop() {
        if manager.isDeviceMotionActive { manager.stopDeviceMotionUpdates() }
    }
}
