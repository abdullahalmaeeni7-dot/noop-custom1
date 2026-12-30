import Foundation
import WhoopProtocol
import WhoopStore
@testable import WHOOPTracker

/// Time that moves only when a test says so.
@MainActor
final class ManualScheduler: StrapScheduler {
    private(set) var now: Date
    private var timers: [(due: Date, timer: StrapTimer)] = []
    init(now: Date = Date(timeIntervalSince1970: 1_781_000_000)) { self.now = now }

    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> StrapTimer {
        let timer = StrapTimer(action)
        timers.append((now.addingTimeInterval(seconds), timer))
        return timer
    }

    func advance(_ seconds: TimeInterval) async {
        let end = now.addingTimeInterval(seconds)
        while let index = timers.indices.filter({ timers[$0].due <= end }).min(by: { timers[$0].due < timers[$1].due }) {
            let next = timers.remove(at: index)
            now = max(now, next.due)
            next.timer.fire()
            await settle()
        }
        now = end
        await settle()
    }
}

/// Lets queued work, including database writes on other threads, finish.
@MainActor
func settle() async {
    for _ in 0..<12 { await Task.yield() }
    try? await Task.sleep(nanoseconds: 3_000_000)
}

@MainActor
func waitUntil(_ timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > end { return false }
        await settle()
    }
    return true
}

/// Answers like a strap: nothing works before pairing, chunks are resent until confirmed, and a
/// confirmed chunk is gone for good.
@MainActor
final class SimulatedStrap: StrapTransport {
    enum Pairing { case accept, refuse, refuseOnce, silent }
    struct Chunk { var trim: UInt32; var records: [[UInt8]] }
    struct Write: Equatable { var opcode: UInt8; var payload: [UInt8]; var confirmed: Bool }

    let model: StrapModel
    let session: StrapSession
    let scheduler: ManualScheduler
    var pairing = Pairing.accept
    var clockUnix: UInt32 = 0
    var chunks: [Chunk] = []
    /// A strap may close a session with more still stored.
    var chunksPerSession = Int.max
    var answersHistory = true
    var stopsMidway = false
    /// Runs just before a chunk is deleted, to check what the phone had saved by then.
    var willDelete: ((Chunk) -> Void)?

    private(set) var writes: [Write] = []
    private(set) var log: [String] = []
    private(set) var notifying: Set<StrapChannel> = []
    private(set) var deleted: [UInt32] = []
    private(set) var resets = 0
    private(set) var realtime = false
    var isLinked = false
    private var paired = false
    private var sentThisSession = 0
    private var awaiting: Chunk?

    init(model: StrapModel, session: StrapSession, scheduler: ManualScheduler) {
        self.model = model; self.session = session; self.scheduler = scheduler
        session.attach(self)
    }

    var channels: [StrapChannel] {
        [.heartRate, .battery] + (model == .whoop4
            ? [.whoop4Command, .whoop4Responses, .whoop4Events, .whoop4Data]
            : [.whoop5Command, .whoop5Responses, .whoop5Events, .whoop5Data, .whoop5Extra])
    }
    func opcodes() -> [UInt8] { writes.map(\.opcode) }

    func connect(id: String = "strap", restored: Bool = false, notifying: Set<StrapChannel> = []) async {
        isLinked = true; self.notifying = notifying; paired = false; awaiting = nil
        session.linkOpened(strapID: id, model: model, restored: restored)
        session.channelsFound(channels)
        await settle()
    }

    func disconnect(intentional: Bool = false, timedOut: Bool = false) async {
        isLinked = false; notifying = []; paired = false
        session.linkClosed(intentional: intentional, timedOut: timedOut)
        await settle()
    }

    // MARK: StrapTransport

    func isNotifying(_ channel: StrapChannel) -> Bool { notifying.contains(channel) }
    func read(_ channel: StrapChannel) { log.append("read \(channel)") }
    func resetLink() { resets += 1 }

    func setNotify(_ enabled: Bool, for channel: StrapChannel) {
        log.append("\(enabled ? "subscribe" : "unsubscribe") \(channel)\(paired ? "" : " before pairing")")
        if enabled { notifying.insert(channel) } else { notifying.remove(channel) }
    }

    func write(_ bytes: [UInt8], to channel: StrapChannel, confirmed: Bool) {
        let start = model == .whoop4 ? 4 : 8
        let write = Write(opcode: bytes[start + 2], payload: Array(bytes[(start + 3)..<(bytes.count - 4)]), confirmed: confirmed)
        writes.append(write)
        log.append("write \(write.opcode)")
        if confirmed {
            if !paired {
                switch pairing {
                case .silent: return
                case .refuse: later { self.session.writeFinished(channel, failure: .notPaired) }; return
                case .refuseOnce:
                    pairing = .accept
                    later { self.session.writeFinished(channel, failure: .notPaired) }; return
                case .accept: paired = true
                }
            }
            later { self.session.writeFinished(channel, failure: nil) }
        }
        guard paired else { return }
        switch StrapCommand(rawValue: write.opcode) {
        case .setClock where write.payload.count >= 8:
            clockUnix = write.payload.prefix(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }
        case .getClock: respond(11, le32(clockUnix) + [0, 0])
        case .getBatteryLevel: respond(26, [0xBC, 0x02])
        case .getDataRange: respond(34, [0] + le32(UInt32(scheduler.now.timeIntervalSince1970) - 60))
        case .toggleRealtimeHR: realtime = write.payload.first == 1
        case .sendHistoricalData: if answersHistory { sentThisSession = 0; sendNext(first: true) }
        case .historicalDataResult: confirm(write.payload)
        default: break
        }
    }

    // MARK: Stored history

    private func sendNext(first: Bool = false) {
        guard sentThisSession < chunksPerSession, let chunk = chunks.first else {
            emit(meta(3), on: data); return
        }
        sentThisSession += 1; awaiting = chunk
        emit(meta(1), on: data)
        for record in chunk.records { emit(record, on: data) }
        if stopsMidway { return }
        emit(meta(2, trim: chunk.trim), on: data)
    }

    private func confirm(_ payload: [UInt8]) {
        guard let chunk = awaiting, payload.count >= 9, payload[0] == 1,
              Array(payload[1..<5]) == le32(chunk.trim) else { return }
        willDelete?(chunk)
        awaiting = nil; chunks.removeFirst(); deleted.append(chunk.trim)
        sendNext()
    }

    // MARK: Frames

    private var data: StrapChannel { model == .whoop4 ? .whoop4Data : .whoop5Data }
    private func later(_ action: @escaping @MainActor () -> Void) { Task { @MainActor in action() } }

    /// Delivered in 20-byte pieces, as Bluetooth does.
    func emit(_ frame: [UInt8], on channel: StrapChannel) {
        guard notifying.contains(channel) else { return }
        for start in stride(from: 0, to: frame.count, by: 20) {
            let piece = Array(frame[start..<min(start + 20, frame.count)])
            later { self.session.received(piece, on: channel) }
        }
    }

    func heartRate(_ bpm: UInt8, rr: [UInt16] = []) {
        guard notifying.contains(.heartRate) else { return }
        let beats = rr.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        session.received([rr.isEmpty ? 0x00 : 0x10, bpm] + beats, on: .heartRate)
    }

    private func respond(_ opcode: UInt8, _ body: [UInt8]) {
        guard model == .whoop4 else { return }
        emit(frameFromPayload([0, 1] + body, type: 36, seq: 1, cmd: opcode), on: .whoop4Responses)
    }

    private func meta(_ kind: UInt8, trim: UInt32 = 0) -> [UInt8] {
        let body = le32(UInt32(scheduler.now.timeIntervalSince1970)) + [0, 0] + le32(1) + le32(trim) + le32(16)
        return model == .whoop4 ? frameFromPayload(body, type: 49, cmd: kind)
            : puffinCommandFrame(cmd: kind, seq: 0, payload: body, type: 49)
    }

    func realtimeFrame(bpm: UInt8) -> [UInt8] {
        frameFromPayload(le32(UInt32(scheduler.now.timeIntervalSince1970)) + [0, 0, bpm, 0], type: 40)
    }
}

func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> (8 * UInt32($0))) & 0xFF) } }

/// One second of stored data, in the exact layout each strap generation uses.
enum StoredRecord {
    private static let whoop4 = "aa5a008e2f18000000000000f153650000000000003f0152030000000000000000dc053075000000cdcc4c3dcdcccc3d5a657e3f00000040cdcc4c3dcdcccc3d5a657e3f504668428403200364006400b80bb80b000000000000c25c1a88"
    private static let whoop5 = "aa01740001003fb12f1280733d8401b69f266a66460066025a0265020000000000007b0a8d656463ff0012163cf6a439bf2924fd3ed763fe3e3200aa000000000000000000f7000901f10b0007010c020c00000000000000000000000000000000000000000000000100656f1e1e0000009d61a7c00000003e862817"

    static func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    static func make(_ model: StrapModel, unix: Int, bpm: UInt8, rr: UInt16, gravity: (Float, Float, Float) = (0.05, 0.1, 0.99),
                     version: UInt8? = nil) -> [UInt8] {
        var frame = bytes(model == .whoop4 ? whoop4 : whoop5)
        let at = model == .whoop4 ? (unix: 11, hr: 21, gravity: 40, inner: 4, version: 5) : (unix: 15, hr: 22, gravity: 45, inner: 8, version: 9)
        frame.replaceSubrange(at.unix..<(at.unix + 4), with: le32(UInt32(unix)))
        frame[at.hr] = bpm; frame[at.hr + 1] = 1
        frame[at.hr + 2] = UInt8(rr & 0xFF); frame[at.hr + 3] = UInt8(rr >> 8)
        frame[at.hr + 4] = 0; frame[at.hr + 5] = 0
        for (index, value) in [gravity.0, gravity.1, gravity.2].enumerated() {
            let start = at.gravity + index * 4
            frame.replaceSubrange(start..<(start + 4), with: le32(value.bitPattern))
        }
        if let version { frame[at.version] = version }
        let end = frame.count - 4
        frame.replaceSubrange(end..<(end + 4), with: le32(crc32(Array(frame[at.inner..<end]))))
        return frame
    }

    static func chunk(_ model: StrapModel, trim: UInt32, from unix: Int, count: Int = 20) -> SimulatedStrap.Chunk {
        .init(trim: trim, records: (0..<count).map { make(model, unix: unix + $0, bpm: UInt8(58 + $0 % 5), rr: 1000) })
    }
}

/// A database that can be told to refuse writes.
final class UnreliableStore: HistoryWriting, @unchecked Sendable {
    let store: WhoopStore
    private let lock = NSLock()
    private var refusing = false
    var refusesWrites: Bool {
        get { lock.withLock { refusing } }
        set { lock.withLock { refusing = newValue } }
    }
    init(_ store: WhoopStore) { self.store = store }
    struct Full: Error {}
    func insert(_ streams: Streams, deviceId: String) async throws
        -> (hr: Int, rr: Int, events: Int, battery: Int, spo2: Int, skinTemp: Int, resp: Int, gravity: Int) {
        if refusesWrites { throw Full() }
        return try await store.insert(streams, deviceId: deviceId)
    }
    func setCursor(_ name: String, _ value: Int) async throws {
        if refusesWrites { throw Full() }
        try await store.setCursor(name, value)
    }
}
