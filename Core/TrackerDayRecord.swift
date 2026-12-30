import Foundation

public struct TrackerWorkoutRecord: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var averageHeartRate: Double
    public var peakHeartRate: Int
    /// 0–21.
    public var strain: Double?
    public var energyKcal: Double?
    public init(start: Date, end: Date, averageHeartRate: Double, peakHeartRate: Int, strain: Double?, energyKcal: Double?) {
        self.start = start; self.end = end; self.averageHeartRate = averageHeartRate
        self.peakHeartRate = peakHeartRate; self.strain = strain; self.energyKcal = energyKcal
    }

    /// The same workout keeps the same identity every time the day is scored again.
    public var activity: ActivityRecord {
        let seconds = UInt64(max(0, start.timeIntervalSince1970))
        let bytes = (0..<8).map { UInt8(truncatingIfNeeded: seconds >> (56 - $0 * 8)) }
        let id = UUID(uuid: (0x57, 0x48, 0x4f, 0x4f, 0x50, 0x42, 0x81, 0x4e, 0x84, 0, bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7]))
        let minutes = min(1440, max(1, Int((end.timeIntervalSince(start) / 60).rounded())))
        return ActivityRecord(id: id, start: start, durationMinutes: minutes, name: "Activity", strain: strain, automaticallyDetected: true)
    }
}

/// One day scored from the band's own readings. It is stored beside imported values, never over them,
/// so scoring the day again can replace it without touching a WHOOP export.
public struct TrackerDayRecord: Codable, Equatable, Sendable {
    public var recovery: Int?
    /// 0–21.
    public var strain: Double?
    public var sleepPerformance: Int?
    public var sleepMinutes: Int?
    public var sleepNeededMinutes: Int?
    public var sleepStart: Date?
    public var sleepEnd: Date?
    public var sleepBreakdown: SleepBreakdown?
    public var restingHeartRate: Double?
    public var hrv: Double?
    public var respiratoryRate: Double?
    public var skinTemperatureCelsius: Double?
    public var steps: Int?
    public var energyKcal: Double?
    public var workouts: [TrackerWorkoutRecord]
    public init(workouts: [TrackerWorkoutRecord] = []) { self.workouts = workouts }

    public func validate() throws {
        func inside<T: Comparable>(_ value: T?, _ range: ClosedRange<T>) -> Bool { value.map(range.contains) ?? true }
        guard inside(recovery, 0...100), inside(strain, 0...21), inside(sleepPerformance, 0...100),
              inside(sleepMinutes, 0...1440), inside(sleepNeededMinutes, 0...1440),
              inside(restingHeartRate, 1...300), inside(hrv, 0...1000), inside(respiratoryRate, 0...100),
              inside(skinTemperatureCelsius, 0...60), inside(steps, 0...1_000_000), inside(energyKcal, 0...100_000),
              workouts.count <= 200, workouts.allSatisfy({ inside($0.strain, 0...21) && $0.end >= $0.start }) else {
            throw ImportError.invalid("A tracker measurement is outside its supported range.")
        }
        try sleepBreakdown?.validated()
    }
}

/// Where the scores of a shown day come from.
public enum DayOrigin: Equatable, Sendable { case tracker, imported, logged }

extension DailySnapshot {
    /// Read on the day as shown (`combined`): an imported score that replaced the band's makes the day an imported one.
    public var origin: DayOrigin {
        if let tracker {
            return recovery == tracker.recovery && strain == tracker.strain && sleepPerformance == tracker.sleepPerformance ? .tracker : .imported
        }
        guard confirmedSleep != nil else { return .imported }
        var logged = DailySnapshot.empty(on: date, source: source)
        logged.confirmedSleep = confirmedSleep
        logged.heartRates = heartRates
        return self == logged ? .logged : .imported
    }

    /// The day as the screens show it. Scores from an imported WHOOP day win; the band supplies everything else.
    public var combined: DailySnapshot {
        guard let tracker else { return self }
        var day = self
        let official = recovery != nil || strain != nil || sleepPerformance != nil
        func pick<T>(_ imported: T?, _ measured: T?) -> T? { official ? imported ?? measured : measured ?? imported }
        day.recovery = pick(recovery, tracker.recovery)
        day.strain = pick(strain, tracker.strain)
        day.sleepPerformance = pick(sleepPerformance, tracker.sleepPerformance)
        day.restingHeartRate = pick(restingHeartRate, tracker.restingHeartRate)
        day.hrv = pick(hrv, tracker.hrv)
        day.respiratoryRate = pick(respiratoryRate, tracker.respiratoryRate)
        day.skinTemperatureCelsius = pick(skinTemperatureCelsius, tracker.skinTemperatureCelsius)
        if let minutes = tracker.sleepMinutes, minutes > 0, !official || sleepMinutes == 0 {
            day.sleepMinutes = minutes
            day.sleepNeededMinutes = official && sleepNeededMinutes > 0 ? sleepNeededMinutes : tracker.sleepNeededMinutes ?? sleepNeededMinutes
            day.sleepBreakdown = pick(sleepBreakdown, tracker.sleepBreakdown)
            day.sleepFromAppleHealth = nil
        }
        // Apple Health already combines the iPhone with any other source.
        if steps == 0 { day.steps = tracker.steps ?? 0 }
        if energyKcal == 0 { day.energyKcal = tracker.energyKcal ?? 0 }
        return day
    }
}

public extension Array where Element == ActivityRecord {
    /// Adds or replaces a saved activity.
    mutating func mergeSavedActivity(_ record: ActivityRecord) {
        if let index = firstIndex(where: { $0.id == record.id }) { self[index] = record } else { append(record) }
    }

    /// Activities the band noticed, leaving out any the wearer already logged or imported.
    func adding(detected: [ActivityRecord]) -> [ActivityRecord] {
        self + detected.filter { candidate in !contains { $0.overlaps(candidate) } }
    }
}

private extension ActivityRecord {
    func overlaps(_ other: ActivityRecord) -> Bool {
        id == other.id || (start < other.start.addingTimeInterval(Double(other.durationMinutes) * 60) &&
            other.start < start.addingTimeInterval(Double(durationMinutes) * 60))
    }
}
