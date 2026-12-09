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
    /// A key press or mouse click while right Command is not held. Only the fact
    /// is reported, never which key: it means the cursor may have moved.
    var onUserInput: (() -> Void)?

    private static let rightCommandKeyCode: Int64 = 54
    private static let deviceRightCommandMask: UInt64 = 0x10  // NX_DEVICERCMDKEYMASK

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private(set) var isHolding = false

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
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        tap = nil; source = nil; isHolding = false
    }

    private func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // Events are lost while the tap is disabled. If right Command was
            // released in that time, end the hold now so recording stops.
            let held = CGEventSource.flagsState(.hidSystemState).rawValue & Self.deviceRightCommandMask != 0
            if isHolding && !held { isHolding = false; onRelease?() }
        case .flagsChanged:
            guard event.getIntegerValueField(.keyboardEventKeycode) == Self.rightCommandKeyCode else { return }
            let down = event.flags.rawValue & Self.deviceRightCommandMask != 0
            if down && !isHolding { isHolding = true; onPress?() }
            else if !down && isHolding { isHolding = false; onRelease?() }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            onUserInput?()
        case .keyDown:
            guard isHolding else { onUserInput?(); return }
            onOtherKeyDuringHold?(event.getIntegerValueField(.keyboardEventKeycode),
                                  event.flags.contains(.maskCommand))
        default:
            break
        }
    }
}
