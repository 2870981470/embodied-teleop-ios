import Foundation

/// 六个平移轴的顺序：从屏幕 12 点方向按顺时针排列（第一人称视角，Y/Z 符号已对调）。
/// +X（上）→ +Z（右上）→ +Y（右下）→ −X（下）→ −Z（左下）→ −Y（左上）
struct AxisSpec {
    let label: String
    let dim: Int
    let sign: Double
}

enum TeleopAxes {
    static let clockwise: [AxisSpec] = [
        AxisSpec(label: "+X", dim: 0, sign: 1.0),
        AxisSpec(label: "+Z", dim: 2, sign: 1.0),
        AxisSpec(label: "+Y", dim: 1, sign: 1.0),
        AxisSpec(label: "−X", dim: 0, sign: -1.0),
        AxisSpec(label: "−Z", dim: 2, sign: -1.0),
        AxisSpec(label: "−Y", dim: 1, sign: -1.0)
    ]

    static let axisNames: [String] = ["X", "Y", "Z"]

    static func axisName(_ dim: Int) -> String {
        guard dim >= 0 && dim < axisNames.count else { return "?" }
        return axisNames[dim]
    }
}

/// 左盘输出：direction 为基座系下的单位方向，magnitude 为死区/幂曲线后的权重 u_L。
struct LeftStickOutput: Equatable {
    var direction: [Double] = [0.0, 0.0, 0.0]
    var magnitude: Double = 0.0
    var sector: Int = -1
    var missingAxis: Int = -1
    var angleDeg: Double = 0.0
}

/// 左右平移联合归一结果：‖v_lin_norm‖ = min(1, W)。
struct CombinedLinearOutput: Equatable {
    var vLinNorm: [Double] = [0.0, 0.0, 0.0]
    var rawW: Double = 0.0
    var scaleK: Double = 1.0
    var effLeft: Double = 0.0
    var effRight: Double = 0.0
}