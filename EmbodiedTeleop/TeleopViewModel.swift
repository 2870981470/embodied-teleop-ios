import Foundation
import SwiftUI
import UIKit

/// 一个页面级状态机：连接管理、遥操作会话、30Hz 上行、单按钮夹爪与回读状态。
final class TeleopViewModel: ObservableObject {
    // MARK: - 连接
    @Published var host: String = "192.168.1.100"
    @Published var port: String = "8000"
    @Published var connectionText: String = "未连接"
    @Published var connected: Bool = false

    // MARK: - 机械臂回读状态
    @Published var fsm: String = "DISCONNECTED"
    @Published var gripperValue: Double = 0.0
    @Published var eePos: [Double] = [0.0, 0.0, 0.0]
    @Published var teleopActive: Bool = false
    @Published var teleopText: String = "未开始"
    @Published var lastError: String = ""

    // MARK: - 夹爪单按钮
    @Published var gripperBusy: Bool = false
    private var gripperTarget: Double?
    private var gripperDeadline: Date?
    private var pendingGripperReqId: String?
    private var gripperCounter: Int = 0

    // MARK: - 摇杆输入
    @Published var leftOutput = LeftStickOutput()
    @Published var leftTouching: Bool = false
    @Published var rightRaw: Double = 0.0
    @Published var rightTouching: Bool = false
    /// 右摇杆按下瞬间锁定的“补轴”维度（0=X，1=Y，2=Z），按住期间不随左盘变化。
    @Published var rightLockedAxis: Int = 1
    @Published var attitudeNorm: [Double] = [0.0, 0.0, 0.0]
    @Published var combined = CombinedLinearOutput()
    @Published var vLinNorm: [Double] = [0.0, 0.0, 0.0]
    @Published var lastSentSeq: Int = 0

    private let client = TeleopClient()
    private var sessionId: String = UUID().uuidString
    private var seq: Int = 0
    private var timer: Timer?

    init() {
        client.onOpen = { [weak self] in
            guard let self = self else { return }
            self.connected = true
            self.connectionText = "已连接"
            self.lastError = ""
        }
        client.onClose = { [weak self] in
            self?.handleDisconnected(reason: "连接断开")
        }
        client.onError = { [weak self] message in
            self?.lastError = message
        }
        client.onMessage = { [weak self] msg in
            self?.handleMessage(msg)
        }
    }

    // MARK: - 连接

    func connect() {
        let hostText = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let portText = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hostText.isEmpty,
              let p = Int(portText), p > 0, p < 65536,
              let url = URL(string: "ws://\(hostText):\(p)/ws") else {
            lastError = "IP 或端口无效"
            return
        }
        lastError = ""
        connectionText = "连接中…"
        client.connect(url: url)
    }

    func disconnect() {
        if teleopActive {
            endTeleop(reason: "user_disconnect")
        }
        client.disconnect()
        handleDisconnected(reason: "未连接")
    }

    private func handleDisconnected(reason: String) {
        stopTimer()
        UIApplication.shared.isIdleTimerDisabled = false
        connected = false
        connectionText = reason
        teleopActive = false
        teleopText = "未开始"
        gripperBusy = false
        gripperTarget = nil
        pendingGripperReqId = nil
        clearInputs()
    }

    // MARK: - 遥操作会话

    func toggleTeleop() {
        guard connected else {
            teleopText = "请先连接"
            return
        }
        if teleopActive {
            endTeleop(reason: "user_end")
            return
        }
        guard fsm == "ENABLED" else {
            teleopText = "请先在电脑端使能（当前 \(fsm)）"
            return
        }
        sessionId = UUID().uuidString
        seq = 0
        lastSentSeq = 0
        teleopText = "请求开始…"
        lastError = ""
        client.send([
            "type": "teleop_begin",
            "session_id": sessionId,
            "client": "ios",
            "version": 1,
            "ts_ms": Int(Date().timeIntervalSince1970 * 1000.0)
        ])
    }

    private func endTeleop(reason: String) {
        if teleopActive {
            sendZeroOnce(deadman: false)
            client.send([
                "type": "teleop_end",
                "session_id": sessionId,
                "reason": reason
            ])
        }
        stopLocalTeleop(message: "已结束")
    }

    private func stopLocalTeleop(message: String) {
        stopTimer()
        UIApplication.shared.isIdleTimerDisabled = false
        teleopActive = false
        teleopText = message
        clearInputs()
    }

    private func startTimer() {
        stopTimer()
        let t = Timer(timeInterval: 1.0 / TeleopMath.sendHz, repeats: true) { [weak self] _ in
            self?.sendTick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - 上行指令（30Hz）

    private func sendTick() {
        guard teleopActive, connected else { return }
        seq += 1
        lastSentSeq = seq
        client.send([
            "type": "teleop_twist",
            "session_id": sessionId,
            "seq": seq,
            "ts_ms": Int(Date().timeIntervalSince1970 * 1000.0),
            "deadman": true,
            "frame": "base",
            "v_lin_norm": vLinNorm,
            "v_ang_norm": attitudeNorm
        ])
    }

    private func sendZeroOnce(deadman: Bool) {
        guard connected else { return }
        seq += 1
        lastSentSeq = seq
        client.send([
            "type": "teleop_twist",
            "session_id": sessionId,
            "seq": seq,
            "ts_ms": Int(Date().timeIntervalSince1970 * 1000.0),
            "deadman": deadman,
            "frame": "base",
            "v_lin_norm": [0.0, 0.0, 0.0],
            "v_ang_norm": [0.0, 0.0, 0.0]
        ])
    }

    // MARK: - 前后台切换

    func handleScenePhase(_ phase: ScenePhase) {
        guard phase != .active else { return }
        // 退到后台 / 锁屏：立即发零速 + 结束遥操作，避免残留指令
        if teleopActive {
            endTeleop(reason: "app_background")
        }
        clearInputs()
    }

    // MARK: - 摇杆回调

    func leftChanged(dx: Double, dyUp: Double) {
        leftTouching = true
        leftOutput = TeleopMath.left(dx: dx, dyUp: dyUp)
        // 左盘一移动就实时更新右补轴缺失维度，不依赖右摇杆是否按下。
        if leftOutput.magnitude > 0.0 && leftOutput.missingAxis >= 0 {
            rightLockedAxis = leftOutput.missingAxis
        }
        recomputeLinear()
    }

    func leftEnded() {
        leftTouching = false
        leftOutput = LeftStickOutput()
        recomputeLinear()
    }

    /// 右摇杆按下时沿用左盘当前缺失轴；左盘移动时会实时刷新该维度。
    func rightBegan() {
        rightTouching = true
        if leftTouching && leftOutput.magnitude > 0.0 && leftOutput.missingAxis >= 0 {
            rightLockedAxis = leftOutput.missingAxis
        }
    }

    func rightChanged(_ raw: Double) {
        rightTouching = true
        rightRaw = min(max(raw, -1.0), 1.0)
        recomputeLinear()
    }

    func rightEnded() {
        rightTouching = false
        rightRaw = 0.0
        recomputeLinear()
    }

    func attitudeChanged(dx: Double, dyUp: Double) {
        attitudeNorm = TeleopMath.attitude(dx: dx, dyUp: dyUp)
    }

    func attitudeEnded() {
        attitudeNorm = [0.0, 0.0, 0.0]
    }

    private func recomputeLinear() {
        let shapedRight = TeleopMath.shapeLinear(rightRaw)
        combined = TeleopMath.combine(left: leftOutput,
                                      rightSigned: shapedRight,
                                      rightAxis: rightLockedAxis)
        vLinNorm = combined.vLinNorm
    }

    private func clearInputs() {
        leftTouching = false
        rightTouching = false
        leftOutput = LeftStickOutput()
        rightRaw = 0.0
        attitudeNorm = [0.0, 0.0, 0.0]
        recomputeLinear()
    }

    // MARK: - 夹爪单按钮（下一步动作文案 + 实际回读同步）

    var canOperateGripper: Bool {
        connected && !gripperBusy && (fsm == "ENABLED" || (fsm == "RUNNING" && teleopActive))
    }

    var gripperNextAction: String {
        gripperValue < 0.5 ? "open" : "close"
    }

    var gripperButtonTitle: String {
        if gripperBusy { return "运动中…" }
        return gripperNextAction == "open" ? "张开夹爪" : "闭合夹爪"
    }

    var gripperStatusText: String {
        if gripperValue >= 0.85 { return "已张开" }
        if gripperValue <= 0.15 { return "已闭合" }
        return "中间开度"
    }

    func tapGripper() {
        guard canOperateGripper else { return }
        let action = gripperNextAction
        let target = action == "open" ? 1.0 : 0.0
        gripperCounter += 1
        let reqId = "g-\(Int(Date().timeIntervalSince1970 * 1000.0))-\(gripperCounter)"

        pendingGripperReqId = reqId
        gripperTarget = target
        gripperBusy = true
        gripperDeadline = Date().addingTimeInterval(1.5)

        client.send([
            "type": "gripper_cmd",
            "req_id": reqId,
            "action": action,
            "value": target,
            "ts_ms": Int(Date().timeIntervalSince1970 * 1000.0)
        ])
    }

    // MARK: - 服务端消息

    private func handleMessage(_ msg: [String: Any]) {
        guard let type = msg["type"] as? String else { return }
        switch type {
        case "state":
            if let f = msg["fsm"] as? String {
                fsm = f
            }
            if let g = doubleValue(msg["gripper"]) {
                gripperValue = min(max(g, 0.0), 1.0)
            }
            if let ee = doubleArray(msg["ee_pos"]), ee.count >= 3 {
                eePos = Array(ee.prefix(3))
            }
            syncGripperFromState()

        case "teleop_ack":
            let action = msg["action"] as? String ?? ""
            let ok = (msg["ok"] as? Bool) ?? false
            if action == "begin" {
                if ok {
                    teleopActive = true
                    teleopText = "遥操作中"
                    UIApplication.shared.isIdleTimerDisabled = true
                    startTimer()
                } else {
                    teleopText = "开始失败"
                    lastError = (msg["error"] as? String) ?? "teleop_begin 失败"
                }
            } else if action == "end" {
                stopLocalTeleop(message: "已结束")
            }

        case "teleop_status":
            let active = (msg["active"] as? Bool) ?? false
            let sid = msg["session_id"] as? String ?? ""
            if !active && teleopActive && (sid.isEmpty || sid == sessionId) {
                let reason = msg["reason"] as? String ?? "server_stopped"
                stopLocalTeleop(message: "遥操作已停止（\(reason)）")
            }

        case "joint_ack":
            if let action = msg["action"] as? String, action == "gripper" {
                let req = msg["req_id"] as? String
                let ok = (msg["ok"] as? Bool) ?? true
                if req == nil || req == pendingGripperReqId {
                    if !ok {
                        gripperBusy = false
                        gripperTarget = nil
                        pendingGripperReqId = nil
                        lastError = (msg["error"] as? String) ?? "夹爪指令失败"
                    } else {
                        // 已受理：继续按实际回读等待到位（最长 1.2s）
                        gripperDeadline = Date().addingTimeInterval(1.2)
                    }
                }
            }

        case "error":
            lastError = (msg["message"] as? String)
                ?? (msg["code"] as? String)
                ?? "服务端错误"

        default:
            break
        }
    }

    private func syncGripperFromState() {
        guard gripperBusy else { return }
        if let target = gripperTarget, abs(gripperValue - target) <= 0.06 {
            gripperBusy = false
            gripperTarget = nil
            pendingGripperReqId = nil
            return
        }
        if let deadline = gripperDeadline, Date() > deadline {
            gripperBusy = false
            gripperTarget = nil
            pendingGripperReqId = nil
            lastError = "夹爪未在预期时间内到位，已按回读状态同步"
        }
    }

    // MARK: - JSON 类型辅助

    private func doubleValue(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let n = any as? NSNumber { return n.doubleValue }
        return nil
    }

    private func doubleArray(_ any: Any?) -> [Double]? {
        if let arr = any as? [Double] { return arr }
        if let arr = any as? [NSNumber] { return arr.map { $0.doubleValue } }
        if let arr = any as? [Any] {
            let vals = arr.compactMap { doubleValue($0) }
            return vals.count == arr.count ? vals : nil
        }
        return nil
    }
}