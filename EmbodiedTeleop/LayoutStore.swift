import Foundation
import SwiftUI

enum LayoutItem: String, CaseIterable, Identifiable {
    case leftPad = "leftPad"
    case attitude = "attitude"
    case rightStick = "rightStick"
    case gripper = "gripper"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftPad: return "左盘"
        case .attitude: return "姿态组"
        case .rightStick: return "Z 杆"
        case .gripper: return "夹爪"
        }
    }
}

struct LayoutItemState: Codable {
    var dx: Double = 0.0
    var dy: Double = 0.0
    var scale: Double = 1.0
}

/// 自定义布局：仅保存各控件相对默认位置的归一化偏移与缩放。
final class LayoutStore: ObservableObject {
    @Published var editing: Bool = false
    @Published var selected: LayoutItem = .leftPad
    @Published private(set) var items: [String: LayoutItemState] = [:]

    private let storageKey = "embodied.teleop.layout.v1"
    private let minScale = 0.70
    private let maxScale = 1.60

    init() {
        load()
    }

    func state(for item: LayoutItem) -> LayoutItemState {
        items[item.rawValue] ?? LayoutItemState()
    }

    func offset(for item: LayoutItem, canvas: CGSize) -> CGSize {
        let st = state(for: item)
        return CGSize(width: CGFloat(st.dx) * canvas.width, height: CGFloat(st.dy) * canvas.height)
    }

    func scale(for item: LayoutItem) -> CGFloat {
        CGFloat(state(for: item).scale)
    }

    func setOffset(item: LayoutItem, offset: CGSize, canvas: CGSize) {
        guard canvas.width > 1, canvas.height > 1 else { return }
        var st = state(for: item)
        st.dx = Double(min(max(offset.width / canvas.width, -0.46), 0.46))
        st.dy = Double(min(max(offset.height / canvas.height, -0.42), 0.42))
        items[item.rawValue] = st
        save()
    }

    func adjustScale(item: LayoutItem, delta: Double) {
        var st = state(for: item)
        st.scale = min(max(st.scale + delta, minScale), maxScale)
        items[item.rawValue] = st
        save()
    }

    func reset() {
        items = [:]
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: LayoutItemState].self, from: data) else {
            return
        }
        items = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}