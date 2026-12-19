import Foundation
import CoreMotion

struct ImuSample {
    let tsMs: Double
    let quat: [Double]      // [w, x, y, z]
    let rpyDeg: [Double]    // [roll, pitch, yaw]
    let rotationRate: [Double] // rad/s
    let gravity: [Double]
    let userAccel: [Double]
}

/// CoreMotion 30Hz 设备姿态采样；仅在主线程回调。
final class ImuMotion {
    private let motion = CMMotionManager()
    private(set) var running = false
    var onSample: ((ImuSample) -> Void)?
    var onAvailability: ((Bool) -> Void)?

    func start() {
        guard !running else { return }
        guard motion.isDeviceMotionAvailable else {
            onAvailability?(false)
            return
        }
        onAvailability?(true)
        motion.deviceMotionUpdateInterval = 1.0 / 30.0
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] dm, _ in
            guard let self = self, let dm = dm else { return }
            let q = dm.attitude.quaternion
            let quat = QuatMath.normalize([Double(q.w), Double(q.x), Double(q.y), Double(q.z)])
            let rpy = QuatMath.quatToRPYDeg(quat)
            let rr = dm.rotationRate
            let gr = dm.gravity
            let ua = dm.userAcceleration
            let sample = ImuSample(
                tsMs: Date().timeIntervalSince1970 * 1000.0,
                quat: quat,
                rpyDeg: rpy,
                rotationRate: [Double(rr.x), Double(rr.y), Double(rr.z)],
                gravity: [Double(gr.x), Double(gr.y), Double(gr.z)],
                userAccel: [Double(ua.x), Double(ua.y), Double(ua.z)]
            )
            self.onSample?(sample)
        }
        running = true
    }

    func stop() {
        if running {
            motion.stopDeviceMotionUpdates()
        }
        running = false
    }
}