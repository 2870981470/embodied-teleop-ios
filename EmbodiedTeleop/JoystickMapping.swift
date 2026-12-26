import Foundation

enum ManualGear: String, CaseIterable {
    case fine = "精细", standard = "标准", fast = "快速", smart = "智能"
}


/// 标准档平移映射与 PC 端 app/teleop/weights.py 保持一致。
///
/// - 左盘：XY 平面连续映射（与腕部相机画面一致），上 = +X，下 = -X，
///   左 = +Y，右 = -Y；
///   任意方向都同时给出 X/Y 分量，支持任意象限组合；
/// - 单轴保护区：距离 ±X / ±Y 轴中心 ±5° 内只输出该单轴（另一轴严格为 0），
///   5°~10° 平滑过渡到正常组合，避免想走单轴时带出另一轴；
/// - 死区/半径：m = clamp((r - r0) / (R - r0), 0, 1)^p；半径只影响模长，不改变方向权重；
/// - 右杆：固定 Z 轴，上推 = +Z，下拉 = -Z；
/// - 联合归一：q = u_L·d_L + u_R·e_Z，W = ‖q‖，k = 1 / max(1, W)，v = k·q；
///   因为 d_L ⊥ e_Z，所以 W = √(u_L² + u_R²)，输出模长 ≤ 1。
enum TeleopMath {
    static let sendHz: Double = 30.0
    static let deadzone: Double = 0.12
    static let exponent: Double = 1.0
    static let axisGuardDeg: Double = 5.0
    static let axisBlendDeg: Double = 5.0

    // MARK: - 左盘 2D → XY 平面方向

    private static func unit(_ v: [Double]) -> [Double] {
        let n = sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])
        if n < 1e-12 { return [0.0, 0.0, 0.0] }
        return [v[0] / n, v[1] / n, v[2] / n]
    }

    /// 象限卡心方向：0=+X，1=右(-Y)，2=-X，3=左(+Y)。
    private static func pureAxisDir(_ quadrant: Int) -> [Double] {
        switch quadrant {
        case 0: return [1.0, 0.0, 0.0]
        case 1: return [0.0, -1.0, 0.0]
        case 2: return [-1.0, 0.0, 0.0]
        default: return [0.0, 1.0, 0.0]
        }
    }

    /// dx 向右为正，dyUp 向上为正（均为归一化半径坐标，模长 ≤ 1）。
    static func left(dx: Double, dyUp: Double, radius: Double = 1.0) -> LeftStickOutput {
        guard dx.isFinite, dyUp.isFinite, radius.isFinite, radius > 0 else { return LeftStickOutput() }
        let R = max(radius, 1e-9)
        let r = hypot(dx, dyUp)
        guard r.isFinite else { return LeftStickOutput() }
        let r0 = R * deadzone
        if r <= r0 {
            return LeftStickOutput()
        }

        let m = pow(min(max((r - r0) / (R - r0), 0.0), 1.0), exponent)
        let ux = dx / r
        let uy = dyUp / r
        // 与腕部相机画面对应（base 系 X 前、Y 左、Z 上）：
        // 上 = +X，下 = -X，右 = -Y，左 = +Y
        let natural = [uy, -ux, 0.0]
        var phi = atan2(dx, dyUp) // 从 12 点顺时针
        if phi < 0 { phi += 2.0 * .pi }

        let step = Double.pi / 2.0
        let quadrant = ((Int((phi / step).rounded()) % 4) + 4) % 4
        let nearest = Double(quadrant) * step
        let delta = abs(atan2(sin(phi - nearest), cos(phi - nearest)))
        let guardRad = axisGuardDeg * Double.pi / 180.0
        let blendRad = axisBlendDeg * Double.pi / 180.0

        let dir: [Double]
        if delta <= guardRad {
            // 纯单轴保护区：另一轴严格为 0
            dir = pureAxisDir(quadrant)
        } else if delta < guardRad + blendRad {
            var t = (delta - guardRad) / blendRad
            t = t * t * (3.0 - 2.0 * t)
            let pure = pureAxisDir(quadrant)
            dir = unit((0..<3).map { pure[$0] + (natural[$0] - pure[$0]) * t })
        } else {
            dir = unit(natural)
        }

        return LeftStickOutput(
            direction: dir,
            magnitude: m,
            missingAxis: TeleopAxes.rightAxisDim,
            angleDeg: phi * 180.0 / .pi
        )
    }

    // MARK: - 一维死区/曲线（右 Z 杆、Roll 滑条共用）

    static func shapeLinear(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let v = min(max(value, -1.0), 1.0)
        let a = abs(v)
        if a <= deadzone { return 0.0 }
        let m = pow(min((a - deadzone) / (1.0 - deadzone), 1.0), exponent)
        return v >= 0 ? m : -m
    }

    // MARK: - 姿态摇杆：水平 → yaw(绕基座 Z)，垂直 → pitch(绕基座 Y)，roll 独立输入

    static func attitude(dx: Double, dyUp: Double, radius: Double = 1.0) -> [Double] {
        // Reuse the radial dead zone and axis guard to preserve diagonal speed.
        let pad = left(dx: dx, dyUp: dyUp, radius: radius)
        return [0, pad.direction[0] * pad.magnitude, pad.direction[1] * pad.magnitude]
    }

    // Apply response curves after combining all three axes so simultaneous inputs
    // cannot exceed the mode limit or alter the requested direction.
    static func manualOutput(_ vector: [Double], gear: ManualGear) -> [Double] {
        guard vector.count == 3, vector.allSatisfy({ $0.isFinite }) else { return [0, 0, 0] }
        let n = min(1, sqrt(vector.reduce(0.0) { $0 + $1 * $1 }))
        let gain: Double
        switch gear {
        case .smart: gain = 0.22 + 0.78 * n * (2 - n)
        case .fine: gain = 0.35 * (0.45 + 0.55 * n)
        case .standard: return vector
        case .fast: gain = 1 + 0.72 * (1 - n)
        }
        return vector.map { $0 * gain }
    }

    /// 合并姿态盘（yaw/pitch）与 Roll 回中滑条，输出 [roll, pitch, yaw]。
    static func attitudeWithRoll(pitchYaw: [Double], rollRaw: Double) -> [Double] {
        let roll = shapeLinear(rollRaw)
        let pitch = pitchYaw.count > 1 ? pitchYaw[1] : 0.0
        let yaw = pitchYaw.count > 2 ? pitchYaw[2] : 0.0
        let n = sqrt(roll * roll + pitch * pitch + yaw * yaw)
        let k = n > 1.0 ? 1.0 / n : 1.0
        return [roll * k, pitch * k, yaw * k]
    }

    // MARK: - 左右平移联合归一

    /// rightSigned 已经做过 shapeLinear，范围 [-1, 1]；正方向对应 +Z。
    static func combine(left: LeftStickOutput, rightSigned: Double) -> CombinedLinearOutput {
        let uL = left.magnitude
        let r = min(max(rightSigned, -1.0), 1.0)
        let uR = abs(r)

        let W = sqrt(uL * uL + uR * uR)
        let k = W > 1.0 ? 1.0 / W : 1.0

        var lin = [0.0, 0.0, 0.0]
        for i in 0..<3 {
            lin[i] = left.direction[i] * uL * k
        }
        lin[TeleopAxes.rightAxisDim] += r * k

        return CombinedLinearOutput(
            vLinNorm: lin,
            rawW: W,
            scaleK: k,
            effLeft: uL * k,
            effRight: uR * k
        )
    }
}