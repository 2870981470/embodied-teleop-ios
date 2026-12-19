import Foundation
import SwiftUI

/// 独立 IMU 姿态控制窗口：
/// - 左侧实时 3D 可视化手机姿态（相对校准基准；未校准时为手机原始姿态）；
/// - 右侧显示 Roll / Pitch / Yaw、当前 q_target 目标姿态、姿态校准与“实时姿态控制”开关；
/// - 开启后复用主 30Hz 定时器发送 ori_mode=imu + q_target；返回主控页自动关闭。
struct ImuAttitudePage: View {
    @ObservedObject var vm: TeleopViewModel
    @ObservedObject var visual: ImuVisualState

    @GestureState private var pressing = false
    @State private var settings = false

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
                    Picker("跟随模式", selection: Binding(
                        get: { vm.spatialEnabled },
                        set: { vm.setSpatial($0) })) {
                        Text("仅旋转").tag(false)
                        Text("6D 平移＋旋转").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .disabled(vm.imuSyncActive || vm.calibBusy)
                    Text(vm.imuSyncActive && vm.spatialEnabled ? vm.translationReadout :
                            (vm.spatialEnabled ? vm.trackingStatus + (vm.pivot == nil ? " · 未补偿" : " · 已补偿") + "\n" + vm.feedbackText : "XYZ 平移未启用"))
                        .monospacedDigit()
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(vm.spatialEnabled ? teal : orange)
                    AttitudeCubeView(quat: visual.quat)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text(vm.settling ? "稳住手机…" : (vm.followPaused ? "点按离合接管" : (vm.clutch ? "保持中 · 松开接管" : "按住离合")))
                        .font(.system(size: 14, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundColor(.white)
                        .background(vm.clutch ? orange : ink)
                        .cornerRadius(10)
                        .opacity(vm.imuSyncActive ? 1 : 0.4)
                        .gesture(DragGesture(minimumDistance: 0)
                            .updating($pressing) { _, state, _ in state = true })
                        .onChange(of: pressing) { vm.setClutch($0) }
                        .onDisappear { vm.setClutch(false) }
                }
                .padding(6)
                .frame(width: cubeW)
                .background(Color.white)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(cardStroke, lineWidth: 1))
                .cornerRadius(12)

                // MARK: 右侧读数与控制
                VStack(alignment: .leading, spacing: compact ? 4 : 6) {
                    HStack(spacing: 6) {
                        Button("调参 / 记录") { settings = true }
                            .disabled(vm.imuSyncActive)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(ink)
                        Text(vm.imuSyncActive ? (vm.spatialEnabled ? ("6D " + vm.followGear.rawValue) : "仅旋转中") : "跟随关闭")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(vm.imuSyncActive ? teal : muted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(vm.imuSyncActive
                                        ? Color(red: 0.90, green: 0.97, blue: 0.94)
                                        : Color(red: 0.95, green: 0.96, blue: 0.98))
                            .cornerRadius(7)
                        Spacer(minLength: 2)
                        Text(vm.diagnostics)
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
                            Text(vm.imuSyncActive ? "请先停止跟随" : (vm.calibBusy ? "校准中…" : (vm.imuCalibrated ? "重新校准姿态" : "姿态校准")))
                                .font(.system(size: 12, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(Color(red: 1.0, green: 0.96, blue: 0.90))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(Color(red: 0.99, green: 0.73, blue: 0.45), lineWidth: 1).allowsHitTesting(false))
                        .foregroundColor(Color(red: 0.60, green: 0.20, blue: 0.07))
                        .cornerRadius(10)
                        .disabled(vm.imuSyncActive || vm.calibBusy)
                        .opacity(vm.imuSyncActive || vm.calibBusy ? 0.55 : 1.0)

                        Button(action: { vm.toggleImuSync() }) {
                            Text(vm.imuSyncActive ? "停止跟随" : (vm.spatialEnabled ? "开始六自由度跟随" : "开启仅旋转跟随"))
                                .font(.system(size: 12, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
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

                    Button(action: vm.tapGripper) {
                        HStack {
                            Text(vm.gripperButtonTitle).bold()
                            Text(vm.connected ? vm.gripperStatusText : "未连接").font(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(vm.gripperNextAction == "open" ? blue : teal)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                    }
                    .buttonStyle(.plain)
                    .disabled(!vm.canOperateGripper)
                    .opacity(vm.canOperateGripper ? 1 : 0.5)
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                Form {
                    if vm.spatialEnabled { pivotSection }
                    Section("跟随模式") {
                        Picker("模式", selection: $vm.followGear) {
                            ForEach(ManualGear.allCases, id: \.self) { gear in
                                Text(gear.rawValue).tag(gear)
                            }
                        }.pickerStyle(.segmented)
                        if vm.followGear == .smart {
                            Toggle("按速度调节增益", isOn: $vm.adaptiveGain)
                            Toggle("抑制平移和旋转串扰", isOn: $vm.intentAssist)
                            Toggle("短时延迟补偿（最多 25 ms）", isOn: $vm.latencyAssist)
                            Text("智能增益在下方倍率基础上变化。固定 1∶1 示教请选择标准档，并将两项倍率设为 ×1。").font(.caption)
                        } else if vm.followGear == .fine {
                            Text("精细档将下方两项倍率再乘以 0.4。").font(.caption)
                        }
                    }.disabled(vm.imuSyncActive)
                    Section("平移 · 锁定后该轴不发送速度") {
                        Picker("平移比例", selection: $vm.translationGain) {
                            Text("平移 ×0.25").tag(0.25)
                            Text("×0.5").tag(0.5)
                            Text("×1").tag(1.0)
                        }.pickerStyle(.segmented).disabled(!vm.spatialEnabled)
                        axisLocks($vm.translationLocks)
                    }.disabled(vm.imuSyncActive || !vm.spatialEnabled)
                    Section("旋转 · 锁定基座旋转向量分量") {
                        Picker("灵敏度", selection: $vm.gain) {
                            Text("精细 ×0.35").tag(0.35)
                            Text("标准 ×1").tag(1.0)
                            Text("快速 ×1.3").tag(1.3)
                        }.pickerStyle(.segmented)
                        axisLocks($vm.locks)
                    }.disabled(vm.imuSyncActive)
                    Section("本地采样 · 最多 6000 帧") {
                        Button(vm.recording ? "停止记录" : "开始新记录") { vm.toggleRecording() }
                        if let url = vm.recordURL { ShareLink("导出 IMU CSV", item: url) }
                        if let url = vm.actionRecordURL { ShareLink("导出动作 JSONL", item: url) }
                    }
                }
                .navigationTitle("姿态设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button(vm.pivotBusy ? "取消并关闭" : "完成") { settings = false } }
                .onDisappear { if vm.pivotBusy { vm.cancelPivotFit() } }
            }
        }
    }

    private var pivotSection: some View {
        Section("手腕旋转中心 · 仅本次 6D 模式有效") {
            if vm.pivotBusy {
                Text(vm.pivotPrompt).bold()
                ProgressView(value: Double(8 - vm.pivotSeconds), total: 8)
                Button("取消标定 · 剩余 \(vm.pivotSeconds) 秒") { vm.cancelPivotFit() }
            } else {
                if !vm.pivotPrompt.isEmpty { Text(vm.pivotPrompt).bold() }
                if vm.canSetPivot {
                    Text("手腕支稳，保持握姿。按提示左右转动、上下俯仰，不要平移手机。换手或换握姿后请重标。")
                        .font(.caption)
                    Button(vm.pivot == nil ? "开始标定 · 8 秒" : "重新标定 · 8 秒") { vm.startPivotFit() }
                    if vm.pivot != nil {
                        HStack {
                            Text(vm.pivotPreview).monospacedDigit()
                            Spacer()
                            Button("预览归零") { vm.resetPivotPreview() }
                        }
                        Button("关闭补偿", role: .destructive) { vm.clearPivot() }
                    }
                } else {
                    Text("结束遥操作并等待夹爪和姿态校准完成后可标定。")
                }
            }
        }
    }

    private func axisLocks(_ mask: Binding<Int>) -> some View {
        HStack {
            ForEach(0..<3, id: \.self) { i in
                let bit = 1 << i
                Button {
                    mask.wrappedValue ^= bit
                } label: {
                    Label(["X", "Y", "Z"][i], systemImage: mask.wrappedValue & bit == 0 ? "lock.open" : "lock.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(mask.wrappedValue & bit == 0 ? muted : orange)
            }
        }
    }

    private var statusHint: String {
        if vm.calibBusy { return vm.calibrationHint }
        if !vm.connected { return "相机定位与 PC 连接独立，请先在顶栏连接 PC 服务" }
        if !vm.imuAvailable { return "IMU 不可用，请检查运动权限" }
        if vm.followPaused { return vm.settling ? "正在等待静止和新回读" : vm.lastError }
        if let issue = vm.spatialBlock { return issue }
        if !vm.lastError.isEmpty { return vm.lastError }
        if vm.spatialEnabled {
            if vm.clutch { return "平移和旋转已暂停 · 松开后稳住手机，等待重新接管" }
            if vm.translationLocks == 7 { return "XYZ 已全部锁定，请在调参中解锁平移轴" }
            if vm.imuCalibrated && !vm.imuSyncActive { return "位置和姿态已就绪 · 点「开始六自由度跟随」" }
            if !vm.imuSyncActive { return "按姿态校准后稳住手机 · 相机定位可在校准后完成" }
            return String(format: "误差 %.1f mm · 末端 XYZ  %.0f  %.0f  %.0f mm",
                          vm.trackingErrorMM, vm.eePosBase[0] * 1000, vm.eePosBase[1] * 1000, vm.eePosBase[2] * 1000)
        }
        if vm.clutch { return "保持上一帧目标，可操作夹爪。松开时请稳住手机。" }
        if vm.imuSyncActive && !vm.teleopActive {
            return "实时姿态控制已开启，但遥操作尚未开始：请点顶栏「开始遥操作」后才会发送控制命令。"
        }
        if !vm.imuCalibrated {
            return "未校准：当前显示手机原始姿态。开启控制前必须先姿态校准，避免末端跳转。"
        }
        return "已校准 · 按住离合可调整握姿，关闭同步后需重新校准。"
    }

    private var statusHintColor: Color {
        if !vm.lastError.isEmpty || (vm.imuSyncActive && !vm.teleopActive) { return orange }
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