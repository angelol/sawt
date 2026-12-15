import ApplicationServices
import Carbon
import Cocoa
import SawtCore

/// Types text into the focused field with synthesized key events (R6.2, R6.3).
///
/// Method verified by the spike: events from a private-state event source with
/// all modifier flags cleared, posted at the session event tap, so apps read them as
/// plain text even while right Command is held. One event pair per character.
final class Typer {
    private let queue = DispatchQueue(label: "sawt.typer")
    private let source = CGEventSource(stateID: .privateState)
    private let charDelay: useconds_t = 2_000
    private static let backspaceKeyCode: CGKeyCode = 51
    private static let axTimeout: Float = 0.05
    private static let axSlowThreshold: TimeInterval = 0.04
    private static let axBackoffDuration: TimeInterval = 0.25
    private static let systemWide: AXUIElement = {
        let el = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(el, axTimeout)
        return el
    }()

    private let lock = NSLock()
    private var targetPid: pid_t = 0
    private var targetFrontmostPid: pid_t?
    private var active = false
    /// Explicit cancellation (`halt()`), distinct from focus loss.
    private var halted = false
    /// Focus left the target app (latched by app-activation notification or `checkTarget`).
    private var focusChanged = false
    /// `onFocusLost` is emitted at most once per generation, and only when an op is actually dropped.
    private var focusLossReported = false
    private var axBackoffUntil: Date = .distantPast
    /// Incremented by `begin`, so operations queued for an earlier dictation are dropped.
    private var generation = 0
    private var activationObserver: NSObjectProtocol?

    /// Called on the main thread when typing stopped because focus left the target app (R6.6).
    var onFocusLost: (() -> Void)?

    init() {
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.handleAppActivated(app?.processIdentifier)
        }
    }

    deinit {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
    }

    /// Process ID of the application currently receiving keyboard focus according
    /// to Accessibility. Tracks non-activating overlays (e.g. Spotlight, Raycast)
    /// that take keyboard focus without changing `NSWorkspace.frontmostApplication`.
    static func focusedApplicationPid() -> pid_t? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(v as! AXUIElement, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    /// Starts a dictation targeting the app with this process ID.
    func begin(targetPid: pid_t) {
        let frontmost = Thread.isMainThread
            ? NSWorkspace.shared.frontmostApplication?.processIdentifier
            : DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        lock.lock()
        self.targetPid = targetPid
        self.targetFrontmostPid = frontmost
        self.active = true
        self.halted = false
        self.focusChanged = false
        self.focusLossReported = false
        self.axBackoffUntil = .distantPast
        self.generation += 1
        lock.unlock()
    }

    /// Stops typing; queued operations are dropped.
    func halt() {
        lock.lock(); active = false; halted = true; lock.unlock()
    }

    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return halted || focusChanged }

    /// Queues operations. `completion` runs on the main thread after they were applied or dropped.
    func apply(_ ops: [TypingOp], completion: (() -> Void)? = nil) {
        guard !ops.isEmpty else { completion.map { DispatchQueue.main.async(execute: $0) }; return }
        lock.lock(); let gen = generation; lock.unlock()
        queue.async { [self] in
            opsLoop: for op in ops {
                switch op {
                case .type(let text):
                    for ch in text {
                        guard !Self.containsControlCharacter(ch) else { continue }
                        guard checkTarget(gen) else { break opsLoop }
                        post(keyCode: 0, unicode: Array(String(ch).utf16))
                    }
                case .backspace(let n):
                    for _ in 0..<n {
                        guard checkTarget(gen) else { break opsLoop }
                        post(keyCode: Self.backspaceKeyCode, unicode: nil)
                    }
                }
            }
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    /// Waits until everything queued so far has been applied.
    func flush(_ completion: @escaping () -> Void) {
        lock.lock(); let gen = generation; lock.unlock()
        queue.async { [self] in
            lock.lock()
            if gen == generation { active = false }
            lock.unlock()
            DispatchQueue.main.async(execute: completion)
        }
    }

    /// Latches focus loss immediately on the main thread so queued keystrokes drop
    /// without waiting for AppKit's cached `frontmostApplication`, while deferring
    /// `onFocusLost` until an op is actually dropped (switching apps during `.finishing`
    /// when all text was already typed does not overwrite the clipboard).
    private func handleAppActivated(_ activatedPid: pid_t?) {
        lock.lock()
        guard active, !halted, !focusChanged, targetPid > 0 else { lock.unlock(); return }
        if let activatedPid, (activatedPid == targetFrontmostPid || activatedPid == targetPid) {
            lock.unlock()
            return
        }
        focusChanged = true
        lock.unlock()
    }

    private func checkTarget(_ gen: Int) -> Bool {
        lock.lock()
        if halted || !active || gen != generation { lock.unlock(); return false }
        if focusChanged {
            lock.unlock()
            reportFocusLoss(gen: gen)
            return false
        }
        let pid = targetPid
        let expectedFrontmost = targetFrontmostPid
        let skipAX = Date() < axBackoffUntil
        lock.unlock()
        guard pid > 0 else {
            reportFocusLoss(gen: gen)
            return false
        }
        let (frontmost, secureInput) = DispatchQueue.main.sync {
            (NSWorkspace.shared.frontmostApplication?.processIdentifier, IsSecureEventInputEnabled())
        }
        if secureInput || frontmost != expectedFrontmost {
            reportFocusLoss(gen: gen)
            return false
        }
        let isOverlayTarget = pid != expectedFrontmost
        if !skipAX || isOverlayTarget {
            let t0 = Date()
            if let axPid = Self.focusedApplicationPid() {
                if axPid != pid {
                    reportFocusLoss(gen: gen)
                    return false
                }
            } else if isOverlayTarget {
                // Dictation started in a non-activating overlay (pid != frontmost);
                // fail closed if Accessibility can no longer confirm that overlay has focus.
                reportFocusLoss(gen: gen)
                return false
            } else if Date().timeIntervalSince(t0) >= Self.axSlowThreshold {
                // Avoid compounding a transient AX timeout across every character.
                lock.lock()
                if gen == generation { axBackoffUntil = Date().addingTimeInterval(Self.axBackoffDuration) }
                lock.unlock()
            }
        }
        return true
    }

    private func reportFocusLoss(gen: Int) {
        lock.lock()
        guard active, !halted, gen == generation else { lock.unlock(); return }
        focusChanged = true
        guard !focusLossReported else { lock.unlock(); return }
        focusLossReported = true
        lock.unlock()
        DispatchQueue.main.async { self.onFocusLost?() }
    }

    /// Defense-in-depth guard at the HID sink against control characters
    /// (CR, LF, ESC, C0/C1, DEL, Unicode line/paragraph separators, and
    /// Apple Private Use Area function keys U+F700–U+F8FF).
    private static func containsControlCharacter(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
                || v == 0x2028 || v == 0x2029
                || (v >= 0xF700 && v <= 0xF8FF)
        }
    }

    private func post(keyCode: CGKeyCode, unicode: [UniChar]?) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { return }
            e.flags = []
            if let unicode { e.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode) }
            // Posting cleared flags at the HID tap clears the right Command bit
            // read by HotkeyMonitor, making the watchdog end a live hold.
            e.post(tap: .cgSessionEventTap)
        }
        usleep(charDelay)
    }
}
