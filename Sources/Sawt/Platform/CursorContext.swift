import AppKit
import ApplicationServices

/// What is in front of the text cursor in the focused field, read through
/// Accessibility. Many apps answer; terminals and some Electron apps don't.
enum CursorContext {
    enum Before: Equatable {
        /// Start of the field, or whitespace before the cursor: no space needed.
        case startOrWhitespace
        /// A letter, digit or punctuation before the cursor: start with a space.
        case text
        /// The app didn't say.
        case unknown
    }

    /// Terminals expose their whole scrollback as one text area and report the
    /// selection, not the shell's cursor (Ghostty always says position 0). Their
    /// answer is meaningless, so they are treated as not answering.
    static let terminalBundleIDs: Set<String> = [
        "com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2", "com.github.wez.wezterm",
        "net.kovidgoyal.kitty", "org.alacritty", "dev.warp.Warp-Stable", "co.zeit.hyper",
    ]

    /// Reads the character before the cursor in the focused element of the app.
    /// Call off the main thread: a slow app can take up to the messaging timeout.
    static func characterBefore(pid: pid_t) -> Before {
        if let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, terminalBundleIDs.contains(id) {
            return .unknown
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let focused: AXUIElement = copy(app, kAXFocusedUIElementAttribute) else { return .unknown }
        AXUIElementSetMessagingTimeout(focused, 0.25)

        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rv = rangeValue, CFGetTypeID(rv) == AXValueGetTypeID() else { return .unknown }
        var range = CFRange()
        guard AXValueGetValue(rv as! AXValue, .cfRange, &range) else { return .unknown }
        if range.location == 0 {
            // Reliable only for an empty field; some apps report 0 whatever the cursor.
            var count: CFTypeRef?
            if AXUIElementCopyAttributeValue(focused, kAXNumberOfCharactersAttribute as CFString, &count) == .success,
               (count as? Int) == 0 {
                return .startOrWhitespace
            }
            return .unknown
        }

        // Preferred: ask for exactly the character before the cursor.
        var before = CFRange(location: range.location - 1, length: 1)
        if let param = AXValueCreate(.cfRange, &before) {
            var out: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(focused, kAXStringForRangeParameterizedAttribute as CFString,
                                                          param, &out) == .success,
               let s = out as? String, let ch = s.last {
                return classify(ch)
            }
        }
        // Fallback: the whole value (UTF-16 offsets, like the range).
        if let value: String = copy(focused, kAXValueAttribute) {
            let utf16 = Array(value.utf16)
            let i = range.location - 1
            if i >= 0, i < utf16.count, let ch = String(utf16CodeUnits: [utf16[i]], count: 1).last {
                return classify(ch)
            }
        }
        return .unknown
    }

    private static func classify(_ ch: Character) -> Before {
        ch.isWhitespace || ch.isNewline ? .startOrWhitespace : .text
    }

    private static func copy<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }
}
