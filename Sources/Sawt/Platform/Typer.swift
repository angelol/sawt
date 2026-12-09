import Cocoa
import SawtCore

/// Types text into the focused field with synthesized key events (R6.2, R6.3).
///
/// Method verified by the spike: events from a private-state event source with
/// all modifier flags cleared, posted at the HID event tap, so apps read them as
/// plain text even while right Command is held. One event pair per character.
final class Typer {
    private let queue = DispatchQueue(label: "sawt.typer")
    private let source = CGEventSource(stateID: .privateState)
    private let charDelay: useconds_t = 2_000
    private static let backspaceKeyCode: CGKeyCode = 51

    private let lock = NSLock()
    private var targetPid: pid_t = 0
    private var stopped = false
    /// Incremented by `begin`, so operations queued for an earlier dictation are dropped.
    private var generation = 0

    /// Called on the main thread when typing stopped because focus left the target app (R6.6).
    var onFocusLost: (() -> Void)?

    /// Starts a dictation targeting the app with this process ID.
    func begin(targetPid: pid_t) {
        lock.lock(); self.targetPid = targetPid; stopped = false; generation += 1; lock.unlock()
    }

    /// Stops typing; queued operations are dropped.
    func halt() {
        lock.lock(); stopped = true; lock.unlock()
    }

    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// Queues operations. `completion` runs on the main thread after they were applied or dropped.
    func apply(_ ops: [TypingOp], completion: (() -> Void)? = nil) {
        guard !ops.isEmpty else { completion.map { DispatchQueue.main.async(execute: $0) }; return }
        lock.lock(); let gen = generation; lock.unlock()
        queue.async { [self] in
            for op in ops {
                switch op {
                case .type(let text):
                    for ch in text {
                        guard checkTarget(gen) else { break }
                        post(keyCode: 0, unicode: Array(String(ch).utf16))
                    }
                case .backspace(let n):
                    for _ in 0..<n {
                        guard checkTarget(gen) else { break }
                        post(keyCode: Self.backspaceKeyCode, unicode: nil)
                    }
                }
            }
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    /// Waits until everything queued so far has been applied.
    func flush(_ completion: @escaping () -> Void) {
        queue.async { DispatchQueue.main.async(execute: completion) }
    }

    private func checkTarget(_ gen: Int) -> Bool {
        lock.lock()
        if stopped || gen != generation { lock.unlock(); return false }
        let pid = targetPid
        lock.unlock()
        let front = DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        if front == pid { return true }
        lock.lock(); stopped = true; lock.unlock()
        DispatchQueue.main.async { self.onFocusLost?() }
        return false
    }

    private func post(keyCode: CGKeyCode, unicode: [UniChar]?) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { return }
            e.flags = []
            if let unicode { e.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode) }
            e.post(tap: .cghidEventTap)
        }
        usleep(charDelay)
    }
}
