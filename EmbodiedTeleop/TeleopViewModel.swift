import Foundation
import SwiftUI
import UIKit
import simd

/// 一个页面级状态机：连接管理、遥操作会话、30Hz 上行、单按钮夹爪、IMU 与回读状态。
final class TeleopViewModel: ObservableObject {
    // MARK: - 连接
    @Published var host: String = "192.168.1.100"
    @Published var port: String = "8000"
    @Published var connectionText: String = "未连接"
    @Published var connected: Bool = false

    // MARK: - 机械臂回读状态（末端基座坐标）
    @Published var fsm: String = "DISCONNECTED"
    @Published var gripperValue: Double = 0.0
    @Published var eePosBase: [Double] = [0.0, 0.0, 0.0]
    @Published var hasEeBase: Bool = false
    @Published var eeQuatBase: [Double]? = nil
    @Published var teleopActive: Bool = false
    @Published var teleopText: String = "未开始"
    @Published var lastError: String = ""

    // MARK: - 夹爪单按钮
    @Published var gripperBusy: Bool = false
    /// 最近一次夹爪命令目标（本机发送或服务端 state.target_gripper）：
    /// 用来决定下一个动作是张开还是闭合，不能用夹爪回读阈值判断
    /// （夹住物体时回读到不了 0，否则按钮会一直停留在“闭合”而松不开）。
    @Published private(set) var gripperKnownTarget: Double?
    private var gripperPreviousKnownTarget: Double?
    private var gripperTarget: Double?
    private var gripperDeadline: Date?
    private var pendingGripperReqId: String?
    private var gripperCounter: Int = 0
    private var gripperAckReceivedAt: Date?
    private var gripperStableValue: Double?
    private var gripperStableSince: Date?

    // MARK: - 摇杆输入
    @Published var leftOutput = LeftStickOutput()
    private let haptics = TeleopHaptics()
    private var warningActive = false
    @Published var hapticLevel = HapticLevel(rawValue: UserDefaults.standard.string(forKey: "hapticLevel") ?? "") ?? .normal {
        didSet {
            UserDefaults.standard.set(hapticLevel.rawValue, forKey: "hapticLevel")
            haptics.level = hapticLevel
            haptics.play(.mode, tracking: imuSyncActive)
        }
    }

    @Published private(set) var manualGear = ManualGear.smart
    @Published var followGear = ManualGear.smart
    @Published var adaptiveGain = true
    @Published var intentAssist = true
    @Published var latencyAssist = false
    @Published var sensitivity = 1.0
    @Published var drive = DriveSettings.load() {
        didSet { drive.save() }
    }
    private var travelShift = AutoShift()
    private var turnShift = AutoShift()
    private var shiftTick = 0.0
    private var serverLinear = 0.0
    private var serverAngular = 0.0
    func atSpeedLimit(rotation: Bool) -> Bool {
        guard teleopActive else { return false }
        if imuSyncActive {
            if rotation { return trajectory.speed >= angularCeiling * 0.98 }
            guard let spatial = spatial else { return false }
            return simd_length(spatial.velocity) >= linearCeiling * 0.98
        }
        return rotation ? QuatMath.norm(scaledAngular) >= angularFraction * 0.999 :
            QuatMath.norm(scaledLinear) >= linearFraction * 0.999
    }
    var shiftReadout: String {
        guard teleopActive, serverLinear > 0, serverAngular > 0 else { return "连接并开始遥操作后显示 PC 限速" }
        return String(format: "PC 上限 %.0f mm/s · %.1f°/s", serverLinear * 1000, serverAngular * 180 / .pi)
    }
    var linearCeiling: Double { drive.linearCap(serverLinear > 0 ? serverLinear : linearLimit) }
    var angularCeiling: Double { drive.angularCap(serverAngular > 0 ? serverAngular : 1.2) }
    private var linearFraction: Double { serverLinear > 0 ? linearCeiling / serverLinear : 1 }
    private var angularFraction: Double { serverAngular > 0 ? angularCeiling / serverAngular : 1 }
    var scaledLinear: [Double] {
        DriveSettings.scaled(vLinNorm, factor: travelShift.ratio, cap: linearFraction)
    }
    var scaledAngular: [Double] {
        DriveSettings.scaled(attitudeNorm, factor: turnShift.ratio, cap: angularFraction)
    }
    func rulerCue(_ cue: TouchCue) {
        haptics.play(cue)
        if imuSyncActive && hapticLevel != .off && cue != .tick {
            quietUntil = max(quietUntil, now + 0.045)
        }
    }
    func setRatio(_ value: Double, rotation: Bool) {
        let target = min(drive.high, max(drive.low, value))
        if rotation { drive.turn = target }
        else { drive.travel = target }
    }
    func changeRange(low: Double, high: Double) {
        var update = drive
        update.low = low
        update.high = high
        update.turn = min(high, max(low, update.turn))
        update.travel = min(high, max(low, update.travel))
        drive = update
    }
    @Published var freezeTranslation = false
    @Published var freezeRotation = false
    private var xyStick = SmartStick()
    private var attitudeStick = SmartStick()
    private var nextPing = 0.0
    private var pingTime = -1.0
    private var rtt = 0.0
    private var lastPong = -10.0
    private var previousTick = 0.0
    private var controlHz = 0.0
    private var lastCue = -1.0
    private var cueLevel = 0
    private var quietUntil = 0.0
    private var prediction: Double { latencyAssist && rtt < 0.12 && now - lastPong < 2 ? 0.5 * rtt : 0 }
    private var smartFollow: Bool { followGear == .smart }
    private var followFactor: Double { followGear == .fine ? 0.4 : 1 }
    @Published private(set) var metrics = ""
    @Published private(set) var jogging = false
    private var jog: JogStep?
    private var repeatJog: (axis: Int, amount: Double)?
    private var repeatAfter = 0.0
    private var jogStartStamp = -1.0
    var jogAvailable: Bool {
        teleopActive && connected && fsm == "RUNNING" && poseOutput && !manualTouching &&
        !imuSyncActive && !manualPaused && actualPosition != nil && !calibBusy
    }
    private var observation: EndEffectorPose? {
        guard let p = actualPosition, let q = eeQuatBase, q.count == 4,
              (0.99...1.01).contains(QuatMath.norm(q)) else { return nil }
        return EndEffectorPose(position: [p.x, p.y, p.z], quaternion: QuatMath.normalize(q))
    }

    func beginJog(axis: Int, amount: Double, repeating: Bool) {
        guard jogAvailable, !jogging, let actual = observation,
              !(axis < 3 ? freezeTranslation : freezeRotation),
              let step = JogStep(actual: actual, axis: axis, amount: amount, time: now) else { return }
        engine?.reset()
        jog = step
        jogStartStamp = feedbackStamp ?? -1
        jogging = true
        repeatJog = repeating ? (axis, amount) : nil
        repeatAfter = now + 0.35
        lastError = ""
        haptics.play(.contact)
    }

    func cancelJog() {
        guard jogging else { return }
        jog = nil
        repeatJog = nil
        jogging = false
        if teleopActive { sendZeroOnce(deadman: false) }
    }

    private func jogTick() {
        guard jogAvailable, let actual = observation, let stamp = feedbackStamp,
              let step = jog, let grip = gripperKnownTarget, now - step.start < 1.5 else {
            cancelJog()
            lastError = "微动中止 · 检查末端回读与可达范围"
            return
        }
        let drift = zip(step.goal.position, actual.position).map { $0.0 - $0.1 }
        if step.rotation && QuatMath.norm(drift) >= 0.015 {
            cancelJog()
            lastError = "旋转微动位置偏差超限"
            return
        }
        if stamp > jogStartStamp && step.reached(actual) {
            guard let next = repeatJog else { cancelJog(); return }
            if now >= repeatAfter {
                jog = JogStep(actual: actual, axis: next.axis, amount: next.amount, time: now)
                jogStartStamp = stamp
                repeatAfter = now + 0.18
            }
            sendAction(["deadman": false], urgent: false)
            return
        }
        let zero = [0.0, 0.0, 0.0]
        guard var packet = engine?.generate(mode: actionMode, time: now, actual: actual,
            linear: zero, angular: zero, orientation: step.goal.quaternion, position: step.goal.position,
            gripper: grip, lockXYZ: false) else {
            cancelJog()
            lastError = "微动偏差超限或控制超时"
            return
        }
        packet["lock_xyz"] = step.rotation
        packet["deadman"] = true
        packet["feedback_mono"] = stamp
        sendAction(packet, urgent: false)
    }
    @Published private var attitudeTouching = false
    @Published private var rollTouching = false
    var manualTouching: Bool { leftTouching || rightTouching || attitudeTouching || rollTouching }

    func setManualGear(_ gear: ManualGear) {
        guard !manualTouching else { return }
        manualGear = gear
        haptics.play(.mode)
    }

    @Published var leftTouching: Bool = false
    @Published var rightRaw: Double = 0.0
    @Published var rightTouching: Bool = false
    /// 右杆固定补 Z 轴（0=X，1=Y，2=Z）。
    @Published var rightLockedAxis: Int = TeleopAxes.rightAxisDim
    @Published var attitudeNorm: [Double] = [0.0, 0.0, 0.0]
    @Published var combined = CombinedLinearOutput()
    @Published var vLinNorm: [Double] = [0.0, 0.0, 0.0]
    @Published var lastSentSeq: Int = 0

    private var pitchYawNorm: [Double] = [0.0, 0.0] // [pitch, yaw]
    private var rollRaw: Double = 0.0

    // MARK: - IMU / 姿态同步
    @Published var imuSendEnabled: Bool = false
    @Published var imuAvailable: Bool = false
    @Published var imuCalibrated: Bool = false
    @Published var calibBusy: Bool = false
    @Published var imuSyncActive: Bool = false

    @Published private(set) var spatialEnabled = false
    @Published private(set) var trackingStatus = ""
    var fastTranslation: Bool { followGear == .fast }
    @Published var translationGain: Double = [0.25, 0.5, 1.0].first(where: {
        $0 == UserDefaults.standard.double(forKey: "translationGain")
    }) ?? 0.5 {
        didSet { UserDefaults.standard.set(translationGain, forKey: "translationGain") }
    }
    @Published var translationLocks = 0
    private var beginPending = false
    var trackingErrorMM: Double { (spatial?.errorMeters ?? 0) * 1000 }
    var translationReadout: String {
        guard let control = spatial else { return "" }
        func xyz(_ value: SIMD3<Double>) -> String {
            String(format: "%+.0f  %+.0f  %+.0f", value.x * 1000, value.y * 1000, value.z * 1000)
        }
        let source = pivot == nil ? "手机 XYZ  " : "补偿 XYZ  "
        return source + xyz(control.input) + " mm\n指令 XYZ  " + xyz(control.velocity) + " mm/s"
    }

    @Published private(set) var pivot: WristPivot?
    @Published private(set) var pivotPrompt = ""
    @Published private(set) var pivotSeconds = 0
    private var previewOrigin: SIMD3<Double>?
    @Published private(set) var pivotPreview = ""
    private var previewTime = 0.0
    private var pivotFrames: [CameraPose] = []
    private var pivotStart = 0.0
    private var pivotAttempt = 0
    var pivotBusy: Bool { pivotSeconds > 0 }
    var canSetPivot: Bool {
        spatialEnabled && !teleopActive && !beginPending && !calibBusy && !imuSyncActive && !gripperBusy
    }

    func startPivotFit() {
        guard canSetPivot, !pivotBusy else { return }
        guard let pose = tracker.current else {
            pivotPrompt = "请等待定位正常，再开始标定"
            return
        }
        clearPivot()
        pivotAttempt += 1
        let attempt = pivotAttempt
        pivotFrames.removeAll()
        pivotStart = pose.time
        pivotSeconds = 8
        pivotPrompt = "保持握姿，手腕支在桌面上"
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self] in
            guard let self = self, self.pivotBusy, self.pivotAttempt == attempt else { return }
            self.cancelPivotFit("采样超时，请检查相机定位")
        }
    }

    func cancelPivotFit(_ message: String = "") {
        pivotSeconds = 0
        pivotPrompt = message
        pivotFrames.removeAll()
    }

    func clearPivot() {
        guard canSetPivot else { return }
        cancelPivotFit()
        previewOrigin = nil
        pivotPreview = ""
        pivot = nil
    }

    func resetPivotPreview() {
        guard let pivot = pivot, let pose = tracker.current else { return }
        previewOrigin = pose.position + pose.rotation * pivot.lever
    }

    private func collectPivot(_ pose: CameraPose) {
        guard pivotBusy else {
            if let pivot = pivot, canSetPivot, pose.time - previewTime >= 0.15 {
                previewTime = pose.time
                let point = pose.position + pose.rotation * pivot.lever
                if let origin = previewOrigin {
                    let d = point - origin
                    pivotPreview = String(format: "补偿后位移 %.1f mm", sqrt(d.x*d.x + d.y*d.y + d.z*d.z) * 1000)
                } else { previewOrigin = point }
            }
            return
        }
        guard canSetPivot else { cancelPivotFit("标定已中断"); return }
        let elapsed = pose.time - pivotStart
        guard elapsed >= 1 else { return }
        if elapsed < 8 {
            let remaining = Int(ceil(8 - elapsed))
            if remaining != pivotSeconds {
                pivotSeconds = remaining
                pivotPrompt = elapsed < 4.5 ? "固定手腕，缓慢左右转动约 ±25°" : "固定手腕，缓慢上下俯仰约 ±25°"
            }
            if let last = pivotFrames.last, pose.time - last.time < 0.035 { return }
            pivotFrames.append(pose)
            return
        }
        do {
            let fit = try WristPivot.fit(pivotFrames)
            pivot = fit
            resetPivotPreview()
            cancelPivotFit(String(format: "补偿已启用 · 拟合误差 %.1f mm", fit.rms * 1000))
        } catch WristPivot.FitError.insufficientMotion {
            cancelPivotFit("转动范围不足，请分别左右转动和上下俯仰")
        } catch {
            cancelPivotFit("中心移动过多，请支稳手腕后重试")
        }
    }

    private let tracker = SpatialTracker()
    private var spatial: SpatialControl?
    private var linearLimit = 0.0
    private var feedbackAt = -1.0
    private var feedbackRate = 0.0
    var feedbackText: String {
        guard connected else { return "PC 未连接" }
        guard hasEeBase else { return "未收到 XYZ" }
        guard feedbackAt >= 0 else { return "无有效回读时间戳" }
        let ms = max(0, now - feedbackAt) * 1000
        if ms >= 200 { return String(format: "回读超时 %.0f ms", ms) }
        return String(format: "回读 %.0f Hz · %.0f ms 前", feedbackRate, ms)
    }
    private var feedbackStamp: Double?
    private var releaseAt: Double?
    @Published private(set) var settling = false
    private var actualPosition: SIMD3<Double>? {
        guard hasEeBase, feedbackStamp != nil, now - feedbackAt < 0.20 else { return nil }
        return SIMD3(eePosBase[0], eePosBase[1], eePosBase[2])
    }

    func setSpatial(_ enabled: Bool) {
        guard enabled != spatialEnabled else { return }
        clearImuCalibration()
        clearInputs()
        spatialEnabled = enabled
        lastError = ""
        if enabled {
            tracker.start()
        } else {
            cancelPivotFit()
            previewOrigin = nil
            pivotPreview = ""
            pivot = nil
            tracker.stop()
            trackingStatus = ""
        }
    }

    private func stopSpatial(_ reason: String) {
        clearImuCalibration()
        clearInputs()
        lastError = reason
        if teleopActive { sendZeroOnce(deadman: true) }
        haptics.play(.warning)
    }

    private func anchorSpatial() -> Bool {
        guard let pose = tracker.current, let actual = actualPosition,
              let control = SpatialControl(pose, robot: actual, speedLimit: linearLimit, pivot: pivot, fast: fastTranslation) else {
            stopSpatial("请保持手机朝前，检查定位与末端回读后重新校准")
            return false
        }
        spatial = control
        return true
    }

    @Published private(set) var clutch = false
    @Published var gain = UserDefaults.standard.double(forKey: "imuGain").clampedGain {
        didSet { UserDefaults.standard.set(gain, forKey: "imuGain") }
    }
    @Published var locks = UserDefaults.standard.integer(forKey: "imuLocks") {
        didSet { UserDefaults.standard.set(locks, forKey: "imuLocks") }
    }
    @Published private(set) var recording = false
    @Published private(set) var recordURL: URL?
    @Published private(set) var actionRecordURL: URL?
    private var actionRows: [String] = []
    private var snapshots: [Int: [String: Any]] = [:]
    private var rawPad = [0.0, 0.0, 0.0, 0.0]
    private var workspaceLow: [Double]?
    private var workspaceHigh: [Double]?

    private func snapshot() -> [String: Any] {
        var frame: [String: Any] = ["phone_mono": now, "control_hz": controlHz,
            "source": jogging ? "jog" : (imuSyncActive ? (spatialEnabled ? "6d" : "imu") : "manual"),
            "gear": (imuSyncActive ? followGear : manualGear).rawValue,
            "stick_raw": rawPad + [rightRaw, rollRaw], "linear_intent": scaledLinear,
            "angular_intent": scaledAngular, "actual_gripper": gripperValue]
        frame["travel_ratio"] = travelShift.ratio
        frame["turn_ratio"] = turnShift.ratio
        if let step = jog {
            frame["jog_goal"] = step.goal.position + step.goal.quaternion
        }
        if let sample = latestImu, imuSyncActive {
            frame["imu_raw"] = sample.quat
            frame["imu_filtered"] = sample.filtered
            frame["imu_mono"] = sample.time
            frame["orientation_intent"] = trajectory.output
            if let spatial = spatial {
                let v = spatial.offset
                frame["translation_intent"] = [v.x, v.y, v.z]
                if let pose = tracker.current {
                    frame["camera_xyz"] = [pose.position.x, pose.position.y, pose.position.z]
                    frame["camera_mono"] = pose.time
                }
            }
        }
        if let actual = observation {
            frame["observed_pose"] = actual.position + actual.quaternion
            frame["observed_mono"] = feedbackStamp
        }
        return frame
    }

    private func updateMetrics() {
        guard let e = engine else { return }
        let ping = rtt > 0 && now - lastPong < 2 ? String(format: "%.0f ms", rtt * 1000) : "—"
        let timing = String(format: "%.0f Hz · RTT ", controlHz) + ping
        if poseOutput {
            metrics = String(format: "误差 %.1f mm %.1f° · 余量 %.0f%% · ",
                e.errors.position * 1000, e.errors.rotation * 180 / .pi, e.scale * 100) + timing
        } else { metrics = timing }
        var near = false
        if let lo = workspaceLow, let hi = workspaceHigh, let p = observation?.position,
           lo.count == 3, hi.count == 3 {
            near = (0..<3).contains { min(p[$0] - lo[$0], hi[$0] - p[$0]) < 0.015 }
        }
        let level = near || e.scale < 0.25 ? 2 : (e.scale < 0.65 ? 1 : 0)
        if level > 0 && now - lastCue > (level > cueLevel ? 0.7 : 2.0) {
            haptics.play(level == 2 ? .edge : .travel)
            lastCue = now
            if imuSyncActive && hapticLevel != .off { quietUntil = now + 0.065 }
        }
        cueLevel = level
    }
    private var exportID = UUID()
    private var rows: [String] = []

    func toggleRecording() {
        recording.toggle()
        if recording {
            exportID = UUID()
            rows.removeAll()
            actionRows.removeAll()
            snapshots.removeAll()
            actionRecordURL = nil
            recordURL = nil
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("imu-\(UUID()).csv")
        let frames = rows
        let actions = actionRows
        let actionFile = url.deletingLastPathComponent().appendingPathComponent("actions-\(exportID).jsonl")
        let id = exportID
        DispatchQueue.global(qos: .utility).async {
            let result = Result {
                let header = "time,w,x,y,z,speed,acceleration,fw,fx,fy,fz,active,tw,tx,ty,tz\n"
                try (header + frames.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
                if !actions.isEmpty {
                    try (actions.joined(separator: "\n") + "\n").write(to: actionFile, atomically: true, encoding: .utf8)
                }
                return url
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.exportID == id else { return }
                switch result {
                case .success(let file):
                    self.recordURL = file
                    self.actionRecordURL = actions.isEmpty ? nil : actionFile
                case .failure(let error): self.lastError = error.localizedDescription
                }
            }
        }
    }

    private var trajectory = AttitudeTrajectory(QuatMath.identity)
    private var lastTick = 0.0
    private var nextRaw = 0.0
    private var tapUntil = 0.0
    private var stationary = CalibrationWindow()
    private var calibrationPhone: [Double]?
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var fresh: ImuSample? {
        guard let sample = latestImu, now - sample.time < 0.12 else { return nil }
        return sample
    }
    var diagnostics: String {
        guard let sample = fresh else { return "等待 IMU" }
        let mode = clutch ? "离合保持" : (sample.locked ? "静止" : "运动")
        return String(format: "%.0f Hz · %.1f°/s · ", sample.hz,
                      QuatMath.norm(sample.rotationRate) * 180 / .pi) + mode
    }

    func setClutch(_ held: Bool) {
        guard imuSyncActive else { return }
        if held {
            recoveryPressed = followPaused
            releaseAt = nil
            settling = false
            clutch = true
            trajectory = AttitudeTrajectory(trajectory.output)
            spatial?.hold()
            if (spatialEnabled || direct) && teleopActive { sendZeroOnce(deadman: true) }
        } else if clutch {
            guard !followPaused || recoveryPressed else { return }
            recoveryPressed = false
            if spatialEnabled || followPaused {
                // Wait for braking and a new robot sample before choosing the new origin.
                releaseAt = now
                settling = true
            } else {
                guard let sample = fresh else { invalidateMotion(); return }
                qPhone0 = sample.filtered
                qEef0 = trajectory.output
                lastTick = 0
                clutch = false
            }
        }
    }

    private func resumeSpatialIfReady(_ sample: ImuSample, tick: Double) {
        guard let release = releaseAt else { return }
        guard tick - release < 2 else {
            if followPaused {
                releaseAt = nil
                settling = false
                lastError = pauseMessage
                return
            }
            stopSpatial("重新接管超时，请稳住手机并重新校准")
            return
        }
        guard tick - release >= 0.15, feedbackAt > release, stationary.ready,
              let current = eeQuatBase, (0.9...1.1).contains(QuatMath.norm(current)),
              actualPosition != nil, fsm == "RUNNING",
              !spatialEnabled || anchorSpatial() else { return }
        clearPause()
        qPhone0 = sample.filtered
        qEef0 = QuatMath.normalize(current)
        trajectory = AttitudeTrajectory(current)
        releaseAt = nil
        settling = false
        clutch = false
        lastTick = 0
    }

    private func invalidateMotion() {
        if direct && imuSyncActive && teleopActive {
            pauseAction("IMU 采样中断")
            return
        }
        if imuSyncActive && teleopActive { sendZeroOnce(deadman: true) }
        clearImuCalibration()
        haptics.play(.warning)
        lastError = "IMU 数据中断，请重新校准"
    }

    private let imu = ImuMotion()
    /// 独立 IMU 姿态窗口订阅的可视化状态（不触发主界面重绘）。
    let imuVisual = ImuVisualState()
    private var latestImu: ImuSample?
    private var imuSeq: Int = 0
    private var qPhone0: [Double]?
    private var qEef0: [Double]?
    private var pendingCalibReqId: String?
    private var calibCounter: Int = 0
    private var lastVisualPublishMs: Double = 0.0

    @Published private(set) var actionMode = ActionMode.pose
    @Published private(set) var actionPreview = ""
    private var engine: ActionEngine?
    var canChangeAction: Bool { !beginPending && !teleopActive && !manualTouching && !imuSyncActive }
    func chooseAction(_ mode: ActionMode) {
        guard canChangeAction else { return }
        actionMode = mode
        lastError = ""
    }

    private var direct: Bool { actionMode != .legacy }
    private var poseOutput: Bool { actionMode == .pose || actionMode == .delta }

    private func sendAction(_ data: [String: Any], urgent: Bool) {
        var packet = data
        packet["type"] = "robot_action"
        packet["version"] = 1
        packet["mode"] = actionMode.rawValue
        packet["session_id"] = sessionId
        packet["seq"] = seq
        packet["frame"] = "base"
        packet["ts_ms"] = Int(Date().timeIntervalSince1970 * 1000)
        if data["deadman"] as? Bool == true {
            if seq % 3 == 0 || actionPreview.isEmpty {
                updateMetrics()
                let xyz = (data["position"] ?? data["action"] ?? data["linear"]) as? [Double] ?? []
                let units = actionMode == .twist ? "mm/s" : "mm"
                actionPreview = xyz.prefix(3).map { String(format: "%+.1f", $0 * 1000) }.joined(separator: " ") + " " + units
            }
        } else {
            engine?.reset()
            if !actionPreview.isEmpty { actionPreview = ""; metrics = "" }
        }
        if recording {
            snapshots = snapshots.filter { $0.key >= seq - 3 }
            snapshots[seq] = snapshot()
        }
        client.send(packet, urgent: urgent)
    }

    private func emitControl(_ payload: [String: Any], urgent: Bool) {
        guard direct else { client.send(payload, urgent: urgent); return }
        let linear = payload["v_lin_norm"] as? [Double] ?? [0, 0, 0]
        let angular = payload["v_ang_norm"] as? [Double] ?? [0, 0, 0]
        let q = payload["q_target"] as? [Double]
        if (q == nil && QuatMath.norm(linear) == 0 && QuatMath.norm(angular) == 0) ||
            (imuSyncActive && (clutch || now < tapUntil)) {
            sendAction(["deadman": false], urgent: urgent)
            return
        }
        guard let stamp = feedbackStamp, let p = actualPosition, let measured = eeQuatBase,
              (0.9...1.1).contains(QuatMath.norm(measured)), let grip = gripperKnownTarget else {
            pauseAction("末端或夹爪回读超时")
            return
        }
        let actual = EndEffectorPose(position: [p.x, p.y, p.z], quaternion: QuatMath.normalize(measured))
        let position = spatialEnabled && imuSyncActive && poseOutput ? spatial?.positionGoal : nil
        let lock = position == nil && QuatMath.norm(linear) < 1e-9
        guard var fields = engine?.generate(mode: actionMode, time: now, actual: actual,
                linear: linear, angular: angular, orientation: q, position: position,
                gripper: grip, lockXYZ: lock, smooth: manualGear == .smart, angularCap: angularCeiling) else {
            pauseAction(engine?.interruption ?? "动作未就绪")
            return
        }
        fields["deadman"] = true
        fields["feedback_mono"] = stamp
        sendAction(fields, urgent: urgent)
    }

    @Published private(set) var followPaused = false
    private var manualPaused = false
    private var pauseMessage = ""
    private var recoveryPressed = false

    private func pauseAction(_ reason: String) {
        guard teleopActive, !followPaused, !manualPaused else { return }
        cancelJog()
        if imuSyncActive {
            followPaused = true
            clutch = true
            releaseAt = nil
            settling = false
            spatial?.hold()
            pauseMessage = reason + " · 已暂停，稳住手机后按一下离合"
        } else {
            manualPaused = true
            pauseMessage = reason + " · 已暂停，请松开全部摇杆后重新操作"
        }
        lastError = pauseMessage
        sendZeroOnce(deadman: false)
        haptics.play(.warning)
    }

    private func clearPause() {
        if lastError == pauseMessage { lastError = "" }
        pauseMessage = ""
        followPaused = false
        recoveryPressed = false
        manualPaused = false
    }

    private func rejectAction(_ reason: String) {
        endTeleop(reason: "action_interrupted")
        lastError = reason
        haptics.play(.warning)
    }

    private let client = TeleopClient()
    private var sessionId: String = UUID().uuidString
    private var seq: Int = 0
    private var timer: Timer?

    init() {
        haptics.level = hapticLevel
        tracker.onPose = { [weak self] pose in self?.collectPivot(pose) }
        tracker.onStatus = { [weak self] status, ready in
            guard let self = self, self.spatialEnabled else { return }
            if self.trackingStatus != status { self.trackingStatus = status }
            if !ready { self.previewOrigin = nil; self.pivotPreview = "" }
            if !ready && self.pivotBusy { self.cancelPivotFit("定位中断，请重新标定") }
            if !ready && self.imuSyncActive {
                self.stopSpatial(status + "，需重新校准")
            }
        }
        client.onActionSubmitted = { [weak self] text in
            guard let self = self, self.recording else { return }
            var row = text
            if var packet = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                if let number = packet["seq"] as? Int {
                    packet["trace"] = self.snapshots.removeValue(forKey: number)
                } else {
                    packet["trace"] = self.snapshot()
                    packet["session_id"] = self.sessionId
                    packet["last_motion_seq"] = self.seq
                }
                if JSONSerialization.isValidJSONObject(packet), let data = try? JSONSerialization.data(withJSONObject: packet) {
                    row = String(decoding: data, as: UTF8.self)
                }
            }
            self.actionRows.append(row)
            if self.actionRows.count >= 6000 { self.toggleRecording() }
        }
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
        imu.onAvailability = { [weak self] ok in
            self?.imuAvailable = ok
        }
        imu.onSample = { [weak self] sample in
            self?.handleImuSample(sample)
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
        imu.start()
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
        jog = nil
        repeatJog = nil
        jogging = false
        previousTick = 0
        metrics = ""
        serverLinear = 0
        serverAngular = 0
        engine = nil
        actionPreview = ""
        UIApplication.shared.isIdleTimerDisabled = false
        connected = false
        connectionText = reason
        beginPending = false
        teleopActive = false
        teleopText = "未开始"
        gripperBusy = false
        gripperTarget = nil
        pendingGripperReqId = nil
        gripperDeadline = nil
        gripperAckReceivedAt = nil
        gripperStableValue = nil
        gripperStableSince = nil
        gripperKnownTarget = nil
        gripperPreviousKnownTarget = nil
        hasEeBase = false
        eePosBase = [0.0, 0.0, 0.0]
        eeQuatBase = nil
        if recording { toggleRecording() }
        stationary = CalibrationWindow()
        feedbackAt = -1
        feedbackStamp = nil
        feedbackRate = 0
        rtt = 0
        nextPing = 0
        setSpatial(false)
        imu.stop()
        imuAvailable = false
        latestImu = nil
        lastVisualPublishMs = 0.0
        clearImuCalibration()
        imuVisual.quat = QuatMath.identity
        clearInputs()
    }

    // MARK: - 遥操作会话

    func toggleTeleop() {
        guard !pivotBusy else { return }
        guard !beginPending else { return }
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
        warningActive = false
        beginPending = true
        let request = sessionId
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, self.beginPending, self.sessionId == request else { return }
            self.disconnect()
            self.lastError = "遥操作开始超时，请重新连接"
        }
        teleopText = "请求开始…"
        lastError = ""
        var requestData: [String: Any] = [
            "type": "teleop_begin",
            "session_id": sessionId,
            "client": "ios",
            "version": direct ? 3 : 2,
            "ts_ms": Int(Date().timeIntervalSince1970 * 1000.0)
        ]
        if direct { requestData["action_mode"] = actionMode.rawValue }
        client.send(requestData)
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
        jog = nil
        repeatJog = nil
        jogging = false
        previousTick = 0
        metrics = ""
        serverLinear = 0
        serverAngular = 0
        engine = nil
        actionPreview = ""
        UIApplication.shared.isIdleTimerDisabled = false
        beginPending = false
        teleopActive = false
        teleopText = message
        clearImuCalibration()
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

    private func sendTick(urgent: Bool = false) {
        guard teleopActive, connected else { return }
        seq += 1
        lastSentSeq = seq
        let tickTime = now
        let elapsed = max(0, tickTime - shiftTick)
        shiftTick = tickTime
        travelShift.advance(to: drive.travel, dt: elapsed, seconds: drive.shiftSeconds)
        turnShift.advance(to: drive.turn, dt: elapsed, seconds: drive.shiftSeconds)
        if !urgent {
            if previousTick > 0 && tickTime > previousTick {
                let hz = min(60, 1 / (tickTime - previousTick))
                controlHz = controlHz == 0 ? hz : controlHz * 0.85 + hz * 0.15
            }
            previousTick = tickTime
        }
        if direct && !urgent && tickTime >= nextPing {
            pingTime = tickTime
            nextPing = tickTime + 1
            client.send(["type": "ping", "ts": tickTime])
        }
        if jogging { jogTick(); return }
        if manualPaused || followPaused {
            if manualPaused && !manualTouching { clearPause() }
            if followPaused, let sample = fresh { resumeSpatialIfReady(sample, tick: now) }
            sendAction(["deadman": false], urgent: urgent)
            return
        }
        var payload: [String: Any] = [
            "type": "teleop_twist",
            "session_id": sessionId,
            "seq": seq,
            "ts_ms": Int(Date().timeIntervalSince1970 * 1000.0),
            "deadman": true,
            "frame": "base",
            "v_lin_norm": scaledLinear
        ]
        if imuSyncActive {
            let tick = now
            if direct && lastTick > 0 && tick - lastTick >= 0.12 {
                pauseAction("控制帧间隔过长")
                return
            }
            guard let sample = fresh, let phone = qPhone0, let base = qEef0,
                  lastTick == 0 || tick - lastTick < 0.12 else {
                invalidateMotion()
                return
            }
            if spatialEnabled && clutch {
                guard tracker.current != nil, actualPosition != nil else {
                    stopSpatial("离合期间定位或回读丢失，请重新校准")
                    return
                }
                lastTick = tick
                resumeSpatialIfReady(sample, tick: tick)
                payload["v_lin_norm"] = [0.0, 0.0, 0.0]
                payload["v_ang_norm"] = [0.0, 0.0, 0.0]
                payload["ori_mode"] = "manual"
                emitControl(payload, urgent: false)
                return
            }
            if !clutch && abs(QuatMath.dot(phone, sample.filtered)) < 0.10 {
                clearImuCalibration()
                haptics.play(.warning)
                lastError = "手机旋转接近半圈，请重新校准"
                sendZeroOnce(deadman: true)
                return
            }
            if spatialEnabled {
                guard let pose = tracker.current, let actual = actualPosition, let stamp = feedbackStamp else {
                    if direct && tracker.current != nil { pauseAction("机械臂回读超时") }
                    else { stopSpatial("定位或机械臂回读超时，请重新校准") }
                    return
                }
                var command = [0.0, 0.0, 0.0]
                if !clutch && tick >= max(tapUntil, quietUntil) && lastTick > 0 {
                    guard let v = spatial?.command(pose, actual: actual, gain: translationGain * followFactor,
                                                   elapsed: tick - lastTick, locks: translationLocks, generatePose: poseOutput,
                                                   smart: smartFollow, adaptive: adaptiveGain, assist: intentAssist,
                                                   angularSpeed: QuatMath.norm(sample.rotationRate), prediction: prediction,
                                                   ratio: travelShift.ratio, cap: linearCeiling) else {
                        if direct { pauseAction("移动幅度或跟随误差过大") }
                        else { stopSpatial("移动幅度或跟随误差过大，请重新校准") }
                        return
                    }
                    command = v
                } else {
                    spatial?.hold()
                }
                payload["feedback_mono"] = stamp
                payload["v_lin_norm"] = command
            }
            if !clutch && tick >= max(tapUntil, quietUntil) && lastTick > 0 {
                trajectory.advance(phone: sample.filtered, reference: phone, base: base,
                                   gain: gain * followFactor, locks: locks, elapsed: tick - lastTick,
                                   maxSpeed: angularCeiling,
                                   maxAccel: engine?.limits.angularAcceleration ?? 6,
                                   measured: direct ? eeQuatBase : nil,
                                   smart: smartFollow, adaptive: adaptiveGain, assist: intentAssist,
                                   translationSpeed: spatial?.phoneSpeed ?? 0, prediction: prediction,
                                   ratio: turnShift.ratio)
            }
            lastTick = tick
            let qTarget = trajectory.output
            payload["v_ang_norm"] = [0.0, 0.0, 0.0]
            payload["ori_mode"] = "imu"
            payload["q_target"] = qTarget
        } else {
            payload["v_ang_norm"] = scaledAngular
            payload["ori_mode"] = "manual"
        }
        emitControl(payload, urgent: urgent)
    }

    private func sendZeroOnce(deadman: Bool) {
        guard connected else { return }
        seq += 1
        lastSentSeq = seq
        if direct {
            sendAction(["deadman": false], urgent: true)
            return
        }
        client.send([
            "type": "teleop_twist",
            "session_id": sessionId,
            "seq": seq,
            "ts_ms": Int(Date().timeIntervalSince1970 * 1000.0),
            "deadman": deadman,
            "frame": "base",
            "v_lin_norm": [0.0, 0.0, 0.0],
            "v_ang_norm": [0.0, 0.0, 0.0],
            "ori_mode": "manual"
        ], urgent: true)
    }

    // MARK: - IMU 采样与姿态同步

    private func handleImuSample(_ sample: ImuSample) {
        if let previous = latestImu, sample.time - previous.time > 0.12 {
            stationary = CalibrationWindow()
            // 6D takes fresh phone and robot anchors at engagement, so an idle
            // sampling gap must not erase an already completed handshake.
            if imuSyncActive || calibBusy || (imuCalibrated && !spatialEnabled) { invalidateMotion() }
        }
        latestImu = sample
        if recording {
            var values = [sample.time] + sample.quat
            values.append(QuatMath.norm(sample.rotationRate))
            values.append(QuatMath.norm(sample.userAccel))
            values += sample.filtered
            values.append(imuSyncActive ? 1 : 0)
            values += trajectory.output
            rows.append(values.map { String($0) }.joined(separator: ","))
            if rows.count >= 6000 { toggleRecording() }
        }
        stationary.push(sample.quat, time: sample.time, speed: QuatMath.norm(sample.rotationRate),
                        acceleration: QuatMath.norm(sample.userAccel))
        if calibBusy {
            if pendingCalibReqId == nil {
                requestCalibrationIfStable()
            } else if !stationary.ready {
                calibrationPhone = nil
            }
        }
        // 独立 IMU 窗口可视化：约 25Hz 刷新，不发布到主 ViewModel 的 @Published 字段
        if sample.tsMs - lastVisualPublishMs >= 40.0 || lastVisualPublishMs == 0.0 {
            lastVisualPublishMs = sample.tsMs
            publishImuVisual(sample.quat)
        }
        guard imuSendEnabled, connected, sample.time >= nextRaw else { return }
        nextRaw = max(sample.time, nextRaw + 1.0 / 30)
        if nextRaw == sample.time { nextRaw += 1.0 / 30 }
        imuSeq += 1
        client.send([
            "type": "imu_sample",
            "ts_ms": sample.tsMs,
            "seq": imuSeq,
            "ref_frame": "xArbitraryZVertical",
            "quat": sample.quat,
            "rpy_deg": sample.rpyDeg,
            "rotation_rate": sample.rotationRate,
            "gravity": sample.gravity,
            "user_accel": sample.userAccel
        ])
    }

    /// 已校准时显示“基座系下相对校准基准的手机姿态”，未校准时显示手机原始姿态。
    private func publishImuVisual(_ phoneQuat: [Double]) {
        if let q0 = qPhone0 {
            imuVisual.quat = QuatMath.imuBaseDeltaQuat(qPhone0: q0, qPhoneCur: phoneQuat)
        } else {
            imuVisual.quat = QuatMath.normalize(phoneQuat)
        }
    }

    func toggleImuSend() {
        imuSendEnabled.toggle()
        if imuSendEnabled {
            imu.start()
            if !imuAvailable {
                lastError = "设备不支持运动传感器"
            }
        }
    }

    /// 姿态校准：向 PC 请求当前末端基座四元数 q_eef0，同时记录手机当前姿态 q_phone0。
    func calibrateAttitude() {
        guard !pivotBusy else { return }
        guard connected else {
            lastError = "请先连接电脑端服务"
            return
        }
        guard !imuSyncActive, !calibBusy else { return }
        if !imuAvailable || fresh == nil {
            imu.stop()
            latestImu = nil
            imu.start()
        }
        guard imuAvailable else {
            lastError = "IMU 不可用，请检查运动权限"
            return
        }
        clearImuCalibration()
        stationary = CalibrationWindow()
        calibCounter += 1
        let attempt = calibCounter
        calibBusy = true
        lastError = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self = self, self.calibCounter == attempt, self.calibBusy,
                  self.pendingCalibReqId == nil else { return }
            self.calibBusy = false
            self.lastError = self.fresh == nil ? "未收到 IMU 数据，请检查运动权限" : "手机未稳定，请按校准后静止半秒"
        }
    }

    private func requestCalibrationIfStable() {
        guard let mean = stationary.mean, fresh != nil else { return }
        calibrationPhone = mean
        let reqId = "calib-\(Int(Date().timeIntervalSince1970 * 1000.0))-\(calibCounter)"
        pendingCalibReqId = reqId
        client.send([
            "type": "teleop_imu_calib",
            "req_id": reqId,
            "ts_ms": Int(Date().timeIntervalSince1970 * 1000.0)
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self, self.pendingCalibReqId == reqId else { return }
            self.calibBusy = false
            self.pendingCalibReqId = nil
            self.lastError = "姿态校准超时，请检查 PC 端服务"
        }
    }

    var spatialBlock: String? {
        guard spatialEnabled, imuCalibrated, !imuSyncActive else { return nil }
        if linearLimit == 0 { return "已校准 · 请更新并重启 PC 服务，确认 vel_frame 为 base" }
        if tracker.current == nil { return "已校准 · " + trackingStatus }
        if feedbackStamp == nil { return "已校准 · 未收到回读时间戳，请更新并重启 PC 服务" }
        if actualPosition == nil { return "已校准 · 位置回读超时，请检查网络和机械臂连接" }
        if !teleopActive || fsm != "RUNNING" { return "已校准 · 请点顶栏「开始遥操作」" }
        if !stationary.ready { return "已校准 · 稳住手机约半秒后开始跟随" }
        return nil
    }

    func toggleImuSync() {
        guard !pivotBusy else { return }
        if imuSyncActive {
            disableImuSync()
            return
        }
        guard connected else {
            lastError = "请先连接电脑端服务"
            return
        }
        guard imuAvailable, imuCalibrated, latestImu != nil else {
            lastError = "请先完成姿态校准，再开启姿态同步"
            return
        }
        guard var base = qEef0, let sample = fresh else { invalidateMotion(); return }
        if spatialEnabled {
            guard spatialBlock == nil else { return }
            guard let current = eeQuatBase,
                  (0.9...1.1).contains(QuatMath.norm(current)) else {
                lastError = "请稳住手机并检查末端姿态回读"
                return
            }
            guard anchorSpatial() else { return }
            base = QuatMath.normalize(current)
            qEef0 = base
            qPhone0 = sample.filtered
        }
        engine?.reset()
        trajectory = AttitudeTrajectory(base)
        lastTick = 0
        imuSyncActive = true
        rollRaw = 0.0
        pitchYawNorm = [0.0, 0.0]
        recomputeAttitude()
        lastError = ""
        haptics.play(.mode)
        quietUntil = now + 0.08
    }

    private func disableImuSync() {
        if teleopActive { sendZeroOnce(deadman: true) }
        clearImuCalibration()
    }

    /// 切换回主控页时调用：自动关闭 IMU 姿态同步，恢复手动姿态控制。
    func stopImuSyncForPageSwitch() {
        if imuSyncActive && teleopActive { sendZeroOnce(deadman: true) }
        setSpatial(false)
        if imuSyncActive || calibBusy || imuCalibrated { clearImuCalibration() }
    }

    /// 供 IMU 独立窗口展示当前将发送的末端目标姿态。
    func imuTargetQuatNow() -> [Double]? {
        currentImuTargetQuat()
    }

    private func clearImuCalibration() {
        clearPause()
        spatial = nil
        releaseAt = nil
        settling = false
        clutch = false
        calibrationPhone = nil
        imuSyncActive = false
        imuCalibrated = false
        qPhone0 = nil
        qEef0 = nil
        calibBusy = false
        pendingCalibReqId = nil
        rollRaw = 0.0
        pitchYawNorm = [0.0, 0.0]
        recomputeAttitude()
        lastVisualPublishMs = 0.0
        if let sample = latestImu {
            publishImuVisual(sample.quat)
        } else {
            imuVisual.quat = QuatMath.identity
        }
    }

    private func currentImuTargetQuat() -> [Double]? {
        guard imuCalibrated, fresh != nil else { return nil }
        return imuSyncActive ? trajectory.output : qEef0
    }

    var calibrationHint: String {
        pendingCalibReqId == nil ? "校准中 · 请稳住手机约半秒" : "校准中 · 正在读取机械臂姿态"
    }

    var imuStatusText: String {
        if imuSyncActive { return "姿态同步: 同步中" }
        if calibBusy { return "姿态同步: 校准中" }
        if imuCalibrated { return "姿态同步: 已校准" }
        return "姿态同步: 未校准"
    }

    var canToggleImuSync: Bool {
        connected && imuAvailable && (imuCalibrated || imuSyncActive)
    }

    var rollEnabled: Bool {
        !imuSyncActive
    }

    // MARK: - 前后台切换

    func handleScenePhase(_ phase: ScenePhase) {
        if phase != .active { cancelJog() }
        if phase != .active && pivotBusy { cancelPivotFit("标定已中断") }
        if phase == .background { setSpatial(false) }
        guard phase != .active else { return }
        if beginPending {
            disconnect()
            return
        }
        // 退到后台 / 锁屏：立即发零速 + 结束遥操作，避免残留指令
        if teleopActive {
            endTeleop(reason: "app_background")
        }
        clearInputs()
    }

    // MARK: - 摇杆回调

    func leftChanged(dx: Double, dyUp: Double) {
        haptics.update(.xy, dx, dyUp)
        rawPad[0] = dx; rawPad[1] = dyUp
        leftTouching = true
        leftOutput = manualGear == .smart ? xyStick.pad(dx, dyUp) : TeleopMath.left(dx: dx, dyUp: dyUp)
        recomputeLinear()
    }

    func leftEnded() {
        guard leftTouching else { return }
        rawPad[0] = 0; rawPad[1] = 0
        leftTouching = false
        leftOutput = LeftStickOutput()
        recomputeLinear()
        if !imuSyncActive { sendTick(urgent: true) }
        xyStick = SmartStick()
        haptics.end(.xy)
    }

    func rightBegan() {
        rightTouching = true
    }

    func rightChanged(_ raw: Double) {
        haptics.update(.z, raw)
        rightTouching = true
        rightRaw = min(max(raw, -1.0), 1.0)
        recomputeLinear()
    }

    func rightEnded() {
        guard rightTouching else { return }
        rightTouching = false
        rightRaw = 0.0
        recomputeLinear()
        if !imuSyncActive { sendTick(urgent: true) }
        haptics.end(.z)
    }

    func attitudeChanged(dx: Double, dyUp: Double) {
        guard !imuSyncActive else { return }
        haptics.update(.attitude, dx, dyUp)
        rawPad[2] = dx; rawPad[3] = dyUp
        attitudeTouching = true
        var v = TeleopMath.attitude(dx: dx, dyUp: dyUp)
        if manualGear == .smart {
            let pad = attitudeStick.pad(dx, dyUp)
            v = [0, pad.direction[0] * pad.magnitude, pad.direction[1] * pad.magnitude]
        }
        pitchYawNorm = [v.count > 1 ? v[1] : 0.0, v.count > 2 ? v[2] : 0.0]
        recomputeAttitude()
    }

    func attitudeEnded() {
        guard attitudeTouching else { return }
        rawPad[2] = 0; rawPad[3] = 0
        attitudeTouching = false
        pitchYawNorm = [0.0, 0.0]
        recomputeAttitude()
        if !imuSyncActive { sendTick(urgent: true) }
        attitudeStick = SmartStick()
        haptics.end(.attitude)
    }

    func rollChanged(_ raw: Double) {
        guard !imuSyncActive else { return }
        haptics.update(.roll, raw)
        rollTouching = true
        rollRaw = min(max(raw, -1.0), 1.0)
        recomputeAttitude()
    }

    func rollEnded() {
        guard rollTouching else { return }
        rollTouching = false
        rollRaw = 0.0
        recomputeAttitude()
        if !imuSyncActive { sendTick(urgent: true) }
        haptics.end(.roll)
    }

    private func recomputeAttitude() {
        if imuSyncActive {
            attitudeNorm = [0.0, 0.0, 0.0]
            return
        }
        let combinedAngles = TeleopMath.attitudeWithRoll(
            pitchYaw: [0.0, pitchYawNorm[0], pitchYawNorm[1]],
            rollRaw: rollRaw
        )
        attitudeNorm = TeleopMath.manualOutput(combinedAngles, gear: manualGear).map { freezeRotation ? 0 : $0 * sensitivity }
    }

    private func recomputeLinear() {
        let shapedRight = TeleopMath.shapeLinear(rightRaw)
        combined = TeleopMath.combine(left: leftOutput, rightSigned: shapedRight)
        vLinNorm = TeleopMath.manualOutput(combined.vLinNorm, gear: manualGear).map { freezeTranslation ? 0 : $0 * sensitivity }
    }

    /// 布局编辑时调用，清空当前摇杆输入。
    func clearAllInputs() {
        let shouldStop = manualTouching && teleopActive && !imuSyncActive
        clearInputs()
        if shouldStop { sendZeroOnce(deadman: true) }
    }

    private func clearInputs() {
        xyStick = SmartStick()
        attitudeStick = SmartStick()
        haptics.reset()
        rollTouching = false
        rawPad[2] = 0; rawPad[3] = 0
        attitudeTouching = false
        rawPad[0] = 0; rawPad[1] = 0
        leftTouching = false
        rightTouching = false
        leftOutput = LeftStickOutput()
        rightRaw = 0.0
        rollRaw = 0.0
        pitchYawNorm = [0.0, 0.0]
        attitudeNorm = [0.0, 0.0, 0.0]
        recomputeLinear()
    }

    // MARK: - 夹爪单按钮（下一步动作文案 + 实际回读同步）

    var canOperateGripper: Bool {
        connected && !pivotBusy && !gripperBusy && (fsm == "ENABLED" || (fsm == "RUNNING" && teleopActive))
    }

    var gripperNextAction: String {
        // 优先按最近一次目标值切换：目标=0（闭合/夹持）时下一步一定是张开，
        // 即使夹爪被物体挡住、回读无法到 0 也不会卡在“闭合夹爪”。
        let reference: Double
        if let target = gripperKnownTarget {
            reference = target
        } else {
            reference = gripperValue
        }
        return reference < 0.5 ? "open" : "close"
    }

    var gripperButtonTitle: String {
        if gripperBusy { return "运动中…" }
        return gripperNextAction == "open" ? "张开夹爪" : "闭合夹爪"
    }

    var gripperStatusText: String {
        if gripperValue >= 0.85 { return "已张开" }
        if gripperValue <= 0.15 { return "已闭合" }
        if let target = gripperKnownTarget, target <= 0.5 { return "夹持中" }
        return "中间开度"
    }

    func tapGripper() {
        guard canOperateGripper else { return }
        if imuSyncActive {
            tapUntil = now + 0.10
            trajectory.hold()
        }
        haptics.play(.contact, tracking: imuSyncActive)
        let action = gripperNextAction
        let target = action == "open" ? (engine?.limits.open ?? 1.0) : (engine?.limits.close ?? 0.0)
        gripperCounter += 1
        let reqId = "g-\(Int(Date().timeIntervalSince1970 * 1000.0))-\(gripperCounter)"

        gripperPreviousKnownTarget = gripperKnownTarget
        gripperKnownTarget = target
        pendingGripperReqId = reqId
        gripperTarget = target
        gripperBusy = true
        gripperDeadline = Date().addingTimeInterval(1.5)
        gripperAckReceivedAt = nil
        gripperStableValue = nil
        gripperStableSince = nil

        client.send([
            "type": "gripper_cmd",
            "req_id": reqId,
            "action": action,
            "value": target,
            "ts_ms": Int(Date().timeIntervalSince1970 * 1000.0)
        ], urgent: true)
    }

    // MARK: - 服务端消息

    private func handleMessage(_ msg: [String: Any]) {
        guard let type = msg["type"] as? String else { return }
        switch type {
        case "pong":
            if let sent = doubleValue(msg["client_ts"]), abs(sent - pingTime) < 0.0001 {
                let elapsed = now - sent
                if elapsed > 0 && elapsed < 1 { rtt = elapsed; lastPong = now }
            }
        case "state":
            if let f = msg["fsm"] as? String {
                fsm = f
            }
            if let g = doubleValue(msg["gripper"]) {
                gripperValue = min(max(g, 0.0), 1.0)
            }
            // 非在途命令时，用服务端 target_gripper 同步“下一步动作”依据；
            // 兼容不含该字段的旧服务端（此时退回回读值）。
            if !gripperBusy, let tg = doubleValue(msg["target_gripper"]) {
                gripperKnownTarget = min(max(tg, 0.0), 1.0)
            }
            // 优先读取机器人基座坐标系下的末端位置，不再显示世界系 ee_pos
            if let base = doubleArray(msg["ee_pos_base"]), base.count >= 3,
               base.prefix(3).allSatisfy({ $0.isFinite }) {
                if let stamp = doubleValue(msg["feedback_mono"]), stamp.isFinite,
                   msg["connected"] as? Bool == true {
                    if stamp > (feedbackStamp ?? -1) {
                        let arrival = now
                        let dt = arrival - feedbackAt
                        if feedbackAt >= 0 && dt > 0.005 {
                            feedbackRate = feedbackRate == 0 ? 1 / dt : 0.85 * feedbackRate + 0.15 / dt
                        }
                        feedbackStamp = stamp
                        feedbackAt = arrival
                    } else if stamp < (feedbackStamp ?? -1) {
                        return
                    }
                } else {
                    feedbackAt = -1
                }
                eePosBase = Array(base.prefix(3))
                hasEeBase = true
            } else {
                feedbackAt = -1
                hasEeBase = false
            }
            if let q = doubleArray(msg["ee_quat_base"]), q.count == 4 {
                eeQuatBase = q
            } else {
                eeQuatBase = nil
            }
            if spatialEnabled && imuSyncActive {
                guard let current = eeQuatBase, (0.9...1.1).contains(QuatMath.norm(current)),
                      actualPosition != nil, fsm == "RUNNING" else {
                    if direct && fsm == "RUNNING" { pauseAction("机械臂回读异常") }
                    else { stopSpatial("机械臂状态异常，请检查回读并重新校准") }
                    return
                }
                if !clutch && QuatMath.norm(rotationError(trajectory.output, current)) > 0.52 {
                    if direct { pauseAction("末端姿态跟随误差过大") }
                    else { stopSpatial("末端姿态跟随误差过大，请重新校准") }
                    return
                }
            }
            syncGripperFromState()

        case "teleop_ack":
            let action = msg["action"] as? String ?? ""
            let ok = (msg["ok"] as? Bool) ?? false
            if action == "begin" {
                guard beginPending, !ok || msg["session_id"] as? String == sessionId else { return }
                beginPending = false
                if ok {
                    if direct {
                        guard doubleValue(msg["action_version"]) == 1,
                              msg["action_mode"] as? String == actionMode.rawValue,
                              let config = msg["config"] as? [String: Any],
                              let limits = ActionLimits(config: config) else {
                            client.send(["type": "teleop_end", "session_id": sessionId, "reason": "unsupported_actions"])
                            lastError = "PC 不支持该动作格式，请更新服务或选择旧版兼容"
                            teleopText = "未开始"
                            return
                        }
                        workspaceLow = doubleArray(config["workspace_min"])
                        workspaceHigh = doubleArray(config["workspace_max"])
                        engine = ActionEngine(limits: limits)
                        linearLimit = limits.linear
                    }
                    let profile = msg["config"] as? [String: Any]
                    serverLinear = doubleValue(profile?["v_max"]) ?? 0
                    serverAngular = doubleValue(profile?["w_max"]) ?? 0
                    travelShift = AutoShift(drive.travel)
                    turnShift = AutoShift(drive.turn)
                    shiftTick = now
                    clearInputs()
                    teleopActive = true
                    teleopText = "遥操作中"
                    UIApplication.shared.isIdleTimerDisabled = true
                    startTimer()
                } else {
                    teleopText = "开始失败"
                    lastError = (msg["error"] as? String) ?? "teleop_begin 失败"
                }
            } else if action == "end" && !beginPending && teleopActive {
                stopLocalTeleop(message: "已结束")
            }

        case "teleop_status":
            let active = (msg["active"] as? Bool) ?? false
            let sid = msg["session_id"] as? String ?? ""
            if teleopActive && sid == sessionId {
                let warning = !(msg["motion_warning"] as? String ?? "").isEmpty
                if warning && !warningActive {
                    haptics.play(.warning)
                    if imuSyncActive && hapticLevel != .off { quietUntil = now + 0.12 }
                    if (msg["ik_fail_count"] as? Int ?? 0) > 0 {
                        let id = sessionId
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                            guard let self = self, self.teleopActive, self.sessionId == id else { return }
                            self.haptics.play(.edge)
                            if self.imuSyncActive && self.hapticLevel != .off { self.quietUntil = self.now + 0.08 }
                        }
                    }
                }
                warningActive = warning
            }
            if !active && teleopActive && (sid.isEmpty || sid == sessionId) {
                let reason = msg["reason"] as? String ?? "server_stopped"
                stopLocalTeleop(message: "遥操作已停止（\(reason)）")
                if reason == "position_drift" { lastError = "旋转时末端偏移过大，已停控，请检查机械臂姿态" }
            }

        case "teleop_imu_calib_ack":
            let req = msg["req_id"] as? String
            guard let pending = pendingCalibReqId, req == pending else { return }
            let ok = (msg["ok"] as? Bool) ?? false
            if ok,
               let q = doubleArray(msg["quat"]), q.count == 4,
               (0.9...1.1).contains(QuatMath.norm(q)),
               let phone = calibrationPhone, let sample = fresh, stationary.ready,
               QuatMath.norm(rotationError(sample.quat, phone)) < 0.01 {
                linearLimit = 0
                if msg["vel_frame"] as? String == "base",
                   let limit = doubleValue(msg["v_max"]), (0.005...0.5).contains(limit) {
                    linearLimit = limit
                }
                qEef0 = QuatMath.normalize(q)
                qPhone0 = QuatMath.normalize(phone)
                imuCalibrated = true
                haptics.play(.success)
                calibBusy = false
                pendingCalibReqId = nil
                lastError = ""
                lastVisualPublishMs = 0.0
                publishImuVisual(phone) // 校准瞬间相对旋转为 0，可视化回到基准姿态
            } else {
                imuCalibrated = false
                calibBusy = false
                pendingCalibReqId = nil
                lastError = (msg["error"] as? String) ?? (ok ? "校准时手机移动，请稳住后重试" : "PC 未返回有效末端姿态")
            }

        case "joint_ack":
            if let action = msg["action"] as? String, action == "gripper" {
                let req = msg["req_id"] as? String
                let ok = (msg["ok"] as? Bool) ?? true
                if gripperBusy && req == pendingGripperReqId {
                    if !ok {
                        gripperKnownTarget = gripperPreviousKnownTarget
                        gripperBusy = false
                        gripperTarget = nil
                        pendingGripperReqId = nil
                        gripperDeadline = nil
                        gripperAckReceivedAt = nil
                        gripperStableValue = nil
                        gripperStableSince = nil
                        lastError = (msg["error"] as? String) ?? "夹爪指令失败"
                    } else {
                        // 已受理：以服务端实际映射的目标值为准，继续按回读等待到位或夹持停稳
                        if let v = doubleValue(msg["value"]) {
                            let clipped = min(max(v, 0.0), 1.0)
                            gripperTarget = clipped
                            gripperKnownTarget = clipped
                        }
                        gripperDeadline = Date().addingTimeInterval(1.2)
                        gripperAckReceivedAt = Date()
                        gripperStableValue = gripperValue
                        gripperStableSince = Date()
                    }
                }
            }

        case "error":
            if direct && teleopActive && msg["code"] as? String == "teleop_rejected" {
                let reason = msg["message"] as? String ?? "动作无效"
                switch reason {
                case "stale_feedback": pauseAction("PC 收到的回读已超时")
                case "target_outside_workspace": pauseAction("已到工作空间边界")
                default: rejectAction("动作已被拒绝 · " + reason)
                }
                return
            }
            if spatialEnabled && imuSyncActive && msg["code"] as? String == "teleop_rejected" {
                stopSpatial("PC 拒绝控制命令，请检查延迟和回读后重新校准")
                return
            }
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
            haptics.play(.success)
            if imuSyncActive && hapticLevel != .off { quietUntil = now + 0.09 }
            finishGripperCommand()
            return
        }
        // 收到服务端受理回执后，若回读连续 0.5s 基本不变，视为夹到物体停住（正常夹持）
        // 或张开受阻，按回读同步并结束“运动中…”，不再报错卡住。
        if gripperAckReceivedAt != nil {
            if let last = gripperStableValue {
                if abs(gripperValue - last) <= 0.004 {
                    if let since = gripperStableSince, Date().timeIntervalSince(since) >= 0.50 {
                        let target = gripperTarget ?? 0.0
                        let isClose = target <= 0.5
                        finishGripperCommand()
                        if !isClose {
                            lastError = "夹爪未完全张开，已按回读同步"
                        }
                        return
                    }
                } else {
                    gripperStableValue = gripperValue
                    gripperStableSince = Date()
                }
            } else {
                gripperStableValue = gripperValue
                gripperStableSince = Date()
            }
        }
        if let deadline = gripperDeadline, Date() > deadline {
            let target = gripperTarget ?? 0.0
            let isClose = target <= 0.5
            finishGripperCommand()
            if !isClose {
                lastError = "夹爪未在预期时间内张开，已按回读同步"
            }
        }
    }

    private func finishGripperCommand() {
        gripperBusy = false
        gripperTarget = nil
        pendingGripperReqId = nil
        gripperDeadline = nil
        gripperAckReceivedAt = nil
        gripperStableValue = nil
        gripperStableSince = nil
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
private extension Double {
    var clampedGain: Double { (0.2...1.5).contains(self) ? self : 1 }
}
