import Foundation

/// 极简 WebSocket 客户端（文本 JSON 帧），所有回调统一派发到主线程。
final class TeleopClient: NSObject, URLSessionWebSocketDelegate {
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?
    var onError: ((String) -> Void)?
    var onMessage: (([String: Any]) -> Void)?

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var currentURL: URL?

    func connect(url: URL) {
        disconnect()
        currentURL = url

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
        currentURL = nil
    }

    func send(_ dict: [String: Any]) {
        guard let t = task, t.state == .running else { return }
        guard JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else { return }
        t.send(.string(text)) { [weak self] error in
            guard let error = error else { return }
            DispatchQueue.main.async {
                self?.onError?("发送失败: \(error.localizedDescription)")
            }
        }
    }

    private func receiveLoop(task t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self = self, self.task === t else { return }
            switch result {
            case .failure(let error):
                DispatchQueue.main.async {
                    self.onClose?()
                    self.onError?("连接断开: \(error.localizedDescription)")
                }
            case .success(let message):
                switch message {
                case .string(let text):
                    if let data = text.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        DispatchQueue.main.async {
                            self.onMessage?(obj)
                        }
                    }
                case .binary:
                    break
                @unknown default:
                    break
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
            self.onClose?()
        }
    }
}