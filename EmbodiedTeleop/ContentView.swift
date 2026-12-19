import SwiftUI

struct ContentView: View {
    @StateObject private var vm = TeleopViewModel()
    @Environment(\.scenePhase) private var scenePhase

    private let bg = Color(red: 0.96, green: 0.97, blue: 0.98)
    private let ink = Color(red: 0.09, green: 0.13, blue: 0.20)
    private let muted = Color(red: 0.36, green: 0.40, blue: 0.47)
    private let cardStroke = Color(red: 0.85, green: 0.88, blue: 0.93)
    private let blue = Color(red: 0.15, green: 0.39, blue: 0.92)
    private let orange = Color(red: 0.71, green: 0.33, blue: 0.04)
    private let teal = Color(red: 0.06, green: 0.47, blue: 0.43)

    var body: some View {
        GeometryReader { geo in
            ZStack {
                bg.ignoresSafeArea()
                if geo.size.width > geo.size.height {
                    landscapeLayout(size: geo.size)
                } else {
                    portraitLayout(width: geo.size.width)
                }
            }
        }
        .onChange(of: scenePhase) { newPhase in
            vm.handleScenePhase(newPhase)
        }
        .preferredColorScheme(.light)
        .statusBarHidden(true)
    }

    // MARK: - 竖屏兼容布局

    private func portraitLayout(width: CGFloat) -> some View {
        VStack(spacing: 8) {
            topBar
            statusCard
            Spacer(minLength: 2)
            controlArea(width: width)
            Spacer(minLength: 2)
            footer
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - 横屏主布局

    private func landscapeLayout(size: CGSize) -> some View {
        let pad = min(min(max(size.height * 0.62, 150), size.width * 0.27), 280)
        let attDia = min(min(max(size.height * 0.46, 112), size.width * 0.20), 190)
        let stickW = min(max(size.width * 0.095, 68), 104)
        let hintW = min(max(size.width * 0.145, 92), 150)
        let gripW = min(max(size.width * 0.095, 72), 104)

        return VStack(spacing: 8) {
            landscapeHeader

            HStack(alignment: .center, spacing: 10) {
                JoystickPad(
                    title: "平移 · 六扇区左盘",
                    accent: blue,
                    diameter: pad,
                    showHex: true,
                    onBegan: {},
                    onChanged: { dx, dy in
                        vm.leftChanged(dx: dx, dyUp: dy)
                    },
                    onEnded: {
                        vm.leftEnded()
                    }
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text(leftHint)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(muted)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(vLinText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(ink.opacity(0.78))
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("左盘实时决定右补轴方向\n姿态摇杆与平移独立")
                        .font(.system(size: 10.5))
                        .foregroundColor(muted.opacity(0.9))
                        .lineLimit(2)
                }
                .frame(width: hintW, alignment: .leading)

                Spacer(minLength: 0)

                JoystickPad(
                    title: "姿态 · Yaw / Pitch",
                    accent: orange,
                    diameter: attDia,
                    showHex: false,
                    showAttitudeLabels: true,
                    onBegan: nil,
                    onChanged: { dx, dy in
                        vm.attitudeChanged(dx: dx, dyUp: dy)
                    },
                    onEnded: {
                        vm.attitudeEnded()
                    }
                )

                VerticalStickPad(
                    title: "补轴 \(vm.rightAxisTitle)",
                    accent: teal,
                    width: stickW,
                    height: attDia,
                    onBegan: {
                        vm.rightBegan()
                    },
                    onChanged: { v in
                        vm.rightChanged(v)
                    },
                    onEnded: {
                        vm.rightEnded()
                    }
                )

                VStack(spacing: 6) {
                    Button(vm.gripperButtonTitle) {
                        vm.tapGripper()
                    }
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: gripW, height: 56)
                    .background(gripperButtonColor)
                    .foregroundColor(Color.white)
                    .cornerRadius(12)
                    .disabled(!vm.canOperateGripper)
                    .opacity(vm.canOperateGripper || vm.gripperBusy ? 1.0 : 0.55)

                    Text(gripperHint)
                        .font(.system(size: 10.5))
                        .foregroundColor(muted)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.65)
                        .frame(width: gripW)
                }
            }

            footer
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var landscapeHeader: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text("具身遥操作")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(ink)
                    .fixedSize()
                badge("链路", vm.connectionText, color: vm.connected ? .green : muted)
                badge("机械臂", vm.fsm, color: fsmColor)
                badge("遥操作", vm.teleopText, color: vm.teleopActive ? .green : muted)
                Spacer(minLength: 2)
                TextField("电脑 IP", text: $vm.host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.numbersAndPunctuation)
                    .font(.system(size: 12.5, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .background(Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(cardStroke, lineWidth: 1))
                    .frame(width: 112)
                    .disabled(vm.connected || vm.teleopActive)
                TextField("端口", text: $vm.port)
                    .keyboardType(.numberPad)
                    .font(.system(size: 12.5, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 6)
                    .background(Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(cardStroke, lineWidth: 1))
                    .frame(width: 44)
                    .disabled(vm.connected || vm.teleopActive)
                Button(vm.connected ? "断开" : "连接") {
                    if vm.connected {
                        vm.disconnect()
                    } else {
                        vm.connect()
                    }
                }
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(vm.connected ? Color(red: 0.88, green: 0.90, blue: 0.93) : blue)
                .foregroundColor(vm.connected ? ink : Color.white)
                .cornerRadius(8)
            }
            HStack(spacing: 8) {
                Text("末端 ee_pos (m): \(eeText)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !vm.lastError.isEmpty {
                    Text(vm.lastError)
                        .font(.system(size: 11))
                        .foregroundColor(Color(red: 0.71, green: 0.25, blue: 0.05))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 4)
                Button(vm.teleopActive ? "结束遥操作" : "开始遥操作") {
                    vm.toggleTeleop()
                }
                .font(.system(size: 13, weight: .bold))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(vm.teleopActive ? Color(red: 0.86, green: 0.15, blue: 0.15) : teal)
                .foregroundColor(Color.white)
                .cornerRadius(9)
                .disabled(!vm.connected)
                .opacity(vm.connected ? 1.0 : 0.5)
            }
        }
    }

    // MARK: - 顶栏：连接地址

    private var topBar: some View {
        HStack(spacing: 6) {
            Text("具身遥操作")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(ink)
                .fixedSize()
            Spacer(minLength: 2)
            TextField("电脑 IP", text: $vm.host)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.numbersAndPunctuation)
                .font(.system(size: 13, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(Color.white)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(cardStroke, lineWidth: 1))
                .frame(width: 122)
                .disabled(vm.connected || vm.teleopActive)
            TextField("端口", text: $vm.port)
                .keyboardType(.numberPad)
                .font(.system(size: 13, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 7)
                .background(Color.white)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(cardStroke, lineWidth: 1))
                .frame(width: 52)
                .disabled(vm.connected || vm.teleopActive)
            Button(vm.connected ? "断开" : "连接") {
                if vm.connected {
                    vm.disconnect()
                } else {
                    vm.connect()
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(vm.connected ? Color(red: 0.88, green: 0.90, blue: 0.93) : blue)
            .foregroundColor(vm.connected ? ink : Color.white)
            .cornerRadius(8)
        }
    }

    // MARK: - 状态卡片

    private var fsmColor: Color {
        vm.fsm == "ENABLED" ? .green : (vm.fsm == "RUNNING" ? .orange : muted)
    }

    private var statusCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                badge("链路", vm.connectionText, color: vm.connected ? .green : muted)
                badge("机械臂", vm.fsm, color: fsmColor)
                badge("遥操作", vm.teleopText, color: vm.teleopActive ? .green : muted)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("末端 ee_pos (m)")
                        .font(.system(size: 11))
                        .foregroundColor(muted)
                    Text(eeText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                Button(vm.teleopActive ? "结束遥操作" : "开始遥操作") {
                    vm.toggleTeleop()
                }
                .font(.system(size: 14, weight: .bold))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(vm.teleopActive ? Color(red: 0.86, green: 0.15, blue: 0.15) : teal)
                .foregroundColor(Color.white)
                .cornerRadius(10)
                .disabled(!vm.connected)
                .opacity(vm.connected ? 1.0 : 0.5)
            }
            if !vm.lastError.isEmpty {
                Text(vm.lastError)
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 0.71, green: 0.25, blue: 0.05))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(Color.white)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(cardStroke, lineWidth: 1))
        .cornerRadius(12)
    }

    private func badge(_ title: String, _ value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text("\(title): \(value)")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Color(red: 0.96, green: 0.97, blue: 0.99))
        .cornerRadius(8)
    }

    // MARK: - 控制区（竖屏）

    private func controlArea(width: CGFloat) -> some View {
        let pad = min(max(width * 0.47, 150), 225)
        let rightW = min(max(width * 0.34, 110), 150)
        let attDia = min(rightW, 108)

        return HStack(alignment: .center, spacing: 8) {
            VStack(spacing: 6) {
                JoystickPad(
                    title: "平移 · 六扇区左盘",
                    accent: blue,
                    diameter: pad,
                    showHex: true,
                    onBegan: {},
                    onChanged: { dx, dy in
                        vm.leftChanged(dx: dx, dyUp: dy)
                    },
                    onEnded: {
                        vm.leftEnded()
                    }
                )
                Text(leftHint)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(muted)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .frame(width: pad)
                Text(vLinText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(ink.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: pad)
            }

            Spacer(minLength: 0)

            VStack(spacing: 8) {
                JoystickPad(
                    title: "姿态 · Yaw / Pitch",
                    accent: orange,
                    diameter: attDia,
                    showHex: false,
                    showAttitudeLabels: true,
                    onBegan: nil,
                    onChanged: { dx, dy in
                        vm.attitudeChanged(dx: dx, dyUp: dy)
                    },
                    onEnded: {
                        vm.attitudeEnded()
                    }
                )

                VerticalStickPad(
                    title: "补轴 \(vm.rightAxisTitle)",
                    accent: teal,
                    width: rightW,
                    height: 108,
                    onBegan: {
                        vm.rightBegan()
                    },
                    onChanged: { v in
                        vm.rightChanged(v)
                    },
                    onEnded: {
                        vm.rightEnded()
                    }
                )

                Button(vm.gripperButtonTitle) {
                    vm.tapGripper()
                }
                .font(.system(size: 15, weight: .bold))
                .frame(width: rightW, height: 52)
                .background(gripperButtonColor)
                .foregroundColor(Color.white)
                .cornerRadius(12)
                .disabled(!vm.canOperateGripper)
                .opacity(vm.canOperateGripper || vm.gripperBusy ? 1.0 : 0.55)

                Text(gripperHint)
                    .font(.system(size: 10.5))
                    .foregroundColor(muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: rightW)
            }
        }
    }

    // MARK: - 文案

    private var eeText: String {
        let x = vm.eePos.count > 0 ? vm.eePos[0] : 0.0
        let y = vm.eePos.count > 1 ? vm.eePos[1] : 0.0
        let z = vm.eePos.count > 2 ? vm.eePos[2] : 0.0
        return String(format: "x %.3f  y %.3f  z %.3f", x, y, z)
    }

    private var leftHint: String {
        if vm.leftOutput.magnitude <= 0.0 || vm.leftOutput.sector < 0 {
            if vm.leftTouching {
                return "中位死区：v = 0"
            }
            let axis = TeleopAxes.axisName(vm.rightLockedAxis)
            return "松手 / 死区 12%\n右补轴：±\(axis)"
        }
        let sector = vm.leftOutput.sector
        let a = TeleopAxes.clockwise[sector].label
        let b = TeleopAxes.clockwise[(sector + 1) % 6].label
        let miss = TeleopAxes.axisName(vm.leftOutput.missingAxis)
        let pct = Int((vm.leftOutput.magnitude * 100.0).rounded())
        return "扇区 \(sector)：\(a) ↔ \(b) · 缺 \(miss) 轴\nu_L = \(pct)%"
    }

    private var vLinText: String {
        let v = vm.vLinNorm
        return String(format: "v = (%.2f, %.2f, %.2f)  W=%.2f k=%.2f",
                      v.count > 0 ? v[0] : 0.0,
                      v.count > 1 ? v[1] : 0.0,
                      v.count > 2 ? v[2] : 0.0,
                      vm.combined.rawW, vm.combined.scaleK)
    }

    private var gripperHint: String {
        let pct = Int((vm.gripperValue * 100.0).rounded())
        return "当前：\(vm.gripperStatusText) · 开度 \(pct)%"
    }

    private var gripperButtonColor: Color {
        if vm.gripperBusy {
            return Color(red: 0.85, green: 0.60, blue: 0.10)
        }
        guard vm.canOperateGripper else {
            return Color(red: 0.62, green: 0.66, blue: 0.72)
        }
        return vm.gripperNextAction == "open" ? blue : ink
    }

    private var footer: some View {
        Text("死区 12% · 30Hz 上行 · 联合归一 ‖v‖ ≤ 1 · 松手 / 后台 / 断线自动归零")
            .font(.system(size: 10.5))
            .foregroundColor(muted)
            .multilineTextAlignment(.center)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

extension TeleopViewModel {
    var rightAxisTitle: String {
        let dim = min(max(rightLockedAxis, 0), 2)
        return "±\(TeleopAxes.axisName(dim))"
    }
}