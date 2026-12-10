import Foundation
import os

/// Logging. `info` always goes to the unified log (Console.app, subsystem "io.github.angelol.sawt").
/// `debug` lines, which include timings and transcript text, are also written to
/// ~/Library/Logs/Sawt/sawt.log, but only when the debug log is on (N2.1, N3).
enum Log {
    private static let logger = Logger(subsystem: "io.github.angelol.sawt", category: "sawt")
    private static let queue = DispatchQueue(label: "sawt.log")
    private static var handle: FileHandle?
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    #if DEBUG
    /// Self-tests print every log line to stdout and always log debug lines.
    static var echo = false
    /// Self-tests record notification titles here.
    static var notifications: [String] = []
    static var onNotification: ((String) -> Void)?
    #endif

    static var debugEnabled: Bool {
        #if DEBUG
        if echo { return true }
        #endif
        return Settings.shared.debugLog
    }

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Sawt/sawt.log")
    }

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        if debugEnabled { write(message) }
    }

    static func debug(_ message: @autoclosure () -> String) {
        guard debugEnabled else { return }
        let m = message()
        logger.debug("\(m, privacy: .private)")
        write(m)
    }

    private static func write(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)\n"
        #if DEBUG
        if echo { print(line, terminator: ""); fflush(stdout); return }
        #endif
        queue.async {
            if handle == nil {
                let url = fileURL
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                }
                handle = try? FileHandle(forWritingTo: url)
                handle?.seekToEndOfFile()
            }
            handle?.write(line.data(using: .utf8)!)
        }
    }
}
