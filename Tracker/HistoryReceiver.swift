import Foundation
import WhoopProtocol
import WhoopStore

/// What the receiver needs from storage. `WhoopStore` provides it; tests use a failing one.
protocol HistoryWriting: AnyObject, Sendable {
    @discardableResult
    func insert(_ streams: Streams, deviceId: String) async throws
        -> (hr: Int, rr: Int, events: Int, battery: Int, spo2: Int, skinTemp: Int, resp: Int, gravity: Int)
    func setCursor(_ name: String, _ value: Int) async throws
}
extension WhoopStore: HistoryWriting {}

/// Collects one stored-history session. Port of NOOP's `Backfiller` (PolyForm Noncommercial
/// 1.0.0, Copyright 2026 NoopApp).
///
/// The strap deletes a chunk once receipt is confirmed, so the order is fixed: decoded rows are
/// written, undecodable records are archived, the cursor is saved, and only then is the chunk
/// confirmed. Any failure stops every later confirmation in the session, because confirming a
/// later chunk would also release the earlier one.
@MainActor
final class HistoryReceiver {
    struct Totals: Equatable {
        var rows = 0
        var heartRates = 0
        var motion = 0
        var chunks = 0
        var undecoded = 0
        var newestTimestamp: Int?
    }

    private let store: HistoryWriting
    private let deviceID: String
    private let archive: ([[UInt8]], UInt32, DeviceFamily) -> Bool
    private let confirm: (UInt32, [UInt8]) -> Void
    private let log: (String) -> Void
    private let now: () -> Date

    /// Maps the strap clock to real time. Nil means the strap clock is already trusted as real time.
    var clock: ClockRef?
    var oldestStored: Int?
    var newestStored: Int?

    private(set) var isReceiving = false
    private(set) var writeFailed = false
    private(set) var totals = Totals()
    private(set) var lastConfirmedTrim: UInt32?
    /// The strap answered that it has no position in its own storage.
    private(set) var reportedNoCursor = false
    private var family = DeviceFamily.whoop4
    private var chunk: [[UInt8]] = []
    /// Changes with every session, so work finishing late cannot confirm on a newer link.
    private var session = 0

    init(store: HistoryWriting, deviceID: String, now: @escaping () -> Date,
         archive: @escaping ([[UInt8]], UInt32, DeviceFamily) -> Bool,
         log: @escaping (String) -> Void, confirm: @escaping (UInt32, [UInt8]) -> Void) {
        self.store = store; self.deviceID = deviceID; self.now = now
        self.archive = archive; self.log = log; self.confirm = confirm
    }

    func begin(family: DeviceFamily) {
        self.family = family; session += 1
        isReceiving = true; writeFailed = false; reportedNoCursor = false
        totals = Totals(); chunk.removeAll(keepingCapacity: true)
    }

    func cancel() { isReceiving = false; session += 1; chunk.removeAll(keepingCapacity: true) }

    func receive(_ frame: [UInt8]) async {
        switch classifyHistoricalMeta(parseFrame(frame, family: family)) {
        case .start: chunk.removeAll(keepingCapacity: true)
        case .end(_, let trim): await finishChunk(trim: trim, endFrame: frame)
        case .complete: cancel()
        case .other: if isReceiving { chunk.append(frame) }
        }
    }

    /// The eight bytes of a chunk's end marker that must be echoed back to confirm it.
    static func confirmationBytes(_ frame: [UInt8], family: DeviceFamily) -> [UInt8]? {
        let start = family == .whoop5 ? 21 : 17
        guard frame.count >= start + 8 else { return nil }
        return Array(frame[start..<(start + 8)])
    }

    private func finishChunk(trim: UInt32, endFrame: [UInt8]) async {
        guard let confirmation = Self.confirmationBytes(endFrame, family: family) else { return }
        let frames = chunk, current = session
        chunk.removeAll(keepingCapacity: true)
        if !frames.isEmpty {
            let time = Int(now().timeIntervalSince1970)
            let reference = clock ?? ClockRef(device: time, wall: time)
            let family = family, oldest = oldestStored, newest = newestStored
            let (decoded, rejected) = await Task.detached(priority: .utility) {
                (extractHistoricalStreams(frames.map { parseFrame($0, family: family) },
                                          deviceClockRef: reference.device, wallClockRef: reference.wall, family: family,
                                          sessionOldestUnix: oldest, sessionNewestUnix: newest, subLagInterp: false),
                 rejectedHistoricalRecords(frames, family: family))
            }.value
            do {
                let saved = try await store.insert(decoded, deviceId: deviceID)
                totals.rows += saved.hr + saved.rr + saved.spo2 + saved.skinTemp + saved.resp + saved.gravity
                totals.heartRates += saved.hr
                totals.motion += saved.gravity
                if let newest = (decoded.hr.map(\.ts) + decoded.gravity.map(\.ts)).max() {
                    totals.newestTimestamp = max(totals.newestTimestamp ?? newest, newest)
                }
            } catch {
                fail("could not save decoded records")
                return
            }
            if decoded.droppedImplausible > 0 { log("History: \(decoded.droppedImplausible) records had impossible dates and were skipped") }
            if !rejected.isEmpty {
                totals.undecoded += rejected.count
                guard archive(rejected, trim, family) else { fail("could not archive undecoded records"); return }
            }
        }
        if trim == .max { reportedNoCursor = true }
        guard !writeFailed, current == session else { return }
        do { try await store.setCursor("strap_trim", Int(trim)) }
        catch { fail("could not save the history position"); return }
        guard current == session else { return }
        totals.chunks += 1
        lastConfirmedTrim = trim
        confirm(trim, confirmation)
    }

    private func fail(_ reason: String) {
        writeFailed = true
        log("History: \(reason). Receipt is withheld, so the strap keeps this data")
    }
}
