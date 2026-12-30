import Foundation
import WhoopProtocol
import WhoopStore

/// The one object the app talks to: it owns the strap session, the on-device database and scoring.
@MainActor
public final class TrackerEngine {
    public struct StoredTotals: Equatable, Sendable {
        public var heartRates = 0
        public var oldest: Date?
        public var newest: Date?
        public init() {}
    }
    public struct HeartRatePoint: Equatable, Sendable {
        public var date: Date
        public var bpm: Double
    }

    public let session: StrapSession
    public let log: StrapLog
    public private(set) var results = TrackerResults()
    public private(set) var isScoring = false
    /// The database could not be opened. Nothing is confirmed to the strap in that state.
    public private(set) var storageFailed = false

    public var onStateChange: ((StrapState) -> Void)?
    public var onHistorySaved: ((_ finished: Bool) -> Void)?
    public var onResults: ((TrackerResults) -> Void)?

    private static let modelKey = "tracker.model"
    private let preferences: UserDefaults
    private let folder: URL?
    private var store: WhoopStore?
    private var scoring: TrackerScoring?
    private var registeredModel: StrapModel?
    private var scoringRequest: (profile: TrackerProfile, references: [TrackerReferenceNight])?

    /// `directory` is for tests; the app uses its own protected folder.
    public init(scheduler: StrapScheduler? = nil, preferences: UserDefaults = .standard, directory: URL? = nil) {
        self.preferences = preferences
        folder = directory ?? (try? TrackerDatabase.directory())
        log = StrapLog(fileURL: folder?.appendingPathComponent("connection.log"))
        session = StrapSession(scheduler: scheduler ?? MainQueueScheduler(), preferences: preferences, log: log)
        session.onStateChange = { [weak self] state in self?.stateChanged(state) }
        session.onHistorySaved = { [weak self] finished in self?.onHistorySaved?(finished) }
    }

    /// The generation last seen, so searching can start with the right one.
    public var lastModel: StrapModel { preferences.string(forKey: Self.modelKey).flatMap(StrapModel.init(rawValue:)) ?? .whoop4 }

    /// Safe to call repeatedly; a failed open is tried again.
    public func openStorage() async {
        guard store == nil, let folder else { storageFailed = store == nil; return }
        do {
            let opened = try await TrackerDatabase.open(in: folder)
            guard store == nil else { return }
            store = opened; storageFailed = false
            scoring = TrackerScoring(store: opened, deviceID: TrackerDatabase.deviceID, cacheURL: folder.appendingPathComponent("scores.json"))
            register(session.state.model)
            session.attach(store: opened, deviceID: TrackerDatabase.deviceID,
                           archive: RejectedRecordArchive(fileURL: folder.appendingPathComponent("undecoded.jsonl")))
        } catch {
            storageFailed = true
            session.note("The tracker database could not be opened: \(type(of: error))")
        }
    }

    private func stateChanged(_ state: StrapState) {
        if state.isBonded || state.reading != nil { register(state.model) }
        onStateChange?(state)
    }

    private func register(_ model: StrapModel?) {
        guard let model, model != registeredModel else { return }
        preferences.set(model.rawValue, forKey: Self.modelKey)
        guard let store else { return }
        registeredModel = model
        let now = Int(Date().timeIntervalSince1970)
        // Decides which of the strap's two beat sources is read back.
        try? DeviceRegistryStore(dbQueue: store.registryWriter).add(PairedDevice(
            id: TrackerDatabase.deviceID, brand: "WHOOP", model: model.rawValue, sourceKind: .liveBLE,
            capabilities: Set(Metric.allCases), status: .active, addedAt: now, lastSeenAt: now))
    }

    // MARK: Scores

    /// Scores the last three weeks. A request made while one is running starts another afterwards.
    public func score(profile: TrackerProfile, references: [TrackerReferenceNight], now: Date = Date(), timeZone: TimeZone = .current) async {
        scoringRequest = (profile, references)
        guard !isScoring else { return }
        await openStorage()
        guard let scoring else { return }
        isScoring = true
        defer { isScoring = false }
        while let request = scoringRequest {
            scoringRequest = nil
            await session.flush()
            let found = await scoring.run(model: session.state.model ?? lastModel, profile: request.profile,
                                          references: request.references, now: now, timeZone: timeZone)
            results = found
            onResults?(found)
        }
    }

    public func heartRates(from start: Date, to end: Date, everySeconds seconds: Int = 60) async -> [HeartRatePoint] {
        guard let store else { return [] }
        let found = try? await store.hrBuckets(deviceId: TrackerDatabase.deviceID, from: Int(start.timeIntervalSince1970),
                                               to: Int(end.timeIntervalSince1970), bucketSeconds: seconds)
        return (found ?? []).map { HeartRatePoint(date: Date(timeIntervalSince1970: TimeInterval($0.ts)), bpm: $0.bpm) }
    }

    public func storedTotals() async -> StoredTotals {
        var totals = StoredTotals()
        guard let store else { return totals }
        let id = TrackerDatabase.deviceID, far = 4_102_444_800
        guard let print = try? await store.hrFingerprint(deviceId: id, from: 0, to: far) else { return totals }
        totals.heartRates = print.count
        if print.count > 0 {
            totals.newest = Date(timeIntervalSince1970: TimeInterval(print.maxTs))
            totals.oldest = (try? await store.hrSamples(deviceId: id, from: 0, to: far, limit: 1))?.first
                .map { Date(timeIntervalSince1970: TimeInterval($0.ts)) }
        }
        return totals
    }

    /// Removes every reading, score and log kept by the tracker on this iPhone.
    public func deleteEverything() async throws {
        await openStorage()
        guard let store else { throw CocoaError(.fileReadUnknown) }
        try await store.deleteAllData(deviceId: TrackerDatabase.deviceID)
        await scoring?.reset()
        if let folder { try? FileManager.default.removeItem(at: folder.appendingPathComponent("undecoded.jsonl")) }
        results = TrackerResults()
        registeredModel = nil
        register(session.state.model)
        onResults?(results)
    }
}
