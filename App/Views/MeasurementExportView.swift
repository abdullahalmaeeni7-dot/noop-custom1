import SwiftUI
import UniformTypeIdentifiers
import WHOOPCore

struct MeasurementExportView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var tracker: DeviceModel
    @Environment(\.dismiss) private var dismiss
    @State private var customRange = false
    @State private var start = DashboardDatePolicy.today()
    @State private var end = DashboardDatePolicy.today()
    @State private var showingProfile = false
    @State private var importing = false
    @State private var exporting = false
    @State private var preparing = false
    @State private var format = MeasurementExportFormat.json
    @State private var document = MeasurementExportDocument(data: Data())
    @State private var filename = "WHOOP-saved-measurements"
    @State private var message: String?
    @State private var savedMessage: String?
    @State private var work: Task<Void, Never>?

    init(initialRange: ClosedRange<Date>? = nil) {
        _customRange = State(initialValue: initialRange != nil)
        _start = State(initialValue: initialRange?.lowerBound ?? DashboardDatePolicy.today())
        _end = State(initialValue: initialRange?.upperBound ?? DashboardDatePolicy.today())
    }
    private var highlights: ProfileHighlights { ProfileHighlightsCalculator.calculate(days: selected) }
    private var range: ClosedRange<Date>? { customRange ? start...max(start, end) : nil }
    private var selection: Result<[DailySnapshot], Error> { Result { try MeasurementExport.selectedDays(store.days, range: range) } }
    private var selected: [DailySnapshot] { (try? selection.get()) ?? [] }
    private var sampleCount: Int { selected.reduce(0) { $0 + $1.heartRates.count } }
    private var busy: Bool { preparing || store.isImporting }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    overview
                    profileSummary
                    dates
                    highlightsSummary
                    exportOptions
                    if selected.contains(where: { $0.cycleRecords != nil }) {
                        Text(L10n.text("Some dates contain multiple cycles. Home shows the latest cycle; JSON exports and full backups retain every cycle's measurements."))
                            .font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
                    }
                    importOptions
                    if let savedMessage {
                        Label(savedMessage, systemImage: "checkmark.circle.fill").foregroundStyle(PulseColor.mint)
                            .accessibilityIdentifier("exportSuccess")
                    }
                    Text(L10n.text("JSON contains your profile, highlights and daily measurements. Activities, journal entries and nutrition are not included. Use Save full backup for everything."))
                        .font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
                }.padding(20).frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
            .background(PulseColor.background).navigationTitle(L10n.text("Export Data")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.text("Done")) { dismiss() }.frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("exportDone")
                }
            }
            .toolbarBackground(PulseColor.background, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
        }
        .font(PulseFont.body(15)).foregroundStyle(PulseColor.text).tint(PulseColor.sleep).preferredColorScheme(.dark)
        .environment(\.calendar, DayCalendar.utc).environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        .sheet(isPresented: $showingProfile) { WHOOPProfileView() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip, .json, .commaSeparatedText]) { result in
            switch result {
            case .success(let url):
                work = Task { @MainActor in
                    defer { work = nil }
                    do { try await store.importFile(url); savedMessage = "Import complete. Your available data is ready to export." }
                    catch { report(error) }
                }
            case .failure(let error): report(error)
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: format == .json ? .json : .commaSeparatedText,
                      defaultFilename: filename) { result in
            switch result {
            case .success: savedMessage = "Export saved to your chosen location."
            case .failure(let error): report(error)
            }
        }
        .alert(L10n.text("Export data"), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button(L10n.text("OK"), role: .cancel) { message = nil }
        } message: { Text(L10n.text(message ?? "")) }
        .onDisappear { work?.cancel() }
    }

    private var overview: some View {
        PulseCard(padding: 18) {
            Image(systemName: "square.and.arrow.up").font(.system(size: 30, weight: .light)).foregroundStyle(PulseColor.sleep)
            Text(L10n.text("Your saved measurements")).font(PulseFont.body(24).weight(.semibold))
            HStack(spacing: 24) {
                count(selected.count, label: "DAYS")
                count(sampleCount, label: "HEART-RATE SAMPLES")
            }
            Text(L10n.text("Your imported days and your tracker’s measurements."))
                .font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
            if case .failure(let error) = selection {
                Text(L10n.text(error.localizedDescription)).foregroundStyle(PulseColor.yellow)
            } else if selected.isEmpty {
                Label(L10n.text("No saved measurements in this range. Import a data file or choose another range."), systemImage: "tray")
                    .font(PulseFont.body(14)).foregroundStyle(PulseColor.muted).accessibilityIdentifier("exportEmptyState")
            }
        }
    }

    private var profileSummary: some View {
        PulseCard(padding: 18) {
            HStack {
                Text(L10n.text("PERSONALIZATION")).font(PulseFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 0.8)
                Spacer()
                Button(L10n.text("EDIT PROFILE")) { showingProfile = true }.font(PulseFont.label(10)).frame(minWidth: 44, minHeight: 44).disabled(busy)
            }
            Text(L10n.text(store.profile.displayName.isEmpty ? "Choose your name, age and day streak" : store.profile.displayName)).font(PulseFont.body(18).weight(.semibold))
            if !store.profile.age.isEmpty { Text(L10n.text("Age: ") + store.profile.age).font(PulseFont.body(14)) }
            if !store.profile.whoopAge.isEmpty { Text(L10n.text("WHOOP Age display: ") + store.profile.whoopAge).font(PulseFont.body(14)) }
            if let streak = store.profile.dayStreakOverride { Text(L10n.text("Chosen day streak: \(streak)")).font(PulseFont.body(14)) }
            Text(L10n.text("Chosen profile values are tagged user-configured. Measured records and calculated streaks remain separate.")).font(PulseFont.body(12)).foregroundStyle(PulseColor.muted)
        }
    }
    private var highlightsSummary: some View {
        let values = highlights
        return PulseCard(padding: 18) {
            Text(L10n.text("DATA HIGHLIGHTS")).font(PulseFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 0.8)
            HStack(alignment: .top) {
                highlight(values.bestSleepPerformance, title: "Best Sleep", suffix: "%")
                highlight(values.peakRecovery, title: "Peak Recovery", suffix: "%")
                highlight(values.peakStrain, title: "Max Strain", suffix: "", digits: 1)
            }
            Text(L10n.text("Includes HRV and resting heart rate records, max heart rate, longest sleep and day streaks from the selected dates."))
                .font(PulseFont.body(12)).foregroundStyle(PulseColor.muted)
        }
    }
    private func highlight(_ value: ProfileRecord?, title: String, suffix: String, digits: Int = 0) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L10n.text(value.map { $0.value.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(digits))) + suffix } ?? "No data")).font(PulseFont.number(value == nil ? 14 : 24))
            Text(L10n.text(title)).font(PulseFont.body(12)).foregroundStyle(PulseColor.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func canExport(_ format: MeasurementExportFormat) -> Bool {
        let profileOnly = store.profile.isPersonalized && (format == .json || format == .highlightsCSV)
        return !busy && (!selected.isEmpty || profileOnly) && (format != .heartRateCSV || sampleCount > 0 || tracker.totals.heartRates > 0)
    }

    private var dates: some View {
        PulseCard(padding: 18) {
            Text(L10n.text("DATE RANGE")).font(PulseFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 0.8)
            Toggle(L10n.text("Choose dates"), isOn: $customRange).frame(minHeight: 44)
                .onChange(of: customRange) { _, enabled in
                    if enabled, let days = try? MeasurementExport.selectedDays(store.days), let first = days.first, let last = days.last {
                        start = first.date; end = last.date
                    }
                }
            if customRange {
                DatePicker("From", selection: $start, in: ...end, displayedComponents: .date).frame(minHeight: 44)
                DatePicker("Through", selection: $end, in: start..., displayedComponents: .date).frame(minHeight: 44)
            }
            Text(L10n.text(customRange ? "Includes both selected dates." : "All saved dates"))
                .font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
        }.disabled(busy)
    }

    private var exportOptions: some View {
        PulseCard(padding: 18) {
            Text(L10n.text("SAVE TO FILES")).font(PulseFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 0.8)
            exportButton("SAVE JSON", detail: "Profile, highlights, day archive and heart-rate samples. Can be imported back into this app.", format: .json)
            exportButton("SAVE PROFILE & HIGHLIGHTS CSV", detail: "Your chosen profile values and all calculated records/streaks, with units and dates.", format: .highlightsCSV)
            exportButton("SAVE DAILY CSV", detail: "One row per day for a spreadsheet. Heart-rate sample counts, not the individual samples.", format: .dailyCSV)
            exportButton("SAVE HEART-RATE CSV", detail: "Time and heart rate, with one reading per minute from your tracker.", format: .heartRateCSV)
            if preparing {
                HStack(spacing: 12) {
                    ProgressView().tint(PulseColor.sleep)
                    Text(L10n.text("Preparing export…"))
                    Spacer()
                    Button(L10n.text("Cancel")) { work?.cancel() }.frame(minWidth: 44, minHeight: 44)
                }.accessibilityIdentifier("exportPreparing")
            }
        }
    }

    private var importOptions: some View {
        PulseCard(padding: 18) {
            Text(L10n.text("ADD YOUR DATA")).font(PulseFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 0.8)
            Button { savedMessage = nil; importing = true } label: {
                Label(L10n.text("Import WHOOP ZIP, CSV or app JSON"), systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            }.accessibilityIdentifier("exportImportData")
            if store.isImporting { ProgressView(L10n.text("Importing measurements…")).tint(PulseColor.sleep) }
        }.buttonStyle(PulsePressStyle()).disabled(busy)
    }

    private func count(_ value: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text(value.formatted())).font(PulseFont.number(30)).accessibilityIdentifier(label == "DAYS" ? "exportDayCount" : "exportSampleCount")
            Text(L10n.text(label)).font(PulseFont.label(9)).tracking(AppLanguage.isArabic ? 0 : 0.8).foregroundStyle(PulseColor.muted)
        }
    }

    private func exportButton(_ title: String, detail: String, format: MeasurementExportFormat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { prepare(format) } label: {
                Label(L10n.text(title), systemImage: "square.and.arrow.up").font(PulseFont.label(12)).tracking(AppLanguage.isArabic ? 0 : 0.8)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(PulseColor.elevated, in: RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(PulsePressStyle()).disabled(!canExport(format))
                .opacity(canExport(format) ? 1 : 0.45)
                .accessibilityIdentifier("export-\(format.rawValue)")
            Text(L10n.text(detail)).font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
        }
    }

    private func prepare(_ requestedFormat: MeasurementExportFormat) {
        guard !busy else { return }
        preparing = true; savedMessage = nil
        let saved = store.days, selectedRange = range
        let personal = store.profile
        let exportDate = Date()
        work = Task { @MainActor in
            defer { preparing = false; work = nil }
            let snapshot = requestedFormat == .heartRateCSV ? await addingTrackerHeartRates(to: saved, in: selectedRange) : saved
            let worker = Task.detached(priority: .userInitiated) {
                try MeasurementExport.make(days: snapshot, format: requestedFormat, range: selectedRange, profile: personal, asOf: exportDate)
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                try Task.checkCancellation()
                document = MeasurementExportDocument(data: result.data)
                filename = URL(fileURLWithPath: result.filename).deletingPathExtension().lastPathComponent
                format = requestedFormat; exporting = true
            } catch { report(error) }
        }
    }

    /// The tracker's readings live in their own database, so they are added only to the heart-rate file.
    private func addingTrackerHeartRates(to saved: [DailySnapshot], in range: ClosedRange<Date>?) async -> [DailySnapshot] {
        let start = range.flatMap { DeviceModel.localDay($0.lowerBound)?.start } ?? tracker.totals.oldest
        let end = range.flatMap { DeviceModel.localDay($0.upperBound)?.end } ?? tracker.totals.newest?.addingTimeInterval(60)
        guard let start, let end else { return saved }
        let readings = await tracker.heartRates(from: start, to: end)
        let byDay = Dictionary(grouping: readings) { DashboardDatePolicy.today(now: $0.timestamp) }
        var days = saved.reduce(into: [Date: DailySnapshot]()) { $0[DayCalendar.start(of: $1.date)] = $1 }
        for (date, measured) in byDay {
            var day = days[date] ?? .empty(on: date)
            let known = Set(day.heartRates.map(\.timestamp))
            day.heartRates = (day.heartRates + measured.filter { !known.contains($0.timestamp) }).sorted { $0.timestamp < $1.timestamp }
            days[date] = day
        }
        return days.values.sorted { $0.date < $1.date }
    }

    private func report(_ error: Error) {
        if error is CancellationError || (error as? CocoaError)?.code == .userCancelled { return }
        message = error.localizedDescription
    }
}

private struct MeasurementExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
