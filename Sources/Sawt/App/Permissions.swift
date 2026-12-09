import AVFoundation
import Cocoa

/// The three permissions sawt needs (R8.1).
enum Permission: CaseIterable, Identifiable {
    case accessibility, microphone, screenRecording
    var id: Self { self }

    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .microphone: return "Microphone"
        case .screenRecording: return "Screen Recording"
        }
    }

    var explanation: String {
        switch self {
        case .accessibility:
            return "Detects the right Command key and types the transcript into the app you are using."
        case .microphone:
            return "Records your voice while you hold right Command."
        case .screenRecording:
            return "Reads the text in the window you are dictating into, so names and terms are spelled correctly. The screenshot stays on this Mac; only the recognized text is sent to OpenAI. Optional: dictation works without it."
        }
    }

    var isGranted: Bool {
        switch self {
        case .accessibility: return AXIsProcessTrusted()
        case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        }
    }

    /// Shows the system prompt where macOS has one, then opens the right System Settings page.
    func request() {
        switch self {
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) { openSettings() }
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { _ in }
            default: openSettings()
            }
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { openSettings() }
        }
    }

    func openSettings() {
        let anchor: String
        switch self {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .microphone: anchor = "Privacy_Microphone"
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
