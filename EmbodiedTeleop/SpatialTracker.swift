import ARKit
import simd
import AVFoundation
import QuartzCore

// ARSession's default delegate queue is the main queue. Retain only pose data.
final class SpatialTracker: NSObject, ARSessionDelegate {
    private var session: ARSession?
    private var requested = false
    private var latest: CameraPose?
    var onPose: ((CameraPose) -> Void)?
    var onStatus: ((String, Bool) -> Void)?
    var current: CameraPose? {
        guard let pose = latest, CACurrentMediaTime() - pose.time < 0.12 else { return nil }
        return pose
    }

    func stop() {
        requested = false
        session?.delegate = nil
        session?.pause()
        session = nil
        latest = nil
    }

    func start() {
        stop()
        guard ARWorldTrackingConfiguration.isSupported else {
            onStatus?("设备不支持 ARKit", false)
            return
        }
        requested = true
        onStatus?("等待相机授权", false)
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self, self.requested, self.session == nil else { return }
                guard granted else {
                    self.onStatus?("请在系统设置中允许相机", false)
                    return
                }
                let config = ARWorldTrackingConfiguration()
                config.worldAlignment = .gravity
                let ar = ARSession()
                self.session = ar
                ar.delegate = self
                self.onStatus?("缓慢扫视周围环境", false)
                ar.run(config)
            }
        }
    }

    private func lost(_ reason: String) {
        latest = nil
        onStatus?(reason, false)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard session === self.session else { return }
        guard case .normal = frame.camera.trackingState,
              CACurrentMediaTime() - frame.timestamp < 0.12 else {
            lost("定位受限，改善光照并缓慢移动")
            return
        }
        let m = frame.camera.transform.columns
        let p = SIMD3(Double(m.3.x), Double(m.3.y), Double(m.3.z))
        let f = SIMD3(-Double(m.2.x), -Double(m.2.y), -Double(m.2.z))
        guard simd_length(p).isFinite, simd_length(f).isFinite else {
            lost("定位数据异常")
            return
        }
        if let old = latest {
            let dt = frame.timestamp - old.time
            guard dt > 0, dt < 0.12, simd_distance(p, old.position) < 0.015 + 1.5 * dt else {
                lost("定位跳变，请重新校准")
                return
            }
        }
        let right = SIMD3(Double(m.0.x), Double(m.0.y), Double(m.0.z))
        let up = SIMD3(Double(m.1.x), Double(m.1.y), Double(m.1.z))
        guard simd_length(right).isFinite, simd_length(up).isFinite else {
            lost("相机姿态异常")
            return
        }
        let rotation = simd_double3x3(columns: (right, up, -f))
        let pose = CameraPose(time: frame.timestamp, position: p, forward: f, rotation: rotation)
        latest = pose
        onPose?(pose)
        onStatus?("定位正常", true)
    }

    func sessionWasInterrupted(_ session: ARSession) {
        if session === self.session { lost("定位中断") }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        if session === self.session { lost("定位失败，请重新开启 6D") }
    }
}
