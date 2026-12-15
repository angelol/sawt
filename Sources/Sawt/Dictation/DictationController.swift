import Cocoa
import SawtCore

/// Runs a dictation from right-Command press to the final text (R1–R6).
///
/// Everything here runs on the main thread. Transcripts are applied in order.
/// A new hold can buffer audio while the previous transcript is finishing.
final class DictationController {
    enum Phase { case idle, recording, finishing }

    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { onPhaseChange?(phase) } }
    }
    var onPhaseChange: ((Phase) -> Void)?

    let hotkey = HotkeyMonitor()
    private let recorder: AudioSource
    private let typer: TextSink
    private let contextSource: ContextSource
    private let cursorSource: CursorSource
    /// Process ID and name of the app that receives the text.
    private let frontmostApp: () -> (pid: pid_t, name: String)
    private let connections = ConnectionProvider()
    private var dictation: Dictation?
    /// Dictation whose final typing ops are still flushing on `typer`, so a late
    /// `onFocusLost` callback from that final burst still triggers clipboard fallback.
    private var finishingDictation: Dictation?
    private var queued: Dictation?
    private var nextId = 1
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []

    /// For the leading space (R6.4.3) when the app can't tell what is before the
    /// cursor: the app and last typed character of the previous dictation, and
    /// whether the user pressed a key or clicked since then.
    private var previous: (pid: pid_t, endsWithText: Bool)?
    private var inputSincePrevious = false

    /// Longest wait for the final transcript after the commit.
    private static let finalTimeout: TimeInterval = 30
    /// OCR gives up after this long and the dictation continues without context (R3.4).
    /// Audio is buffered meanwhile, so a longer wait delays the text but loses nothing.
    private static let contextTimeout: TimeInterval = 1.0
    /// Delay before running OCR and claiming a WebSocket, so accidental taps and
    /// fast shortcuts (right Cmd+C / right Cmd+Click) never capture or transmit screen text.
    /// Audio is buffered from keydown, so normal dictations lose no words.
    private static let holdDebounce: TimeInterval = 0.15
    /// Presses shorter than this are never committed (matches minimumCommitBytes).
    private static let minimumHoldDuration: TimeInterval = 0.1
    /// Upper bound on a single continuous hold so a missed release can never stream indefinitely.
    private static let maxRecordingDuration: TimeInterval = 30 * 60
    /// If the session isn't ready this long after starting, retry once on a new connection.
    private static let sessionReadyTimeout: TimeInterval = 4
    /// The API rejects a commit with less audio than this ("Expected at least 100ms").
    private static let minimumCommitBytes = AudioFormat.bytes(forMilliseconds: 100)

    /// State of one dictation.
    private final class Dictation {
        let id: Int
        let start = Date()
        let targetPid: pid_t
        let targetName: String
        var client: RealtimeClient?
        var sessionStarted = false
        var holdTimer: DispatchWorkItem?
        var maxDurationTimer: DispatchWorkItem?
        var contextDone = false
        var context: ScreenContext?
        var sessionEventId: String?
        var retriedWithoutContext = false
        /// session.update sent; audio is streamed right behind it (the socket keeps order).
        var streaming = false
        /// session.updated received.
        var sessionReady = false
        /// Audio sent before session.updated; resent if the connection has to be replaced.
        var unconfirmedAudio: [Data] = []
        var reconnected = false
        var commitEventId: String?
        var pendingAudio: [Data] = []
        var bytesSent = 0
        var released = false
        var releasedAt: Date?
        var committed = false
        var planner = TypingPlanner()
        var opsIssued = false
        var focusLost = false
        var finalTimer: DispatchWorkItem?
        var loggedFirstChunk = false
        var loggedFirstDelta = false

        init(id: Int, targetPid: pid_t, targetName: String) {
            self.id = id; self.targetPid = targetPid; self.targetName = targetName
        }

        var totalAudioBytes: Int { bytesSent + pendingAudio.reduce(0) { $0 + $1.count } }
        var holdDuration: TimeInterval { (releasedAt ?? Date()).timeIntervalSince(start) }

        func ms() -> Int { Int(Date().timeIntervalSince(start) * 1000) }
    }

    init(recorder: AudioSource = AudioRecorder(),
         typer: TextSink = Typer(),
         contextSource: ContextSource = ScreenContextSource(),
         cursorSource: CursorSource = AccessibilityCursorSource(),
         frontmostApp: @escaping () -> (pid: pid_t, name: String) = {
             let pid = Typer.focusedApplicationPid()
                 ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
                 ?? 0
             let app = NSRunningApplication(processIdentifier: pid)
                 ?? NSWorkspace.shared.frontmostApplication
             return (pid, app?.localizedName ?? "unknown app")
         }) {
        self.recorder = recorder
        self.typer = typer
        self.contextSource = contextSource
        self.cursorSource = cursorSource
        self.frontmostApp = frontmostApp
        hotkey.onPress = { [weak self] in self?.press() }
        hotkey.onRelease = { [weak self] in self?.release() }
        hotkey.onOtherKeyDuringHold = { [weak self] code, cmd in self?.otherKey(code: code, commandFlag: cmd) }
        hotkey.onMouseDownDuringHold = { [weak self] in self?.mouseDownDuringHold() }
        hotkey.onUserInput = { [weak self] in self?.inputSincePrevious = true }
        typer.onFocusLost = { [weak self] in
            guard let d = self?.dictation ?? self?.finishingDictation else { return }
            d.focusLost = true
            Log.info("dictation \(d.id): frontmost app changed; typing stopped")
        }
        let ws = NSWorkspace.shared.notificationCenter
        for (name, label) in [
            (NSWorkspace.willSleepNotification, "system sleep"),
            (NSWorkspace.screensDidSleepNotification, "screen sleep"),
            (NSWorkspace.sessionDidResignActiveNotification, "session resigned"),
        ] {
            workspaceObservers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.cancelForSystemEvent(label)
            })
        }
        distributedObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.cancelForSystemEvent("screen locked")
            }
        )
    }

    deinit {
        let ws = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { ws.removeObserver(observer) }
        let dist = DistributedNotificationCenter.default()
        for observer in distributedObservers { dist.removeObserver(observer) }
    }

    /// Starts listening for the hotkey. Returns false without the Accessibility permission.
    @discardableResult
    func start() -> Bool {
        let ok = hotkey.start()
        connections.prepareSpare(apiKey: Settings.shared.apiKey)
        return ok
    }

    #if DEBUG
    /// Opens the pre-opened connection without starting the hotkey (self-test).
    func prepareConnections() {
        connections.prepareSpare(apiKey: Settings.shared.apiKey)
    }
    #endif

    func settingsChanged() {
        connections.discardSpare()
        connections.prepareSpare(apiKey: Settings.shared.apiKey)
    }

    // MARK: - Hotkey

    func press() {
        guard phase != .recording, queued == nil else { return }
        guard Settings.shared.apiKey != nil else {
            Notifier.post("sawt: no API key", "Add your OpenAI API key in sawt's settings.", openSettings: true)
            return
        }
        let app = frontmostApp()
        let d = Dictation(id: nextId, targetPid: app.pid, targetName: app.name)
        nextId += 1
        // Bind each chunk to its recording, even if delivery runs after release.
        recorder.onChunk = { [weak self, weak d] data in
            DispatchQueue.main.async {
                guard let self, let d else { return }
                if self.queued === d { d.pendingAudio.append(data) }
                else if self.dictation === d { self.audioChunk(data) }
            }
        }
        // Microphone first, so the first words are recorded (R2.3).
        do {
            let device = Settings.shared.microphoneUID.flatMap(AudioRecorder.device(withUID:))
            try recorder.start(deviceID: device?.id)
            Log.debug("dictation \(d.id): +\(d.ms()) ms microphone started")
        } catch {
            Notifier.post("sawt: dictation failed", "Microphone could not be started: \(error.localizedDescription)")
            return
        }

        let maxTimer = DispatchWorkItem { [weak self, weak d] in
            guard let self, let d, !d.released, self.dictation === d || self.queued === d else { return }
            Log.info("dictation \(d.id): reached maximum recording duration; finishing")
            self.hotkey.resetHold()
            self.release()
        }
        d.maxDurationTimer = maxTimer
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, Self.maxRecordingDuration - d.holdDuration), execute: maxTimer)

        if phase == .finishing {
            queued = d
            phase = .recording
            Log.info("dictation \(d.id): buffering audio while previous dictation finishes")
        } else {
            activate(d)
        }
    }

    private func activate(_ d: Dictation) {
        dictation = d
        phase = d.released ? .finishing : .recording
        typer.begin(targetPid: d.targetPid)
        Log.debug("dictation \(d.id): right Command down, target \(d.targetName)")
        decideLeadingSpace(d)

        if d.released {
            DispatchQueue.main.async { [weak self] in self?.finishAfterRelease(d) }
            return
        }

        // Wait briefly before running OCR and claiming a WebSocket so brief
        // accidental taps and fast shortcuts never send screen text to OpenAI.
        let holdTimer = DispatchWorkItem { [weak self, weak d] in
            guard let self, let d, self.dictation === d, !d.released else { return }
            self.beginCaptureAndStream(d)
        }
        d.holdTimer = holdTimer
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, Self.holdDebounce - d.holdDuration), execute: holdTimer)
    }

    private func beginCaptureAndStream(_ d: Dictation) {
        guard dictation === d, !d.sessionStarted else { return }
        guard let apiKey = Settings.shared.apiKey else {
            fail(d, "Add your OpenAI API key in sawt's settings.", openSettings: true)
            return
        }
        d.sessionStarted = true
        d.holdTimer?.cancel()
        d.holdTimer = nil
        let client = connections.take(apiKey: apiKey)
        d.client = client

        // Screen context in parallel (R2.2, R3).
        if Settings.shared.contextEnabled && contextSource.isAvailable {
            let pid = d.targetPid, source = contextSource
            Task {
                let result = await source.capture(pid: pid, timeout: Self.contextTimeout)
                await MainActor.run { self.contextFinished(d, result) }
            }
        } else {
            d.contextDone = true
            if Settings.shared.contextEnabled && !ContextCapture.isSensitiveApp(pid: d.targetPid) {
                // No Screen Recording permission: the app name is still useful context.
                d.context = ScreenContext(ocrText: "", appName: d.targetName)
                Log.debug("dictation \(d.id): no Screen Recording permission; sending only the app name")
            } else {
                Log.debug("dictation \(d.id): screen context turned off")
            }
        }

        // Connection (R2.4).
        attach(client, to: d)
        if client.openedAt != nil { configureSessionIfReady(d) }
        scheduleSessionCheck(d)
    }

    /// A pre-opened connection can be dead (e.g. after sleep) without having
    /// reported it. If the session isn't ready in time, retry once on a new connection.
    private func scheduleSessionCheck(_ d: Dictation) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sessionReadyTimeout) { [weak self, weak d] in
            guard let self, let d, self.dictation === d, d.sessionStarted, !d.sessionReady else { return }
            guard !d.reconnected, let apiKey = Settings.shared.apiKey else {
                self.fail(d, "Could not connect to OpenAI.")
                return
            }
            Log.info("dictation \(d.id): session not ready after \(Int(Self.sessionReadyTimeout)) s; reconnecting")
            d.reconnected = true
            d.client?.onEvent = nil
            d.client?.onOpen = nil
            d.client?.onClose = nil
            d.client?.close()
            self.connections.discardSpare()
            let newClient = self.connections.take(apiKey: apiKey)
            d.client = newClient
            d.sessionEventId = nil
            // Everything sent on the dead connection is sent again on the new one.
            d.streaming = false
            d.bytesSent -= d.unconfirmedAudio.reduce(0) { $0 + $1.count }
            d.pendingAudio = d.unconfirmedAudio + d.pendingAudio
            d.unconfirmedAudio = []
            d.committed = false
            d.commitEventId = nil
            d.finalTimer?.cancel()
            d.finalTimer = nil
            self.attach(newClient, to: d)
            self.scheduleSessionCheck(d)
        }
    }

    /// R6.4.3: start with a space when the text continues non-whitespace text.
    /// Asks the app first; if it doesn't answer, continues the previous dictation
    /// only if it went to the same app and the user hasn't typed or clicked since.
    private func decideLeadingSpace(_ d: Dictation) {
        let fallback = previous.map { $0.pid == d.targetPid && $0.endsWithText } == true && !inputSincePrevious
        d.planner.leadingSpace = fallback
        let pid = d.targetPid, source = cursorSource
        DispatchQueue.global(qos: .userInitiated).async {
            let before = source.characterBefore(pid: pid)
            DispatchQueue.main.async {
                guard self.dictation === d else { return }
                switch before {
                case .text: d.planner.leadingSpace = true
                case .startOrWhitespace: d.planner.leadingSpace = false
                case .unknown: break
                }
                Log.debug("dictation \(d.id): +\(d.ms()) ms character before cursor: \(before); leading space: \(d.planner.leadingSpace)\(before == .unknown ? " (from previous dictation)" : "")")
            }
        }
    }

    func release() {
        if let queued {
            guard !queued.released else { return }
            queued.maxDurationTimer?.cancel()
            queued.released = true
            queued.releasedAt = Date()
            recorder.stop()
            if queued.holdDuration < Self.minimumHoldDuration { self.queued = nil }
            phase = .finishing
            return
        }
        guard let d = dictation, !d.released else { return }
        d.released = true
        d.releasedAt = Date()
        d.holdTimer?.cancel()
        d.holdTimer = nil
        d.maxDurationTimer?.cancel()
        d.maxDurationTimer = nil
        phase = .finishing
        recorder.stop()
        Log.debug("dictation \(d.id): +\(d.ms()) ms right Command up")
        // Chunks already converted are queued on the main thread; finish after them.
        DispatchQueue.main.async { [weak self] in self?.finishAfterRelease(d) }
    }

    /// R1.3: another key while right Command is held and nothing typed yet → it was a shortcut.
    func otherKey(code: Int64, commandFlag: Bool) {
        Log.debug("key \(code) pressed while right Command held (Command flag \(commandFlag ? "set" : "not set"))")
        if let queued, !queued.released { discardQueued(); return }
        guard let d = dictation, !d.released, !d.opsIssued else { return }
        Log.info("dictation \(d.id): cancelled, right Command was used for a shortcut")
        cancel(d)
    }

    /// A mouse click while right Command is held and nothing typed yet → e.g. right Cmd+Click.
    func mouseDownDuringHold() {
        Log.debug("mouse clicked while right Command held")
        if let queued, !queued.released { discardQueued(); return }
        guard let d = dictation, !d.released, !d.opsIssued else { return }
        Log.info("dictation \(d.id): cancelled, right Command was used with a mouse click")
        cancel(d)
    }

    private func discardQueued() {
        guard let queued else { return }
        queued.maxDurationTimer?.cancel()
        recorder.stop()
        self.queued = nil
        phase = .finishing
    }

    private func cancelForSystemEvent(_ reason: String) {
        hotkey.resetHold()
        discardQueued()
        connections.discardSpare()
        guard let d = dictation else { return }
        Log.info("dictation \(d.id): cancelled (\(reason))")
        cancel(d, prepareSpare: false)
    }

    // MARK: - Context and session

    private func contextFinished(_ d: Dictation, _ result: Result<ContextCapture.Result, ContextCapture.Failure>) {
        guard dictation === d else { return }
        switch result {
        case .success(let r):
            d.context = ScreenContext(ocrText: r.text, appName: d.targetName)
            Log.debug("dictation \(d.id): +\(d.ms()) ms screen context ready: capture \(r.captureMs) ms, OCR \(r.ocrMs) ms, \(r.text.count) characters, \(d.context!.keywords.count) keywords")
        case .failure(.sensitiveWindow(let reason)):
            d.context = nil
            Log.info("dictation \(d.id): skipped screen context (\(reason))")
        case .failure(let f):
            d.context = ScreenContext(ocrText: "", appName: d.targetName)
            Log.info("dictation \(d.id): continuing without screen text (\(f)); sending only the app name")
        }
        d.contextDone = true
        configureSessionIfReady(d)
    }

    private func attach(_ client: RealtimeClient, to d: Dictation) {
        client.onOpen = { [weak self] in
            guard let self, self.dictation === d else { return }
            Log.debug("dictation \(d.id): +\(d.ms()) ms connection open")
            self.configureSessionIfReady(d)
        }
        client.onEvent = { [weak self] event, _ in
            guard let self, self.dictation === d else { return }
            self.handle(event, d)
        }
        client.onClose = { [weak self] error in
            guard let self, self.dictation === d else { return }
            let reason = error?.localizedDescription ?? "connection closed"
            self.fail(d, "Connection to OpenAI lost: \(reason)")
        }
    }

    /// `minimal`: the retry after a rejected session update (R4.4) sends only the
    /// model, so neither the screen context nor a bad setting can block dictation.
    private func configureSessionIfReady(_ d: Dictation, minimal: Bool = false) {
        guard dictation === d, let client = d.client, client.openedAt != nil, d.contextDone else { return }
        guard d.sessionEventId == nil || minimal else { return }
        if !minimal && d.released && !d.streaming
            && (d.holdDuration < Self.minimumHoldDuration || d.totalAudioBytes < Self.minimumCommitBytes) {
            Log.debug("dictation \(d.id): press too short (\(d.totalAudioBytes) bytes); skipping session update")
            end(d)
            return
        }
        let s = Settings.shared
        var config = TranscriptionConfig()
        if !minimal {
            if let prompt = d.context?.prompt { Log.debug("dictation \(d.id): prompt starts: \(prompt.prefix(80).debugDescription)") }
            config.languages = s.languages
            config.delay = s.delay
            config.noiseReduction = s.noiseReduction == "off" ? nil : s.noiseReduction
            config.prompt = d.context?.prompt
            config.keywords = d.context?.keywords
        }
        d.sessionEventId = client.updateSession(config)
        if !d.streaming {
            d.streaming = true
            Log.debug("dictation \(d.id): +\(d.ms()) ms session update sent; sending \(d.pendingAudio.count) buffered chunks")
            for chunk in d.pendingAudio { send(chunk, d) }
            d.pendingAudio.removeAll()
            if d.released { commitIfReady(d) }
        }
    }

    // MARK: - Events

    private func handle(_ event: ServerEvent, _ d: Dictation) {
        switch event {
        case .sessionUpdated:
            guard !d.sessionReady else { return }
            d.sessionReady = true
            d.unconfirmedAudio.removeAll()
            Log.debug("dictation \(d.id): +\(d.ms()) ms session confirmed")

        case let .error(type, code, message, clientEventId):
            Log.info("dictation \(d.id): API error \(type)/\(code ?? "-"): \(message)")
            if clientEventId != nil, clientEventId == d.commitEventId {
                // The commit was rejected (e.g. too little audio): nothing to transcribe.
                end(d)
            } else if clientEventId != nil, clientEventId == d.sessionEventId {
                if !d.retriedWithoutContext {
                    // R4.4: retry once with only the model set.
                    d.retriedWithoutContext = true
                    configureSessionIfReady(d, minimal: true)
                    let aboutContext = message.contains("prompt") || message.contains("keywords")
                    if !aboutContext {
                        Notifier.post("sawt: a setting was rejected by OpenAI",
                                      "Dictating with default settings. Check the settings. OpenAI said: \(Self.shorten(message))")
                    }
                } else {
                    fail(d, "OpenAI rejected the session settings: \(Self.shorten(message))")
                }
            } else if type == "invalid_request_error" && code == "invalid_api_key" {
                fail(d, "OpenAI rejected the API key. Check it in sawt's settings.", openSettings: true)
            }

        case let .committed(itemId, _):
            d.planner.committed(itemId: itemId)

        case let .delta(itemId, text):
            if !d.loggedFirstDelta {
                d.loggedFirstDelta = true
                Log.debug("dictation \(d.id): +\(d.ms()) ms first transcript delta")
            }
            apply(d.planner.delta(itemId: itemId, text: text), d)

        case let .completed(itemId, transcript):
            Log.debug("dictation \(d.id): +\(d.ms()) ms final transcript: \(transcript)")
            apply(d.planner.completed(itemId: itemId, transcript: transcript), d)
            finishIfDone(d)

        case let .failed(itemId, message):
            Log.info("dictation \(d.id): transcription failed: \(message)")
            apply(d.planner.failed(itemId: itemId), d)
            finishIfDone(d)

        case .sessionCreated, .other:
            break
        }
    }

    private func apply(_ ops: [TypingOp], _ d: Dictation) {
        guard !ops.isEmpty, !d.focusLost else { return }
        let first = !d.opsIssued
        d.opsIssued = true
        let receivedMs = d.ms()
        typer.apply(ops) { [weak self] in
            if first, self?.dictation === d {
                Log.debug("dictation \(d.id): +\(d.ms()) ms first text typed (\(d.ms() - receivedMs) ms after it arrived)")
            }
        }
    }

    // MARK: - Audio

    private func audioChunk(_ data: Data) {
        guard let d = dictation, !d.committed else { return }
        if !d.loggedFirstChunk {
            d.loggedFirstChunk = true
            Log.debug("dictation \(d.id): +\(d.ms()) ms first audio chunk")
        }
        if d.streaming { send(data, d) } else { d.pendingAudio.append(data) }
    }

    private func send(_ data: Data, _ d: Dictation) {
        d.client?.appendAudio(data)
        d.bytesSent += data.count
        if !d.sessionReady { d.unconfirmedAudio.append(data) }
    }

    // MARK: - Finishing

    private func finishAfterRelease(_ d: Dictation) {
        guard dictation === d else { return }
        if !d.streaming
            && (d.holdDuration < Self.minimumHoldDuration || d.totalAudioBytes < Self.minimumCommitBytes) {
            Log.debug("dictation \(d.id): short press (\(d.totalAudioBytes) bytes); skipping context and network")
            end(d)
            return
        }
        if !d.sessionStarted {
            beginCaptureAndStream(d)
            return
        }
        commitIfReady(d)
    }

    /// One dictation is one audio turn: commit once, after the key is released.
    private func commitIfReady(_ d: Dictation) {
        guard dictation === d, let client = d.client, d.released, d.streaming, !d.committed else { return }
        d.committed = true
        guard d.bytesSent >= Self.minimumCommitBytes else {
            // R5.3.1: never commit an empty (or too short) buffer.
            Log.debug("dictation \(d.id): only \(d.bytesSent) bytes of audio; nothing to commit")
            end(d)
            return
        }
        d.commitEventId = client.commit()
        let seconds = Double(d.bytesSent) / Double(AudioFormat.bytes(forMilliseconds: 1000))
        Log.debug(String(format: "dictation \(d.id): +\(d.ms()) ms commit sent (%.1f s of audio)", seconds))
        let timer = DispatchWorkItem { [weak self, weak d] in
            guard let self, let d, self.dictation === d else { return }
            self.fail(d, "No final transcript from OpenAI within \(Int(Self.finalTimeout)) seconds.")
        }
        d.finalTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.finalTimeout, execute: timer)
    }

    private func finishIfDone(_ d: Dictation) {
        guard d.committed, d.planner.allTurnsFinished else { return }
        end(d)
    }

    /// Ends the dictation after the typer has applied everything queued.
    private func end(_ d: Dictation) {
        guard dictation === d else { return }
        d.holdTimer?.cancel(); d.holdTimer = nil
        d.maxDurationTimer?.cancel(); d.maxDurationTimer = nil
        d.finalTimer?.cancel(); d.finalTimer = nil
        finishingDictation = d
        dictation = nil
        d.client?.onClose = nil
        d.client?.close()
        if d.planner.skippedCorrections > 0 {
            Log.info("dictation \(d.id): final transcript differed from the typed text by more than \(d.planner.maxCorrection) characters; correction skipped")
            Log.debug("dictation \(d.id): typed: \(d.planner.typedText)")
        }
        typer.flush { [weak self] in
            guard let self else { return }
            if self.finishingDictation === d { self.finishingDictation = nil }
            if d.focusLost {
                self.copyToClipboard(d.planner.fullText,
                                     reason: "You switched apps during the dictation, so typing stopped.")
            } else if let last = d.planner.typedText.last {
                self.previous = (d.targetPid, !last.isWhitespace)
                self.inputSincePrevious = false
            }
            Log.debug("dictation \(d.id): +\(d.ms()) ms done")
            if let next = self.queued {
                guard self.frontmostApp().pid == next.targetPid else {
                    self.discardQueued()
                    self.phase = .idle
                    Notifier.post("sawt: dictation cancelled", "The target app changed before transcription started.")
                    return
                }
                self.queued = nil
                self.activate(next)
                return
            }
            self.phase = .idle
            self.connections.prepareSpare(apiKey: Settings.shared.apiKey)
        }
    }

    private func cancel(_ d: Dictation, prepareSpare: Bool = true) {
        discardQueued()
        if d.opsIssued { previous = nil }
        recorder.stop()
        typer.halt()
        d.holdTimer?.cancel(); d.holdTimer = nil
        d.maxDurationTimer?.cancel(); d.maxDurationTimer = nil
        d.finalTimer?.cancel(); d.finalTimer = nil
        d.client?.onClose = nil
        d.client?.close()
        if finishingDictation === d { finishingDictation = nil }
        dictation = nil
        phase = .idle
        if prepareSpare {
            connections.prepareSpare(apiKey: Settings.shared.apiKey)
        }
    }

    /// N4: show the error; keep typed text; put any transcript on the clipboard.
    private func fail(_ d: Dictation, _ message: String, openSettings: Bool = false) {
        guard dictation === d else { return }
        Log.info("dictation \(d.id): \(message)")
        recorder.stop()
        let text = d.planner.fullText
        cancel(d)
        if !text.isEmpty {
            copyToClipboard(text, reason: message)
        } else {
            Notifier.post("sawt: dictation failed", message, openSettings: openSettings)
        }
    }

    private static func shorten(_ text: String, to limit: Int = 160) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "…"
    }

    private func copyToClipboard(_ text: String, reason: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Notifier.post("sawt: transcript copied to the clipboard", reason)
    }
}
