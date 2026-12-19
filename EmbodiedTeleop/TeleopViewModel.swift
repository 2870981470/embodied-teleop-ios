import Foundation
import SwiftUI
import UIKit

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

    @Published private(set) var precision = false
    @Published private var attitudeTouching = false
    @Published private var rollTouching = false
    var manualTouching: Bool { leftTouching || rightTouching || attitudeTouching || rollTouching }

    func togglePrecision() {
        guard !manualTouching else { return }
        precision.toggle()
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
    @Published var translationGain = 0.5
    @Published var translationLocks = 0
    private var beginPending = false
    var trackingErrorMM: Double { (spatial?.errorMeters ?? 0) * 1000 }
    private let tracker = SpatialTracker()
    private var spatial: SpatialControl?
    private var linearLimit = 0.0
    private var feedbackAt = -1.0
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
              let control = SpatialControl(pose, robot: actual, speedLimit: linearLimit) else {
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
    private var exportID = UUID()
    private var rows: [String] = []

    func toggleRecording() {
        recording.toggle()
        if recording {
            exportID = UUID()
            rows.removeAll()
            recordURL = nil
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("imu-\(UUID()).csv")
        let frames = rows
        let id = exportID
        DispatchQueue.global(qos: .utility).async {
            let result = Result {
                let header = "time,w,x,y,z,speed,acceleration,fw,fx,fy,fz,active,tw,tx,ty,tz\n"
                try (header + frames.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
                return url
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.exportID == id else { return }
                switch result {
                case .success(let file): self.recordURL = file
                case .failure(let error): self.lastError = error.localizedDescription
                }
            }
        }
    }

    private var trajectory = AttitudeTrajectory(QuatMath.identity)
    private var lastTick = 0.0
    private var nextRaw = 0.0
    private var tapUntil = 0.0
    private var stationary: [ImuSample] = []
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
            releaseAt = nil
            settling = false
            clutch = true
            trajectory = AttitudeTrajectory(trajectory.output)
            spatial?.hold()
            if spatialEnabled && teleopActive { sendZeroOnce(deadman: true) }
        } else if clutch {
            if spatialEnabled {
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
            stopSpatial("重新接管超时，请稳住手机并重新校准")
            return
        }
        guard tick - release >= 0.15, feedbackAt > release, sample.locked,
              let current = eeQuatBase, (0.9...1.1).contains(QuatMath.norm(current)),
              anchorSpatial() else { return }
        qPhone0 = sample.filtered
        qEef0 = QuatMath.normalize(current)
        trajectory = AttitudeTrajectory(current)
        releaseAt = nil
        settling = false
        clutch = false
        lastTick = 0
    }

    private func invalidateMotion() {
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

    private let client = TeleopClient()
    private var sessionId: String = UUID().uuidString
    private var seq: Int = 0
    private var timer: Timer?

    init() {
        haptics.level = hapticLevel
        tracker.onStatus = { [weak self] status, ready in
            guard let self = self, self.spatialEnabled else { return }
            if self.trackingStatus != status { self.trackingStatus = status }
            if !ready && (self.imuCalibrated || self.calibBusy) {
                self.stopSpatial(status + "，需重新校准")
            }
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
        stationary.removeAll()
        feedbackAt = -1
        feedbackStamp = nil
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
        client.send([
            "type": "teleop_begin",
            "session_id": sessionId,
            "client": "ios",
            "version": 2,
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
        var payload: [String: Any] = [
            "type": "teleop_twist",
            "session_id": sessionId,
            "seq": seq,
            "ts_ms": Int(Date().timeIntervalSince1970 * 1000.0),
            "deadman": true,
            "frame": "base",
            "v_lin_norm": vLinNorm
        ]
        if imuSyncActive {
            let tick = now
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
                client.send(payload)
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
                    stopSpatial("定位或机械臂回读超时，请重新校准")
                    return
                }
                var command = [0.0, 0.0, 0.0]
                if !clutch && tick >= tapUntil && lastTick > 0 {
                    guard let v = spatial?.command(pose, actual: actual, gain: translationGain,
                                                   elapsed: tick - lastTick, locks: translationLocks) else {
                        stopSpatial("移动幅度或跟随误差过大，请重新校准")
                        return
                    }
                    command = v
                } else {
                    spatial?.hold()
                }
                payload["feedback_mono"] = stamp
                payload["v_lin_norm"] = command
            }
            if !clutch && tick >= tapUntil && lastTick > 0 {
                trajectory.advance(phone: sample.filtered, reference: phone, base: base,
                                   gain: gain, locks: locks, elapsed: tick - lastTick)
            }
            lastTick = tick
            let qTarget = trajectory.output
            payload["v_ang_norm"] = [0.0, 0.0, 0.0]
            payload["ori_mode"] = "imu"
            payload["q_target"] = qTarget
        } else {
            payload["v_ang_norm"] = attitudeNorm
            payload["ori_mode"] = "manual"
        }
        client.send(payload, urgent: urgent)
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
            "v_ang_norm": [0.0, 0.0, 0.0],
            "ori_mode": "manual"
        ], urgent: true)
    }

    // MARK: - IMU 采样与姿态同步

    private func handleImuSample(_ sample: ImuSample) {
        if let previous = latestImu, sample.time - previous.time > 0.12 {
            stationary.removeAll()
            if imuCalibrated || calibBusy { invalidateMotion() }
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
        if sample.locked {
            stationary.append(sample)
            if stationary.count > 12 { stationary.removeFirst() }
        } else {
            stationary.removeAll()
            if calibBusy { calibrationPhone = nil }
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
        guard connected else {
            lastError = "请先连接电脑端服务"
            return
        }
        guard imuAvailable, latestImu != nil else {
            lastError = "IMU 尚未就绪，请稍后重试"
            return
        }
        if spatialEnabled && (tracker.current == nil || actualPosition == nil) {
            lastError = "等待定位与位置回读，请确认 PC 服务已更新"
            return
        }
        guard !imuSyncActive, !calibBusy, fresh != nil, stationary.count >= 6 else {
            lastError = "请先关闭同步并稳住手机约半秒，再校准"
            return
        }
        clearImuCalibration()
        var mean = stationary[0].quat
        for (i, sample) in stationary.enumerated().dropFirst() {
            let step = rotationError(sample.quat, mean).map { $0 / Double(i + 1) }
            mean = QuatMath.mul(QuatMath.exp(step), mean)
        }
        calibrationPhone = mean
        calibCounter += 1
        let reqId = "calib-\(Int(Date().timeIntervalSince1970 * 1000.0))-\(calibCounter)"
        pendingCalibReqId = reqId
        calibBusy = true
        imuCalibrated = false
        lastError = ""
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

    func toggleImuSync() {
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
            guard teleopActive && fsm == "RUNNING" else {
                lastError = "请先开始遥操作，再开启六自由度跟随"
                return
            }
            guard sample.locked, let current = eeQuatBase,
                  (0.9...1.1).contains(QuatMath.norm(current)) else {
                lastError = "请稳住手机并检查末端姿态回读"
                return
            }
            guard anchorSpatial() else { return }
            base = QuatMath.normalize(current)
            qEef0 = base
            qPhone0 = sample.filtered
        }
        trajectory = AttitudeTrajectory(base)
        lastTick = 0
        imuSyncActive = true
        rollRaw = 0.0
        pitchYawNorm = [0.0, 0.0]
        recomputeAttitude()
        lastError = ""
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
        leftTouching = true
        leftOutput = TeleopMath.left(dx: dx, dyUp: dyUp)
        recomputeLinear()
    }

    func leftEnded() {
        guard leftTouching else { return }
        leftTouching = false
        leftOutput = LeftStickOutput()
        recomputeLinear()
        if !imuSyncActive { sendTick(urgent: true) }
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
        attitudeTouching = true
        let v = TeleopMath.attitude(dx: dx, dyUp: dyUp)
        pitchYawNorm = [v.count > 1 ? v[1] : 0.0, v.count > 2 ? v[2] : 0.0]
        recomputeAttitude()
    }

    func attitudeEnded() {
        guard attitudeTouching else { return }
        attitudeTouching = false
        pitchYawNorm = [0.0, 0.0]
        recomputeAttitude()
        if !imuSyncActive { sendTick(urgent: true) }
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
        attitudeNorm = TeleopMath.manualOutput(combinedAngles, precision: precision)
    }

    private func recomputeLinear() {
        let shapedRight = TeleopMath.shapeLinear(rightRaw)
        combined = TeleopMath.combine(left: leftOutput, rightSigned: shapedRight)
        vLinNorm = TeleopMath.manualOutput(combined.vLinNorm, precision: precision)
    }

    /// 布局编辑时调用，清空当前摇杆输入。
    func clearAllInputs() {
        let shouldStop = manualTouching && teleopActive && !imuSyncActive
        clearInputs()
        if shouldStop { sendZeroOnce(deadman: true) }
    }

    private func clearInputs() {
        haptics.reset()
        rollTouching = false
        attitudeTouching = false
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
        connected && !gripperBusy && (fsm == "ENABLED" || (fsm == "RUNNING" && teleopActive))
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
            trajectory = AttitudeTrajectory(trajectory.output)
        }
        haptics.play(.contact, tracking: imuSyncActive)
        let action = gripperNextAction
        let target = action == "open" ? 1.0 : 0.0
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
                        feedbackStamp = stamp
                        feedbackAt = now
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
                    stopSpatial("机械臂状态异常，请检查回读并重新校准")
                    return
                }
                if !clutch && QuatMath.norm(rotationError(trajectory.output, current)) > 0.52 {
                    stopSpatial("末端姿态跟随误差过大，请重新校准")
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
                    clearInputs()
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
            if teleopActive && sid == sessionId {
                let warning = !(msg["motion_warning"] as? String ?? "").isEmpty
                if warning && !warningActive { haptics.play(.warning) }
                warningActive = warning
            }
            if !active && teleopActive && (sid.isEmpty || sid == sessionId) {
                let reason = msg["reason"] as? String ?? "server_stopped"
                stopLocalTeleop(message: "遥操作已停止（\(reason)）")
            }

        case "teleop_imu_calib_ack":
            let req = msg["req_id"] as? String
            guard let pending = pendingCalibReqId, req == pending else { return }
            let ok = (msg["ok"] as? Bool) ?? false
            if ok,
               let q = doubleArray(msg["quat"]), q.count == 4,
               (0.9...1.1).contains(QuatMath.norm(q)),
               let phone = calibrationPhone, let sample = fresh, sample.locked,
               QuatMath.norm(rotationError(sample.quat, phone)) < 0.01 {
                if spatialEnabled {
                    guard msg["vel_frame"] as? String == "base",
                          let limit = doubleValue(msg["v_max"]), (0.005...0.5).contains(limit) else {
                        stopSpatial("请更新 PC 服务并将 vel_frame 设置为 base")
                        return
                    }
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
                lastError = (msg["error"] as? String) ?? "姿态校准失败：IMU 未就绪或机器人状态不可用"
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
            haptics.play(.success, tracking: imuSyncActive)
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
