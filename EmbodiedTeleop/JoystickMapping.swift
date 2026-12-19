import Foundation

/// 摇杆映射与左右联合归一（与 PC 端 app/teleop/weights.py 保持一致）。
///
/// - 左盘：6 等分圆盘，每个 60° 扇区内对相邻两轴做正弦插值：
///     w_a = sin((1-u)·π/2)，w_b = sin(u·π/2)，恒有 w_a² + w_b² = 1
/// - 死区/半径：m = clamp((r - r0) / (R - r0), 0, 1)^p；半径只影响模长，不改变方向权重；
/// - 右补轴：沿左盘缺失轴带正负号，u_R = |right_signed|；
/// - 联合归一：q = u_L·d_L + u_R·e_R，W = ‖q‖，k = 1 / max(1, W)，v = k·q；
///   因为 d_L ⊥ e_R，所以 W = √(u_L² + u_R²)，输出模长 ≤ 1，超限时左右同比例缩放。
enum TeleopMath {
    static let sendHz: Double = 30.0
    static let deadzone: Double = 0.12
    static let exponent: Double = 1.0

    // MARK: - 左盘 2D → 六扇区

    /// dx 向右为正，dyUp 向上为正（均为归一化半径坐标，模长 ≤ 1）。
    static func left(dx: Double, dyUp: Double, radius: Double = 1.0) -> LeftStickOutput {
        let R = max(radius, 1e-9)
        let r = hypot(dx, dyUp)
        let r0 = R * deadzone
        if r <= r0 {
            return LeftStickOutput()
        }

        let m = pow(min(max((r - r0) / (R - r0), 0.0), 1.0), exponent)

        // 从 12 点方向顺时针的极角 φ ∈ [0, 2π)
        var phi = atan2(dx, dyUp)
        if phi < 0 { phi += 2.0 * .pi }

        let width = Double.pi / 3.0
        let f = min(phi / width, 6.0 - 1e-12)
        let i = min(max(Int(floor(f)), 0), 5)
        let u = min(max(f - Double(i), 0.0), 1.0)

        let a = TeleopAxes.clockwise[i]
        let b = TeleopAxes.clockwise[(i + 1) % 6]
        let wa = sin((1.0 - u) * .pi / 2.0)
        let wb = sin(u * .pi / 2.0)

        var dir = [0.0, 0.0, 0.0]
        dir[a.dim] += a.sign * wa
        dir[b.dim] += b.sign * wb

        let missing = [0, 1, 2].first(where: { $0 != a.dim && $0 != b.dim }) ?? 1

        return LeftStickOutput(
            direction: dir,
            magnitude: m,
            sector: i,
            missingAxis: missing,
            angleDeg: phi * 180.0 / .pi
        )
    }

    // MARK: - 一维死区/曲线（右补轴、姿态两轴共用）

    static func shapeLinear(_ value: Double) -> Double {
        let v = min(max(value, -1.0), 1.0)
        let a = abs(v)
        if a <= deadzone { return 0.0 }
        let m = pow(min((a - deadzone) / (1.0 - deadzone), 1.0), exponent)
        return v >= 0 ? m : -m
    }

    // MARK: - 姿态摇杆：水平 → yaw(绕基座 Z)，垂直 → pitch(绕基座 Y)，roll 恒 0

    static func attitude(dx: Double, dyUp: Double, radius: Double = 1.0) -> [Double] {
        let R = max(radius, 1e-9)
        let x = shapeLinear(dx / R)
        let y = shapeLinear(dyUp / R)
        let n = hypot(x, y)
        let k = n > 1.0 ? 1.0 / n : 1.0
        // [roll, pitch, yaw] —— 对应 PC 端 v_ang_norm 的 [ωx, ωy, ωz]
        return [0.0, y * k, x * k]
    }

    // MARK: - 左右平移联合归一

    /// rightSigned 已经做过 shapeLinear，范围 [-1, 1]；正方向对应 +missingAxis。
    static func combine(left: LeftStickOutput, rightSigned: Double, rightAxis: Int) -> CombinedLinearOutput {
        let uL = left.magnitude
        let r = min(max(rightSigned, -1.0), 1.0)
        let uR = abs(r)

        var rightDir = [0.0, 0.0, 0.0]
        if uR > 0.0 && rightAxis >= 0 && rightAxis < 3 {
            rightDir[rightAxis] = r >= 0 ? 1.0 : -1.0
        }

        let W = sqrt(uL * uL + uR * uR)
        let k = W > 1.0 ? 1.0 / W : 1.0

        var lin = [0.0, 0.0, 0.0]
        for i in 0..<3 {
            lin[i] = (left.direction[i] * uL + rightDir[i] * uR) * k
        }

        return CombinedLinearOutput(
            vLinNorm: lin,
            rawW: W,
            scaleK: k,
            effLeft: uL * k,
            effRight: uR * k
        )
    }
}