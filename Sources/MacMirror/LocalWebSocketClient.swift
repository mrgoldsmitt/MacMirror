import Foundation

/// Secure WebSocket (`wss://<host>:<port>`) client matching `phoenix::LocalClientMessenger`:
/// - Ignores self-signed TLS certificate errors on SMART Board receivers (`QWebSocket::ignoreSslErrors()` / `VerifyNone`).
/// - Sends every JSON message strictly as a **WebSocket Binary Frame** (`QWebSocket::sendBinaryMessage`),
///   and accepts both binary and text JSON frames on receive.
public final class LocalWebSocketClient: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate, @unchecked Sendable {

    public enum WSError: Error, LocalizedError {
        case invalidURL(String)
        case timeout(String)
        case connectionClosed(String)
        case notConnected
        case serializationFailed

        public var errorDescription: String? {
            switch self {
            case .invalidURL(let url):
                return "Ungültige WebSocket-URL: \(url)"
            case .timeout(let host):
                return "Zeitüberschreitung beim Verbindungsaufbau zu \(host)"
            case .connectionClosed(let reason):
                return "WebSocket-Verbindung geschlossen: \(reason)"
            case .notConnected:
                return "WebSocket nicht verbunden."
            case .serializationFailed:
                return "JSON-Serialisierung für WebSocket fehlgeschlagen."
            }
        }
    }

    private let logger = FileLogger.shared
    private let stateLock = NSLock()
    private let delegateQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.name = "com.smarttech.smartmirrorapp.native.wss"
        return q
    }()

    private var urlSession: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var isOpenFlag: Bool = false
    private var explicitlyDisconnected: Bool = false

    public var onMessage: (@Sendable ([String: Any]) -> Void)?
    public var onDisconnect: (@Sendable (String) -> Void)?

    public override init() {
        super.init()
    }

    deinit {
        disconnect()
    }

    public func connect(host: String, port: UInt16 = 8443, timeout: TimeInterval = 3.0) async throws {
        disconnect()

        guard let url = URL(string: "wss://\(host):\(port)") else {
            throw WSError.invalidURL("wss://\(host):\(port)")
        }

        stateLock.withLock {
            explicitlyDisconnected = false
            isOpenFlag = false
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = 0
        // Bypass system HTTP proxy for direct LAN receiver connections
        cfg.connectionProxyDictionary = [:]

        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: delegateQueue)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 16 * 1024 * 1024

        stateLock.withLock {
            self.urlSession = session
            self.webSocketTask = task
        }

        logger.log(.info, category: "WSS", "Öffne lokale WebSocket-Verbindung zu \(url.absoluteString) (Timeout \(timeout)s)…")

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            self?.finishOpenContinuation(with: .failure(WSError.timeout(url.absoluteString)))
        }

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                stateLock.withLock {
                    self.openContinuation = continuation
                }
                task.resume()
            }
            timeoutTask.cancel()
        } catch {
            timeoutTask.cancel()
            disconnect()
            throw error
        }

        startReceiveLoop(for: task)
    }

    public func send(jsonObject: [String: Any]) async throws {
        guard let task = stateLock.withLock({ isOpenFlag ? webSocketTask : nil }) else {
            throw WSError.notConnected
        }
        guard JSONSerialization.isValidJSONObject(jsonObject),
              let data = try? JSONSerialization.data(withJSONObject: jsonObject) else {
            throw WSError.serializationFailed
        }

        if let text = String(data: data, encoding: .utf8) {
            let subject = (jsonObject["subject"] as? String) ?? "unknown"
            logger.log(.debug, category: "WSS-TX", "[\(subject)] \(text.prefix(2000))")
        }

        // Send strictly as WebSocket Binary Frame matching LocalClientMessenger::send -> QWebSocket::sendBinaryMessage
        try await task.send(.data(data))
    }

    public func disconnect() {
        let (task, session, pendingCont) = stateLock.withLock { () -> (URLSessionWebSocketTask?, URLSession?, CheckedContinuation<Void, Error>?) in
            explicitlyDisconnected = true
            isOpenFlag = false
            let t = webSocketTask
            let s = urlSession
            let c = openContinuation
            webSocketTask = nil
            urlSession = nil
            openContinuation = nil
            return (t, s, c)
        }
        pendingCont?.resume(throwing: WSError.connectionClosed("Abgebrochen"))
        task?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
    }

    private func finishOpenContinuation(with result: Result<Void, Error>) {
        let cont = stateLock.withLock { () -> CheckedContinuation<Void, Error>? in
            let c = openContinuation
            openContinuation = nil
            if case .success = result {
                isOpenFlag = true
            }
            return c
        }
        guard let cont else { return }
        switch result {
        case .success:
            cont.resume()
        case .failure(let error):
            cont.resume(throwing: error)
        }
    }

    private func startReceiveLoop(for task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let payloadData: Data?
                switch message {
                case .data(let data):
                    payloadData = data
                case .string(let str):
                    payloadData = str.data(using: .utf8)
                @unknown default:
                    payloadData = nil
                }

                if let data = payloadData {
                    if let rawText = String(data: data, encoding: .utf8) {
                        self.logger.log(.debug, category: "WSS-RX", String(rawText.prefix(2000)))
                    }
                    if let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                        self.onMessage?(dict)
                    }
                }
                if self.stateLock.withLock({ self.isOpenFlag && self.webSocketTask === task }) {
                    self.startReceiveLoop(for: task)
                }

            case .failure(let error):
                let shouldNotify = self.stateLock.withLock { () -> Bool in
                    let wasExplicit = self.explicitlyDisconnected
                    self.isOpenFlag = false
                    return !wasExplicit
                }
                if shouldNotify {
                    self.logger.log(.warn, category: "WSS", "Receive-Loop beendet: \(error.localizedDescription)")
                    self.onDisconnect?(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - URLSessionWebSocketDelegate & Self-Signed TLS

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        logger.log(.info, category: "WSS", "WebSocket Handshake erfolgreich (Protocol: \(`protocol` ?? "binary"))")
        finishOpenContinuation(with: .success(()))
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let reasonStr = reason.flatMap { String(data: $0, encoding: .utf8) } ?? "Code \(closeCode.rawValue)"
        finishOpenContinuation(with: .failure(WSError.connectionClosed(reasonStr)))
        let shouldNotify = stateLock.withLock { () -> Bool in
            let wasExplicit = explicitlyDisconnected
            isOpenFlag = false
            return !wasExplicit
        }
        if shouldNotify {
            logger.log(.info, category: "WSS", "WebSocket vom Empfänger geschlossen (\(reasonStr)).")
            onDisconnect?(reasonStr)
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        finishOpenContinuation(with: .failure(error))
        let shouldNotify = stateLock.withLock { () -> Bool in
            let wasOpen = isOpenFlag
            let wasExplicit = explicitlyDisconnected
            isOpenFlag = false
            return wasOpen && !wasExplicit
        }
        if shouldNotify {
            logger.log(.warn, category: "WSS", "WebSocket Task-Fehler: \(error.localizedDescription)")
            onDisconnect?(error.localizedDescription)
        }
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
