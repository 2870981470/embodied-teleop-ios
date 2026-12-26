import Foundation
import simd

struct CameraPose {
    let time: Double
    let position: SIMD3<Double>
    let forward: SIMD3<Double>
    var rotation = matrix_identity_double3x3
}

// During calibration p_i + R_i * lever = constant. Subtracting the mean
// eliminates the unknown world point, leaving three camera-local unknowns.
struct WristPivot {
    let lever: SIMD3<Double>
    let rms: Double

    enum FitError: Error {
        case insufficientMotion, inconsistentGrip
    }

    static func fit(_ frames: [CameraPose]) throws -> WristPivot {
        guard frames.count >= 50 else { throw FitError.insufficientMotion }
        let weight = 1.0 / Double(frames.count)
        let zero = simd_double3x3(diagonal: SIMD3<Double>.zero)
        var meanR = zero
        var meanP = SIMD3<Double>.zero
        for frame in frames {
            meanR = meanR + frame.rotation * weight
            meanP += frame.position * weight
        }
        var gram = zero
        var rhs = SIMD3<Double>.zero
        for frame in frames {
            let a = frame.rotation - meanR
            gram = gram + (a.transpose * a) * weight
            rhs += (a.transpose * (meanP - frame.position)) * weight
        }
        // A single rotation axis leaves the axial component unobservable.
        guard gram.determinant > 1e-9 else { throw FitError.insufficientMotion }
        let inverse = gram.inverse
        let noiseGain = inverse.columns.0.x + inverse.columns.1.y + inverse.columns.2.z
        guard noiseGain > 0, noiseGain < 350 else { throw FitError.insufficientMotion }
        let lever = inverse * rhs
        guard simd_length(lever) <= 0.32 else { throw FitError.inconsistentGrip }
        let center = meanP + meanR * lever
        var sum = 0.0
        for frame in frames {
            let residual = simd_distance(center, frame.position + frame.rotation * lever)
            guard residual < 0.018 else { throw FitError.inconsistentGrip }
            sum += residual * residual
        }
        let rms = sqrt(sum * weight)
        guard rms <= 0.006 else { throw FitError.inconsistentGrip }
        return WristPivot(lever: lever, rms: rms)
    }
}

private func magnitude(_ v: SIMD3<Double>) -> Double {
    sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
}

// Gravity-aligned AR world (+Y up) -> robot base (forward, left, up).
struct SpatialControl {
    private let camera: CameraPose
    private let fast: Bool
    private let pivot: WristPivot?
    private let robot: SIMD3<Double>
    private let x: SIMD3<Double>
    private let speedLimit: Double
    private var adaptiveMotion = AdaptiveMotion()
    private var scaled = ScaledMotion()
    var phoneSpeed: Double { adaptiveMotion.speed }
    private var travel = SIMD3<Double>.zero
    var positionGoal: [Double] {
        let goal = robot + travel
        return [goal.x, goal.y, goal.z]
    }
    private var correcting = false
    private(set) var errorMeters = 0.0
    private var previousTime: Double?
    private var previousTarget = SIMD3<Double>.zero
    private var feed = SIMD3<Double>.zero
    private(set) var input = SIMD3<Double>.zero
    private(set) var offset = SIMD3<Double>.zero
    private(set) var velocity = SIMD3<Double>.zero

    init?(_ pose: CameraPose, robot: SIMD3<Double>, speedLimit: Double, pivot: WristPivot? = nil, fast: Bool = false) {
        let horizontal = SIMD3(pose.forward.x, 0, pose.forward.z)
        let n = magnitude(horizontal)
        guard n > 0.35, (0.005...0.5).contains(speedLimit) else { return nil }
        self.fast = fast
        self.pivot = pivot
        camera = pose
        self.robot = robot
        self.speedLimit = speedLimit
        x = horizontal / n
    }

    mutating func hold() {
        velocity = .zero
        previousTime = nil
        feed = .zero
        correcting = false
    }

    mutating func command(_ pose: CameraPose, actual: SIMD3<Double>, gain: Double,
                          elapsed: Double, locks: Int = 0, generatePose: Bool = false,
                          smart: Bool = false, adaptive: Bool = true, assist: Bool = true,
                          angularSpeed: Double = 0, prediction: Double = 0, ratio: Double = 1, cap: Double? = nil) -> [Double]? {
        let rawDelta = pose.position - camera.position
        guard magnitude(rawDelta) < 0.45 else { return nil }
        var delta = rawDelta
        var margin = 0.0
        if let pivot = pivot {
            // Both rotation and translation come from the same ARFrame.
            let shift = (pose.rotation - camera.rotation) * pivot.lever
            delta += shift
            let arc = magnitude(shift)
            // Suppress only small residuals near a pivot-dominated motion.
            // Do not attenuate a deliberate translation during a turn.
            if arc > 0.006 && magnitude(delta) < 0.25 * arc {
                margin = min(0.002, pivot.rms * gain)
                if smart && assist {
                    // Adapt rejection to observed pivot sweep and calibration noise.
                    // Do not learn a new lever arm from an intentional translation.
                    let confidence = min(1, angularSpeed / 0.5)
                    let residual = min(0.003, min(arc * 0.15, 2 * pivot.rms + 0.0005))
                    margin = max(margin, confidence * residual * gain)
                }
            }
        }
        guard magnitude(delta) < 0.45 else { return nil }
        var mapped = SIMD3(x.x * delta.x + x.z * delta.z,
                           x.z * delta.x - x.x * delta.z, delta.y)
        input = mapped
        for i in 0..<3 where locks & (1 << i) != 0 { mapped[i] = 0 }
        let dt = min(0.04, max(0, elapsed))
        var target = mapped * gain
        if smart {
            let value = adaptiveMotion.update(mapped, dt: dt, angular: false, otherSpeed: angularSpeed,
                                              adaptive: adaptive, assist: assist, prediction: prediction)
            target = value * gain
            for i in 0..<3 where locks & (1 << i) != 0 { target[i] = 0 }
        }
        target = scaled.update(target, ratio: ratio)
        // Differentiate distinct AR frames only. Bound feed-forward before filtering
        // so a relocalization or a fast wrist flick cannot build up stored velocity.
        let limit = min(speedLimit, cap ?? 0.06)
        let interval = pose.time - (previousTime ?? pose.time)
        if interval >= 0.008 && interval <= 0.10 {
            let raw = (target - previousTarget) / interval
            let bounded = raw * min(1, limit / max(1e-9, magnitude(raw)))
            feed += (bounded - feed) * (1 - exp(-(fast ? 36.0 : 28.0) * interval))
        } else {
            feed = .zero
        }
        previousTime = pose.time
        previousTarget = target
        if smart { offset = target }
        else { offset += (target - offset) * (1 - exp(-(fast ? 48.0 : 32.0) * dt)) }
        // For direct pose output the phone advances its virtual trajectory.
        // Only the execution layer closes the loop on physical position.
        var error = generatePose ? offset - travel : robot + offset - actual
        for i in 0..<3 where locks & (1 << i) != 0 {
            error[i] = 0
            velocity[i] = 0
        }
        let distance = magnitude(error)
        // Stop on excessive lag instead of chasing a distant target.
        guard distance < 0.10, magnitude(offset) <= 0.20 else { return nil }
        errorMeters = magnitude(robot + offset - actual)
        if generatePose && errorMeters >= 0.10 { return nil }
        // A wider entry band prevents repeated starts from sub-millimetre noise.
        if distance < (smart ? 0.00035 : 0.0015) + margin { correcting = false }
        if distance > (smart ? 0.00075 : 0.0025) + margin { correcting = true }
        let direction = error / max(distance, 1e-9)
        let parallel = feed * direction
        let approach = parallel.x + parallel.y + parallel.z
        let feedback = max(0, distance - 0.001) * (fast ? 7.0 : 6.0)
        let brake = sqrt(2 * 0.35 * max(0, distance - 0.001))
        let speed = correcting ? min(limit, brake, max(0, feedback + (fast ? 0.78 : 0.60) * approach)) : 0
        let desired = direction * speed
        var dv = desired - velocity
        if smart {
            // Critical damping with implicit integration, bounded feed-forward and braking.
            let omega = 17.0
            let denom = pow(1 + omega * dt, 2)
            let spring = error * (omega * omega)
            let next = (velocity + (spring + feed * (1.4 * omega)) * dt) / denom
            let cap = min(limit, sqrt(0.70 * distance))
            let goal = correcting ? next * min(1, cap / max(1e-9, magnitude(next))) : .zero
            dv = goal - velocity
            for i in 0..<3 where locks & (1 << i) != 0 { dv[i] = 0 }
        }
        velocity += dv * min(1, 0.35 * dt / max(magnitude(dv), 1e-9))
        if generatePose {
            let lag = robot + travel - actual
            let scale = trackingScale([lag.x, lag.y, lag.z], [velocity.x, velocity.y, velocity.z], limit: 0.030)
            velocity *= scale
            travel += velocity * dt
        }
        let norm = velocity / speedLimit
        return [norm.x, norm.y, norm.z]
    }
}
