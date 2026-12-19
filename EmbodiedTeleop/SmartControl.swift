import Foundation

private func ramp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
    let t = max(0, min(1, (x - lo) / (hi - lo)))
    return t * t * (3 - 2 * t)
}

struct SmartStick {
    private var snapped = false
    private var jitter = 0.0
    private var last = 0.0

    mutating func pad(_ x: Double, _ y: Double) -> LeftStickOutput {
        let radius = hypot(x, y)
        guard radius.isFinite else { return LeftStickOutput() }
        if radius < 0.12 { jitter += (min(0.05, abs(radius - last)) - jitter) * 0.18 }
        last = radius
        let zone = 0.12 + jitter
        guard radius > zone else { snapped = false; return LeftStickOutput() }
        let angle = atan2(min(abs(x), abs(y)), max(abs(x), abs(y))) * 180 / Double.pi
        snapped = angle <= (snapped ? 8 : 5)
        var pad = TeleopMath.left(dx: x, dyUp: y)
        pad.magnitude = min(1, (radius - zone) / (1 - zone))
        if snapped {
            pad.direction = abs(x) > abs(y) ? [0, x > 0 ? 1 : -1, 0] : [y > 0 ? 1 : -1, 0, 0]
        }
        return pad
    }
}

// One Euro low pass on relative translation or a base-frame rotation vector.
// The integral stores weighted increments, never the absolute pose times a changing gain.
struct AdaptiveMotion {
    private var raw = SIMD3<Double>.zero
    private var filtered = SIMD3<Double>.zero
    private var derivative = SIMD3<Double>.zero
    private var accepted = SIMD3<Double>.zero
    private var integral = SIMD3<Double>.zero
    private var suppressed = false
    private(set) var speed = 0.0
    private(set) var gain = 1.0

    mutating func update(_ sample: SIMD3<Double>, dt: Double, angular: Bool,
                         otherSpeed: Double, adaptive: Bool, assist: Bool, prediction: Double) -> SIMD3<Double> {
        guard dt > 0, dt.isFinite, sample.x.isFinite, sample.y.isFinite, sample.z.isFinite,
              otherSpeed.isFinite, prediction.isFinite else { return integral }
        func alpha(_ hz: Double) -> Double { 1 / (1 + 1 / (2 * Double.pi * hz * dt)) }
        derivative += ((sample - raw) / dt - derivative) * alpha(3)
        raw = sample
        speed = sqrt(derivative.x * derivative.x + derivative.y * derivative.y + derivative.z * derivative.z)
        let rate = angular ? speed / 5 : speed
        filtered += (sample - filtered) * alpha(min(22, 3.5 + 90 * rate))
        let delta = filtered - accepted
        let length = sqrt(delta.x * delta.x + delta.y * delta.y + delta.z * delta.z)
        let other = angular ? otherSpeed : otherSpeed / 5
        suppressed = assist && other > (suppressed ? 0.025 : 0.045) && rate < other * (suppressed ? 0.38 : 0.22)
        let weight = suppressed ? ramp(rate / max(other, 0.001), 0.08, 0.38) : 1
        let multiplier = 0.2 + 0.8 * ramp(rate, 0.006, 0.095) + 0.2 * ramp(rate, 0.095, 0.22)
        gain = weight * (adaptive ? multiplier : 1)
        guard length >= (angular ? 0.001 : 0.00035) else { return integral }
        accepted = filtered
        integral += delta * gain
        // Predict at most half a measured round trip, with no prediction at rest or on reversal.
        let along = delta.x * derivative.x + delta.y * derivative.y + delta.z * derivative.z
        let lead = along > 0 ? min(0.025, max(0, prediction), (angular ? 0.012 : 0.002) / max(speed, 1e-8)) : 0
        return integral + derivative * (lead * gain)
    }
}

// Jerk-limited change in velocity. A released input always cancels the ramp.
struct VelocityRamp {
    private var acceleration = [0.0, 0.0, 0.0]
    mutating func next(_ current: [Double], _ desired: [Double], dt: Double, limit: Double) -> [Double] {
        guard dt > 0, QuatMath.norm(desired) > 1e-9 else {
            acceleration = [0, 0, 0]
            return QuatMath.norm(desired) < 1e-9 ? [0, 0, 0] : current
        }
        let diff = zip(desired, current).map { $0.0 - $0.1 }
        let scale = min(1 / dt, limit / max(1e-9, QuatMath.norm(diff)))
        let change = zip(diff, acceleration).map { $0.0 * scale - $0.1 }
        let factor = min(1, limit * 14 * dt / max(1e-9, QuatMath.norm(change)))
        var result = current
        for i in 0..<3 {
            acceleration[i] += factor * change[i]
            let step = acceleration[i] * dt
            if diff[i] * step <= 0 { acceleration[i] = 0 }
            else if abs(step) >= abs(diff[i]) { result[i] = desired[i]; acceleration[i] = 0 }
            else { result[i] += step }
        }
        let cap = max(QuatMath.norm(current), QuatMath.norm(desired))
        let k = min(1, cap / max(1e-9, QuatMath.norm(result)))
        return result.map { $0 * k }
    }
}

struct JogStep {
    let goal: EndEffectorPose
    let rotation: Bool
    let start: Double
    init?(actual: EndEffectorPose, axis: Int, amount: Double, time: Double) {
        guard (0..<6).contains(axis), [0.5, 1.0, 5.0].contains(abs(amount)),
              actual.position.count == 3, actual.quaternion.count == 4 else { return nil }
        start = time
        rotation = axis >= 3
        var p = actual.position
        var rv = [0.0, 0.0, 0.0]
        if axis < 3 { p[axis] += amount / 1000 }
        else { rv[axis - 3] = amount * Double.pi / 180 }
        goal = EndEffectorPose(position: p, quaternion: QuatMath.mul(QuatMath.exp(rv), actual.quaternion))
    }
    func reached(_ actual: EndEffectorPose) -> Bool {
        let dp = zip(goal.position, actual.position).map { $0.0 - $0.1 }
        return QuatMath.norm(dp) < 0.0002 && QuatMath.norm(rotationError(goal.quaternion, actual.quaternion)) < 0.003
    }
}
