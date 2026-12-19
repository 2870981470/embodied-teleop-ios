import Foundation
import SwiftUI

/// 独立 IMU 姿态控制窗口：
/// - 左侧实时 3D 可视化手机姿态（相对校准基准；未校准时为手机原始姿态）；
/// - 右侧显示 Roll / Pitch / Yaw、当前 q_target 目标姿态、姿态校准与“实时姿态控制”开关；
/// - 开启后复用主 30Hz 定时器发送 ori_mode=imu + q_target；返回主控页自动关闭。
struct ImuAttitudePage: View {
    @ObservedObject var vm: TeleopViewModel
    @ObservedObject var visual: ImuVisualState

    private let ink = Color(red: 0.09, green: 0.13, blue: 0.20)
    private let muted = Color(red: 0.36, green: 0.40, blue: 0.47)
    private let cardStroke = Color(red: 0.85, green: 0.88, blue: 0.93)
    private let blue = Color(red: 0.15, green: 0.39, blue: 0.92)
    private let orange = Color(red: 0.71, green: 0.33, blue: 0.04)
    private let teal = Color(red: 0.06, green: 0.47, blue: 0.43)

    private var rpy: [Double] {
        QuatMath.quatToRPYDeg(visual.quat)
    }

    private var targetRPY: [Double]? {
        guard let q = vm.imuTargetQuatNow() else { return nil }
        return QuatMath.quatToRPYDeg(q)
    }

    var body: some View {
        GeometryReader { geo in
            let cubeW = max(190, min(geo.size.width * 0.40, geo.size.height * 1.02))
            let compact = geo.size.height < 245
            HStack(spacing: 10) {
                // MARK: 左侧 3D 姿态可视化
                VStack(spacing: 3) {
                    HStack(spacing: 5) {
                        Text("手机姿态 3D")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(ink)
                        Spacer(minLength: 2)
                        Text(vm.imuCalibrated ? "基座系 · 相对校准" : "原始姿态 · 未校准")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(vm.imuCalibrated ? teal : orange)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    AttitudeCubeView(quat: visual.quat)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(6)
                .frame(width: cubeW)
                .background(Color.white)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(cardStroke, lineWidth: 1))
                .cornerRadius(12)

                // MARK: 右侧读数与控制
                VStack(alignment: .leading, spacing: compact ? 4 : 6) {
                    HStack(spacing: 6) {
                        Text("IMU 姿态控制")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(ink)
                        Text(vm.imuSyncActive ? "实时控制: 开" : "实时控制: 关")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(vm.imuSyncActive ? teal : muted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(vm.imuSyncActive
                                        ? Color(red: 0.90, green: 0.97, blue: 0.94)
                                        : Color(red: 0.95, green: 0.96, blue: 0.98))
                            .cornerRadius(7)
                        Spacer(minLength: 2)
                        Text("连接:\(vm.connectionText) · \(vm.fsm) · \(vm.teleopText)")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }

                    HStack(spacing: 5) {
                        valueCard("Roll", rpy[0], color: orange)
                        valueCard("Pitch", rpy[1], color: blue)
                        valueCard("Yaw", rpy[2], color: teal)
                    }

                    if let t = targetRPY {
                        Text(String(format: "末端目标 q_target  R %+.1f°  P %+.1f°  Y %+.1f°",
                                    t[0], t[1], t[2]))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(ink.opacity(0.82))
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    } else {
                        Text("末端目标 q_target  未生成（需先完成校准）")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    }

                    HStack(spacing: 7) {
                        Button(action: { vm.calibrateAttitude() }) {
                            Text(vm.calibBusy ? "校准中…" : (vm.imuCalibrated ? "重新校准姿态" : "姿态校准"))
                                .font(.system(size: 12, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, compact ? 7 : 9)
                        }
                        .buttonStyle(.plain)
                        .background(Color(red: 1.0, green: 0.96, blue: 0.90))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(Color(red: 0.99, green: 0.73, blue: 0.45), lineWidth: 1))
                        .foregroundColor(Color(red: 0.60, green: 0.20, blue: 0.07))
                        .cornerRadius(10)
                        .disabled(vm.calibBusy || !vm.connected || !vm.imuAvailable)
                        .opacity((vm.connected && vm.imuAvailable && !vm.calibBusy) ? 1.0 : 0.5)

                        Button(action: { vm.toggleImuSync() }) {
                            Text(vm.imuSyncActive ? "关闭实时姿态控制" : "开启实时姿态控制")
                                .font(.system(size: 12, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, compact ? 7 : 9)
                        }
                        .buttonStyle(.plain)
                        .background(vm.imuSyncActive
                                    ? Color(red: 0.86, green: 0.15, blue: 0.15)
                                    : teal)
                        .foregroundColor(Color.white)
                        .cornerRadius(10)
                        .disabled(!vm.canToggleImuSync && !vm.imuSyncActive)
                        .opacity(vm.canToggleImuSync || vm.imuSyncActive ? 1.0 : 0.45)
                    }

                    Text(statusHint)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(statusHintColor)
                        .lineLimit(2)
                        .minimumScaleFactor(0.65)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("流程：保持手机与末端当前姿态 → 姿态校准 → 开启实时姿态控制。\n开启后 30Hz 发送 q_target（PC 限幅执行）；返回主控自动关闭同步。")
                        .font(.system(size: 9.5))
                        .foregroundColor(muted)
                        .lineLimit(2)
                        .minimumScaleFactor(0.65)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private var statusHint: String {
        if vm.imuSyncActive && !vm.teleopActive {
            return "实时姿态控制已开启，但遥操作尚未开始：请点顶栏「开始遥操作」后才会发送控制命令。"
        }
        if !vm.imuCalibrated {
            return "未校准：当前显示手机原始姿态。开启控制前必须先姿态校准，避免末端跳转。"
        }
        return "已校准：校准瞬间目标误差为 0，不跳变；移动手机即可实时发送末端姿态目标。"
    }

    private var statusHintColor: Color {
        if vm.imuSyncActive && !vm.teleopActive { return orange }
        if !vm.imuCalibrated { return orange }
        return teal
    }

    private func valueCard(_ title: String, _ value: Double, color: Color) -> some View {
        VStack(spacing: 1) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(muted)
            Text(String(format: "%+.1f°", value))
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background(Color(red: 0.96, green: 0.97, blue: 0.99))
        .cornerRadius(8)
    }
}

/// 3D 手机姿态线框：用四元数旋转矩阵变换手机长方体顶点并做等轴投影，
/// 同时绘制基座系 +X(红) / +Y(绿) / +Z(蓝) 参考轴。
struct AttitudeCubeView: View {
    let quat: [Double]

    var body: some View {
        Canvas { context, size in
            let c = CGPoint(x: size.width / 2.0, y: size.height / 2.0)
            let scale = min(size.width, size.height) * 0.29
            let m = QuatMath.rotationMatrix(quat)
            let ink = Color(red: 0.09, green: 0.13, blue: 0.20)
            let blue = Color(red: 0.15, green: 0.39, blue: 0.92)

            func tf(_ v: [Double]) -> [Double] {
                [
                    m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
                    m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
                    m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2]
                ]
            }

            func proj(_ v: [Double]) -> CGPoint {
                CGPoint(
                    x: c.x + CGFloat(v[1] * 0.95 + v[0] * 0.42) * scale,
                    y: c.y - CGFloat(v[2] * 0.95 - v[0] * 0.30 + v[1] * 0.12) * scale
                )
            }

            // 地面参考环
            let ringRect = CGRect(x: c.x - scale * 1.05, y: c.y + scale * 0.50,
                                  width: scale * 2.10, height: scale * 0.62)
            context.stroke(Path(ellipseIn: ringRect),
                           with: .color(Color(red: 0.80, green: 0.85, blue: 0.92).opacity(0.75)),
                           lineWidth: 1.0)

            // 基座系参考轴
            let origin = proj([0.0, 0.0, 0.0])
            let axes: [([Double], Color, String)] = [
                ([0.95, 0.0, 0.0], Color(red: 0.86, green: 0.22, blue: 0.22), "+X"),
                ([0.0, 0.95, 0.0], Color(red: 0.10, green: 0.62, blue: 0.30), "+Y"),
                ([0.0, 0.0, 0.95], Color(red: 0.15, green: 0.39, blue: 0.92), "+Z")
            ]
            for axis in axes {
                let end = proj(axis.0)
                var line = Path()
                line.move(to: origin)
                line.addLine(to: end)
                context.stroke(line, with: .color(axis.1),
                               style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
                let dot = Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5,
                                                 width: 5, height: 5))
                context.fill(dot, with: .color(axis.1))
                let labelPoint = CGPoint(x: end.x + (end.x >= origin.x ? 9 : -9),
                                         y: end.y - 9)
                context.draw(
                    Text(axis.2)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundColor(axis.1),
                    at: labelPoint,
                    anchor: .center
                )
            }

            // 手机长方体（校准时：宽沿 Y 横向、高沿 Z、厚度沿 X）
            let hx = 0.10, hy = 0.74, hz = 0.42
            let verts: [[Double]] = [
                [-hx, -hy, -hz], [hx, -hy, -hz], [hx, hy, -hz], [-hx, hy, -hz],
                [-hx, -hy, hz], [hx, -hy, hz], [hx, hy, hz], [-hx, hy, hz]
            ]
            let pv = verts.map { proj(tf($0)) }

            let faces: [[Int]] = [
                [0, 1, 2, 3], [4, 5, 6, 7],
                [0, 1, 5, 4], [1, 2, 6, 5],
                [2, 3, 7, 6], [3, 0, 4, 7]
            ]
            for (idx, face) in faces.enumerated() {
                var p = Path()
                p.move(to: pv[face[0]])
                p.addLine(to: pv[face[1]])
                p.addLine(to: pv[face[2]])
                p.addLine(to: pv[face[3]])
                p.closeSubpath()
                // 第 2 个面 [4,5,6,7] 为 +X 侧（屏幕正面）
                context.fill(p, with: .color(blue.opacity(idx == 1 ? 0.22 : 0.06)))
            }

            let edges: [(Int, Int)] = [
                (0, 1), (1, 2), (2, 3), (3, 0),
                (4, 5), (5, 6), (6, 7), (7, 4),
                (0, 4), (1, 5), (2, 6), (3, 7)
            ]
            for (a, b) in edges {
                var p = Path()
                p.move(to: pv[a])
                p.addLine(to: pv[b])
                context.stroke(p, with: .color(ink.opacity(0.74)), lineWidth: 1.6)
            }
        }
    }
}