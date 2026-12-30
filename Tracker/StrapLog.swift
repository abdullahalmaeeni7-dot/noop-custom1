import Foundation

/// A short, shareable record of what the Bluetooth connection did. It holds connection steps
/// and byte counts only: no heart rate, no health values and no strap identifiers.
@MainActor
public final class StrapLog {
    public private(set) var lines: [String] = []
    private let limit: Int
    private let formatter: DateFormatter
    private let fileURL: URL?
    private var unsaved = 0

    public init(limit: Int = 600, fileURL: URL? = nil) {
        self.limit = limit
        self.fileURL = fileURL
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        if let fileURL, let saved = try? String(contentsOf: fileURL, encoding: .utf8) {
            lines = saved.split(separator: "\n").suffix(limit).map(String.init)
        }
    }

    public func add(_ line: String, at date: Date = Date()) {
        lines.append(formatter.string(from: date) + "  " + line)
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        unsaved += 1
        if unsaved >= 20 { save() }
    }

    public func save() {
        guard let fileURL, unsaved > 0 else { return }
        unsaved = 0
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = [.atomic]
        #endif
        try? Data(text.utf8).write(to: fileURL, options: options)
    }

    public var text: String { lines.joined(separator: "\n") + "\n" }
}
