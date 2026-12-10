import ApplicationServices
import Carbon
import Cocoa
import ScreenCaptureKit
import Vision

/// Screenshot of the frontmost window, read with on-device OCR (R2.2, R3).
/// The image stays in memory and is never written to disk or sent anywhere (N1).
enum ContextCapture {
    struct Result {
        let text: String
        let captureMs: Int
        let ocrMs: Int
    }

    enum Failure: Error, CustomStringConvertible {
        case noWindow, captureFailed(String), timedOut, sensitiveWindow(String)
        var description: String {
            switch self {
            case .noWindow: return "no on-screen window of the frontmost app"
            case .captureFailed(let m): return "screenshot failed: \(m)"
            case .timedOut: return "timed out"
            case .sensitiveWindow(let reason): return "skipped sensitive window (\(reason))"
            }
        }
    }

    /// Dedicated credential managers whose window contents should not be OCR'd
    /// and transmitted as transcription context.
    static let sensitiveBundleIDs: Set<String> = [
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.dashlane.Dashlane",
        "com.lastpass.LastPass",
        "com.enpass.Enpass-Desktop",
        "com.strongboxsafe.Strongbox",
    ]

    /// Captures the frontmost window of `pid` and returns its text.
    /// Gives up after `timeout` seconds (R3.4).
    /// Text is always recognized at the accurate level: the fast level drops
    /// diacritics in names (Szczepański, Joaquín), which defeats the purpose.
    static func capture(pid: pid_t, timeout: TimeInterval) async -> Swift.Result<Result, Failure> {
        // A task group would wait for the capture even after the timeout, because
        // ScreenCaptureKit calls don't stop when cancelled. Race them instead:
        // the first to finish resumes the continuation.
        await withCheckedContinuation { continuation in
            let once = Once()
            Task.detached {
                let result = await captureAndRead(pid: pid)
                if once.claim() { continuation.resume(returning: result) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.claim() { continuation.resume(returning: .failure(.timedOut)) }
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }

    static func isSensitiveApp(pid: pid_t) -> Bool {
        guard pid > 0, let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else {
            return false
        }
        return sensitiveBundleIDs.contains(bundleID)
    }

    private static func sensitiveReason(pid: pid_t) async -> String? {
        if await MainActor.run(body: { IsSecureEventInputEnabled() }) {
            return "secure input active"
        }
        if isSensitiveApp(pid: pid) {
            return "password manager"
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
           let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() {
            let element = f as! AXUIElement
            AXUIElementSetMessagingTimeout(element, 0.1)
            var subrole: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success,
               (subrole as? String) == (kAXSecureTextFieldSubrole as String) {
                return "password field"
            }
        }
        return nil
    }

    private static func captureAndRead(pid: pid_t) async -> Swift.Result<Result, Failure> {
        guard pid > 0 else { return .failure(.noWindow) }
        if let reason = await sensitiveReason(pid: pid) {
            return .failure(.sensitiveWindow(reason))
        }
        let t0 = Date()
        // CGWindowList returns on-screen windows front to back; the first normal
        // window (layer 0) of the app is the one the user is looking at.
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        guard let info = list.first(where: {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }), let windowID = info[kCGWindowNumber as String] as? CGWindowID else {
            return .failure(.noWindow)
        }
        let image: CGImage
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                return .failure(.noWindow)
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int(window.frame.width * scale)
            config.height = Int(window.frame.height * scale)
            config.showsCursor = false
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            return .failure(.captureFailed(error.localizedDescription))
        }
        let t1 = Date()
        let text = recognizeText(in: image, accurate: true)
        let t2 = Date()
        return .success(Result(text: text,
                               captureMs: Int(t1.timeIntervalSince(t0) * 1000),
                               ocrMs: Int(t2.timeIntervalSince(t1) * 1000)))
    }

    /// Recognized lines in reading order (top to bottom, then left to right), joined by newlines.
    static func recognizeText(in image: CGImage, accurate: Bool) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        // Names and identifiers are the point; don't "correct" them to dictionary words.
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return "" }
        let observations = request.results ?? []
        let sorted = observations.sorted { a, b in
            let ay = a.boundingBox.midY, by = b.boundingBox.midY
            if abs(ay - by) > min(a.boundingBox.height, b.boundingBox.height) / 2 { return ay > by }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        return sorted.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
