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
struct ActionEngine {
    let limits: ActionLimits
    private var target: EndEffectorPose?
    private var lastTime: Double?
    private var velocity = [0.0, 0.0, 0.0]
    private var omega = [0.0, 0.0, 0.0]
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
                           position: [Double]?, gripper: Double, lockXYZ: Bool) -> [String: Any]? {
        let elapsed = time - (lastTime ?? time)
        guard elapsed >= 0, elapsed < 0.12, mode != .legacy,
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
            velocity = slew(velocity, input.map { $0 * limits.linear }, dt * limits.acceleration)
            omega = slew(omega, bounded(angular, 1).map { $0 * limits.angular }, dt * limits.angularAcceleration)
            let p = zip(p0, velocity).map { $0.0 + $0.1 * dt }
            let q = QuatMath.mul(QuatMath.exp(omega.map { $0 * dt }), prior.quaternion)
            goal = EndEffectorPose(position: p, quaternion: q)
        }
        let dp = zip(goal.position, actual.position).map { $0.0 - $0.1 }
        let dr = rotationError(goal.quaternion, actual.quaternion)
        guard QuatMath.norm(dp) < (lockXYZ ? 0.015 : 0.10), QuatMath.norm(dr) < 0.52 else { return nil }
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
                omega = slew(omega, bounded(dr.map { $0 * 8 }, limits.angular),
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
