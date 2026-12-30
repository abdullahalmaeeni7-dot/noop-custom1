import Foundation
import WhoopProtocol
import WhoopStore

/// Saves what the strap sends live. Port of NOOP's `Collector` (PolyForm Noncommercial 1.0.0,
/// Copyright 2026 NoopApp) without its research captures.
@MainActor
final class LiveCollector {
    private let store: HistoryWriting
    private let deviceID: String
    private let now: () -> Date
    private let log: (String) -> Void
    private var frames: [ParsedFrame] = []
    private var firstFrameAt: Date?
    private var pending = Streams()
    private var lastContact: StandardHRContact?
    /// Rows kept in memory while the database cannot be written, roughly six hours of readings.
    private static let maximumPending = 60_000

    var clock: ClockRef?
    var family = DeviceFamily.whoop4

    init(store: HistoryWriting, deviceID: String, now: @escaping () -> Date, log: @escaping (String) -> Void) {
        self.store = store; self.deviceID = deviceID; self.now = now; self.log = log
    }

    /// WHOOP 4.0 frames carry the strap clock, so they wait until that clock is known.
    func add(_ parsed: ParsedFrame) {
        frames.append(parsed)
        if clock == nil, frames.count > 4096 { frames.removeFirst(frames.count - 4096) }
        let started = firstFrameAt ?? now()
        firstFrameAt = started
        guard clock != nil, frames.count >= 64 || now().timeIntervalSince(started) >= 30 else { return }
        Task { await flush() }
    }

    func add(_ reading: StandardHeartRate.Reading, at date: Date) {
        let timestamp = Int(date.timeIntervalSince1970)
        if (30...220).contains(reading.bpm) { pending.hr.append(HRSample(ts: timestamp, bpm: reading.bpm)) }
        let channel: RRSourceChannel = family == .whoop5 ? .whoop5Standard : .whoop4Standard
        for value in reading.intervals(family: family) where (250...3000).contains(value) {
            pending.rr.append(RRInterval(ts: timestamp, rrMs: value, srcChannel: channel))
        }
        if StandardHRMapping.shouldRecordContact(previous: lastContact, current: reading.contact) {
            lastContact = reading.contact
            pending.events += StandardHRMapping.samples(fromHR: reading.bpm, rr: [], contact: reading.contact, at: timestamp).events
        }
        if pending.hr.count + pending.rr.count + pending.events.count >= 30 { Task { await flush() } }
    }

    func flush() async {
        if let clock, !frames.isEmpty {
            let batch = frames
            frames.removeAll(keepingCapacity: true); firstFrameAt = nil
            let streams = extractStreams(batch, deviceClockRef: clock.device, wallClockRef: clock.wall, family: family)
            do { try await store.insert(streams, deviceId: deviceID) }
            catch {
                frames.insert(contentsOf: batch.suffix(4096), at: 0)
                log("Live: could not save \(batch.count) packets, will retry")
            }
        }
        guard !(pending.hr.isEmpty && pending.rr.isEmpty && pending.events.isEmpty) else { return }
        let batch = pending
        pending = Streams()
        do { try await store.insert(batch, deviceId: deviceID) }
        catch {
            pending.hr = (batch.hr + pending.hr).suffix(Self.maximumPending)
            pending.rr = (batch.rr + pending.rr).suffix(Self.maximumPending)
            pending.events = (batch.events + pending.events).suffix(1000)
            log("Live: could not save \(batch.hr.count) readings, will retry")
        }
    }
}
