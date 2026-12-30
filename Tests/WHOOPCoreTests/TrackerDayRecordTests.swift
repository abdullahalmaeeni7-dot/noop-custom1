import XCTest
@testable import WHOOPCore

final class TrackerDayRecordTests: XCTestCase {
    private let date = DayCalendar.start(of: Date(timeIntervalSince1970: 1_793_491_200))

    private func measured() -> TrackerDayRecord {
        var record = TrackerDayRecord()
        record.recovery = 61; record.strain = 7.4; record.sleepPerformance = 80
        record.sleepMinutes = 410; record.sleepNeededMinutes = 480
        record.sleepBreakdown = SleepBreakdown(awakeMinutes: 20, lightMinutes: 230, deepMinutes: 80, remMinutes: 100, inBedMinutes: 430)
        record.restingHeartRate = 54; record.hrv = 71; record.respiratoryRate = 14.8
        record.steps = 6_100; record.energyKcal = 540
        return record
    }

    func testBandFillsADayWithNothingImported() {
        var day = DailySnapshot.empty(on: date)
        day.tracker = measured()
        let shown = day.combined
        XCTAssertEqual(shown.recovery, 61); XCTAssertEqual(shown.strain, 7.4); XCTAssertEqual(shown.sleepPerformance, 80)
        XCTAssertEqual(shown.sleepMinutes, 410); XCTAssertEqual(shown.sleepNeededMinutes, 480)
        XCTAssertEqual(shown.sleepBreakdown?.deepMinutes, 80)
        XCTAssertEqual(shown.hrv, 71); XCTAssertEqual(shown.steps, 6_100); XCTAssertEqual(shown.energyKcal, 540)
        XCTAssertNil(day.recovery, "The stored day keeps the band's values apart.")
        XCTAssertEqual(shown.combined, shown)
    }

    func testShownDaySaysWhereItsScoresComeFrom() {
        var band = DailySnapshot.empty(on: date)
        band.tracker = measured()
        XCTAssertEqual(band.combined.origin, .tracker)
        band.steps = 9_000
        XCTAssertEqual(band.combined.origin, .tracker, "Apple Health steps do not change whose scores are shown.")
        band.recovery = 88
        XCTAssertEqual(band.combined.origin, .imported)

        var night = DailySnapshot.empty(on: date)
        night.confirmedSleep = ConfirmedSleep(start: date.addingTimeInterval(-3_600), end: date.addingTimeInterval(7 * 3_600), timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(night.combined.origin, .logged)
        night.heartRates = [HeartRateSample(timestamp: date, bpm: 60, trackerRecorded: true)]
        XCTAssertEqual(night.combined.origin, .logged)
        night.recovery = 50
        XCTAssertEqual(night.combined.origin, .imported)
        XCTAssertEqual(DailySnapshot.empty(on: date).origin, .imported)
    }

    func testImportedWhoopScoresWinAndGapsAreFilled() {
        var day = DailySnapshot.empty(on: date)
        day.recovery = 88; day.sleepMinutes = 455; day.sleepNeededMinutes = 500; day.hrv = 92
        day.tracker = measured()
        let shown = day.combined
        XCTAssertEqual(shown.recovery, 88); XCTAssertEqual(shown.hrv, 92)
        XCTAssertEqual(shown.sleepMinutes, 455); XCTAssertEqual(shown.sleepNeededMinutes, 500)
        XCTAssertEqual(shown.strain, 7.4); XCTAssertEqual(shown.restingHeartRate, 54)
    }

    func testBandSleepReplacesAppleHealthSleepButItsStepsStay() {
        var day = DailySnapshot.empty(on: date)
        day.sleepMinutes = 300; day.sleepFromAppleHealth = true; day.steps = 9_000; day.restingHeartRate = 60
        day.tracker = measured()
        let shown = day.combined
        XCTAssertEqual(shown.sleepMinutes, 410); XCTAssertNil(shown.sleepFromAppleHealth)
        XCTAssertEqual(shown.steps, 9_000); XCTAssertEqual(shown.restingHeartRate, 54)
    }

    func testACalibratingDayShowsItsMeasurementsWithoutRecovery() {
        var record = measured(); record.recovery = nil
        var day = DailySnapshot.empty(on: date); day.tracker = record
        XCTAssertNil(day.combined.recovery)
        XCTAssertEqual(day.combined.hrv, 71)
    }

    func testScoresSurviveSavingAndBadValuesAreRefused() throws {
        var day = DailySnapshot.empty(on: date); day.tracker = measured()
        day.tracker?.workouts = [TrackerWorkoutRecord(start: date.addingTimeInterval(60_000), end: date.addingTimeInterval(62_400),
                                                      averageHeartRate: 141, peakHeartRate: 172, strain: 9.1, energyKcal: 380)]
        let backup = LocalBackup(selectedDate: date, days: [day], journal: [], activities: [])
        XCTAssertEqual(try LocalBackupCodec.decode(LocalBackupCodec.encode(backup)).days, [day])
        XCTAssertEqual(ProfileHighlightsCalculator.calculate(days: [day.combined], asOf: date).maxHeartRate?.value, 172)
        day.tracker?.strain = 22
        XCTAssertThrowsError(try LocalBackupCodec.encode(LocalBackup(selectedDate: date, days: [day], journal: [], activities: [])))
    }

    func testDetectedWorkoutsKeepTheirIdentityAndYieldToLoggedOnes() {
        let start = date.addingTimeInterval(60_000)
        let workout = TrackerWorkoutRecord(start: start, end: start.addingTimeInterval(2_400), averageHeartRate: 141, peakHeartRate: 172, strain: 9.1, energyKcal: nil)
        var longer = workout; longer.end = start.addingTimeInterval(3_000)
        XCTAssertEqual(workout.activity.id, longer.activity.id)
        XCTAssertEqual(workout.activity.durationMinutes, 40); XCTAssertEqual(workout.activity.automaticallyDetected, true)
        XCTAssertEqual([ActivityRecord]().adding(detected: [workout.activity]).count, 1)
        let logged = ActivityRecord(start: start.addingTimeInterval(600), durationMinutes: 30, name: "Football")
        XCTAssertEqual([logged].adding(detected: [workout.activity]), [logged])
    }
}
