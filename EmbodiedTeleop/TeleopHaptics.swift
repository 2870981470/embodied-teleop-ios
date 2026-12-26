import Foundation

enum HapticLevel: String, CaseIterable {
    case off = "关闭", soft = "轻柔", normal = "标准", strong = "强烈"
}

enum StickID { case xy, z, attitude, roll }
enum TouchCue { case contact, travel, axis, edge, center, mode, success, warning, tick, major, unity }

// Latch each threshold until the finger has moved clear of it.
struct StickDetents {
    private var pressed = false
    private var moving = false
    private var atEdge = false
    private var aligned = false
    private var ruler = RulerDetents()

    mutating func update(x: Double, y: Double? = nil) -> TouchCue? {
        guard x.isFinite, (y ?? 0).isFinite else { return nil }
        let r = hypot(x, y ?? 0)
        let first = !pressed
        pressed = true
        let previous = moving
        let wasAtEdge = atEdge
        let wasAligned = aligned
        if r > TeleopMath.deadzone { moving = true }
        if r < TeleopMath.deadzone - 0.02 { moving = false }
        if r >= 0.98 { atEdge = true }
        if r < 0.91 { atEdge = false }
        if let y = y, r >= 0.24 {
            let angle = atan2(min(abs(x), abs(y)), max(abs(x), abs(y))) * 180 / Double.pi
            if angle <= TeleopMath.axisGuardDeg { aligned = true }
            if angle > TeleopMath.axisGuardDeg + 3 { aligned = false }
        } else if r < 0.18 { aligned = false }
        let notch = y == nil ? ruler.cross(x + 1) : nil
        if atEdge && !wasAtEdge { return .edge }
        if first { return .contact }
        if previous != moving { return moving ? .travel : .center }
        if aligned && !wasAligned { return .axis }
        return moving ? notch : nil
    }

    mutating func end() -> TouchCue? {
        let needsCenter = moving
        self = StickDetents()
        return needsCenter ? .center : nil
    }
}

#if os(iOS)
import UIKit

final class TeleopHaptics {
    var level: HapticLevel = .normal
    private var detents: [StickID: StickDetents] = [:]
    private let light = UIImpactFeedbackGenerator(style: .light)
    private let medium = UIImpactFeedbackGenerator(style: .medium)
    private let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private let notice = UINotificationFeedbackGenerator()
    private var lastPulse = -1.0
    private var lastWarning = -1.0

    func update(_ id: StickID, _ x: Double, _ y: Double? = nil) {
        let cue = detents[id, default: StickDetents()].update(x: x, y: y)
        if let cue = cue { play(cue) }
    }

    func end(_ id: StickID) {
        guard var state = detents.removeValue(forKey: id) else { return }
        if let cue = state.end() { play(cue) }
    }

    func reset() { detents.removeAll() }

    func play(_ cue: TouchCue, tracking: Bool = false) {
        guard level != .off, UIApplication.shared.applicationState == .active else { return }
        if tracking && cue != .warning { return }
        let now = ProcessInfo.processInfo.systemUptime
        if cue == .warning {
            guard now - lastWarning >= 0.8 else { return }
            lastWarning = now
        } else {
            let gap = cue == .unity ? 0.015 : (cue == .major ? 0.030 : 0.055)
            guard now - lastPulse >= gap else { return }
        }
        lastPulse = now
        if (cue == .success || cue == .warning) && level == .normal {
            notice.notificationOccurred(cue == .success ? .success : .warning)
            return
        }
        let strength: CGFloat
        switch cue {
        case .tick: strength = 0.48
        case .major: strength = 0.83
        case .unity: strength = 1
        case .contact: strength = 0.38
        case .axis, .travel: strength = 0.5
        case .center, .mode: strength = 0.68
        case .edge, .success: strength = 0.88
        case .warning: strength = 1
        }
        let generator: UIImpactFeedbackGenerator
        switch level {
        case .off: return
        case .soft: generator = light
        case .normal: generator = cue == .unity ? heavy : (strength > 0.7 ? medium : light)
        case .strong: generator = strength > 0.7 ? heavy : medium
        }
        let gain: CGFloat = level == .soft ? 0.55 : (level == .strong ? 1.35 : 1)
        generator.impactOccurred(intensity: min(1, strength * gain))
        generator.prepare()
    }
}
#endif
