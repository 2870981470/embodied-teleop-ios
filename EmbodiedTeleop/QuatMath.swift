import Foundation

/// 四元数工具（wxyz 约定），用于 IMU 姿态校准与目标姿态生成。
enum QuatMath {
    static let identity: [Double] = [1.0, 0.0, 0.0, 0.0]

    static func normalize(_ q: [Double]) -> [Double] {
        guard q.count == 4 else { return identity }
        let n = sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3])
        if n < 1e-9 { return identity }
        return [q[0] / n, q[1] / n, q[2] / n, q[3] / n]
    }

    static func conj(_ q: [Double]) -> [Double] {
        guard q.count == 4 else { return identity }
        return [q[0], -q[1], -q[2], -q[3]]
    }

    static func mul(_ a: [Double], _ b: [Double]) -> [Double] {
        guard a.count == 4, b.count == 4 else { return identity }
        let aw = a[0], ax = a[1], ay = a[2], az = a[3]
        let bw = b[0], bx = b[1], by = b[2], bz = b[3]
        return normalize([
            aw * bw - ax * bx - ay * by - az * bz,
            aw * bx + ax * bw + ay * bz - az * by,
            aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw
        ])
    }

    static func rotate(_ q: [Double], _ v: [Double]) -> [Double] {
        let qn = normalize(q)
        let w = qn[0]
        let u = [qn[1], qn[2], qn[3]]
        let t = cross(u, v).map { 2.0 * $0 }
        let c = cross(u, t)
        return [
            v[0] + w * t[0] + c[0],
            v[1] + w * t[1] + c[1],
            v[2] + w * t[2] + c[2]
        ]
    }

    static func cross(_ a: [Double], _ b: [Double]) -> [Double] {
        [
            a[1] * b[2] - a[2] * b[1],
            a[2] * b[0] - a[0] * b[2],
            a[0] * b[1] - a[1] * b[0]
        ]
    }

    static func dot(_ a: [Double], _ b: [Double]) -> Double {
        zip(a, b).reduce(0.0) { $0 + $1.0 * $1.1 }
    }

    static func norm(_ v: [Double]) -> Double {
        sqrt(dot(v, v))
    }

    static func fromAxisAngle(_ axis: [Double], angle: Double) -> [Double] {
        let n = norm(axis)
        if n < 1e-12 { return identity }
        let a = axis.map { $0 / n }
        let s = sin(angle * 0.5)
        return [cos(angle * 0.5), a[0] * s, a[1] * s, a[2] * s]
    }

    static func exp(_ rv: [Double]) -> [Double] {
        let theta = norm(rv)
        if theta < 1e-12 { return identity }
        return fromAxisAngle(rv, angle: theta)
    }

    static func rotVec(_ q: [Double]) -> [Double] {
        var qn = normalize(q)
        if qn[0] < 0 { qn = qn.map { -$0 } }
        let w = min(1.0, max(-1.0, qn[0]))
        let angle = 2.0 * acos(w)
        let s = sqrt(max(1.0 - w * w, 0.0))
        if s < 1e-10 { return [0.0, 0.0, 0.0] }
        let k = angle / s
        return [qn[1] * k, qn[2] * k, qn[3] * k]
    }

    static func quatFromMatrix(_ rows: [[Double]]) -> [Double] {
        guard rows.count == 3, rows[0].count == 3 else { return identity }
        let r00 = rows[0][0], r01 = rows[0][1], r02 = rows[0][2]
        let r10 = rows[1][0], r11 = rows[1][1], r12 = rows[1][2]
        let r20 = rows[2][0], r21 = rows[2][1], r22 = rows[2][2]
        let tr = r00 + r11 + r22
        var q = [1.0, 0.0, 0.0, 0.0]
        if tr > 0 {
            let s = sqrt(tr + 1.0) * 2.0
            q = [0.25 * s, (r21 - r12) / s, (r02 - r20) / s, (r10 - r01) / s]
        } else if r00 > r11 && r00 > r22 {
            let s = sqrt(1.0 + r00 - r11 - r22) * 2.0
            q = [(r21 - r12) / s, 0.25 * s, (r01 + r10) / s, (r02 + r20) / s]
        } else if r11 > r22 {
            let s = sqrt(1.0 + r11 - r00 - r22) * 2.0
            q = [(r02 - r20) / s, (r01 + r10) / s, 0.25 * s, (r12 + r21) / s]
        } else {
            let s = sqrt(1.0 + r22 - r00 - r11) * 2.0
            q = [(r10 - r01) / s, (r02 + r20) / s, (r12 + r21) / s, 0.25 * s]
        }
        return normalize(q)
    }

    static func quatToRPYDeg(_ q: [Double]) -> [Double] {
        let qn = normalize(q)
        let w = qn[0], x = qn[1], y = qn[2], z = qn[3]
        let roll = atan2(2.0 * (w * x + y * z), 1.0 - 2.0 * (x * x + y * y))
        let sinPitch = min(1.0, max(-1.0, 2.0 * (w * y - z * x)))
        let pitch = asin(sinPitch)
        let yaw = atan2(2.0 * (w * z + x * y), 1.0 - 2.0 * (y * y + z * z))
        let k = 180.0 / Double.pi
        return [roll * k, pitch * k, yaw * k]
    }

    /// 姿态矫正后的基座系相对旋转（不叠加末端初始姿态）：
    /// 用校准时手机朝向建立“前向 = 基座 X、左向 = 基座 Y、上 = 基座 Z”的水平参考系，
    /// 把手机相对校准时刻的旋转换算到基座系；校准时返回单位四元数。
    static func imuBaseDeltaQuat(qPhone0: [Double], qPhoneCur: [Double]) -> [Double] {
        let q0 = normalize(qPhone0)
        let qc = normalize(qPhoneCur)
        let qRel = mul(qc, conj(q0))

        // 手机屏幕法向 -Z 为“用户朝向机器人的前向”，投影到水平面得到基座 X
        let forward = rotate(q0, [0.0, 0.0, -1.0])
        var xh = [forward[0], forward[1], 0.0]
        let xhNorm = norm(xh)
        if xhNorm < 1e-6 {
            xh = [1.0, 0.0, 0.0]
        } else {
            xh = xh.map { $0 / xhNorm }
        }
        let zAxis = [0.0, 0.0, 1.0]
        let yh = cross(zAxis, xh) // 左向 = Z × X
        // 行优先矩阵，列为基座 X/Y/Z 在参考系中的方向
        let rows: [[Double]] = [
            [xh[0], yh[0], zAxis[0]],
            [xh[1], yh[1], zAxis[1]],
            [xh[2], yh[2], zAxis[2]]
        ]
        let qR = quatFromMatrix(rows) // base -> ref
        return mul(mul(conj(qR), qRel), qR) // 基座系下的相对旋转
    }

    /// 姿态矫正后的绝对目标姿态：
    /// 把基座系相对旋转左乘到末端基座姿态 qEef0 上。
    /// 校准时 qPhoneCur == qPhone0，相对旋转为单位四元数，返回 qEef0，初始误差为 0，不会跳变。
    static func imuTargetQuat(qPhone0: [Double],
                              qPhoneCur: [Double],
                              qEef0: [Double],
                              maxDeltaRad: Double = 1.4) -> [Double] {
        let qe = normalize(qEef0)
        let qDelta = imuBaseDeltaQuat(qPhone0: qPhone0, qPhoneCur: qPhoneCur)
        var rv = rotVec(qDelta)
        let n = norm(rv)
        if n > maxDeltaRad && n > 1e-9 {
            rv = rv.map { $0 * (maxDeltaRad / n) }
        }
        let qClamped = exp(rv)
        return mul(qClamped, qe)
    }

    /// 四元数 → 3×3 旋转矩阵（行优先），用于 3D 姿态可视化。
    static func rotationMatrix(_ q: [Double]) -> [[Double]] {
        let qn = normalize(q)
        let w = qn[0], x = qn[1], y = qn[2], z = qn[3]
        return [
            [1.0 - 2.0 * (y * y + z * z), 2.0 * (x * y - z * w), 2.0 * (x * z + y * w)],
            [2.0 * (x * y + z * w), 1.0 - 2.0 * (x * x + z * z), 2.0 * (y * z - x * w)],
            [2.0 * (x * z - y * w), 2.0 * (y * z + x * w), 1.0 - 2.0 * (x * x + y * y)]
        ]
    }
}