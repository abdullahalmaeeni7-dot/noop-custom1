import Foundation
import WhoopProtocol

/// Keeps the raw bytes of records this app cannot decode, so confirming receipt to the strap
/// never discards something a later version could read. Same role as NOOP's `RawHistoryArchive`.
struct RejectedRecordArchive {
    static let maximumBytes = 5 * 1024 * 1024
    let fileURL: URL
    var maximumBytes = RejectedRecordArchive.maximumBytes

    /// False means the bytes are not safely stored and receipt must not be confirmed.
    func archive(_ frames: [[UInt8]], trim: UInt32, family: DeviceFamily) -> Bool {
        guard !frames.isEmpty else { return true }
        let text = frames.map { frame in
            "{\"trim\":\(trim),\"family\":\"\(family.rawValue)\",\"frameHex\":\"\(frame.map { String(format: "%02x", $0) }.joined())\"}\n"
        }.joined()
        let data = Data(text.utf8)
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
            if size > 0, size + data.count <= maximumBytes {
                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.synchronize()
                return true
            }
            // Full: keep the newest half so one unreadable firmware cannot stop syncing for good.
            var kept = Data()
            if size > 0, let existing = try? Data(contentsOf: fileURL) {
                let tail = existing.suffix(max(0, maximumBytes / 2 - data.count))
                if let newline = tail.firstIndex(of: 0x0A) { kept = Data(tail[tail.index(after: newline)...]) }
            }
            #if os(iOS)
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            #else
            let options: Data.WritingOptions = [.atomic]
            #endif
            try (kept + data).write(to: fileURL, options: options)
            return true
        } catch { return false }
    }
}
