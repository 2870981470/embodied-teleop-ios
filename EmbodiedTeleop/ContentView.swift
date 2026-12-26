import SwiftUI

private enum TeleopPage {
    case control
    case imu
}

struct ContentView: View {
    @StateObject private var vm = TeleopViewModel()
    @StateObject private var layout = LayoutStore()
    @Environment(\.scenePhase) private var scenePhase
    @State private var dragOrigins: [LayoutItem: CGSize] = [:]
    @State private var speedPanel = false
    @State private var jogPanel = false
    @State private var page: TeleopPage = .control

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
                landscapeRoot(size: geo.size)
            }
        }
        .onChange(of: scenePhase) { newPhase in
            vm.handleScenePhase(newPhase)
        }
        .sheet(isPresented: $speedPanel) { SpeedPanel(vm: vm) }
        .sheet(isPresented: $jogPanel) { JogPanel(vm: vm) }
        .preferredColorScheme(.light)
        .statusBarHidden(true)
    }

    // MARK: - 横屏主布局

    private func landscapeRoot(size: CGSize) -> some View {
        VStack(spacing: 4) {
            landscapeHeader
            if page == .control {
                GeometryReader { canvas in
                    controlCanvas(size: canvas.size)
                }
            } else {
                ImuAttitudePage(vm: vm, visual: vm.imuVisual)
            }
            footer
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }

    private var landscapeHeader: some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Text("具身遥操作")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(ink)
                    .fixedSize()
                Button(page == .control ? "IMU姿态" : "返回主控") {
                    switchPage()
                }
                .font(.system(size: 10.5, weight: .bold))
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(page == .control
                            ? Color(red: 0.91, green: 0.94, blue: 1.0)
                            : Color.white)
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(page == .control ? blue.opacity(0.45) : cardStroke, lineWidth: 1))
                .foregroundColor(blue)
                .cornerRadius(8)
                .fixedSize()
                badge("链路", vm.connectionText, color: vm.connected ? .green : muted)
                badge("机械臂", vm.fsm, color: fsmColor)
                badge("遥操作", vm.teleopText, color: vm.teleopActive ? .green : muted)
                Spacer(minLength: 2)
                if vm.teleopActive {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(vm.lastError.isEmpty ? (vm.actionPreview.isEmpty ? vm.shiftReadout : vm.actionPreview) : vm.lastError)
                            .foregroundColor(vm.lastError.isEmpty ? ink : orange)
                        if !vm.metrics.isEmpty { Text(vm.metrics).foregroundColor(muted) }
                    }.font(.system(size: 10, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.62)
                } else {
                    TextField("电脑 IP", text: $vm.host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.numbersAndPunctuation)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .background(Color.white)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(cardStroke, lineWidth: 1))
                        .frame(width: 106)
                        .disabled(vm.connected || vm.teleopActive)
                    TextField("端口", text: $vm.port)
                        .keyboardType(.numberPad)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 5)
                        .background(Color.white)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(cardStroke, lineWidth: 1))
                        .frame(width: 42)
                        .disabled(vm.connected || vm.teleopActive)
                }
                Button(vm.connected ? "断开" : "连接") {
                    if vm.connected {
                        vm.disconnect()
                    } else {
                        vm.connect()
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(vm.connected ? Color(red: 0.88, green: 0.90, blue: 0.93) : blue)
                .foregroundColor(vm.connected ? ink : Color.white)
                .cornerRadius(8)
            }

            HStack(spacing: 5) {
                Text("末端基座坐标 (m): \(eeBaseText)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .layoutPriority(1)
                Text(!vm.teleopActive && !vm.lastError.isEmpty ? vm.lastError : vm.imuStatusText)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(imuStatusColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .layoutPriority(1)
                Spacer(minLength: 1)
                Button(vm.imuSendEnabled ? "IMU发送:开" : "IMU发送") {
                    vm.toggleImuSend()
                }
                .font(.system(size: 10.5, weight: .bold))
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(vm.imuSendEnabled ? Color(red: 0.93, green: 0.97, blue: 0.94) : Color.white)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(cardStroke, lineWidth: 1))
                .foregroundColor(vm.imuSendEnabled ? teal : ink)
                .cornerRadius(8)

                if page == .control {
                    Button(layout.editing ? "完成布局" : "编辑布局") {
                        toggleLayoutEditing()
                    }
                    .font(.system(size: 10.5, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .background(layout.editing ? Color(red: 0.90, green: 0.94, blue: 1.0) : Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(cardStroke, lineWidth: 1))
                    .foregroundColor(blue)
                    .cornerRadius(8)
                }

                Button(vm.teleopActive ? "结束遥操作" : "开始遥操作") {
                    vm.toggleTeleop()
                }
                .font(.system(size: 11.5, weight: .bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(vm.teleopActive ? Color(red: 0.86, green: 0.15, blue: 0.15) : teal)
                .foregroundColor(Color.white)
                .cornerRadius(8)
                .disabled(!vm.connected)
                .opacity(vm.connected ? 1.0 : 0.5)
            }
        }
    }

    private func toggleLayoutEditing() {
        if layout.editing {
            layout.editing = false
            vm.clearAllInputs()
        } else {
            vm.clearAllInputs()
            layout.editing = true
        }
    }

    private func switchPage() {
        vm.clearAllInputs()
        if page == .control {
            layout.editing = false
            page = .imu
        } else {
            vm.stopImuSyncForPageSwitch()
            page = .control
        }
    }

    // MARK: - 控制画布（支持拖动位置与缩放控件）

    private func controlCanvas(size: CGSize) -> some View {
        let pad = min(max(size.height - 26, 150), size.width * 0.30, 280)
        let attDia = min(max(size.height * 0.42, 88), 138)
        let stickW = min(max(size.width * 0.085, 64), 92)
        let stickH = min(max(attDia, 92), 138)
        let gripW = min(max(size.width * 0.095, 78), 104)
        let sliderW = min(max(size.width * 0.175, 120), 160)
        let hintW = min(max(size.width * 0.12, 94), 124)

        let padCenter = CGPoint(x: pad / 2.0 + max(8.0, size.width * 0.012), y: size.height / 2.0)
        let hintLeft = pad + max(18.0, size.width * 0.022)
        let attCenter = CGPoint(x: size.width * 0.60, y: size.height / 2.0)
        let stickCenter = CGPoint(x: size.width * 0.775, y: size.height / 2.0)
        let gripCenter = CGPoint(x: size.width * 0.895, y: size.height / 2.0)

        return ZStack {
            // 固定提示列
            VStack(alignment: .leading, spacing: 5) {
                Text(leftHint)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(muted)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
                Text(vLinText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(ink.opacity(0.78))
                    .lineLimit(2)
                    .minimumScaleFactor(0.65)
                    .fixedSize(horizontal: false, vertical: true)
                Menu {
                    Picker("手动档位", selection: Binding(
                        get: { vm.manualGear },
                        set: { vm.setManualGear($0) })) {
                        ForEach(ManualGear.allCases, id: \.self) { gear in
                            Text(gear.rawValue).tag(gear)
                        }
                    }
                    Toggle("锁定位置", isOn: $vm.freezeTranslation)
                    Toggle("锁定姿态", isOn: $vm.freezeRotation)
                    Picker("摇杆灵敏度", selection: $vm.sensitivity) {
                        Text("50%").tag(0.5)
                        Text("75%").tag(0.75)
                        Text("100%").tag(1.0)
                    }
                } label: {
                    Text(vm.manualGear.rawValue + "档 ▾")
                        .font(.system(size: 12, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(vm.manualGear == .fast ? orange : (vm.manualGear == .fine ? teal : blue))
                        .foregroundColor(.white)
                        .cornerRadius(9)
                }
                .disabled(vm.manualTouching || layout.editing)
                .accessibilityHint("松开所有摇杆后切换手动速度")
            }
            .frame(width: hintW, alignment: .leading)
            .position(x: hintLeft + hintW / 2.0, y: size.height / 2.0)

            editableBlock(item: .leftPad, defaultCenter: padCenter, canvas: size) {
                JoystickPad(
                    title: "平移 · X / Y 平面",
                    accent: blue,
                    diameter: pad,
                    showPlanarLabels: true,
                    onBegan: {},
                    onChanged: { dx, dy in
                        vm.leftChanged(dx: dx, dyUp: dy)
                    },
                    onEnded: {
                        vm.leftEnded()
                    }
                )
            }

            editableBlock(item: .attitude, defaultCenter: attCenter, canvas: size) {
                VStack(spacing: 3) {
                    JoystickPad(
                        title: "姿态 · Yaw / Pitch",
                        accent: orange,
                        diameter: attDia,
                        showAttitudeLabels: true,
                        isEnabled: !vm.imuSyncActive,
                        onBegan: nil,
                        onChanged: { dx, dy in
                            vm.attitudeChanged(dx: dx, dyUp: dy)
                        },
                        onEnded: {
                            vm.attitudeEnded()
                        }
                    )
                    CenteredSlider(
                        width: sliderW,
                        accent: orange,
                        isEnabled: vm.rollEnabled,
                        onChanged: { value in
                            vm.rollChanged(value)
                        },
                        onEnded: {
                            vm.rollEnded()
                        }
                    )
                }
            }

            editableBlock(item: .rightStick, defaultCenter: stickCenter, canvas: size) {
                VerticalStickPad(
                    title: "补轴 ±Z",
                    accent: teal,
                    width: stickW,
                    height: stickH,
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
            }

            editableBlock(item: .gripper, defaultCenter: gripCenter, canvas: size) {
                VStack(spacing: 4) {
                    Button(vm.gripperButtonTitle) {
                        vm.tapGripper()
                    }
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: gripW, height: 54)
                    .background(gripperButtonColor)
                    .foregroundColor(Color.white)
                    .cornerRadius(12)
                    .disabled(!vm.canOperateGripper)
                    .opacity(vm.canOperateGripper || vm.gripperBusy ? 1.0 : 0.55)

                    Text(gripperHint)
                        .font(.system(size: 10))
                        .foregroundColor(muted)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.65)
                        .frame(width: gripW)
                }
            }

            if layout.editing {
                layoutEditBar
            }
        }
    }

    @ViewBuilder
    private func editableBlock<Content: View>(
        item: LayoutItem,
        defaultCenter: CGPoint,
        canvas: CGSize,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let off = layout.offset(for: item, canvas: canvas)
        let sc = layout.scale(for: item)
        ZStack {
            content()
                .id(vm.teleopActive)
                .id(layout.editing)
                .allowsHitTesting(!layout.editing)
            if layout.editing {
                RoundedRectangle(cornerRadius: 16)
                    .stroke(layout.selected == item ? blue : orange,
                            style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .background(Color.white.opacity(0.02))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        layout.selected = item
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { value in
                                layout.selected = item
                                if dragOrigins[item] == nil {
                                    dragOrigins[item] = layout.offset(for: item, canvas: canvas)
                                }
                                let base = dragOrigins[item] ?? .zero
                                layout.setOffset(
                                    item: item,
                                    offset: CGSize(width: base.width + value.translation.width,
                                                   height: base.height + value.translation.height),
                                    canvas: canvas
                                )
                            }
                            .onEnded { _ in
                                dragOrigins[item] = nil
                            }
                    )
            }
        }
        .scaleEffect(sc)
        .position(x: defaultCenter.x + off.width, y: defaultCenter.y + off.height)
    }

    private var layoutEditBar: some View {
        VStack {
            Spacer()
            HStack(spacing: 7) {
                Text("布局编辑：\(layout.selected.title)")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(ink)
                    .lineLimit(1)
                Button("−") {
                    layout.adjustScale(item: layout.selected, delta: -0.05)
                }
                .buttonStyle(EditMiniButtonStyle())
                Text("\(Int((layout.scale(for: layout.selected) * 100.0).rounded()))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(ink)
                    .frame(minWidth: 36)
                Button("+") {
                    layout.adjustScale(item: layout.selected, delta: 0.05)
                }
                .buttonStyle(EditMiniButtonStyle())
                Text("拖动控件移动位置")
                    .font(.system(size: 10))
                    .foregroundColor(muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Button("恢复默认") {
                    layout.reset()
                }
                .buttonStyle(EditMiniButtonStyle())
                Button("完成") {
                    toggleLayoutEditing()
                }
                .buttonStyle(EditMiniButtonStyle())
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.96))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(cardStroke, lineWidth: 1))
            .cornerRadius(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 2)
    }

    // MARK: - 顶栏状态与辅助

    private var fsmColor: Color {
        vm.fsm == "ENABLED" ? .green : (vm.fsm == "RUNNING" ? .orange : muted)
    }

    private var imuStatusColor: Color {
        if vm.imuSyncActive { return teal }
        if vm.imuCalibrated { return Color(red: 0.20, green: 0.45, blue: 0.25) }
        return Color(red: 0.71, green: 0.33, blue: 0.04)
    }

    private func badge(_ title: String, _ value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text("\(title): \(value)")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color(red: 0.96, green: 0.97, blue: 0.99))
        .cornerRadius(8)
    }

    // MARK: - 文案

    private var eeBaseText: String {
        guard vm.hasEeBase else { return "x --  y --  z --" }
        let x = vm.eePosBase.count > 0 ? vm.eePosBase[0] : 0.0
        let y = vm.eePosBase.count > 1 ? vm.eePosBase[1] : 0.0
        let z = vm.eePosBase.count > 2 ? vm.eePosBase[2] : 0.0
        return String(format: "x %.3f  y %.3f  z %.3f", x, y, z)
    }

    private var leftHint: String {
        if vm.leftOutput.magnitude <= 0.0 {
            if vm.leftTouching {
                return "XY 中位死区"
            }
            return "XY 平面组合\n松手 / 死区 12%"
        }
        let deg = Int(vm.leftOutput.angleDeg.rounded())
        let pct = Int((vm.leftOutput.magnitude * 100.0).rounded())
        return "XY 平面 · 角度 \(deg)°\n推杆 \(pct)%"
    }

    private var vLinText: String {
        let linear = QuatMath.norm(vm.scaledLinear) * 100
        let angular = QuatMath.norm(vm.scaledAngular) * 100
        return String(format: "平移 %.1f%%\n旋转 %.1f%%", linear, angular)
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
        HStack(spacing: 8) {
            Menu {
                Picker("触觉反馈", selection: $vm.hapticLevel) {
                    ForEach(HapticLevel.allCases, id: \.self) { level in
                        Text(level.rawValue).tag(level)
                    }
                }
            } label: {
                Text("震感 ▾")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 6)
                    .frame(minHeight: 26)
                    .background(blue.opacity(0.08))
                    .cornerRadius(6)
            }
            .disabled(vm.manualTouching || vm.imuSyncActive)
            Menu {
                Picker("动作输出", selection: Binding(get: { vm.actionMode }, set: { vm.chooseAction($0) })) {
                    ForEach(ActionMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            } label: {
                Text(vm.actionMode.title + " ▾")
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 6)
                    .frame(minHeight: 26)
                    .background(teal.opacity(0.1))
                    .cornerRadius(6)
            }
            .disabled(!vm.canChangeAction)
            if page == .control {
                Button("微动") { jogPanel = true }
                    .font(.caption.bold()).disabled(vm.manualTouching || layout.editing)
                if vm.freezeTranslation || vm.freezeRotation {
                    Text((vm.freezeTranslation ? "锁位 " : "") + (vm.freezeRotation ? "锁姿" : ""))
                        .font(.caption2).foregroundColor(orange)
                }
            }
            Button("调速") { speedPanel = true }
                .font(.caption.bold())
                .disabled(vm.manualTouching || vm.imuSyncActive || layout.editing)
            LiveRuler(vm: vm, rotation: false)
                .disabled(layout.editing || (vm.imuSyncActive && !vm.spatialEnabled))
            LiveRuler(vm: vm, rotation: true)
                .disabled(layout.editing)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct EditMiniButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .bold))
            .foregroundColor(Color(red: 0.15, green: 0.39, blue: 0.92))
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(Color(red: 0.94, green: 0.96, blue: 1.0))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(red: 0.80, green: 0.85, blue: 0.94), lineWidth: 1))
            .cornerRadius(7)
            .opacity(configuration.isPressed ? 0.65 : 1.0)
    }
}
private struct JogPanel: View {
    @ObservedObject var vm: TeleopViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var distance = 1.0
    @State private var degrees = 1.0
    private let names = ["X", "Y", "Z", "Roll", "Pitch", "Yaw"]

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("基座系微动").bold()
                Spacer()
                Button("停止") { vm.cancelJog() }.tint(.red).buttonStyle(.borderedProminent)
                Button("完成") { vm.cancelJog(); dismiss() }
            }
            HStack {
                ForEach(0..<2, id: \.self) { group in
                    VStack {
                        Picker("步长", selection: group == 0 ? $distance : $degrees) {
                            ForEach([0.5, 1.0, 5.0], id: \.self) { value in
                                Text(String(format: "%g", value) + (group == 0 ? " mm" : "°")).tag(value)
                            }
                        }.pickerStyle(.segmented).disabled(vm.jogging)
                        ForEach(0..<3, id: \.self) { row in
                            let axis = group * 3 + row
                            HStack {
                                ForEach([-1.0, 1.0], id: \.self) { sign in
                                    JogKey(vm: vm, axis: axis, amount: sign * (group == 0 ? distance : degrees),
                                           title: names[axis] + (sign > 0 ? " ＋" : " −"))
                                }
                            }.disabled(group == 0 ? vm.freezeTranslation : vm.freezeRotation)
                        }
                    }
                }
            }.disabled(!vm.jogAvailable)
            Text(vm.lastError.isEmpty ? (vm.jogAvailable ? "轻点一步 · 长按连续 · 松开停止连续微动" : "请选绝对位姿或增量动作，开始遥操作并等待回读") : vm.lastError)
                .font(.caption).lineLimit(1).minimumScaleFactor(0.6)
        }.padding().onDisappear { vm.cancelJog() }
    }
}

private struct JogKey: View {
    @ObservedObject var vm: TeleopViewModel
    let axis: Int
    let amount: Double
    let title: String
    @GestureState private var touching = false
    @State private var continuous = false
    @State private var allowed = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 42)
            .foregroundColor(enabled ? .white : .secondary)
            .background(enabled ? (touching ? Color.orange : Color.blue) : Color.gray.opacity(0.16))
            .cornerRadius(8)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touching) { _, state, _ in state = true }
                .onChanged { value in
                    if hypot(value.translation.width, value.translation.height) > 24 {
                        allowed = false
                        if continuous { vm.cancelJog() }
                    }
                }
                .onEnded { _ in
                    if allowed && !continuous && enabled { vm.beginJog(axis: axis, amount: amount, repeating: false) }
                    allowed = false
                })
            .onChange(of: touching) { down in
                if down { allowed = enabled && !vm.jogging }
                else {
                    if continuous { vm.cancelJog() }
                    continuous = false
                    allowed = false
                }
            }
            .task(id: touching) {
                guard touching else { return }
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, touching, allowed, enabled, !vm.jogging else { return }
                continuous = true
                vm.beginJog(axis: axis, amount: amount, repeating: true)
            }
    }
}

private struct LiveRuler: View {
    @ObservedObject var vm: TeleopViewModel
    let rotation: Bool
    @State private var detents = RulerDetents()
    @GestureState private var dragging = false
    @Environment(\.isEnabled) private var enabled
    private var value: Double { rotation ? vm.drive.turn : vm.drive.travel }
    private var tint: Color { rotation ? .indigo : .teal }

    private func change(_ raw: Double) {
        let v = min(vm.drive.high, max(vm.drive.low, raw))
        let rounded = abs(v - 1) < 0.034 ? 1 : (v * 20).rounded() / 20
        if let cue = detents.cross(rounded) { vm.rulerCue(cue) }
        if rounded != value { vm.setRatio(rounded, rotation: rotation) }
    }

    var body: some View {
        let lo = vm.drive.low
        let hi = vm.drive.high
        HStack(spacing: 4) {
            VStack(spacing: 0) {
                Text((rotation ? "姿态" : "平移") + (vm.atSpeedLimit(rotation: rotation) ? " 满" : ""))
                    .foregroundColor(vm.atSpeedLimit(rotation: rotation) ? .orange : tint)
                Text(String(format: "%.2f×", value)).monospacedDigit()
            }.font(.system(size: 11, weight: .bold)).foregroundColor(tint).frame(width: 40)
            GeometryReader { geo in
                let width = max(1, geo.size.width - 16)
                let x = 8 + width * CGFloat((value - lo) / (hi - lo))
                ZStack(alignment: .topLeading) {
                    Capsule().fill(tint.opacity(0.14)).frame(width: width, height: 4).offset(x: 8, y: 20)
                    Capsule().fill(tint).frame(width: x - 8, height: 4).offset(x: 8, y: 20)
                    Canvas { context, _ in
                        for i in Int(ceil(lo * 10))...Int(floor(hi * 10)) {
                            let px = 8 + width * CGFloat((Double(i) / 10 - lo) / (hi - lo))
                            let h: CGFloat = i == 10 ? 15 : (i % 5 == 0 ? 11 : 6)
                            let line = CGRect(x: px - 0.75, y: 18 - h, width: i == 10 ? 2.5 : 1.5, height: h)
                            context.fill(Path(line), with: .color(i == 10 ? .orange : tint.opacity(0.7)))
                        }
                    }
                    Circle().fill(tint).frame(width: 16, height: 16)
                        .overlay(Circle().stroke(Color.white, lineWidth: 2))
                        .scaleEffect(dragging ? 1.23 : 1).position(x: x, y: 22)
                    HStack {
                        Text(String(format: "%.2f", lo))
                        Spacer()
                        Text(String(format: "%.2f", hi))
                    }.font(.system(size: 9, weight: .medium)).foregroundColor(.secondary).offset(y: 30)
                }
                .frame(width: geo.size.width, height: 44)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).updating($dragging) { _, flag, _ in flag = true }
                    .onChanged { event in
                        guard enabled else { return }
                        _ = detents.cross(value)
                        change(lo + Double((event.location.x - 8) / width) * (hi - lo))
                    })
                .onChange(of: dragging) { if !$0 { detents = RulerDetents() } }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rotation ? "姿态倍率" : "平移倍率")
        .accessibilityValue(String(format: "%.2f 倍", value))
        .accessibilityAdjustableAction { direction in
            change(value + (direction == .increment ? 0.1 : -0.1))
        }
    }
}

private struct SpeedPanel: View {
    @ObservedObject var vm: TeleopViewModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("两条刻度尺共用的倍率范围") {
                    row("最低倍率", Binding(get: { vm.drive.low }, set: { vm.changeRange(low: $0, high: vm.drive.high) }), 0.1...0.9, 0.05, "%.2f×")
                    row("最高倍率", Binding(get: { vm.drive.high }, set: { vm.changeRange(low: vm.drive.low, high: $0) }), 1.1...4, 0.05, "%.2f×")
                    row("换挡过渡", $vm.drive.shiftSeconds, 0.15...1, 0.05, "%.2f 秒")
                    Text("操作中可拖底栏调整平移和姿态。1× 为原档响应，倍率只作用于后续移动。微动步长独立。").font(.caption)
                }
                Section("手机连续控制速度上限") {
                    Text(vm.shiftReadout)
                    row("平移", $vm.drive.linearMM, 5...500, 5, "%.0f mm/s")
                    row("姿态", $vm.drive.angularDeg, 3...69, 1, "%.0f°/s")
                    if vm.teleopActive {
                        Text(String(format: "本次有效上限 %.0f mm/s · %.1f°/s", vm.linearCeiling * 1000, vm.angularCeiling * 180 / .pi))
                    }
                    Text("取手机与 PC 限制中较低的值。到达上限后，提高倍率会更早达到满速。").font(.caption)
                }
                Button("平移和姿态回到 1×") { vm.drive.travel = 1; vm.drive.turn = 1 }
                Button("恢复调速默认值") { vm.drive = DriveSettings() }
            }
            .navigationTitle("调速 · 自动保存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
    }
    private func row(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                     _ step: Double, _ format: String) -> some View {
        HStack {
            Text(label).frame(width: 86, alignment: .leading)
            Slider(value: value, in: range, step: step)
            Text(String(format: format, value.wrappedValue)).monospacedDigit().frame(width: 102, alignment: .trailing)
        }
    }
}
