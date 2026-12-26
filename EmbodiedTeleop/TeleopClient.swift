import Foundation

/// 极简 WebSocket 客户端（文本 JSON 帧），所有回调统一派发到主线程。
final class TeleopClient: NSObject, URLSessionWebSocketDelegate {
    var onActionSubmitted: ((String) -> Void)?
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?
    var onError: ((String) -> Void)?
    var onMessage: (([String: Any]) -> Void)?

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var motionInFlight = false
    private var pendingMotion: (payload: [String: Any], queued: TimeInterval)?
    private var rawInFlight = false

    func connect(url: URL) {
        disconnect()

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 5.0
        config.waitsForConnectivity = false
        let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = s

        let t = s.webSocketTask(with: url)
        task = t
        t.resume()
        receiveLoop(task: t)
    }

    func disconnect() {
        let old = task
        task = nil
        old?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
        session = nil
        motionInFlight = false
        pendingMotion = nil
        rawInFlight = false
    }

    // Keep only the newest unsent motion. Stop packets bypass the slot.
    func send(_ dict: [String: Any], urgent: Bool = false) {
        guard let t = task, t.state == .running else { return }
        let kind = dict["type"] as? String
        let motion = (kind == "teleop_twist" || kind == "robot_action") && !urgent
        let raw = kind == "imu_sample"
        if urgent || kind == "teleop_end" { pendingMotion = nil }
        if motion && motionInFlight {
            pendingMotion = (dict, ProcessInfo.processInfo.systemUptime)
            return
        }
        if raw && (rawInFlight || pendingMotion != nil) { return }
        guard JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else { return }
        if kind == "robot_action" || kind == "gripper_cmd" { onActionSubmitted?(text) }
        if motion { motionInFlight = true }
        if raw { rawInFlight = true }
        t.send(.string(text)) { [weak self] error in
            DispatchQueue.main.async {
                guard let self = self, self.task === t else { return }
                if let error = error {
                    self.disconnect()
                    self.onClose?()
                    self.onError?("发送失败: \(error.localizedDescription)")
                    return
                }
                if raw { self.rawInFlight = false }
                if motion {
                    self.motionInFlight = false
                    let next = self.pendingMotion
                    self.pendingMotion = nil
                    if let next = next, ProcessInfo.processInfo.systemUptime - next.queued < 0.08 {
                        self.send(next.payload)
                    }
                }
            }
        }
    }

    private func receiveLoop(task t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.task === t else { return }
                    self.disconnect()
                    self.onClose?()
                    self.onError?("连接断开: \(error.localizedDescription)")
                }
            case .success(let message):
                // 只有文本状态帧才切主线程解析回调；相机二进制帧直接丢弃并立刻继续收包，
                // 不再把视频帧塞进主队列，避免拖慢 teleop 状态刷新导致 200ms 回读超时。
                if case .string(let text) = message,
                   let data = text.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, self.task === t else { return }
                        self.onMessage?(obj)
                    }
                }
                self.receiveLoop(task: t)
            }
        }
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession,
                    webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.task === webSocketTask else { return }
            self.onOpen?()
        }
    }

    func urlSession(_ session: URLSession,
                    webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
                    reason: Data?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.task === webSocketTask else { return }
            self.disconnect()
            self.onClose?()
        }
    }
}