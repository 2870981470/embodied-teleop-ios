import Foundation

enum ActionMode: String, CaseIterable {
    case pose = "eef_pose"
    case delta = "eef_delta"
    case twist = "eef_twist"
    case legacy = "teleop_twist"

    var title: String {
        switch self {
        case .pose: return "绝对位姿"
        case .delta: return "增量动作"
        case .twist: return "物理速度"
        case .legacy: return "旧版兼容"
        }
    }
}

struct EndEffectorPose {
    let position: [Double]   // metres in robot base
    let quaternion: [Double] // wxyz
}

struct ActionLimits {
    let linear: Double
    let angular: Double
    let acceleration: Double
    let angularAcceleration: Double
    let open: Double
    let close: Double

    init?(config: [String: Any]) {
        guard config["vel_frame"] as? String == "base",
              let v = config["v_max"] as? Double, (0.005...0.5).contains(v),
              let w = config["w_max"] as? Double, (0.05...3).contains(w),
              let a = config["accel_lin"] as? Double, a > 0, a.isFinite,
              let alpha = config["accel_ang"] as? Double, alpha > 0, alpha.isFinite else { return nil }
        open = config["gripper_open_value"] as? Double ?? 1
        close = config["gripper_close_value"] as? Double ?? 0
        guard (0...1).contains(open), (0...1).contains(close) else { return nil }
        linear = v
        angular = w
        acceleration = a
        angularAcceleration = alpha
    }
}

// Independent of UIKit, ARKit and WebSocket. The sender supplies timing and feedback.
// Reduce only motion that increases lag. Reversing the input stays responsive.
func trackingScale(_ lag: [Double], _ step: [Double], limit: Double) -> Double {
    let distance = QuatMath.norm(lag)
    guard distance > limit * 0.5 else { return 1 }
    let projection = zip(lag, step).reduce(0.0) { $0 + $1.0 * $1.1 }
    if projection < 0 { return 1 }
    return max(0, 2 * (1 - distance / limit))
}

struct ActionEngine {
    private(set) var interruption = "动作数据无效"
    let limits: ActionLimits
    private var target: EndEffectorPose?
    private var lastTime: Double?
    private var velocity = [0.0, 0.0, 0.0]
    private var omega = [0.0, 0.0, 0.0]
    private var translationRamp = VelocityRamp()
    private var rotationRamp = VelocityRamp()
    private(set) var errors = (position: 0.0, rotation: 0.0)
    private(set) var scale = 1.0
    private var translating = false

    init(limits: ActionLimits) { self.limits = limits }

    mutating func reset() { self = ActionEngine(limits: limits) }

    private func bounded(_ v: [Double], _ cap: Double) -> [Double] {
        let scale = min(1, cap / max(1e-12, QuatMath.norm(v)))
        return v.map { $0 * scale }
    }

    private func slew(_ v: [Double], _ goal: [Double], _ step: Double) -> [Double] {
        if QuatMath.norm(goal) < 1e-9 { return [0, 0, 0] }
        let dv = bounded(zip(goal, v).map { $0.0 - $0.1 }, step)
        return zip(v, dv).map { $0.0 + $0.1 }
    }

    // Each delta is tied to its own measured reference. Dropped packets do not
    // change the meaning of the next one, and resends do not integrate twice.
    mutating func generate(mode: ActionMode, time: Double, actual: EndEffectorPose,
                           linear: [Double], angular: [Double], orientation: [Double]?,
                           position: [Double]?, gripper: Double, lockXYZ: Bool, smooth: Bool = false, angularCap: Double? = nil) -> [String: Any]? {
        let elapsed = time - (lastTime ?? time)
        interruption = "控制帧间隔过长"
        guard elapsed >= 0, elapsed < 0.12 else { return nil }
        interruption = "动作数据无效"
        guard mode != .legacy,
              actual.position.count == 3, actual.quaternion.count == 4,
              linear.count == 3, angular.count == 3, (0...1).contains(gripper) else { return nil }
        guard actual.position.allSatisfy({ $0.isFinite }),
              (0.99...1.01).contains(QuatMath.norm(actual.quaternion)),
              linear.allSatisfy({ $0.isFinite }), angular.allSatisfy({ $0.isFinite }) else { return nil }
        if let q = orientation {
            guard q.count == 4, (0.99...1.01).contains(QuatMath.norm(q)) else { return nil }
        }
        if let p = position {
            guard orientation != nil, p.count == 3, p.allSatisfy({ $0.isFinite }) else { return nil }
        }
        let input = lockXYZ ? [0.0, 0.0, 0.0] : bounded(linear, 1)
        lastTime = time
        let dt = min(0.04, elapsed)
        let prior = target ?? actual
        let moving = !lockXYZ
        let p0 = translating && !moving ? actual.position : prior.position
        translating = moving
        var goal: EndEffectorPose
        if let q = orientation {
            goal = EndEffectorPose(position: lockXYZ ? p0 : (position ?? p0), quaternion: q)
        } else {
            let v = input.map { $0 * limits.linear }
            let w = bounded(angular, 1).map { $0 * limits.angular }
            if smooth {
                velocity = translationRamp.next(velocity, v, dt: dt, limit: limits.acceleration)
                omega = rotationRamp.next(omega, w, dt: dt, limit: limits.angularAcceleration)
            } else {
                velocity = slew(velocity, v, dt * limits.acceleration)
                omega = slew(omega, w, dt * limits.angularAcceleration)
            }
            if mode != .twist {
                let lag = zip(p0, actual.position).map { $0.0 - $0.1 }
                let rotation = rotationError(prior.quaternion, actual.quaternion)
                let vScale = trackingScale(lag, velocity, limit: 0.030)
                let wScale = trackingScale(rotation, omega, limit: 0.18)
                velocity = velocity.map { $0 * vScale }
                omega = omega.map { $0 * wScale }
            }
            let p = zip(p0, velocity).map { $0.0 + $0.1 * dt }
            let q = QuatMath.mul(QuatMath.exp(omega.map { $0 * dt }), prior.quaternion)
            goal = EndEffectorPose(position: p, quaternion: q)
        }
        let dp = zip(goal.position, actual.position).map { $0.0 - $0.1 }
        let dr = rotationError(goal.quaternion, actual.quaternion)
        errors = (QuatMath.norm(dp), QuatMath.norm(dr))
        scale = mode == .twist ? 1 : min(trackingScale(dp, dp, limit: 0.030), trackingScale(dr, dr, limit: 0.18))
        guard QuatMath.norm(dp) < (lockXYZ ? 0.015 : 0.10) else {
            interruption = String(format: "位置偏差 %.1f mm", QuatMath.norm(dp) * 1000)
            return nil
        }
        guard QuatMath.norm(dr) < 0.52 else {
            interruption = String(format: "姿态偏差 %.1f°", QuatMath.norm(dr) * 180 / .pi)
            return nil
        }
        target = goal
        var fields: [String: Any] = ["mode": mode.rawValue, "lock_xyz": lockXYZ]
        switch mode {
        case .pose:
            fields["position"] = goal.position
            fields["quaternion"] = goal.quaternion
            fields["gripper"] = gripper
        case .delta:
            fields["reference"] = actual.position + actual.quaternion
            fields["action"] = dp + dr + [gripper]
        case .twist:
            if orientation != nil {
                velocity = bounded(input.map { $0 * limits.linear }, limits.linear)
                omega = slew(omega, bounded(dr.map { $0 * 12 }, min(limits.angular, angularCap ?? limits.angular)),
                             dt * limits.angularAcceleration)
            }
            fields["linear"] = velocity
            fields["angular"] = omega
            fields["gripper"] = gripper
            // A velocity command has no accumulated position setpoint.
            target = nil
        case .legacy: return nil
        }
        return fields
    }
}
