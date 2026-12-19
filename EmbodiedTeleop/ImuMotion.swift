import Foundation
import CoreMotion
import Combine

/// IMU 独立窗口的可视化状态，与主 ViewModel 的发布字段隔离，
/// 仅让姿态窗口以约 25Hz 刷新，避免主界面整页频繁重绘。
final class ImuVisualState: ObservableObject {
    @Published var quat: [Double] = QuatMath.identity
}

struct ImuSample {
    let time: Double
    let filtered: [Double]
    let locked: Bool
    let hz: Double
    let tsMs: Double
    let quat: [Double]      // [w, x, y, z]
    let rpyDeg: [Double]    // [roll, pitch, yaw]
    let rotationRate: [Double] // rad/s
    let gravity: [Double]
    let userAccel: [Double]
}

/// CoreMotion 100Hz 后台采样滤波，主线程接收结果。
final class ImuMotion {
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()
    private var generation = 0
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
        motion.deviceMotionUpdateInterval = 1.0 / 100.0
        generation += 1
        let token = generation
        let filter = MotionFilter()
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] dm, _ in
            guard let self = self, let dm = dm else { return }
            let q = dm.attitude.quaternion
            let raw = [q.w, q.x, q.y, q.z]
            let quat = QuatMath.normalize(raw)
            let rpy = QuatMath.quatToRPYDeg(quat)
            let rr = dm.rotationRate
            let gr = dm.gravity
            let ua = dm.userAcceleration
            guard let filtered = filter.update(raw, time: dm.timestamp,
                speed: QuatMath.norm([rr.x, rr.y, rr.z]),
                acceleration: QuatMath.norm([ua.x, ua.y, ua.z])) else { return }
            let sample = ImuSample(
                time: dm.timestamp, filtered: filtered, locked: filter.locked, hz: filter.hz,
                tsMs: Date().timeIntervalSince1970 * 1000.0,
                quat: quat,
                rpyDeg: rpy,
                rotationRate: [Double(rr.x), Double(rr.y), Double(rr.z)],
                gravity: [Double(gr.x), Double(gr.y), Double(gr.z)],
                userAccel: [Double(ua.x), Double(ua.y), Double(ua.z)]
            )
            DispatchQueue.main.async {
                guard self.running, self.generation == token,
                      ProcessInfo.processInfo.systemUptime - sample.time < 0.12 else { return }
                self.onSample?(sample)
            }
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