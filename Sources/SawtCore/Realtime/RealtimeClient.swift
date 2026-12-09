import Foundation

/// WebSocket client for a Realtime transcription session.
///
/// Callbacks run on `callbackQueue`. Events sent before the socket is open are
/// queued and sent once it opens.
public final class RealtimeClient: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    public static let transcriptionURL = URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!

    /// Called for every server event, with the parsed event and the raw JSON.
    public var onEvent: ((ServerEvent, Data) -> Void)?
    public var onOpen: (() -> Void)?
    /// Called once when the connection ends, with the error if it failed.
    public var onClose: ((Error?) -> Void)?

    public private(set) var openedAt: Date?
    public let createdAt = Date()

    private let apiKey: String
    private let url: URL
    private let callbackQueue: DispatchQueue
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var isOpen = false
    private var isClosed = false
    private var pending: [String] = []
    private var eventCounter = 0

    public init(apiKey: String, url: URL = RealtimeClient.transcriptionURL, callbackQueue: DispatchQueue = .main) {
        self.apiKey = apiKey
        self.url = url
        self.callbackQueue = callbackQueue
    }

    public var isUsable: Bool {
        lock.lock(); defer { lock.unlock() }
        return !isClosed
    }

    public func connect() {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: delegateQueue)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        lock.lock()
        self.session = session
        self.task = task
        lock.unlock()
        task.resume()
        receive()
    }

    /// Returns a new client event id, unique within this connection.
    public func nextEventId(_ prefix: String = "evt") -> String {
        lock.lock(); defer { lock.unlock() }
        eventCounter += 1
        return "sawt_\(prefix)_\(eventCounter)"
    }

    public func send(_ event: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: event),
              let text = String(data: data, encoding: .utf8) else { return }
        lock.lock()
        if isClosed { lock.unlock(); return }
        guard isOpen, let task else { pending.append(text); lock.unlock(); return }
        lock.unlock()
        task.send(.string(text)) { [weak self] error in
            if let error { self?.finish(error) }
        }
    }

    /// Sends `session.update`; returns the event id so an `error` can be matched to it.
    @discardableResult
    public func updateSession(_ config: TranscriptionConfig) -> String {
        let id = nextEventId("session")
        send(config.sessionUpdateEvent(eventId: id))
        return id
    }

    public func appendAudio(_ pcm16: Data) {
        guard !pcm16.isEmpty else { return }
        send(["type": "input_audio_buffer.append", "audio": pcm16.base64EncodedString()])
    }

    @discardableResult
    public func commit() -> String {
        let id = nextEventId("commit")
        send(["type": "input_audio_buffer.commit", "event_id": id])
        return id
    }

    public func clearBuffer() {
        send(["type": "input_audio_buffer.clear"])
    }

    public func close() {
        lock.lock()
        let task = self.task
        lock.unlock()
        task?.cancel(with: .normalClosure, reason: nil)
        finish(nil)
    }

    // MARK: - Private

    private func receive() {
        lock.lock(); let task = self.task; lock.unlock()
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.finish(error)
            case .success(let message):
                let data: Data?
                switch message {
                case .string(let s): data = s.data(using: .utf8)
                case .data(let d): data = d
                @unknown default: data = nil
                }
                if let data, let event = ServerEvent.parse(data) {
                    self.callbackQueue.async { self.onEvent?(event, data) }
                }
                self.receive()
            }
        }
    }

    private func finish(_ error: Error?) {
        lock.lock()
        if isClosed { lock.unlock(); return }
        isClosed = true
        pending.removeAll()
        let session = self.session
        lock.unlock()
        session?.invalidateAndCancel()
        callbackQueue.async { self.onClose?(error) }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didOpenWithProtocol protocol: String?) {
        lock.lock()
        isOpen = true
        openedAt = Date()
        let queued = pending
        pending.removeAll()
        lock.unlock()
        for text in queued {
            webSocketTask.send(.string(text)) { [weak self] error in
                if let error { self?.finish(error) }
            }
        }
        callbackQueue.async { self.onOpen?() }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let error: Error? = closeCode == .normalClosure ? nil
            : NSError(domain: "RealtimeClient", code: closeCode.rawValue,
                      userInfo: [NSLocalizedDescriptionKey: "WebSocket closed (\(closeCode.rawValue)) \(text)"])
        finish(error)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(error) }
    }
}
