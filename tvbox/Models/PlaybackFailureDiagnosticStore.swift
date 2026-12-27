import Foundation

/// Keeps the last low-risk KSPlayer failure details so the playback page can
/// distinguish transport/HTTP/decoder failures from a generic route failure.
/// The URL itself is never retained; only its public host is used.
enum PlaybackFailureDiagnosticStore {
    private static let lock = NSLock()
    private static var latestDiagnostic: String?

    static func record(error: Error?, url: URL?) {
        let host = url?.host?.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = host?.isEmpty == false ? "，主机 \(host!)" : ""
        let detail: String
        if let error {
            let nsError = error as NSError
            detail = "\(nsError.domain) (\(nsError.code))"
        } else {
            detail = "KSPlayer 未提供底层错误码"
        }

        lock.lock()
        latestDiagnostic = "播放器诊断：\(detail)\(endpoint)"
        lock.unlock()
    }

    static func consume() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let value = latestDiagnostic
        latestDiagnostic = nil
        return value
    }

    static func clear() {
        lock.lock()
        latestDiagnostic = nil
        lock.unlock()
    }
}
