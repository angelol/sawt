#if DEBUG
import Cocoa
import CoreAudio
import SwiftUI
import SawtCore

/// Developer self-tests, run from a terminal against the built binary:
///
///   Sawt --self-test AUDIO.wav [--context TEXT.txt] [--expect WORD,WORD]
///       Runs a full dictation through the real DictationController and the live
///       API. Audio comes from a WAV file (mono PCM16, 24 kHz, e.g. from
///       `say -o f.wav --data-format=LEI16@24000 "..."`), screen context from a
///       text file, and typing is recorded into a string instead of key events.
///   Sawt --self-test-mic
///       Records 2 seconds from the real microphone and reports what arrived.
///   Sawt --render-settings DIR
///       Renders both settings tabs to PNG files without showing a window.
///
/// The API key comes from the Keychain or the OPENAI_API_KEY environment variable.
enum SelfTest {
    static func runIfRequested() {
        var args = CommandLine.arguments
        guard args.count >= 2, args[1].hasPrefix("--self-test") || args[1] == "--render-settings" else { return }
        Log.echo = true
        if let idx = args.firstIndex(of: "--api-key-file") {
            guard idx + 1 < args.count else { fail("missing path for --api-key-file") }
            let path = args[idx + 1]
            guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read \(path)") }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { Settings.shared.testAPIKey = trimmed }
            args.removeSubrange(idx...(idx + 1))
        } else if let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty {
            // Self-tests prefer the key from the environment (.env) over the Keychain.
            Settings.shared.testAPIKey = key
        }
        switch args[1] {
        case "--self-test": dictation(Array(args.dropFirst(2)))
        case "--self-test-mic": microphone()
        case "--self-test-paste": paste()
        case "--self-test-key": keyCheck()
        case "--self-test-cursor": cursor(Array(args.dropFirst(2)))
        case "--self-test-live": live(Array(args.dropFirst(2)))
        case "--self-test-ocr": ocr(args.count > 2 ? args[2] : "Tests/fixtures/slack-context.txt")
        case "--render-settings": renderSettings(dir: args.count > 2 ? args[2] : ".", dark: args.contains("--dark"))
        default: fail("unknown self-test \(args[1])")
        }
    }

    static func fail(_ message: String) -> Never {
        print("SELF-TEST FAILED: \(message)")
        exit(1)
    }

    // MARK: - Full dictation

    private static func dictation(_ args: [String]) {
        guard let audioPath = args.first else { fail("usage: --self-test AUDIO.wav [--context FILE] [--expect A,B]") }
        var contextPath: String?
        var expected: [String] = []
        var hold: Double?
        var expectEmpty = false
        var expectError = false
        var shortcutAt: Double?
        var secondPress = false
        var overlappingHold = false
        var allowNotification = false
        var minMatches: Int?
        var dictations = 1
        var inputBetween = false
        var cursor = CursorContext.Before.unknown
        var expectExact: String?
        var it = args.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--context": contextPath = it.next()
            case "--expect": expected = (it.next() ?? "").split(separator: ",").map(String.init)
            case "--hold": hold = Double(it.next() ?? "")
            case "--expect-empty": expectEmpty = true
            case "--expect-error": expectError = true
            case "--shortcut-at": shortcutAt = Double(it.next() ?? "")
            case "--second-press": secondPress = true
            case "--overlapping-hold": overlappingHold = true
            case "--allow-notification": allowNotification = true
            case "--min-matches": minMatches = Int(it.next() ?? "")
            case "--twice": dictations = 2
            case "--input-between": inputBetween = true
            case "--cursor":
                switch it.next() {
                case "text": cursor = .text
                case "start": cursor = .startOrWhitespace
                default: cursor = .unknown
                }
            case "--expect-contains": expectExact = it.next()
            case "--languages": Settings.shared.testLanguages = (it.next() ?? "").split(separator: ",").map(String.init)
            case "--invalid-key": Settings.shared.testAPIKey = "sk-invalid"
            default: fail("unknown option \(a)")
            }
        }
        guard let wav = FileManager.default.contents(atPath: audioPath) else { fail("cannot read \(audioPath)") }
        let pcm = pcmData(fromWAV: wav)
        let seconds = Double(pcm.count) / Double(AudioFormat.bytes(forMilliseconds: 1000))
        let contextText = contextPath.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        if contextPath != nil && contextText == nil { fail("cannot read \(contextPath!)") }

        let audio = FileAudioSource(pcm: pcm)
        let sink = RecordingTextSink()
        let context = FileContextSource(text: contextText)
        let controller = DictationController(recorder: audio, typer: sink, contextSource: context,
                                             cursorSource: FixedCursorSource(before: cursor),
                                             frontmostApp: { (getpid(), "Slack") })
        var finishedDictations = 0
        let started = Date()
        var pressed = false
        Log.onNotification = { title in
            print("NOTIFICATION: \(title)")
        }
        let holdSeconds = hold ?? (seconds + 0.2)
        func startDictation() {
            print("press")
            pressed = true
            controller.press()
            if let shortcutAt {
                DispatchQueue.main.asyncAfter(deadline: .now() + shortcutAt) {
                    print("other key pressed during hold (shortcut)")
                    controller.otherKey(code: 8, commandFlag: true)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + holdSeconds) {
                print("release")
                controller.release()
                if overlappingHold {
                    guard controller.phase == .finishing else { fail("expected finishing before next hold") }
                    controller.press()
                    guard controller.phase == .recording else { fail("next hold was dropped") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + holdSeconds) { controller.release() }
                } else if secondPress {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        print("second press while finishing")
                        controller.press()
                        controller.release()
                    }
                }
            }
        }
        controller.onPhaseChange = { phase in
            print("phase: \(phase)")
            guard phase == .idle, pressed else { return }
            finishedDictations += 1
            if finishedDictations < dictations {
                if inputBetween { print("user input between dictations"); controller.hotkey.onUserInput?() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { startDictation() }
                return
            }
            // Let late events arrive; the result must not change after idle.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let text = sink.text
                print("\nTYPED TEXT: \(text.debugDescription)")
                print("edits: \(sink.edits) (backspaces: \(sink.backspaces)), notifications: \(Log.notifications)")
                if expectError {
                    if Log.notifications.isEmpty { fail("expected an error notification") }
                } else if !Log.notifications.isEmpty && !allowNotification {
                    fail("unexpected notification: \(Log.notifications)")
                }
                if expectEmpty || expectError {
                    if !text.isEmpty { fail("expected no text, got \(text.debugDescription)") }
                } else {
                    if text.isEmpty { fail("nothing was typed") }
                    let missing = expected.filter { !text.contains($0) }
                    let needed = minMatches ?? expected.count
                    print("expected words found: \(expected.count - missing.count) of \(expected.count) (need \(needed))")
                    if expected.count - missing.count < needed {
                        fail("missing expected words: \(missing.joined(separator: ", "))")
                    }
                }
                if let expectExact, !text.contains(expectExact) {
                    fail("expected the text to contain \(expectExact.debugDescription)")
                }
                if controller.phase != .idle { fail("controller not idle at the end") }
                print(String(format: "SELF-TEST PASSED in %.1f s", Date().timeIntervalSince(started)))
                exit(0)
            }
        }
        controller.prepareConnections()
        print(String(format: "audio: %.1f s, context: %@", seconds,
                     contextText.map { "\($0.count) characters" } ?? "none"))
        // Let the pre-opened connection open, as it would between dictations.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { startDictation() }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(dictations) * (seconds + 30)) { fail("timed out") }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
    }

    // MARK: - Live (real hotkey, typing and screen capture; audio from a file)

    /// Like the app, but the microphone is replaced by a WAV file that plays from
    /// each right-Command press. Driven by scripts/e2e-test.sh, which presses the
    /// key from another process and checks the text that arrives in TextEdit.
    /// Exits after `count` dictations have finished.
    private static func live(_ args: [String]) {
        guard let audioPath = args.first, let wav = FileManager.default.contents(atPath: audioPath) else {
            fail("usage: --self-test-live AUDIO.wav [COUNT]")
        }
        let count = args.count > 1 ? Int(args[1]) ?? 1 : 1
        let controller = DictationController(recorder: FileAudioSource(pcm: pcmData(fromWAV: wav)))
        var finished = 0
        var active = false
        controller.onPhaseChange = { phase in
            print("phase: \(phase)"); fflush(stdout)
            if phase != .idle { active = true; return }
            guard active else { return }
            active = false
            finished += 1
            print("DICTATION DONE \(finished)"); fflush(stdout)
            if finished >= count {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
            }
        }
        guard controller.start() else { fail("event tap could not be created (Accessibility permission missing)") }
        print("screen recording permission: \(CGPreflightScreenCaptureAccess())")
        print("READY"); fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { fail("timed out") }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
    }

    /// Extracts the samples of the "data" chunk from a RIFF/WAVE file.
    static func pcmData(fromWAV wav: Data) -> Data {
        let bytes = [UInt8](wav)
        var i = 12
        while i + 8 <= bytes.count {
            let id = String(bytes: bytes[i..<i + 4], encoding: .ascii) ?? ""
            let size = Int(bytes[i + 4]) | Int(bytes[i + 5]) << 8 | Int(bytes[i + 6]) << 16 | Int(bytes[i + 7]) << 24
            if id == "data" { return Data(bytes[(i + 8)..<min(i + 8 + size, bytes.count)]) }
            i += 8 + size + (size % 2)
        }
        fail("no data chunk in WAV file")
    }

    // MARK: - Microphone

    private static func microphone() {
        let recorder = AudioRecorder()
        var chunks = 0, bytes = 0, peak = 0
        var firstChunk: Date?
        let lock = NSLock()
        recorder.onChunk = { data in
            lock.lock(); defer { lock.unlock() }
            if firstChunk == nil { firstChunk = Date() }
            chunks += 1; bytes += data.count
            data.withUnsafeBytes { raw in
                for s in raw.bindMemory(to: Int16.self) { peak = max(peak, abs(Int(s))) }
            }
        }
        let t0 = Date()
        do {
            let device = Settings.shared.microphoneUID.flatMap(AudioRecorder.device(withUID:))
            try recorder.start(deviceID: device?.id)
        } catch { fail("microphone: \(error.localizedDescription)") }
        let startMs = Int(Date().timeIntervalSince(t0) * 1000)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            recorder.stop()
            lock.lock(); defer { lock.unlock() }
            let firstMs = firstChunk.map { Int($0.timeIntervalSince(t0) * 1000) } ?? -1
            let seconds = Double(bytes) / Double(AudioFormat.bytes(forMilliseconds: 1000))
            print("microphone start: \(startMs) ms, first chunk: \(firstMs) ms after start call")
            print(String(format: "received %d chunks, %.2f s of audio, peak level %d of 32767", chunks, seconds, peak))
            print("input devices: \(AudioRecorder.inputDevices().map(\.name).joined(separator: ", "))")
            if chunks == 0 { fail("no audio arrived") }
            if seconds < 1.5 { fail("too little audio for 2 s of recording") }
            if peak == 0 { fail("audio is all zeros (microphone permission missing or muted?)") }
            print("SELF-TEST PASSED")
            exit(0)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
    }

    // MARK: - Character before the cursor

    /// Prints what Accessibility reports before the cursor in each named running app.
    private static func cursor(_ args: [String]) {
        print("accessibility permission: \(AXIsProcessTrusted())")
        let toEnd = args.contains("--end")
        for name in args where name != "--end" {
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else {
                print("\(name): not running"); continue
            }
            if toEnd {
                // Put the cursor at the end of the focused text, as after typing.
                let ax = AXUIElementCreateApplication(app.processIdentifier)
                var f: CFTypeRef?, n: CFTypeRef?
                if AXUIElementCopyAttributeValue(ax, kAXFocusedUIElementAttribute as CFString, &f) == .success,
                   let el = f.map({ $0 as! AXUIElement }),
                   AXUIElementCopyAttributeValue(el, kAXNumberOfCharactersAttribute as CFString, &n) == .success,
                   let count = n as? Int {
                    var r = CFRange(location: count, length: 0)
                    AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &r)!)
                }
            }
            let t0 = Date()
            let before = CursorContext.characterBefore(pid: app.processIdentifier)
            print("\(name): \(before) (\(Int(Date().timeIntervalSince(t0) * 1000)) ms)")
            // Raw values, to see what the app exposes.
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            var focused: CFTypeRef?
            AXUIElementCopyAttributeValue(ax, kAXFocusedUIElementAttribute as CFString, &focused)
            if let f = focused {
                let el = f as! AXUIElement
                for attr in [kAXRoleAttribute, kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute] {
                    var v: CFTypeRef?
                    let err = AXUIElementCopyAttributeValue(el, attr as CFString, &v)
                    print("   \(attr): \(err == .success ? String(describing: v!) : "error \(err.rawValue)")")
                }
                var v: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &v) == .success, let str = v as? String {
                    print("   AXValue: \(str.count) characters, last 40: \(String(str.suffix(40)).debugDescription)")
                } else { print("   AXValue: unavailable") }
            } else { print("   no focused element") }
        }
        exit(0)
    }

    // MARK: - API key check

    /// The key from the environment must be accepted, a made-up one rejected.
    private static func keyCheck() {
        guard let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"] else { fail("OPENAI_API_KEY not set") }
        Task {
            let good = await APIKeyCheck.check(key)
            let bad = await APIKeyCheck.check("sk-sawt-paste-test-7317")
            print("real key: \(good), made-up key: \(bad)")
            if good != .valid { fail("the real key was not accepted") }
            if bad != .rejected { fail("the made-up key was not rejected") }
            print("SELF-TEST PASSED")
            exit(0)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(30))
        fail("timed out")
    }

    // MARK: - Paste

    /// Sends Cmd+V through the main menu into a focused secure text field (the
    /// API key field is one), as AppKit does for a real key press.
    private static func paste() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        AppDelegate.installEditMenu()
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.string(forType: .string)
        // exit() doesn't run `defer` blocks, so restore explicitly on every way out.
        func restoreClipboard() {
            pasteboard.clearContents()
            if let saved { pasteboard.setString(saved, forType: .string) }
        }
        func finish(_ error: String?) -> Never {
            restoreClipboard()
            if let error { fail(error) }
            print("SELF-TEST PASSED")
            exit(0)
        }
        let probe = "sk-sawt-paste-test-\(Int.random(in: 1000...9999))"
        pasteboard.clearContents()
        pasteboard.setString(probe, forType: .string)

        // Nearly transparent, so the test doesn't flash a window at the user.
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 300, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0.02
        let field = NSSecureTextField(frame: NSRect(x: 10, y: 10, width: 280, height: 24))
        window.contentView?.addSubview(field)
        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<20 where !window.isKeyWindow {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        print("app active: \(app.isActive)")
        window.makeFirstResponder(field)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "v",
                                     charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        // 1. The main menu recognizes Cmd+V. (Without it, a menu bar app ignores Cmd+V.)
        let handled = app.mainMenu?.performKeyEquivalent(with: event) ?? false
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        var value = field.stringValue
        print("menu handled Cmd+V: \(handled); window is key: \(window.isKeyWindow)")
        guard handled else { finish("the main menu did not handle Cmd+V") }
        if !window.isKeyWindow {
            // macOS only activates an app on user interaction, so in a test the window
            // can't become key and AppKit has no key window to route the action to.
            // 2. Deliver the matched menu item's action to the field instead, as AppKit
            //    does when the window is key (the user clicked into it).
            let item = app.mainMenu?.items.compactMap(\.submenu).flatMap(\.items)
                .first { $0.keyEquivalent == "v" && $0.keyEquivalentModifierMask == .command }
            guard let action = item?.action, let responder = window.firstResponder else { finish("no Paste item or responder") }
            app.sendAction(action, to: responder, from: item)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            value = field.stringValue
        }
        window.orderOut(nil)
        print("pasted text arrived in the secure field: \(value == probe)")
        finish(value == probe ? nil : "paste did not reach the text field")
    }

    // MARK: - OCR

    /// Draws a text file into an image like a window at 2x scale, runs the app's
    /// OCR on it, and checks that the names come back as keywords.
    private static func ocr(_ path: String) {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read \(path)") }
        let size = NSSize(width: 1400, height: 1800)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
        (text as NSString).draw(in: NSRect(x: 40, y: 40, width: size.width - 80, height: size.height - 80),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black])
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let cg = rep.cgImage else { fail("could not render text") }
        let names = ["Adaeze", "Oyelaran", "Tomasz", "Szczepański", "Mirjam", "Vlietstra", "Joaquín", "Ibarguren",
                     "Qdrant", "Temporal", "Zitadel", "Vaultwarden", "SAWT-1192", "OPS-877"]
        var ok = true
        for accurate in [false, true] {
            let t0 = Date()
            let recognized = ContextCapture.recognizeText(in: cg, accurate: accurate)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            let keywords = Set(ScreenContext(ocrText: recognized).keywords)
            let missing = names.filter { !keywords.contains($0) }
            print("\(accurate ? "accurate" : "fast    "): \(ms) ms, \(recognized.count) characters, \(keywords.count) keywords, names found \(names.count - missing.count) of \(names.count)\(missing.isEmpty ? "" : ", missing: \(missing.joined(separator: ", "))")")
            if accurate && missing.count > 1 { ok = false }
        }
        if !ok { fail("accurate OCR missed more than one name") }
        print("SELF-TEST PASSED")
        exit(0)
    }

    // MARK: - Settings window rendering

    private static func renderSettings(dir: String, dark: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = SettingsWindow.make(onChange: {})
        if dark { window.appearance = NSAppearance(named: .darkAqua) }
        // Off-screen, so nothing appears on the user's screen.
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFront(nil)
        guard let tabs = window.contentViewController as? NSTabViewController else { fail("no tab view controller") }
        for (index, item) in tabs.tabViewItems.enumerated() {
            tabs.selectedTabViewItemIndex = index
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            // The theme frame includes the title bar and the toolbar.
            guard let frameView = window.contentView?.superview,
                  let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { fail("no bitmap") }
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            let name = item.label.lowercased()
            let path = (dir as NSString).appendingPathComponent("settings-\(name)\(dark ? "-dark" : "").png")
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            let size = window.frame.size
            print("\(name): window \(Int(size.width))x\(Int(size.height)) -> \(path)")
            if size.height < 250 { fail("\(name) tab is only \(Int(size.height)) points high") }
        }
        exit(0)
    }
}

/// Streams PCM from memory in real time, 100 ms per chunk, then silence until stopped.
final class FileAudioSource: AudioSource {
    var onChunk: ((Data) -> Void)?
    private let pcm: Data
    private let lock = NSLock()
    private var running = false
    private var generation = 0

    init(pcm: Data) { self.pcm = pcm }

    func start(deviceID: AudioDeviceID?) throws {
        lock.lock(); running = true; generation += 1; let gen = generation; lock.unlock()
        Thread.detachNewThread { [self, onChunk] in
            let chunk = AudioFormat.bytes(forMilliseconds: 100)
            var offset = 0
            var next = Date()
            while true {
                lock.lock(); let go = running && gen == generation; lock.unlock()
                guard go else { return }
                let data: Data
                if offset < pcm.count {
                    let end = min(offset + chunk, pcm.count)
                    data = pcm.subdata(in: offset..<end)
                    offset = end
                } else {
                    data = Data(count: chunk)
                }
                onChunk?(data)
                next = next.addingTimeInterval(0.1)
                let wait = next.timeIntervalSinceNow
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            }
        }
    }

    func stop() { lock.lock(); running = false; lock.unlock() }
}

/// Applies typing operations to a string, like a text field would.
final class RecordingTextSink: TextSink {
    var onFocusLost: (() -> Void)?
    private(set) var text = ""
    private(set) var edits = 0
    private(set) var backspaces = 0
    private var stopped = false

    func begin(targetPid: pid_t) { stopped = false }
    func halt() { stopped = true }

    func apply(_ ops: [TypingOp], completion: (() -> Void)?) {
        DispatchQueue.main.async { [self] in
            if !stopped {
                for op in ops {
                    edits += 1
                    switch op {
                    case .type(let s): text += s
                    case .backspace(let n): backspaces += n; text.removeLast(min(n, text.count))
                    }
                }
            }
            completion?()
        }
    }

    func flush(_ completion: @escaping () -> Void) { DispatchQueue.main.async(execute: completion) }
}

/// Fixed answer for "what is before the cursor" (the self-test has no real text field).
struct FixedCursorSource: CursorSource {
    let before: CursorContext.Before
    func characterBefore(pid: pid_t) -> CursorContext.Before { before }
}

/// Screen context read from a text file instead of a screenshot.
struct FileContextSource: ContextSource {
    let text: String?
    var isAvailable: Bool { text != nil }
    func capture(pid: pid_t, timeout: TimeInterval) async
        -> Result<ContextCapture.Result, ContextCapture.Failure> {
        guard let text else { return .failure(.noWindow) }
        return .success(ContextCapture.Result(text: text, captureMs: 0, ocrMs: 0))
    }
}
#endif
