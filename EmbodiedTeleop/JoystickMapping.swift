import Foundation

/// 摇杆映射与左右联合归一（与 PC 端 app/teleop/weights.py 保持一致）。
///
/// - 左盘：XY 平面连续映射，上 = +X，下 = -X，左 = +Y，右 = -Y，
///   任意方向都同时给出 X/Y 分量，支持任意象限组合；
/// - 死区/半径：m = clamp((r - r0) / (R - r0), 0, 1)^p；半径只影响模长，不改变方向权重；
/// - 右杆：固定 Z 轴，上推 = +Z，下拉 = -Z；
/// - 联合归一：q = u_L·d_L + u_R·e_Z，W = ‖q‖，k = 1 / max(1, W)，v = k·q；
///   因为 d_L ⊥ e_Z，所以 W = √(u_L² + u_R²)，输出模长 ≤ 1。
enum TeleopMath {
    static let sendHz: Double = 30.0
    static let deadzone: Double = 0.12
    static let exponent: Double = 1.0

    // MARK: - 左盘 2D → XY 平面方向

    /// dx 向右为正，dyUp 向上为正（均为归一化半径坐标，模长 ≤ 1）。
    static func left(dx: Double, dyUp: Double, radius: Double = 1.0) -> LeftStickOutput {
        let R = max(radius, 1e-9)
        let r = hypot(dx, dyUp)
        let r0 = R * deadzone
        if r <= r0 {
            return LeftStickOutput()
        }

        let m = pow(min(max((r - r0) / (R - r0), 0.0), 1.0), exponent)
        let ux = dx / r
        let uy = dyUp / r
        // 第一人称：屏幕向上 = +X，屏幕向右 = -Y，屏幕向左 = +Y
        let dir = [uy, -ux, 0.0]
        var phi = atan2(dx, dyUp)
        if phi < 0 { phi += 2.0 * .pi }

        return LeftStickOutput(
            direction: dir,
            magnitude: m,
            missingAxis: TeleopAxes.rightAxisDim,
            angleDeg: phi * 180.0 / .pi
        )
    }

    // MARK: - 一维死区/曲线（右 Z 杆、姿态两轴、Roll 滑条共用）

    static func shapeLinear(_ value: Double) -> Double {
        let v = min(max(value, -1.0), 1.0)
        let a = abs(v)
        if a <= deadzone { return 0.0 }
        let m = pow(min((a - deadzone) / (1.0 - deadzone), 1.0), exponent)
        return v >= 0 ? m : -m
    }

    // MARK: - 姿态摇杆：水平 → yaw(绕基座 Z)，垂直 → pitch(绕基座 Y)，roll 独立输入

    static func attitude(dx: Double, dyUp: Double, radius: Double = 1.0) -> [Double] {
        let R = max(radius, 1e-9)
        let x = shapeLinear(dx / R)
        let y = shapeLinear(dyUp / R)
        let n = hypot(x, y)
        let k = n > 1.0 ? 1.0 / n : 1.0
        // [roll, pitch, yaw] —— 对应 PC 端 v_ang_norm 的 [ωx, ωy, ωz]
        return [0.0, y * k, x * k]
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