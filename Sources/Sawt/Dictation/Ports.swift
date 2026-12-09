import Cocoa
import CoreAudio
import SawtCore

/// The parts of a dictation that touch the system. The app uses the real
/// implementations; the self-test (`Sawt --self-test`) swaps in file-based ones
/// so the controller can be run end to end against the live API.

protocol AudioSource: AnyObject {
    /// Called on any thread with mono PCM16 at 24 kHz.
    var onChunk: ((Data) -> Void)? { get set }
    func start(deviceID: AudioDeviceID?) throws
    func stop()
}

protocol TextSink: AnyObject {
    /// Called on the main thread when typing stopped because focus left the target app.
    var onFocusLost: (() -> Void)? { get set }
    func begin(targetPid: pid_t)
    func halt()
    func apply(_ ops: [TypingOp], completion: (() -> Void)?)
    func flush(_ completion: @escaping () -> Void)
}

/// Whether the text cursor in the target app has non-whitespace text before it.
protocol CursorSource {
    func characterBefore(pid: pid_t) -> CursorContext.Before
}

struct AccessibilityCursorSource: CursorSource {
    func characterBefore(pid: pid_t) -> CursorContext.Before { CursorContext.characterBefore(pid: pid) }
}

protocol ContextSource {
    /// Whether screen context can be captured at all (e.g. Screen Recording permission).
    var isAvailable: Bool { get }
    func capture(pid: pid_t, accurate: Bool, timeout: TimeInterval) async
        -> Result<ContextCapture.Result, ContextCapture.Failure>
}

extension AudioRecorder: AudioSource {}
extension Typer: TextSink {}

/// Screenshot of the frontmost window plus OCR.
struct ScreenContextSource: ContextSource {
    var isAvailable: Bool { CGPreflightScreenCaptureAccess() }
    func capture(pid: pid_t, accurate: Bool, timeout: TimeInterval) async
        -> Result<ContextCapture.Result, ContextCapture.Failure> {
        await ContextCapture.capture(pid: pid, accurate: accurate, timeout: timeout)
    }
}
