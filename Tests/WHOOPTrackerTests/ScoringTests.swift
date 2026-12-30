import XCTest
import WhoopProtocol
import WhoopStore
@testable import WHOOPTracker

/// Nights written the way a strap stores them, scored through the same engine the app uses.
@MainActor
final class ScoringTests: XCTestCase {
    private let zone = TimeZone(identifier: "Asia/Dubai")!

    private func engine() throws -> (TrackerEngine, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tracker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return (TrackerEngine(scheduler: ManualScheduler(), preferences: UserDefaults(suiteName: UUID().uuidString)!, directory: folder), folder)
    }

    private func local(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Int {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        return Int(calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute))!.timeIntervalSince1970)
    }

    /// Awake days with a brisk hour, and still nights from 23:30 to 07:00.
    private func write(_ store: WhoopStore, days: ClosedRange<Int>, motion: Bool = true, untilHour: Int = 12, strained: Set<Int> = [], channel: RRSourceChannel = .whoop5Historical) async throws {
        var random = SystemSeeded(state: 42)
        var nextBeat = 0.0
        for day in days {
            var streams = Streams()
            let start = local(day, 0) - 4 * 3600, end = day == days.upperBound ? local(day, untilHour) : local(day, 20)
            let asleepFrom = local(day, 0) - 1800, asleepTo = local(day, 7)
            for time in start..<end {
                let asleep = time >= asleepFrom && time < asleepTo
                let workout = !asleep && time >= local(day, 9) && time < local(day, 10)
                let hard = strained.contains(day)
                var bpm = asleep ? (hard ? 62.0 : 52.0) : workout ? 145.0 : 78.0
                if asleep { bpm += (motion ? 3 : 1) * sin(Double(time - asleepFrom) / 5400 * 2 * .pi) }
                bpm += Double(random.next() % 3) - 1
                streams.hr.append(HRSample(ts: time, bpm: Int(bpm)))
                // Beats follow one another, so their lengths add up to the time that passed.
                nextBeat = max(nextBeat, Double(time))
                while nextBeat < Double(time + 1) {
                    let beat = 60_000 / bpm + (asleep ? (hard ? 12 : 45) : 15) * sin(nextBeat * 2 * .pi / 4) + Double(random.next() % 9) - 4
                    streams.rr.append(RRInterval(ts: time, rrMs: Int(beat), srcChannel: channel))
                    nextBeat += beat / 1000
                }
                if motion {
                    let shake = asleep ? 0.001 : workout ? 0.4 : 0.08
                    let wobble = { shake * (Double(random.next() % 200) / 100 - 1) }
                    let lying = asleep ? (0.05, 0.95, 0.2) : (0.7, 0.1, 0.7)
                    streams.gravity.append(GravitySample(ts: time, x: lying.0 + wobble(), y: lying.1 + wobble(), z: lying.2 + wobble()))
                }
                if time % 30 == 0 { streams.skinTemp.append(SkinTempSample(ts: time, raw: asleep ? 3350 : 3150)) }
            }
            try await store.insert(streams, deviceId: TrackerDatabase.deviceID)
        }
    }

    private func date(_ day: Int, _ hour: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(local(day, hour))) }

    func testNightBecomesSleepAndStrain() async throws {
        let (engine, folder) = try engine()
        let store = try await TrackerDatabase.open(in: folder)
        try await write(store, days: 10...10)
        engine.session.linkOpened(strapID: "a", model: .whoop5, restored: false)
        await engine.score(profile: TrackerProfile(age: 30, sex: "male"), references: [], now: date(10, 12), timeZone: zone)
        let day = try XCTUnwrap(engine.results.days.last)
        XCTAssertEqual(day.day, "2026-06-10")
        XCTAssertEqual(try XCTUnwrap(day.sleepMinutes), 450, accuracy: 60)
        XCTAssertEqual(try XCTUnwrap(day.sleepStart).timeIntervalSince(date(10, 0)) / 60, -30, accuracy: 30)
        XCTAssertEqual(try XCTUnwrap(day.sleepEnd).timeIntervalSince(date(10, 7)) / 60, 0, accuracy: 30)
        let stages = (day.deepMinutes ?? 0) + (day.remMinutes ?? 0) + (day.lightMinutes ?? 0)
        XCTAssertEqual(stages, Double(day.sleepMinutes ?? 0), accuracy: 3)
        XCTAssertFalse(day.sleepFromHeartRateOnly)
        XCTAssertEqual(try XCTUnwrap(day.restingHeartRate), 51, accuracy: 5)
        XCTAssertGreaterThan(try XCTUnwrap(day.hrv), 20)
        XCTAssertEqual(try XCTUnwrap(day.skinTemperatureCelsius), 33.5, accuracy: 0.5)
        let strain = try XCTUnwrap(day.strain)
        XCTAssertTrue((3...21).contains(strain), "\(strain)")
        XCTAssertTrue((40...100).contains(try XCTUnwrap(day.sleepPerformance)))
        XCTAssertNil(day.recovery, "one night is not a baseline")
        XCTAssertTrue(engine.results.isCalibrating)
        XCTAssertEqual(engine.results.calibrationNights, 1)
        let minutes = await engine.heartRates(from: date(10, 0), to: date(10, 12))
        XCTAssertEqual(minutes.count, 720)
    }

    func testRecoveryStartsAfterFourNightsAndDropsAfterABadOne() async throws {
        let (engine, folder) = try engine()
        let store = try await TrackerDatabase.open(in: folder)
        try await write(store, days: 6...10, strained: [10])
        engine.session.linkOpened(strapID: "a", model: .whoop5, restored: false)
        let profile = TrackerProfile(age: 30, sex: "male")
        await engine.score(profile: profile, references: [], now: date(8, 12), timeZone: zone)
        XCTAssertTrue(engine.results.isCalibrating)
        await engine.score(profile: profile, references: [], now: date(10, 12), timeZone: zone)
        XCTAssertFalse(engine.results.isCalibrating)
        let recoveries = engine.results.days.filter { $0.day >= "2026-06-06" }.map(\.recovery)
        let good = try XCTUnwrap(engine.results.days.first { $0.day == "2026-06-09" }?.recovery)
        let bad = try XCTUnwrap(engine.results.days.first { $0.day == "2026-06-10" }?.recovery)
        XCTAssertLessThan(bad, good - 15, "\(recoveries)")

        // A relaunch keeps the scores, and unchanged days are not read again.
        let relaunched = TrackerEngine(scheduler: ManualScheduler(), preferences: UserDefaults(suiteName: UUID().uuidString)!, directory: folder)
        relaunched.session.linkOpened(strapID: "a", model: .whoop5, restored: false)
        let began = Date()
        await relaunched.score(profile: profile, references: [], now: date(10, 12), timeZone: zone)
        XCTAssertEqual(relaunched.results.days, engine.results.days)
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
    }

    func testImportedNightsGiveRecoveryOnTheFirstMorning() async throws {
        let (engine, folder) = try engine()
        let store = try await TrackerDatabase.open(in: folder)
        try await write(store, days: 10...10)
        engine.session.linkOpened(strapID: "a", model: .whoop5, restored: false)
        let imported = (1...9).map {
            TrackerReferenceNight(day: String(format: "2026-06-%02d", $0), hrv: 55 + Double($0 % 3), restingHeartRate: 52, respiratoryRate: 15)
        }
        await engine.score(profile: TrackerProfile(age: 30, sex: "male"), references: imported, now: date(10, 12), timeZone: zone)
        XCTAssertNotNil(engine.results.days.last?.recovery)
        XCTAssertFalse(engine.results.isCalibrating)
    }

    func testANightWithoutMotionStillShowsSleep() async throws {
        let (engine, folder) = try engine()
        let store = try await TrackerDatabase.open(in: folder)
        try await write(store, days: 10...10, motion: false, channel: .whoop4Historical)
        engine.session.linkOpened(strapID: "a", model: .whoop4, restored: false)
        await engine.score(profile: TrackerProfile(), references: [], now: date(10, 12), timeZone: zone)
        let day = try XCTUnwrap(engine.results.days.last)
        XCTAssertGreaterThan(try XCTUnwrap(day.sleepMinutes), 300)
        XCTAssertTrue(day.sleepFromHeartRateOnly)
    }

    func testDeletingRemovesEverything() async throws {
        let (engine, folder) = try engine()
        let store = try await TrackerDatabase.open(in: folder)
        try await write(store, days: 10...10)
        await engine.score(profile: TrackerProfile(), references: [], now: date(10, 12), timeZone: zone)
        XCTAssertFalse(engine.results.days.isEmpty)
        try await engine.deleteEverything()
        XCTAssertTrue(engine.results.days.isEmpty)
        let totals = await engine.storedTotals()
        XCTAssertEqual(totals.heartRates, 0)
        await engine.score(profile: TrackerProfile(), references: [], now: date(10, 12), timeZone: zone)
        XCTAssertTrue(engine.results.days.isEmpty)
    }
}

private struct SystemSeeded {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }
}
