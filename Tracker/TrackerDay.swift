import Foundation

/// What the scoring needs to know about the wearer.
public struct TrackerProfile: Equatable, Sendable {
    public var age: Double
    /// "male", "female" or "nonbinary".
    public var sex: String
    public var weightKg: Double
    public var heightCm: Double
    public init(age: Double = 30, sex: String = "nonbinary", weightKg: Double = 70, heightCm: Double = 170) {
        self.age = age; self.sex = sex; self.weightKg = weightKg; self.heightCm = heightCm
    }
}

/// A night from an imported WHOOP export. It lets recovery start without waiting for calibration.
public struct TrackerReferenceNight: Equatable, Sendable {
    /// `yyyy-MM-dd` of the morning the night ended.
    public var day: String
    public var hrv: Double?
    public var restingHeartRate: Double?
    public var respiratoryRate: Double?
    public init(day: String, hrv: Double?, restingHeartRate: Double?, respiratoryRate: Double?) {
        self.day = day; self.hrv = hrv; self.restingHeartRate = restingHeartRate; self.respiratoryRate = respiratoryRate
    }
}

public struct TrackerWorkout: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var averageHeartRate: Double
    public var peakHeartRate: Int
    /// 0–21.
    public var strain: Double?
    public var energyKcal: Double?
}

/// One local calendar day, scored from the strap's own readings.
public struct TrackerDay: Equatable, Sendable {
    /// `yyyy-MM-dd`.
    public var day: String
    /// 1–99, or nil while the personal baseline is still being learned.
    public var recovery: Int?
    /// 0–21.
    public var strain: Double?
    public var sleepPerformance: Int?
    public var sleepNeededMinutes: Int
    public var sleepMinutes: Int?
    public var sleepStart: Date?
    public var sleepEnd: Date?
    public var deepMinutes: Double?
    public var remMinutes: Double?
    public var lightMinutes: Double?
    public var awakeMinutes: Double?
    public var efficiencyPercent: Double?
    public var consistencyPercent: Double?
    /// The night was staged without motion data, so stages are less certain.
    public var sleepFromHeartRateOnly: Bool
    public var restingHeartRate: Double?
    public var hrv: Double?
    public var respiratoryRate: Double?
    public var skinTemperatureCelsius: Double?
    public var steps: Int?
    public var activeEnergyKcal: Double?
    public var workouts: [TrackerWorkout]
}

public struct TrackerResults: Equatable, Sendable {
    /// Oldest first. Days without enough readings are left out.
    public var days: [TrackerDay] = []
    /// Nights with a usable heart rate variability so far, imported nights included.
    public var calibrationNights = 0
    public static let nightsNeeded = 4
    public var isCalibrating: Bool { calibrationNights < Self.nightsNeeded }
    public init() {}
}
