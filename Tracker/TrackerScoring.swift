import Foundation
import StrandAnalytics
import WhoopProtocol
import WhoopStore

/// Turns stored readings into sleep, recovery and strain. The two passes and every input window
/// follow NOOP's `IntelligenceEngine.analyzeRecent` (PolyForm Noncommercial 1.0.0,
/// Copyright 2026 NoopApp); the calculations themselves are its `StrandAnalytics` package.
actor TrackerScoring {
    static let days = 21
    static let minimumReadings = 200
    /// Raise this when scoring changes, so stored nights are scored again.
    private static let version = 1

    /// One day before the personal baseline is applied. Saved so an unchanged day is never scored twice.
    private struct Night: Codable {
        var key: String
        var day: String
        var start: Int?
        var end: Int?
        var sleepMin: Double?
        var efficiency: Double?
        var deepMin: Double?
        var remMin: Double?
        var lightMin: Double?
        var heartRateOnly: Bool
        var restingHR: Int?
        var hrv: Double?
        var respiration: Double?
        var skinTempC: Double?
        var strain: Double?
        var steps: Int?
        var energyKcal: Double?
        var workouts: [TrackerWorkout]
        /// Kept once known, so yesterday's score does not drift as the baseline moves.
        var recovery: Double?
    }

    private let store: WhoopStore
    private let deviceID: String
    private let cacheURL: URL?
    private var nights: [String: Night]

    init(store: WhoopStore, deviceID: String, cacheURL: URL?) {
        self.store = store; self.deviceID = deviceID; self.cacheURL = cacheURL
        let saved = cacheURL.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([Night].self, from: $0) }
        nights = Dictionary((saved ?? []).map { ($0.day, $0) }, uniquingKeysWith: { _, last in last })
    }

    func reset() {
        nights = [:]
        if let cacheURL { try? FileManager.default.removeItem(at: cacheURL) }
    }

    func run(model: StrapModel, profile: TrackerProfile, references: [TrackerReferenceNight],
             now: Date, timeZone: TimeZone) async -> TrackerResults {
        let offset = timeZone.secondsFromGMT(for: now), nowTs = Int(now.timeIntervalSince1970)
        let today = Self.midnight(nowTs, offset: offset)
        let window = (0..<Self.days).map { today - $0 * 86_400 }
        let dayNames = Set(window.map { AnalyticsEngine.dayString($0, offsetSec: offset) })
        nights = nights.filter { dayNames.contains($0.key) }

        // Rounded, so a few minutes' change in habit does not rescore every past day.
        let midsleep = habitualMidsleep(offset: offset, before: today).map { $0 / 1800 * 1800 }
        let anchor = model == .whoop4 ? await skinTemperatureAnchor(from: window[window.count - 1], to: nowTs) : nil
        let config = [String(Self.version), model.rawValue, "\(profile)", "\(offset)",
                      midsleep.map(String.init) ?? "-", anchor.map { String(Int($0)) } ?? "-"].joined(separator: "|")
        for start in window {
            guard !Task.isCancelled else { break }
            await score(start: start, today: today, now: nowTs, offset: offset, model: model, profile: profile,
                        midsleep: midsleep, anchor: anchor, config: config)
        }
        let results = applyBaselines(references: references, profile: profile,
                                     today: AnalyticsEngine.dayString(today, offsetSec: offset))
        save()
        return results
    }

    // MARK: One day

    private func score(start dayStart: Int, today: Int, now: Int, offset: Int, model: StrapModel, profile: TrackerProfile,
                       midsleep: Int?, anchor: Double?, config: String) async {
        let day = AnalyticsEngine.dayString(dayStart, offsetSec: offset)
        // The evening before belongs to this day's night, so reading starts well before midnight.
        let from = dayStart - StreamReadCap.lookbackSeconds
        let to = dayStart < today ? dayStart + 86_400 : min(dayStart + 86_400, now)
        guard let heart = try? await store.hrFingerprint(deviceId: deviceID, from: from, to: to),
              let streams = try? await store.dayStreamFingerprint(deviceId: deviceID, from: from, to: to) else { return }
        guard heart.count >= Self.minimumReadings else { nights[day] = nil; return }
        let key = "\(config)|\(heart.count)|\(heart.maxTs)|\(streams)"
        if nights[day]?.key == key { return }

        let hr = (try? await store.hrSamples(deviceId: deviceID, from: from, to: to, limit: StreamReadCap.hr)) ?? []
        let rr = (try? await store.rrIntervals(deviceId: deviceID, from: from, to: to, limit: StreamReadCap.rr)) ?? []
        let respiration = (try? await store.respSamples(deviceId: deviceID, from: from, to: to, limit: 200_000)) ?? []
        let gravity = (try? await store.gravitySamples(deviceId: deviceID, from: from, to: to, limit: StreamReadCap.gravity)) ?? []
        let steps = (try? await store.stepSamples(deviceId: deviceID, from: from, to: to, limit: 200_000)) ?? []
        let skin = (try? await store.skinTempSamples(deviceId: deviceID, from: from, to: to, limit: StreamReadCap.skin)) ?? []
        let events = (try? await store.events(deviceId: deviceID, from: from, to: to, limit: 50_000)) ?? []
        let bandSleep = ((try? await store.sleepStateSamples(deviceId: deviceID, from: from, to: to)) ?? []).map { (ts: $0.ts, state: $0.state) }

        let dayEnd = dayStart + 86_399
        let dayHR = hr.filter { $0.ts >= dayStart && $0.ts <= dayEnd }
        let daySteps = steps.filter { $0.ts >= dayStart && $0.ts <= dayEnd }
        let dayGravity = gravity.filter { $0.ts >= dayStart && $0.ts <= dayEnd }
        // Without motion there is still a night to find in the heart rate.
        let provided = gravity.count < 2 ? SleepStager.hrOnlySessions(day: day, hr: hr, rr: rr, resp: respiration) : []
        let result = AnalyticsEngine.analyzeDay(
            day: day, hr: hr, rr: rr, resp: respiration, gravity: gravity, steps: steps,
            dayHr: dayHR, daySteps: daySteps, dayGravity: dayGravity,
            skinTemp: skin, skinTempFamily: model.family, skinTempAnchorRaw: anchor,
            profile: UserProfile(weightKg: profile.weightKg, heightCm: profile.heightCm, age: profile.age, sex: profile.sex),
            tzOffsetSeconds: offset, wristOff: AnalyticsEngine.offWristIntervals(events: events, windowEnd: to, hr: hr),
            habitualMidsleepSec: midsleep, bandSleepState: bandSleep, useSleepStagerV2: true, providedSleep: provided)

        let daily = result.daily, blocks = result.mainNightBlocks
        nights[day] = Night(
            key: key, day: day, start: blocks.map(\.start).min(), end: blocks.map(\.end).max(),
            sleepMin: daily.totalSleepMin, efficiency: daily.efficiency,
            deepMin: daily.deepMin, remMin: daily.remMin, lightMin: daily.lightMin,
            heartRateOnly: daily.sleepHrOnly ?? !provided.isEmpty,
            restingHR: daily.restingHr, hrv: daily.avgHrv, respiration: daily.respRateBpm, skinTempC: result.nightlySkinTempC,
            strain: daily.strain.map(Self.strain), steps: daily.steps, energyKcal: daily.activeKcalEst,
            workouts: result.workouts.map {
                TrackerWorkout(start: Date(timeIntervalSince1970: TimeInterval($0.start)), end: Date(timeIntervalSince1970: TimeInterval($0.end)),
                               averageHeartRate: $0.avgHR, peakHeartRate: $0.peakHR, strain: $0.strain.map(Self.strain), energyKcal: $0.caloriesKcal)
            }, recovery: nil)
    }

    /// The analytics score load from 0 to 100; this app shows the familiar 0–21 scale.
    private static func strain(_ value: Double) -> Double {
        min(21, max(0, (value * StrainScorer.whoopMaxStrain / StrainScorer.maxStrain * 10).rounded() / 10))
    }

    /// WHOOP 4.0 reports a raw sensor value, so each strap is read against its own usual level.
    private func skinTemperatureAnchor(from oldest: Int, to now: Int) async -> Double? {
        let samples = try? await store.skinTempSamples(deviceId: deviceID, from: oldest - StreamReadCap.lookbackSeconds, to: now, limit: StreamReadCap.skin)
        return samples.flatMap { Whoop4SkinTemp.deviceAnchorRaw($0.map(\.raw)) }
    }

    private func habitualMidsleep(offset: Int, before today: Int) -> Int? {
        let blocks = nights.values.compactMap { night -> SleepStageTotals.HistoryBlock? in
            guard let start = night.start, let end = night.end, end > start, end < today else { return nil }
            return .init(start: start, end: end, dayKey: night.day)
        }
        return SleepStageTotals.habitualMidsleepSec(blocks, offsetSec: offset)
    }

    // MARK: Personal baselines

    private func applyBaselines(references: [TrackerReferenceNight], profile: TrackerProfile, today: String) -> TrackerResults {
        // A night the strap recorded here replaces an imported one for the same morning.
        let imported = references.filter { nights[$0.day]?.hrv == nil }
        func history(_ metric: String, own: (Night) -> Double?, reference: (TrackerReferenceNight) -> Double?) -> BaselineState? {
            guard let cfg = Baselines.metricCfg[metric] else { return nil }
            let found = ChargeBaselines.history(imported: imported.map { ($0.day, reference($0)) },
                                                own: nights.values.map { ($0.day, own($0)) },
                                                anchorDay: today, cfg: cfg, baselineEpoch: 0)
            return Baselines.foldHistory(found.values, dayKeys: found.dayKeys, cfg: cfg, baselineEpoch: 0)
        }
        let hrv = history("hrv", own: { $0.hrv }, reference: { $0.hrv })
        let restingHR = history("resting_hr", own: { $0.restingHR.map(Double.init) }, reference: { $0.restingHeartRate })
        let respiration = history("resp", own: { $0.respiration }, reference: { $0.respiratoryRate }).flatMap { $0.usable ? $0 : nil }
        let skin = history("skin_temp", own: { $0.skinTempC }, reference: { _ in nil }).flatMap { $0.usable ? $0 : nil }

        let ordered = nights.values.sorted { $0.day < $1.day }
        let hours = ordered.compactMap { night in night.sleepMin.flatMap { $0 > 0 ? $0 / 60 : nil } }
        let need = AnalyticsEngine.Rest.personalizedNeedHours(nightlyHours: hours, age: Int(profile.age))
        let consistency = VitalityEngine.sleepConsistency(nightlyHours: hours)

        var results = TrackerResults()
        results.calibrationNights = hrv?.nValid ?? 0
        for night in ordered {
            let rest = Self.restScore(night, need: need, consistency: consistency)
            var recovery = night.recovery
            if recovery == nil, let value = night.hrv, let resting = night.restingHR, let hrv {
                recovery = RecoveryScorer.recovery(
                    hrv: value, rhr: Double(resting), resp: night.respiration,
                    hrvBaseline: hrv, rhrBaseline: restingHR, respBaseline: respiration,
                    sleepPerf: Self.restScore(night, need: AnalyticsEngine.Rest.defaultNeedHours, consistency: nil).map { $0 / 100 } ?? night.efficiency,
                    skinTempDev: skin.flatMap { base in night.skinTempC.map { (Baselines.deviation($0, state: base).delta * 100).rounded() / 100 } })
                nights[night.day]?.recovery = recovery
            }
            let asleep = night.sleepMin.flatMap { $0 > 0 ? $0 : nil }
            let awake = asleep.flatMap { asleep in night.efficiency.flatMap { $0 > 0 ? max(0, asleep / $0 - asleep) : nil } }
            results.days.append(TrackerDay(
                day: night.day, recovery: recovery.map { min(100, max(0, Int($0.rounded()))) }, strain: night.strain,
                sleepPerformance: rest.map { min(100, max(0, Int($0.rounded()))) }, sleepNeededMinutes: Int((need * 60).rounded()),
                sleepMinutes: asleep.map { Int($0.rounded()) },
                sleepStart: asleep == nil ? nil : night.start.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                sleepEnd: asleep == nil ? nil : night.end.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                deepMinutes: asleep == nil ? nil : night.deepMin, remMinutes: asleep == nil ? nil : night.remMin,
                lightMinutes: asleep == nil ? nil : night.lightMin, awakeMinutes: awake,
                efficiencyPercent: asleep == nil ? nil : night.efficiency.map { $0 * 100 },
                consistencyPercent: asleep == nil ? nil : consistency.map { $0 * 100 },
                sleepFromHeartRateOnly: night.heartRateOnly,
                restingHeartRate: night.restingHR.map(Double.init), hrv: night.hrv, respiratoryRate: night.respiration,
                skinTemperatureCelsius: night.skinTempC, steps: night.steps, activeEnergyKcal: night.energyKcal, workouts: night.workouts))
        }
        return results
    }

    private static func restScore(_ night: Night, need: Double, consistency: Double?) -> Double? {
        guard let minutes = night.sleepMin, minutes > 0, let efficiency = night.efficiency else { return nil }
        let deep = (night.deepMin ?? 0) * 60, restorative = deep + (night.remMin ?? 0) * 60
        return AnalyticsEngine.Rest.composite(tstSeconds: minutes * 60, inBedSeconds: minutes * 60 / max(efficiency, 0.01),
                                              efficiency: efficiency, restorativeSeconds: restorative,
                                              needHours: need, consistency: consistency, deepSeconds: deep)
    }

    private static func midnight(_ time: Int, offset: Int) -> Int {
        let into = (time + offset) % 86_400
        return time - (into < 0 ? into + 86_400 : into)
    }

    private func save() {
        guard let cacheURL, let data = try? JSONEncoder().encode(Array(nights.values)) else { return }
        #if os(iOS)
        try? data.write(to: cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: cacheURL, options: .atomic)
        #endif
    }
}
