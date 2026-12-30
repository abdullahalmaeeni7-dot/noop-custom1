import Foundation
import Combine
import UIKit
import WHOOPCore
import WHOOPTracker

/// What the screens know about the band. The connection itself lives in `StrapLink` and
/// `StrapSession`; readings and scores live in `TrackerEngine`.
@MainActor
final class DeviceModel: ObservableObject {
    @Published private(set) var strap = StrapState()
    @Published private(set) var phase = StrapLink.Phase.idle
    @Published private(set) var notice: StrapLink.Notice?
    @Published private(set) var devices: [NearbyDevice] = []
    @Published private(set) var results = TrackerResults()
    @Published private(set) var isScoring = false
    @Published private(set) var hasScored = false
    @Published private(set) var totals = TrackerEngine.StoredTotals()
    @Published private(set) var storageFailed = false
    let heartRateSamples = PassthroughSubject<HeartRateSample, Never>()

    private let engine = TrackerEngine()
    private let link: StrapLink
    private weak var store: AppStore?
    private var subscriptions: Set<AnyCancellable> = []
    private var lastScored: Date?
    /// Readings arrived while the app was off screen.
    private var scoresAreStale = false
    private var isActive = false
    private var isRecordingWorkout = false
    private static let scoreInterval: TimeInterval = 10 * 60

    init() {
        link = StrapLink(engine: engine)
        link.onChange = { [weak self] in self?.linkChanged() }
        engine.onStateChange = { [weak self] state in self?.strap = state }
        engine.session.onReading = { [weak self] reading in
            self?.heartRateSamples.send(HeartRateSample(timestamp: reading.date, bpm: Double(reading.bpm),
                                                        trackerContactReading: true, trackerRecorded: true))
        }
        engine.onHistorySaved = { [weak self] finished in
            guard let self else { return }
            if finished { self.refreshScores(force: true) } else { Task { await self.refreshTotals() } }
        }
        engine.onResults = { [weak self] results in self?.received(results) }
    }

    private func linkChanged() {
        phase = link.phase; notice = link.notice; devices = link.found
    }

    // MARK: Connection

    var isScanning: Bool { phase == .searching }
    /// The wearer is pairing right now, as opposed to a saved band that is simply out of range.
    var isConnecting: Bool { phase == .connecting }
    var isWaiting: Bool { phase == .waiting }
    var connectedName: String? { phase == .connected ? link.name : nil }
    var hasSavedTracker: Bool { link.savedID != nil }
    var isCalibrating: Bool { hasSavedTracker && hasScored && results.isCalibrating }
    var calibrationNights: Int { min(results.calibrationNights, TrackerResults.nightsNeeded) }
    static let nightsNeeded = TrackerResults.nightsNeeded
    var heartRate: Double? { strap.reading.map { Double($0.bpm) } }
    var heartRateReceivedAt: Date? { strap.reading?.date }
    var isOffBody: Bool { strap.isOnWrist == false }
    /// The one thing worth telling the wearer about the connection, if anything is wrong.
    var trouble: String? {
        if storageFailed { return "The app cannot open its storage on this iPhone. Restart the iPhone, then open the app again." }
        return strap.problem?.message ?? (notice == .preparing ? nil : notice?.message)
    }

    func search() { link.search() }
    func stop() { link.stopSearching() }
    func connect(_ device: NearbyDevice) { link.connect(device.id) }
    func cancelConnecting() { link.cancelConnecting() }
    func disconnect() { link.forget(); linkChanged() }
    func reconnectSavedDevice() { link.reconnectSaved() }
    func syncNow() { engine.session.syncNow() }

    /// Connection steps only: no heart rate, no health values and no band identifiers.
    func connectionLogFile() -> URL? {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let header = "App \(version), iOS \(UIDevice.current.systemVersion), \(strap.model?.rawValue ?? engine.lastModel.rawValue)\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tracker-connection-log.txt")
        do { try Data((header + engine.log.text).utf8).write(to: url, options: .atomic); return url } catch { return nil }
    }

    // MARK: App lifecycle

    func bind(to store: AppStore, recorder: WorkoutRecorder) {
        guard self.store == nil else { return }
        self.store = store
        recorder.$isRecording.removeDuplicates().sink { [weak self] recording in
            self?.isRecordingWorkout = recording; self?.updateRealtime()
        }.store(in: &subscriptions)
        store.$selectedDate.removeDuplicates().sink { [weak self] date in
            Task { await self?.loadHeartRates(for: date) }
        }.store(in: &subscriptions)
        store.$isLoadingSavedData.removeDuplicates().filter { !$0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.refreshScores(force: true)
        }.store(in: &subscriptions)
        store.$profile.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.refreshScores(force: true)
        }.store(in: &subscriptions)
        openStorage()
        link.reconnectSaved()
    }

    /// The database stays locked until the first unlock after a restart, so opening is tried again then.
    func openStorage() {
        Task {
            await engine.openStorage()
            storageFailed = engine.storageFailed
            await refreshTotals()
        }
    }

    func setActive(_ active: Bool) {
        isActive = active
        updateRealtime()
        guard active else { Task { await engine.session.flush() }; return }
        openStorage()
        link.reconnectSaved()
        engine.session.appBecameActive()
        refreshScores()
        refreshVisibleHeartRates()
    }

    /// Called every minute while the app is open.
    func minutePassed() {
        guard isActive else { return }
        link.reconnectSaved()
        refreshScores()
        refreshVisibleHeartRates()
    }

    private func updateRealtime() { engine.session.setRealtime(isActive || isRecordingWorkout) }

    // MARK: Scores and readings

    /// Turns stored readings into sleep, recovery and strain. Skipped off screen, where iOS gives little time.
    func refreshScores(force: Bool = false) {
        guard let store, !store.isLoadingSavedData, UIApplication.shared.applicationState != .background else {
            scoresAreStale = scoresAreStale || force
            return
        }
        if !force, !scoresAreStale, let lastScored, Date().timeIntervalSince(lastScored) < Self.scoreInterval { return }
        lastScored = Date(); scoresAreStale = false
        isScoring = true
        let profile = Self.profile(for: store), references = Self.references(in: store)
        Task {
            await engine.score(profile: profile, references: references)
            isScoring = engine.isScoring
            storageFailed = engine.storageFailed
            await refreshTotals()
            await loadHeartRates(for: store.selectedDate)
        }
    }

    private func received(_ found: TrackerResults) {
        results = found; hasScored = true
        store?.applyTracker(found.days.reduce(into: [:]) { days, day in
            if let date = NutritionDay.date(day.day) { days[date] = TrackerDayRecord(day) }
        })
    }

    private func refreshVisibleHeartRates() {
        guard let store else { return }
        Task { await loadHeartRates(for: store.selectedDate); await refreshTotals() }
    }

    private func refreshTotals() async {
        let found = await engine.storedTotals()
        if found != totals { totals = found }
    }

    private func loadHeartRates(for date: Date) async {
        guard let interval = Self.localDay(date) else { return }
        let samples = await heartRates(from: interval.start, to: min(interval.end, Date()))
        store?.setTrackerHeartRates(samples, on: date)
    }

    func recentHeartRates() async -> [HeartRateSample] {
        await heartRates(from: Date().addingTimeInterval(-86_400), to: Date())
    }

    /// One averaged value per minute.
    func heartRates(from start: Date, to end: Date) async -> [HeartRateSample] {
        guard start < end else { return [] }
        return await engine.heartRates(from: start, to: end).map { HeartRateSample(timestamp: $0.date, bpm: $0.bpm, trackerRecorded: true) }
    }

    func deleteStoredReadings() async throws {
        try await engine.deleteEverything()
        await refreshTotals()
        if let store { store.setTrackerHeartRates([], on: store.selectedDate) }
    }

    /// The archive's date keys are civil days, so this is midnight to midnight where the wearer is.
    static func localDay(_ date: Date) -> DateInterval? {
        let parts = DayCalendar.utc.dateComponents([.year, .month, .day], from: date)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .autoupdatingCurrent
        return calendar.date(from: parts).flatMap { calendar.dateInterval(of: .day, for: $0) }
    }

    private static func profile(for store: AppStore) -> TrackerProfile {
        var profile = TrackerProfile()
        if let age = store.wearerAge { profile.age = Double(age) }
        switch store.profile.gender {
        case .man: profile.sex = "male"
        case .woman: profile.sex = "female"
        case nil: break
        }
        if let weight = store.nutrition.weightKilograms { profile.weightKg = weight }
        if let height = store.nutrition.heightCentimeters { profile.heightCm = height }
        return profile
    }

    /// Imported WHOOP nights let recovery start without waiting for a new baseline.
    private static func references(in store: AppStore) -> [TrackerReferenceNight] {
        let oldest = DashboardDatePolicy.today().addingTimeInterval(-21 * 86_400)
        return store.savedDays.filter { $0.date >= oldest && $0.hrv != nil }.map {
            TrackerReferenceNight(day: NutritionDay.key($0.date), hrv: $0.hrv, restingHeartRate: $0.restingHeartRate, respiratoryRate: $0.respiratoryRate)
        }
    }
}

private extension TrackerDayRecord {
    init(_ day: TrackerDay) {
        self.init(workouts: day.workouts.map {
            TrackerWorkoutRecord(start: $0.start, end: $0.end, averageHeartRate: $0.averageHeartRate, peakHeartRate: $0.peakHeartRate,
                                 strain: $0.strain, energyKcal: $0.energyKcal)
        })
        recovery = day.recovery; strain = day.strain; sleepPerformance = day.sleepPerformance
        sleepMinutes = day.sleepMinutes; sleepNeededMinutes = day.sleepNeededMinutes
        sleepStart = day.sleepStart; sleepEnd = day.sleepEnd
        restingHeartRate = day.restingHeartRate; hrv = day.hrv; respiratoryRate = day.respiratoryRate
        skinTemperatureCelsius = day.skinTemperatureCelsius
        steps = day.steps; energyKcal = day.activeEnergyKcal
        if let asleep = day.sleepMinutes {
            let stages = [day.awakeMinutes, day.lightMinutes, day.deepMinutes, day.remMinutes].compactMap { $0 }.reduce(0, +)
            let percent = { (value: Double?) in value.map { min(100, max(0, $0)) } }
            sleepBreakdown = SleepBreakdown(awakeMinutes: day.awakeMinutes, lightMinutes: day.lightMinutes, deepMinutes: day.deepMinutes,
                                            remMinutes: day.remMinutes, inBedMinutes: min(1440, max(stages, Double(asleep))),
                                            efficiencyPercent: percent(day.efficiencyPercent), consistencyPercent: percent(day.consistencyPercent),
                                            debtMinutes: nil)
        }
    }
}
