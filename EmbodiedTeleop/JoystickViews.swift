import SwiftUI

/// 圆形 2D 摇杆（左盘带六扇区分隔线 / 姿态摇杆带 Yaw、Pitch 四向标识）。
/// 回调参数为归一化坐标：dx 向右为正、dyUp 向上为正，模长已钳制在单位圆内。
struct JoystickPad: View {
    let title: String
    let accent: Color
    let diameter: CGFloat
    var showHex: Bool = false
    var showAttitudeLabels: Bool = false
    var onBegan: (() -> Void)? = nil
    let onChanged: (Double, Double) -> Void
    let onEnded: () -> Void

    @State private var knobOffset: CGSize = .zero
    @State private var dragging: Bool = false

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color(red: 0.36, green: 0.40, blue: 0.47))
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            ZStack {
                Circle()
                    .fill(Color.white)
                    .overlay(
                        Circle().stroke(Color(red: 0.80, green: 0.85, blue: 0.92), lineWidth: 2)
                    )
                if showHex {
                    HexSectorOverlay()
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
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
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
                    .onEnded { _ in
                        dragging = false
                        knobOffset = .zero
                        onEnded()
                    }
            )
        }
    }
}

/// 六扇区分隔线：三条过圆心的直径，从 12 点方向顺时针每 60° 一条。
struct HexSectorOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let c = CGPoint(x: geo.size.width / 2.0, y: geo.size.height / 2.0)
            let R = min(geo.size.width, geo.size.height) / 2.0 - 8.0
            let labelR = R * 0.78
            let labelSize = max(CGFloat(9.0), min(CGFloat(14.0), geo.size.width * 0.075))
            ZStack {
                Path { p in
                    for i in 0..<3 {
                        let a1 = Double(i) * Double.pi / 3.0 - Double.pi / 2.0
                        let a2 = a1 + Double.pi
                        p.move(to: CGPoint(x: c.x + CGFloat(cos(a1)) * R,
                                           y: c.y + CGFloat(sin(a1)) * R))
                        p.addLine(to: CGPoint(x: c.x + CGFloat(cos(a2)) * R,
                                              y: c.y + CGFloat(sin(a2)) * R))
                    }
                }
                .stroke(Color(red: 0.77, green: 0.82, blue: 0.87), lineWidth: 1.2)

                ForEach(0..<6, id: \.self) { i in
                    let angle = Double(i) * Double.pi / 3.0
                    Text(TeleopAxes.clockwise[i].label)
                        .font(.system(size: labelSize, weight: .bold, design: .rounded))
                        .foregroundColor(Color(red: 0.27, green: 0.33, blue: 0.43))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.88))
                        .clipShape(Capsule())
                        .position(
                            x: c.x + CGFloat(sin(angle)) * labelR,
                            y: c.y - CGFloat(cos(angle)) * labelR
                        )
                }

                Circle()
                    .stroke(
                        Color(red: 0.58, green: 0.64, blue: 0.71),
                        style: StrokeStyle(lineWidth: 1.2, dash: [3, 3])
                    )
                    .frame(width: R * 0.32, height: R * 0.32)
                    .position(c)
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
            let labelSize = max(CGFloat(9.0), min(CGFloat(12.5), geo.size.width * 0.074))
            let labelColor = Color(red: 0.48, green: 0.30, blue: 0.10)
            let items: [(String, CGPoint)] = [
                ("Pitch +", CGPoint(x: c.x, y: c.y - R * 0.77)),
                ("Pitch −", CGPoint(x: c.x, y: c.y + R * 0.77)),
                ("Yaw −", CGPoint(x: c.x - R * 0.73, y: c.y)),
                ("Yaw +", CGPoint(x: c.x + R * 0.73, y: c.y))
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

/// 右补轴纵向摇杆：上推 = +missingAxis，下拉 = −missingAxis。
struct VerticalStickPad: View {
    let title: String
    let accent: Color
    let width: CGFloat
    let height: CGFloat
    let onBegan: () -> Void
    let onChanged: (Double) -> Void
    let onEnded: () -> Void

    @State private var knobY: CGFloat = 0
    @State private var dragging: Bool = false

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
                RoundedRectangle(cornerRadius: 6)
                    .fill(accent.opacity(0.90))
                    .frame(width: width * 0.56, height: max(height * 0.18, 18))
                    .offset(y: knobY)
                    .shadow(color: accent.opacity(0.25), radius: 3, x: 0, y: 1)
            }
            .frame(width: width, height: height)
            .contentShape(RoundedRectangle(cornerRadius: 16))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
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
                    .onEnded { _ in
                        dragging = false
                        knobY = 0
                        onEnded()
                    }
            )
        }
    }
}