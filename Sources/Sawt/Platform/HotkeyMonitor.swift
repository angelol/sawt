import Carbon
import Cocoa

/// Watches the right Command key through a session event tap (R1).
///
/// Callbacks run on the main thread. The spike showed that keystrokes sawt
/// itself posts at the HID level don't reach this tap, so every keyDown seen
/// during a hold is a key the user pressed.
final class HotkeyMonitor {
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// Another key went down while right Command was held (R1.3).
    var onOtherKeyDuringHold: ((_ keyCode: Int64, _ hasCommandFlag: Bool) -> Void)?
    /// A mouse button went down while right Command was held (e.g. right Cmd+Click).
    var onMouseDownDuringHold: (() -> Void)?
    /// A key press or mouse click while right Command is not held. Only the fact
    /// is reported, never which key: it means the cursor may have moved.
    var onUserInput: (() -> Void)?

    private static let rightCommandKeyCode: Int64 = 54
    private static let deviceRightCommandMask: UInt64 = 0x10  // NX_DEVICERCMDKEYMASK
    private static let holdPollInterval: DispatchTimeInterval = .milliseconds(250)

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var holdWatchdog: DispatchSourceTimer?
    private var isHardwareHold = false
    private var sawHIDHoldFlag = false
    private(set) var isHolding = false

    deinit { stop() }

    /// Returns false if the tap can't be created (missing Accessibility permission).
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = [CGEventType.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            .reduce(CGEventMask(0)) { $0 | CGEventMask(1 << $1.rawValue) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          // Active tap (events passed through unchanged), as in the
                                          // spike: proven to work with only the Accessibility permission.
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: { _, type, event, refcon in
                                              let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon!).takeUnretainedValue()
                                              monitor.handle(type: type, event: event)
                                              return Unmanaged.passUnretained(event)
                                          }, userInfo: refcon) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        stopHoldWatchdog()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        tap = nil; source = nil; isHolding = false; isHardwareHold = false; sawHIDHoldFlag = false
    }

    /// Clears hold state when an external event (sleep, screen lock, max duration)
    /// ends a dictation without a matching key-up event.
    func resetHold() {
        isHolding = false
        isHardwareHold = false
        sawHIDHoldFlag = false
        stopHoldWatchdog()
    }

    private func beginHold(hardware: Bool) {
        isHolding = true
        isHardwareHold = hardware
        sawHIDHoldFlag = Self.isRightCommandDownInHID()
        startHoldWatchdog()
        // Dispatch asynchronously so the active CGEventTap returns to WindowServer
        // immediately without blocking input delivery on Keychain/AX/AudioEngine IPC.
        DispatchQueue.main.async { [weak self] in self?.onPress?() }
    }

    private func endHold() {
        guard isHolding else { return }
        isHolding = false
        isHardwareHold = false
        sawHIDHoldFlag = false
        stopHoldWatchdog()
        DispatchQueue.main.async { [weak self] in self?.onRelease?() }
    }

    private static func isRightCommandDownInHID() -> Bool {
        CGEventSource.flagsState(.hidSystemState).rawValue & Self.deviceRightCommandMask != 0
    }

    private func shouldEndHoldForLostKeyUp() -> Bool {
        if IsSecureEventInputEnabled() { return true }
        let held = Self.isRightCommandDownInHID()
        if held {
            sawHIDHoldFlag = true
            return false
        }
        // For physical hardware presses, trust HID state unconditionally so even
        // a rapid disconnect/key-up before the first HID read cannot stick the mic.
        // Synthetic events (e.g. e2e/keys.swift, eventSourceUnixProcessID != 0)
        // may not latch bit 0x10 in hidSystemState unless observed set.
        return isHardwareHold || sawHIDHoldFlag
    }

    /// Polls HID modifier state and Secure Event Input while holding so a
    /// suppressed key-up (password field, screen lock, disconnected keyboard)
    /// cannot leave the microphone recording indefinitely.
    private func startHoldWatchdog() {
        stopHoldWatchdog()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.holdPollInterval, repeating: Self.holdPollInterval)
        timer.setEventHandler { [weak self] in
            guard let self, self.isHolding else { self?.stopHoldWatchdog(); return }
            if self.shouldEndHoldForLostKeyUp() {
                self.endHold()
            }
        }
        holdWatchdog = timer
        timer.resume()
    }

    private func stopHoldWatchdog() {
        holdWatchdog?.cancel()
        holdWatchdog = nil
    }

    private func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // Events are lost while the tap is disabled. If right Command was
            // released in that time, end the hold now so recording stops.
            if isHolding && shouldEndHoldForLostKeyUp() {
                endHold()
            }
        case .flagsChanged:
            guard event.getIntegerValueField(.keyboardEventKeycode) == Self.rightCommandKeyCode else { return }
            let down = event.flags.rawValue & Self.deviceRightCommandMask != 0
            if down && !isHolding {
                let hardware = event.getIntegerValueField(.eventSourceUnixProcessID) == 0
                beginHold(hardware: hardware)
            } else if !down && isHolding {
                endHold()
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let holding = isHolding
            DispatchQueue.main.async { [weak self] in
                self?.onUserInput?()
                if holding { self?.onMouseDownDuringHold?() }
            }
        case .keyDown:
            if !isHolding {
                DispatchQueue.main.async { [weak self] in self?.onUserInput?() }
                return
            }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let hasCmd = event.flags.contains(.maskCommand)
            DispatchQueue.main.async { [weak self] in self?.onOtherKeyDuringHold?(code, hasCmd) }
        default:
            break
        }
    }
}
