import Foundation
import SwiftUI
import WHOOPCore

enum AppTab: String, CaseIterable, Identifiable {
    case home, sleep, recovery, strain, nutrition, menu, health
    static let navigationTabs: [AppTab] = [.home, .health, .nutrition, .menu]
    var id: String { rawValue }
    var title: String { self == .menu ? "More" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .home: return "house"
        case .sleep: return "moon"
        case .recovery: return "arrow.triangle.2.circlepath"
        case .strain: return "waveform.path.ecg"
        case .nutrition: return "fork.knife"
        case .health: return "heart"
        case .menu: return "line.3.horizontal"
        }
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published var tab: AppTab = .home
    @Published var selectedDate: Date
    /// The days as shown: imported WHOOP scores first, the band's own readings for everything else.
    @Published private(set) var days: [DailySnapshot]
    /// What is written to disk, with the band's values kept apart from imported ones.
    private(set) var savedDays: [DailySnapshot] {
        didSet {
            days = savedDays.map(\.combined)
            dayIndex = days.enumerated().reduce(into: [:]) { $0[DayCalendar.start(of: $1.element.date)] = $1.offset }
        }
    }
    private var dayIndex: [Date: Int] = [:]
    /// Per-minute heart rate from the band for the selected day. It is read from the tracker's own database and never saved here.
    @Published private var trackerHeartRates: (day: Date, samples: [HeartRateSample])?
    private var lastKnownToday = DashboardDatePolicy.today()
    @Published private(set) var isLoadingSavedData = false
    @Published private(set) var activities: [ActivityRecord]
    @Published private(set) var nutrition = NutritionData()
    @Published private(set) var profile = ProfilePersonalization()
    @Published var persistenceError: String?
    @Published private(set) var isImporting = false
    @Published private(set) var lastImportSummary: String?
    @Published private var journal: [JournalEntry]
    private let storageURL: URL
    private var storageWritable = true
    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    private struct SavedState: Codable, Sendable {
        let version: Int
        let days: [DailySnapshot]
        let activities: [ActivityRecord]
        let journal: [JournalEntry]
        let selectedDate: Date
        let nutrition: NutritionData?
        let profile: ProfilePersonalization?
    }

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        storageURL = documents.appendingPathComponent("whoop-local-data.json")
        days = []; savedDays = []; activities = []; journal = []; selectedDate = DashboardDatePolicy.today()
        if FileManager.default.fileExists(atPath: storageURL.path) {
            isLoadingSavedData = true
            Task { await restoreFromDisk() }
        }
    }

    private struct DiskRestore: Sendable {
        var state: SavedState?
        var error: String?
        var writable = true
    }
    private nonisolated static func readSavedState(at url: URL) -> DiskRestore {
        do {
            let data = try Data(contentsOf: url)
            let state = try ImportReader.jsonDecoder().decode(SavedState.self, from: data)
            guard state.version == 1 else { throw ImportProblem.protectedFile }
            _ = try (state.profile ?? ProfilePersonalization()).validated()
            return DiskRestore(state: state)
        } catch {
            let backup = url.deletingLastPathComponent().appendingPathComponent("whoop-unreadable-\(UUID().uuidString).json")
            do {
                try FileManager.default.copyItem(at: url, to: backup)
                return DiskRestore(error: "Your saved file could not be opened. A separate copy has been kept on this iPhone. Import a backup to restore your days.")
            } catch {
                return DiskRestore(error: "Your saved file could not be opened or backed up. Saving is paused to protect it.", writable: false)
            }
        }
    }
    private func restoreFromDisk() async {
        let url = storageURL
        let restored = await Task.detached(priority: .userInitiated) { Self.readSavedState(at: url) }.value
        if let state = restored.state {
            let initial = LaunchDayData(savedDays: state.days, selectedDate: state.selectedDate)
            savedDays = initial.days; activities = state.activities; journal = state.journal
            selectedDate = initial.selectedDate
            nutrition = state.nutrition ?? NutritionData(); profile = (try? (state.profile ?? ProfilePersonalization()).validated()) ?? ProfilePersonalization()
        }
        storageWritable = restored.writable; persistenceError = restored.error; isLoadingSavedData = false
    }

    /// A Bluetooth restoration launch can precede the first unlock after reboot.
    /// Retry reading the original file before permitting new writes.
    func retryProtectedRestore() {
        guard !storageWritable, !isLoadingSavedData else { return }
        isLoadingSavedData = true
        Task { await restoreFromDisk() }
    }

    var selectedDay: DailySnapshot {
        let key = Self.utc.startOfDay(for: selectedDate)
        var day = dayIndex[key].map { days[$0] } ?? .empty(on: key)
        if let trackerHeartRates, trackerHeartRates.day == key, !trackerHeartRates.samples.isEmpty { day.heartRates = trackerHeartRates.samples }
        return day
    }

    var wearerAge: Int? {
        guard let birth = profile.birthDate,
              let years = DayCalendar.utc.dateComponents([.year], from: birth, to: DashboardDatePolicy.today()).year, (5...110).contains(years) else { return nil }
        return years
    }

    /// The latest measured resting heart rate, to start a workout from.
    var usualRestingHeartRate: Double {
        days.last { $0.restingHeartRate != nil }?.restingHeartRate.map { min(110, max(30, $0.rounded())) } ?? 55
    }

    func setTrackerHeartRates(_ samples: [HeartRateSample], on date: Date) {
        let key = Self.utc.startOfDay(for: date)
        guard key == Self.utc.startOfDay(for: selectedDate) else { return }
        if trackerHeartRates?.day != key || trackerHeartRates?.samples != samples { trackerHeartRates = (key, samples) }
    }

    /// Stores freshly calculated days beside whatever was imported for them.
    func applyTracker(_ records: [Date: TrackerDayRecord]) {
        guard !isLoadingSavedData, !records.isEmpty else { return }
        var updated = savedDays.reduce(into: [Date: DailySnapshot]()) { $0[$1.date] = $1 }
        for (date, record) in records {
            guard (try? record.validate()) != nil else { continue }
            var day = updated[date] ?? .empty(on: date)
            day.tracker = record
            updated[date] = day
        }
        let sorted = updated.values.sorted { $0.date < $1.date }
        guard sorted != savedDays else { return }
        savedDays = sorted
        persist()
    }
    func hasJournal(on date: Date) -> Bool { journal.contains { Self.utc.isDate($0.date, inSameDayAs: date) } }
    var currentJournal: JournalEntry {
        journal.first { Self.utc.isDate($0.date, inSameDayAs: selectedDate) } ?? JournalEntry(date: selectedDate)
    }
    var dayActivities: [ActivityRecord] {
        let key = DayCalendar.start(of: selectedDate)
        let logged = activities.filter { DashboardDatePolicy.today(now: $0.start) == key }
        let detected = dayIndex[key].flatMap { days[$0].tracker?.workouts.map(\.activity) } ?? []
        return logged.adding(detected: detected).sorted { $0.start > $1.start }
    }

    func refreshCurrentDay(now: Date = Date()) {
        let current = DashboardDatePolicy.today(now: now)
        guard current != lastKnownToday else { return }
        selectedDate = DashboardDatePolicy.onRollover(selected: selectedDate, previousToday: lastKnownToday, now: now)
        lastKnownToday = current
    }
    func moveDay(_ offset: Int) {
        if let date = Self.utc.date(byAdding: .day, value: offset, to: selectedDate), date <= DashboardDatePolicy.today() {
            selectedDate = date
        }
    }
    func saveJournal(_ entry: JournalEntry) {
        journal.removeAll { Self.utc.isDate($0.date, inSameDayAs: entry.date) }
        var limited = entry
        limited.note = String(entry.note.prefix(LocalBackupCodec.maximumNoteCharacters))
        journal.append(limited)
        persist()
    }
    func setConfirmedSleep(_ entry: ConfirmedSleep?, on wakeDay: Date) throws {
        guard !isImporting else { throw ImportProblem.protectedFile }
        try entry?.validate(on: wakeDay, now: Date())
        let key = DayCalendar.start(of: wakeDay)
        let before = savedDays
        if let index = savedDays.firstIndex(where: { $0.date == key }) {
            savedDays[index].confirmedSleep = entry
        } else if let entry {
            var day = DailySnapshot.empty(on: key)
            day.confirmedSleep = entry
            savedDays = (savedDays + [day]).sorted { $0.date < $1.date }
        }
        do { try writeState() } catch { savedDays = before; throw error }
    }

    func logActivity(name: String, minutes: Int) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        let start = DeviceModel.localDay(selectedDate)?.start.addingTimeInterval(12 * 3_600) ?? selectedDate
        activities.mergeSavedActivity(ActivityRecord(start: start, durationMinutes: max(1, min(1440, minutes)),
                                         name: trimmed.isEmpty ? "Activity" : trimmed, strain: nil))
        persist()
    }
    func importFile(_ url: URL) async throws {
        guard !isImporting else { return }
        lastImportSummary = nil
        isImporting = true
        defer { isImporting = false }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let imported = try await Task.detached(priority: .userInitiated) {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            if let size = attributes[.size] as? NSNumber, size.int64Value > ImportReader.maximumBytes {
                throw WHOOPCore.ImportError.tooLarge
            }
            let data = try Data(contentsOf: url)
            guard !LocalBackupCodec.isBackup(data) else {
                throw WHOOPCore.ImportError.invalid("This is a complete backup. Choose Restore full backup in the Menu to restore its journal and activities too.")
            }
            return try MeasurementExport.readImport(data, filename: url.lastPathComponent)
        }.value
        guard !imported.days.isEmpty || !imported.activities.isEmpty || imported.profile != nil else { throw ImportProblem.empty }
        let before = stateSnapshot()
        if !imported.days.isEmpty {
            var merged = savedDays.filter { $0.source == .imported }.reduce(into: [Date: DailySnapshot]()) { $0[Self.utc.startOfDay(for: $1.date)] = $1 }
            for day in imported.days {
                var day = day
                if day.tracker == nil { day.tracker = merged[day.date]?.tracker }
                if day.confirmedSleep == nil { day.confirmedSleep = merged[day.date]?.confirmedSleep }
                if let existing = merged[day.date],
                   URL(fileURLWithPath: url.lastPathComponent).pathExtension.lowercased() != "json" {
                    if day.heartRates.isEmpty { day.heartRates = existing.heartRates }
                    if day.steps == 0 { day.steps = existing.steps }
                    if day.recovery == nil { day.recovery = existing.recovery }
                    if day.strain == nil { day.strain = existing.strain }
                    if day.hrv == nil { day.hrv = existing.hrv }
                    if day.oxygenSaturation == nil { day.oxygenSaturation = existing.oxygenSaturation }
                    if day.skinTemperatureCelsius == nil { day.skinTemperatureCelsius = existing.skinTemperatureCelsius }
                    if day.sleepBreakdown == nil { day.sleepBreakdown = existing.sleepBreakdown }
                    if day.restingHeartRate == nil { day.restingHeartRate = existing.restingHeartRate }
                    if day.sleepPerformance == nil { day.sleepPerformance = existing.sleepPerformance }
                    if day.respiratoryRate == nil { day.respiratoryRate = existing.respiratoryRate }
                    if day.sleepMinutes == 0 { day.sleepMinutes = existing.sleepMinutes; day.sleepFromAppleHealth = existing.sleepFromAppleHealth }
                    if day.sleepNeededMinutes == 0 { day.sleepNeededMinutes = existing.sleepNeededMinutes }
                    if day.energyKcal == 0 { day.energyKcal = existing.energyKcal }
                }
                merged[day.date] = day
            }
            savedDays = merged.values.sorted { $0.date < $1.date }
        }
        for activity in imported.activities {
            activities.mergeSavedActivity(activity)
        }
        selectedDate = DashboardDatePolicy.afterImport()
        if let personalized = imported.profile { profile = personalized }
        do { try writeState() } catch { restoreState(before); throw error }
        lastImportSummary = (["Imported \(imported.days.count) days and \(imported.activities.count) workouts."] + (imported.profile == nil ? [] : ["Profile preferences included."]) + imported.notices).joined(separator: " ")
    }

    /// Adds measurements, for example from Apple Health, without touching imported WHOOP day scores.
    func mergeMeasurements(_ incoming: [DailySnapshot], selectToday: Bool = true) throws {
        let before = stateSnapshot()
        var merged = savedDays
        for incomingDay in incoming {
            var day = incomingDay
            day.date = Self.utc.startOfDay(for: day.date)
            day.source = .imported
            if let index = merged.firstIndex(where: { $0.date == day.date }) {
                var previous = merged[index]
                if let value = day.restingHeartRate { previous.restingHeartRate = value }
                if let value = day.hrv { previous.hrv = value }
                if let value = day.respiratoryRate { previous.respiratoryRate = value }
                if let value = day.oxygenSaturation { previous.oxygenSaturation = value }
                if let value = day.skinTemperatureCelsius { previous.skinTemperatureCelsius = value }
                if let value = day.sleepBreakdown { previous.sleepBreakdown = value }
                if day.steps > 0 { previous.steps = day.steps }
                if day.energyKcal > 0 { previous.energyKcal = day.energyKcal }
                previous.mergeReportedSleep(from: day)
                var rates = Dictionary(uniqueKeysWithValues: previous.heartRates.map { ($0.timestamp, $0) })
                for sample in day.heartRates { rates[sample.timestamp] = sample }
                previous.heartRates = rates.values.sorted { $0.timestamp < $1.timestamp }
                merged[index] = previous
            } else { merged.append(day) }
        }
        let sorted = merged.sorted { $0.date < $1.date }
        if !selectToday && savedDays == sorted { return }
        savedDays = sorted
        if selectToday { selectedDate = DashboardDatePolicy.today() }
        do { try writeState() } catch { restoreState(before); throw error }
    }

    func updateNutrition(_ data: NutritionData) throws {
        try NutritionValidation.validate(data)
        let previous = nutrition
        nutrition = data
        do { try writeState() } catch { nutrition = previous; throw error }
    }

    func updateProfile(_ proposed: ProfilePersonalization) throws {
        guard !isImporting else { throw ProfilePersonalizationError.invalid("Wait for the current import to finish before saving your profile.") }
        let validated = try proposed.validated()
        let previous = profile
        profile = validated
        do { try writeState() } catch { profile = previous; throw error }
    }

    func completeSetup() throws {
        guard !isImporting else { throw ProfilePersonalizationError.invalid("Wait for your import to finish before opening Home.") }
        let before = stateSnapshot()
        selectedDate = DashboardDatePolicy.today()
        do { try writeState(); tab = .home }
        catch { restoreState(before); throw error }
    }

    func makeBackup() throws -> Data {
        try LocalBackupCodec.encode(LocalBackup(selectedDate: selectedDate, days: savedDays, journal: journal, activities: activities, nutrition: nutrition, profile: profile))
    }
    func readBackupFile(_ url: URL) async throws -> LocalBackup {
        isImporting = true
        defer { isImporting = false }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        return try await Task.detached(priority: .userInitiated) {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            if let size = attributes[.size] as? NSNumber, size.int64Value > LocalBackupCodec.maximumBytes { throw LocalBackupError.tooLarge }
            return try LocalBackupCodec.decode(Data(contentsOf: url))
        }.value
    }
    /// The sheet supplies only a complete, validated LocalBackup from readBackupFile.
    func restoreBackup(_ backup: LocalBackup) throws {
        let restoredProfile = try (backup.profile ?? ProfilePersonalization()).validated()
        let before = stateSnapshot()
        savedDays = backup.days.sorted { $0.date < $1.date }
        journal = backup.journal; activities = backup.activities
        selectedDate = DashboardDatePolicy.afterImport()
        nutrition = backup.nutrition ?? NutritionData()
        profile = restoredProfile
        do { try writeState() } catch { restoreState(before); throw error }
    }
    func deleteActivity(_ id: UUID) {
        activities.removeAll { $0.id == id }; persist()
    }
    func updateActivity(_ id: UUID, name: String, minutes: Int) {
        // Naming an activity the band noticed turns it into one of the wearer's own.
        if !activities.contains(where: { $0.id == id }), let detected = dayActivities.first(where: { $0.id == id }) { activities.append(detected) }
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        activities[index].name = title.isEmpty ? "Activity" : title
        let duration = max(1, min(1440, minutes))
        if activities[index].durationMinutes != duration {
            activities[index].strain = nil; activities[index].strainIsEstimate = nil
        }
        activities[index].durationMinutes = duration
        activities[index].automaticallyDetected = nil
        persist()
    }
    func deleteJournal() {
        journal.removeAll { Self.utc.isDate($0.date, inSameDayAs: selectedDate) }; persist()
    }
    /// The heart rates themselves are already in the tracker's own database.
    func saveRecordedWorkout(name: String, start: Date, durationSeconds: Int, strain: Double?) throws {
        let before = stateSnapshot()
        let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        activities.mergeSavedActivity(ActivityRecord(start: start, durationMinutes: max(1, min(1440, Int(ceil(Double(durationSeconds) / 60)))),
                                         name: title.isEmpty ? "Workout" : title,
                                         strain: strain, strainIsEstimate: strain == nil ? nil : true))
        selectedDate = DashboardDatePolicy.today(now: start)
        do { try writeState() } catch { restoreState(before); throw error }
    }
    private func stateSnapshot() -> SavedState {
        SavedState(version: 1, days: savedDays, activities: activities, journal: journal, selectedDate: selectedDate, nutrition: nutrition, profile: profile)
    }
    private func restoreState(_ state: SavedState) {
        savedDays = state.days; activities = state.activities; journal = state.journal; selectedDate = state.selectedDate
        nutrition = state.nutrition ?? NutritionData()
        profile = state.profile ?? ProfilePersonalization()
    }

    func clearData() throws {
        let before = stateSnapshot()
        savedDays = []; activities = []; journal = []; nutrition = NutritionData(); profile = ProfilePersonalization()
        trackerHeartRates = nil
        selectedDate = DashboardDatePolicy.today()
        do { try writeState() } catch { restoreState(before); throw error }
    }
    private func persist() {
        do { try writeState() }
        catch { persistenceError = "Your changes are visible, but couldn’t be saved: \(error.localizedDescription)" }
    }
    private func writeState() throws {
        guard storageWritable, !isLoadingSavedData else { throw ImportProblem.protectedFile }
        let state = LocalBackup(selectedDate: selectedDate, days: savedDays, journal: journal, activities: activities, nutrition: nutrition, profile: profile)
        let data = try LocalBackupCodec.encode(state)
        // Encrypted, but still writable once the iPhone has been unlocked after a restart.
        try data.write(to: storageURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var protectedURL = storageURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? protectedURL.setResourceValues(values)
    }
    private enum ImportProblem: LocalizedError {
        case tooLarge, empty, protectedFile
        var errorDescription: String? {
            switch self {
            case .tooLarge: return "Choose a file smaller than 10 MB."
            case .empty: return "This file doesn’t contain any days or heart-rate samples."
            case .protectedFile: return "Saving is paused to protect an unreadable data file. Export the data you can see before closing the app."
            }
        }
    }
}
