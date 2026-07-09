import Foundation
import os

/// Diagnostic tracing that writes to BOTH os_log and a plain file
/// (`/tmp/voltwhispr-debug.log`) so it can be read directly regardless of
/// unified-log visibility. Temporary instrumentation for diagnosing the
/// record → cleanup → clipboard pipeline. Thread-safe (serial file queue),
/// callable from the audio/recognition background callbacks.
enum AppLog {
    static let osLogger = Logger(subsystem: "com.voltcontent.voltwhispr", category: "pipeline")
    static let fileURL = URL(fileURLWithPath: "/tmp/voltwhispr-debug.log")
    private static let queue = DispatchQueue(label: "com.voltcontent.voltwhispr.applog")

    static func trace(_ message: String) {
        osLogger.notice("\(message, privacy: .public)")
        let line = "\(Date()) \(message)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: fileURL.path),
               let fh = try? FileHandle(forWritingTo: fileURL) {
                defer { try? fh.close() }
                _ = try? fh.seekToEnd()
                try? fh.write(contentsOf: data)
            } else {
                try? data.write(to: fileURL)
            }
        }
    }
}
