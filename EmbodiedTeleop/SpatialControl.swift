import Foundation

struct CameraPose {
    let time: Double
    let position: SIMD3<Double>
    let forward: SIMD3<Double>
}

private func magnitude(_ v: SIMD3<Double>) -> Double {
    sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
}

// Gravity-aligned AR world (+Y up) -> robot base (forward, left, up).
struct SpatialControl {
    private let camera: CameraPose
    private let robot: SIMD3<Double>
    private let x: SIMD3<Double>
    private let speedLimit: Double
    private var correcting = false
    private(set) var errorMeters = 0.0
    private var offset = SIMD3<Double>.zero
    private var velocity = SIMD3<Double>.zero

    init?(_ pose: CameraPose, robot: SIMD3<Double>, speedLimit: Double) {
        let horizontal = SIMD3(pose.forward.x, 0, pose.forward.z)
        let n = magnitude(horizontal)
        guard n > 0.35, (0.005...0.5).contains(speedLimit) else { return nil }
        camera = pose
        self.robot = robot
        self.speedLimit = speedLimit
        x = horizontal / n
    }

    mutating func hold() {
        velocity = .zero
        correcting = false
    }

    mutating func command(_ pose: CameraPose, actual: SIMD3<Double>, gain: Double,
                          elapsed: Double, locks: Int = 0) -> [Double]? {
        let delta = pose.position - camera.position
        guard magnitude(delta) < 0.45 else { return nil }
        var mapped = SIMD3(x.x * delta.x + x.z * delta.z,
                           x.z * delta.x - x.x * delta.z, delta.y)
        for i in 0..<3 where locks & (1 << i) != 0 { mapped[i] = 0 }
        let dt = min(0.04, max(0, elapsed))
        offset += (mapped * gain - offset) * (1 - exp(-18 * dt))
        var error = robot + offset - actual
        for i in 0..<3 where locks & (1 << i) != 0 {
            error[i] = 0
            velocity[i] = 0
        }
        let distance = magnitude(error)
        // Stop on excessive lag instead of chasing a distant target.
        guard distance < 0.10, magnitude(offset) <= 0.20 else { return nil }
        errorMeters = distance
        // A wider entry band prevents repeated starts from sub-millimetre noise.
        if distance < 0.0015 { correcting = false }
        if distance > 0.0025 { correcting = true }
        let speed = correcting ? min(speedLimit, 0.06, max(0, distance - 0.001) * 4) : 0
        let desired = error * (speed / max(distance, 1e-9))
        let dv = desired - velocity
        velocity += dv * min(1, 0.35 * dt / max(magnitude(dv), 1e-9))
        let norm = velocity / speedLimit
        return [norm.x, norm.y, norm.z]
    }
}
