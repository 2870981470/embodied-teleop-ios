import SwiftUI

/// 圆形 2D 摇杆（左盘带 XY 四向标识 / 姿态摇杆带 Yaw、Pitch 四向标识）。
/// 回调参数为归一化坐标：dx 向右为正、dyUp 向上为正，模长已钳制在单位圆内。
struct JoystickPad: View {
    let title: String
    let accent: Color
    let diameter: CGFloat
    var showPlanarLabels: Bool = false
    var showAttitudeLabels: Bool = false
    var isEnabled: Bool = true
    var onBegan: (() -> Void)? = nil
    let onChanged: (Double, Double) -> Void
    let onEnded: () -> Void

    @State private var knobOffset: CGSize = .zero
    @State private var dragging: Bool = false
    @GestureState private var touching = false

    private func release() {
        guard dragging else { return }
        dragging = false
        knobOffset = .zero
        onEnded()
    }

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color(red: 0.36, green: 0.40, blue: 0.47))
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            ZStack {
                Circle()
                    .fill(Color.white)
                    .overlay(
                        Circle().stroke(Color(red: 0.80, green: 0.85, blue: 0.92), lineWidth: 2)
                    )
                if showPlanarLabels {
                    PlanarAxisOverlay()
                }
                if showAttitudeLabels {
                    AttitudeLabelOverlay()
                }
                Circle()
                    .fill(accent.opacity(0.90))
                    .frame(width: diameter * 0.16, height: diameter * 0.16)
                    .offset(knobOffset)
                    .shadow(color: accent.opacity(0.25), radius: 3, x: 0, y: 1)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
            .opacity(isEnabled ? 1.0 : 0.45)
            .allowsHitTesting(isEnabled)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { value in
                        guard isEnabled else { return }
                        if !dragging {
                            dragging = true
                            onBegan?()
                        }
                        let cx = diameter / 2.0
                        let cy = diameter / 2.0
                        let dx = value.location.x - cx
                        let dy = value.location.y - cy
                        let dist = hypot(dx, dy)
                        let R = max(diameter / 2.0 - 8.0, 1.0)
                        let clamp = min(dist, R)
                        let ux = dist > 1e-6 ? dx / dist : 0.0
                        let uy = dist > 1e-6 ? dy / dist : 0.0
                        knobOffset = CGSize(width: ux * clamp, height: uy * clamp)
                        // SwiftUI 坐标 y 向下，这里转换为“向上为正”
                        onChanged(Double(ux * clamp / R), Double(-uy * clamp / R))
                    }
                    .onEnded { _ in release() }
            )
            .onChange(of: touching) { if !$0 { release() } }
            .onChange(of: isEnabled) { if !$0 { release() } }
            .onDisappear { release() }

        }
    }
}

/// 左盘 XY 平面四向标识：上 +X、下 −X、左 +Y、右 −Y（第一人称）。
struct PlanarAxisOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let c = CGPoint(x: geo.size.width / 2.0, y: geo.size.height / 2.0)
            let R = min(geo.size.width, geo.size.height) / 2.0 - 8.0
            let labelR = R * 0.80
            let labelSize = max(CGFloat(10.0), min(CGFloat(15.0), geo.size.width * 0.080))
            let labels: [(String, CGPoint)] = [
                ("+X", CGPoint(x: c.x, y: c.y - labelR)),
                ("−X", CGPoint(x: c.x, y: c.y + labelR)),
                ("+Y", CGPoint(x: c.x - labelR, y: c.y)),
                ("−Y", CGPoint(x: c.x + labelR, y: c.y))
            ]
            ZStack {
                Path { p in
                    p.move(to: CGPoint(x: c.x, y: c.y - R))
                    p.addLine(to: CGPoint(x: c.x, y: c.y + R))
                    p.move(to: CGPoint(x: c.x - R, y: c.y))
                    p.addLine(to: CGPoint(x: c.x + R, y: c.y))
                }
                .stroke(Color(red: 0.77, green: 0.82, blue: 0.87), lineWidth: 1.2)

                Circle()
                    .stroke(
                        Color(red: 0.58, green: 0.64, blue: 0.71),
                        style: StrokeStyle(lineWidth: 1.2, dash: [3, 3])
                    )
                    .frame(width: R * 0.32, height: R * 0.32)
                    .position(c)

                ForEach(0..<labels.count, id: \.self) { i in
                    Text(labels[i].0)
                        .font(.system(size: labelSize, weight: .bold, design: .rounded))
                        .foregroundColor(Color(red: 0.27, green: 0.33, blue: 0.43))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.90))
                        .clipShape(Capsule())
                        .position(labels[i].1)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// 姿态摇杆四向标识：右 / 上为正方向，对应 attitude() 的 yaw / pitch 符号。
struct AttitudeLabelOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let c = CGPoint(x: geo.size.width / 2.0, y: geo.size.height / 2.0)
            let R = min(geo.size.width, geo.size.height) / 2.0 - 8.0
            let labelSize = max(CGFloat(8.5), min(CGFloat(12.5), geo.size.width * 0.074))
            let labelColor = Color(red: 0.48, green: 0.30, blue: 0.10)
            let items: [(String, CGPoint)] = [
                ("Pitch +", CGPoint(x: c.x, y: c.y - R * 0.77)),
                ("Pitch −", CGPoint(x: c.x, y: c.y + R * 0.77)),
                ("Yaw −", CGPoint(x: c.x - R * 0.72, y: c.y)),
                ("Yaw +", CGPoint(x: c.x + R * 0.72, y: c.y))
            ]
            ZStack {
                ForEach(0..<items.count, id: \.self) { i in
                    Text(items[i].0)
                        .font(.system(size: labelSize, weight: .bold, design: .rounded))
                        .foregroundColor(labelColor)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.90))
                        .clipShape(Capsule())
                        .position(items[i].1)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// 右 Z 轴纵向摇杆：上推 = +Z，下拉 = −Z。
struct VerticalStickPad: View {
    let title: String
    let accent: Color
    let width: CGFloat
    let height: CGFloat
    var isEnabled: Bool = true
    let onBegan: () -> Void
    let onChanged: (Double) -> Void
    let onEnded: () -> Void

    @State private var knobY: CGFloat = 0
    @State private var dragging: Bool = false
    @GestureState private var touching = false

    private func release() {
        guard dragging else { return }
        dragging = false
        knobY = 0
        onEnded()
    }

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color(red: 0.36, green: 0.40, blue: 0.47))
                .lineLimit(1)

            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color(red: 0.80, green: 0.85, blue: 0.92), lineWidth: 2)
                    )
                Rectangle()
                    .fill(Color(red: 0.87, green: 0.90, blue: 0.94))
                    .frame(width: 2, height: max(height - 28, 8))
                ForEach(-10...10, id: \.self) { i in
                    Rectangle()
                        .fill(accent.opacity(i == 0 ? 0.85 : 0.43))
                        .frame(width: width * (i % 5 == 0 ? 0.78 : 0.36), height: i == 0 ? 2 : 1)
                        .offset(y: CGFloat(i) * height * 0.04)
                }
                RoundedRectangle(cornerRadius: 6)
                    .fill(accent.opacity(0.90))
                    .frame(width: width * 0.56, height: max(height * 0.18, 18))
                    .offset(y: knobY)
                    .shadow(color: accent.opacity(0.25), radius: 3, x: 0, y: 1)
            }
            .frame(width: width, height: height)
            .contentShape(RoundedRectangle(cornerRadius: 16))
            .opacity(isEnabled ? 1.0 : 0.45)
            .allowsHitTesting(isEnabled)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { value in
                        guard isEnabled else { return }
                        if !dragging {
                            dragging = true
                            onBegan()
                        }
                        let cy = height / 2.0
                        let R = max(height / 2.0 - height * 0.10, 1.0)
                        let dy = value.location.y - cy
                        let clampY = min(max(dy, -R), R)
                        knobY = clampY
                        onChanged(Double(-clampY / R))
                    }
                    .onEnded { _ in release() }
            )
            .onChange(of: touching) { if !$0 { release() } }
            .onChange(of: isEnabled) { if !$0 { release() } }
            .onDisappear { release() }
        }
    }
}

/// Roll 回中滑条：左右拖动输出 [-1,1]，松手立即回中归零。
struct CenteredSlider: View {
    let width: CGFloat
    let accent: Color
    var isEnabled: Bool = true
    let onChanged: (Double) -> Void
    let onEnded: () -> Void

    @State private var knobX: CGFloat = 0
    @State private var dragging: Bool = false
    @GestureState private var touching = false

    private func release() {
        guard dragging else { return }
        dragging = false
        knobX = 0
        onEnded()
    }

    var body: some View {
        VStack(spacing: 3) {
            Text("Roll · 回中")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Color(red: 0.48, green: 0.30, blue: 0.10))
                .lineLimit(1)
            ZStack {
                Capsule()
                    .fill(Color(red: 0.94, green: 0.89, blue: 0.82))
                    .frame(width: width, height: 8)
                ForEach(-10...10, id: \.self) { i in
                    Rectangle()
                        .fill(accent.opacity(i == 0 ? 0.85 : 0.45))
                        .frame(width: i == 0 ? 2 : 1, height: i % 5 == 0 ? 20 : 11)
                        .offset(x: CGFloat(i) * (width / 2 - 10) / 10)
                }
                Circle()
                    .fill(isEnabled ? accent : Color(red: 0.62, green: 0.66, blue: 0.72))
                    .frame(width: 20, height: 20)
                    .offset(x: knobX)
            }
            .frame(width: width, height: 28)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1.0 : 0.45)
            .allowsHitTesting(isEnabled)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { value in
                        guard isEnabled else { return }
                        dragging = true
                        let R = max(width / 2.0 - 10.0, 1.0)
                        let dx = value.location.x - width / 2.0
                        let clampX = min(max(dx, -R), R)
                        knobX = clampX
                        onChanged(Double(clampX / R))
                    }
                    .onEnded { _ in release() }
            )
            .onChange(of: touching) { if !$0 { release() } }
            .onChange(of: isEnabled) { if !$0 { release() } }
            .onDisappear { release() }
            HStack {
                Text("Roll −")
                Spacer(minLength: 0)
                Text("Roll +")
            }
            .font(.system(size: 9.5, weight: .bold))
            .foregroundColor(Color(red: 0.48, green: 0.30, blue: 0.10))
            .frame(width: width)
        }

    }
}