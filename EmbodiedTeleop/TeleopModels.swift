import Foundation

/// 轴信息：基座系 X 前、Y 左、Z 上（右手系；与腕部相机第一人称画面对应）。
struct AxisSpec {
    let label: String
    let dim: Int
    let sign: Double
}

enum TeleopAxes {
    /// 左盘平面四向标识：上 +X、下 −X、左 +Y、右 −Y。
    static let planeLabels: [String] = ["+X", "−X", "+Y", "−Y"]
    static let axisNames: [String] = ["X", "Y", "Z"]
    /// 右杆固定补 Z 轴。
    static let rightAxisDim: Int = 2

    static func axisName(_ dim: Int) -> String {
        guard dim >= 0 && dim < axisNames.count else { return "?" }
        return axisNames[dim]
    }
}

/// 左盘输出：direction 为 XY 平面内的单位方向（Z 分量为 0），magnitude 为死区/幂曲线后的权重 u_L。
struct LeftStickOutput: Equatable {
    var direction: [Double] = [0.0, 0.0, 0.0]
    var magnitude: Double = 0.0
    var missingAxis: Int = 2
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