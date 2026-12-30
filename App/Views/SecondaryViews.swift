import SwiftUI
import WHOOPCore

struct MenuView: View {
    @EnvironmentObject private var store: AppStore
    let openDevice: () -> Void
    let importData: () -> Void
    let exportData: () -> Void
    let openDataHelp: () -> Void
    let openAbout: () -> Void
    let clearData: () -> Void
    let openWorkout: () -> Void
    let openActivities: () -> Void
    let exportBackup: () -> Void
    let restoreBackup: () -> Void
    let openLive: () -> Void
    let openHealth: () -> Void
    let openAppleHealth: () -> Void
    let openProfile: () -> Void
    let openJournal: () -> Void
    @State private var showingSetup = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            LanguagePicker()
            SectionHeading(title: "Your WHOOP")
            WCard {
                VStack(spacing: 0) {
                    MenuActionRow(title: "Device connection", symbol: "sensor.tag.radiowaves.forward", action: openDevice)
                    Divider()
                    MenuActionRow(title: "Live camera & photo overlays", symbol: "camera", action: openLive).accessibilityIdentifier("openLiveCamera")
                    Divider()
                    MenuActionRow(title: "Personal details", symbol: "person.crop.circle", action: openProfile)
                    Divider()
                    MenuActionRow(title: "Health Monitor", symbol: "heart.text.square", action: openHealth)
                    Divider()
                    MenuActionRow(title: "Apple Health", symbol: "heart", action: openAppleHealth)
                    Divider()
                    MenuActionRow(title: "Journal", symbol: "book.closed", action: openJournal)
                    Divider()
                    MenuActionRow(title: "Record a workout", symbol: "record.circle", action: openWorkout)
                    Divider()
                    MenuActionRow(title: "Your activities", symbol: "figure.run", action: openActivities)
                }
            }
            SectionHeading(title: "Your data")
            WCard {
                VStack(spacing: 0) {
                    MenuActionRow(title: "Import WHOOP ZIP / day data", symbol: "square.and.arrow.down", action: importData)
                    Divider()
                    MenuActionRow(title: "Export day data", symbol: "square.and.arrow.up", action: exportData)
                    Divider()
                    MenuActionRow(title: "Save full backup", symbol: "externaldrive", action: exportBackup)
                    Divider()
                    MenuActionRow(title: "Restore full backup", symbol: "arrow.counterclockwise", action: restoreBackup)
                    Divider()
                    MenuActionRow(title: "File formats", symbol: "doc.text", action: openDataHelp)
                }
            }
            SectionHeading(title: "About")
            WCard {
                VStack(spacing: 0) {
                    MenuActionRow(title: "Welcome & tracker setup", symbol: "sparkles") { showingSetup = true }
                    Divider()
                    MenuActionRow(title: "About this edition", symbol: "info.circle", action: openAbout)
                }
            }
            WCard {
                MenuActionRow(title: "Delete local data", symbol: "trash", destructive: true, action: clearData)
            }
            Text(L10n.text("\(store.days.count) saved days · \(store.activities.count) logged activities"))
                .font(WFont.body(12)).foregroundStyle(WColor.muted).frame(maxWidth: .infinity).padding(.top, 6)
        }
        .sheet(isPresented: $showingSetup) { SetupGuideView() }
    }
}

private struct MenuActionRow: View {
    let title: String
    let symbol: String
    var destructive = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: symbol).font(.system(size: 19, weight: .light)).frame(width: 26)
                Text(L10n.text(title)).font(WFont.body(16))
                Spacer(); Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(WColor.muted)
            }.foregroundStyle(destructive ? Color.red.opacity(0.9) : Color.white).padding(.vertical, 17)
        }.buttonStyle(.plain)
    }
}

struct DataHelpView: View {
    var body: some View {
        SheetScaffold(title: "YOUR DATA FILES") {
            VStack(alignment: .leading, spacing: 24) {
                SectionHeading(title: "Import a WHOOP export ZIP")
                WCard {
                    Text(L10n.text("CHOOSE THE ORIGINAL ZIP")).font(WFont.label(12)).tracking(AppLanguage.isArabic ? 0 : 0.8)
                    Text(L10n.text("Select the ZIP downloaded from WHOOP, or its individual CSV files. Cycle, primary-sleep and workout records are read on this iPhone. You do not need to unzip it."))
                        .font(WFont.body(15)).foregroundStyle(WColor.muted).padding(.top, 8)
                    Text(L10n.text("Each night belongs to the day you woke up, in the time zone of the file. Journal answers are not imported."))
                        .font(WFont.body(14)).foregroundStyle(WColor.muted).padding(.top, 8)
                }
                SectionHeading(title: "Import a day archive")
                WCard {
                    Text(L10n.text("JSON DAY DATA")).font(WFont.label(12)).tracking(AppLanguage.isArabic ? 0 : 0.8)
                    Text(L10n.text("Use a day-data export from this app as a template. Dates use ISO 8601. Supplied recovery, sleep and strain scores are shown as imported."))
                        .font(WFont.body(15)).foregroundStyle(WColor.muted).padding(.top, 8)
                }
                SectionHeading(title: "Import heart-rate samples")
                WCard {
                    Text(L10n.text("CSV HEART RATE")).font(WFont.label(12)).tracking(AppLanguage.isArabic ? 0 : 0.8)
                    Text(L10n.text("A CSV file needs timestamp and heart_rate columns. Use ISO 8601 timestamps with a timezone and heart rate in beats per minute."))
                        .font(WFont.body(15)).foregroundStyle(WColor.muted).padding(.top, 8)
                    Text("timestamp,heart_rate\n2026-11-08T08:00:00Z,62\n2026-11-08T08:00:01Z,63")
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(WColor.blue).textSelection(.enabled).padding(.top, 12)
                    Text(L10n.text("Heart-rate-only files do not supply sleep, recovery or daily strain scores. They appear as missing values."))
                        .font(WFont.body(14)).foregroundStyle(WColor.muted).padding(.top, 12)
                }
                WCard {
                    Label(L10n.text("UP TO 10 MB PER FILE"), systemImage: "doc").font(WFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 0.6)
                    Text(L10n.text("Imports are checked before they are saved. Files that are too large or contain invalid values are rejected with an explanation."))
                        .font(WFont.body(14)).foregroundStyle(WColor.muted).padding(.top, 9)
                }
            }
        }
    }
}

struct AboutView: View {
    var body: some View {
        SheetScaffold(title: "ABOUT THIS EDITION") {
            VStack(alignment: .leading, spacing: 24) {
                WhoopWordmark().frame(width: 145, height: 28).padding(.vertical, 14)
                Text(L10n.text("YOUR DATA.\nA CLOSER LOOK.")).font(WFont.number(36, bold: true))
                Text(L10n.text("A personal iPhone app that works with your own WHOOP strap. It is not the official WHOOP app and is not affiliated with WHOOP."))
                    .font(WFont.body(16)).foregroundStyle(WColor.muted)
                WCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.text("WHAT YOU CAN DO")).font(WFont.label(12)).tracking(AppLanguage.isArabic ? 0 : 0.7)
                        Text(L10n.text("Sync your strap over Bluetooth, see your sleep, recovery and strain, record workouts, keep a journal, log food, and import or export your data."))
                            .font(WFont.body(15)).foregroundStyle(WColor.muted)
                    }
                }
                WCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.text("HOW SCORES ARE MADE")).font(WFont.label(12)).tracking(AppLanguage.isArabic ? 0 : 0.7)
                        Text(L10n.text("Scores are calculated on this iPhone from your strap’s readings, so they can differ from the official app. They are not medical measurements. Scores you import from a WHOOP export are kept as they were recorded."))
                            .font(WFont.body(15)).foregroundStyle(WColor.muted)
                    }
                }
                WCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.text("BUILT WITH NOOP")).font(WFont.label(12)).tracking(AppLanguage.isArabic ? 0 : 0.7)
                        Text(L10n.text("The strap connection, sync and scoring come from the open NOOP project, used under the PolyForm Noncommercial License 1.0.0. This app is for personal, non-commercial use."))
                            .font(WFont.body(15)).foregroundStyle(WColor.muted)
                        Text("Required Notice: Copyright 2026 NoopApp").font(WFont.body(12)).foregroundStyle(WColor.muted)
                    }
                }
                Text(L10n.text("No WHOOP account or password is needed. Your data stays on this iPhone."))
                    .font(WFont.body(14)).foregroundStyle(WColor.muted)
            }
        }
    }
}

/// The preference is shared by onboarding and all app screens.
struct LanguagePicker: View {
    @AppStorage(AppLanguage.preferenceKey) private var choice = AppLanguage.system.rawValue
    var compact = false
    var body: some View {
        Group {
            if compact {
                Menu {
                    languageOptions
                } label: {
                    Image(systemName: "globe").font(.system(size: 22)).frame(width: 44, height: 44)
                }.accessibilityLabel(L10n.text("Language"))
            } else {
                WCard {
                    HStack {
                        Image(systemName: "globe").foregroundStyle(WColor.muted)
                        Picker(L10n.text("Language"), selection: selection) {
                            Text(L10n.text("Device language")).tag(AppLanguage.system.rawValue)
                            Text("English").tag(AppLanguage.english.rawValue)
                            Text("العربية").tag(AppLanguage.arabic.rawValue)
                        }.frame(minHeight: 44).tint(.white)
                    }
                }
            }
        }
    }
    private var selection: Binding<String> {
        Binding(get: { choice }, set: { AppLanguage.choose(AppLanguage(rawValue: $0) ?? .system); choice = $0 })
    }
    @ViewBuilder private var languageOptions: some View {
        ForEach(AppLanguage.allCases, id: \.rawValue) { language in
            Button { selection.wrappedValue = language.rawValue } label: {
                let title = language == .system ? L10n.text("Device language") : language == .arabic ? "العربية" : "English"
                if choice == language.rawValue { Label(L10n.text(title), systemImage: "checkmark") } else { Text(L10n.text(title)) }
            }
        }
    }
}

struct SetupLanguageTabs: View {
    @AppStorage(AppLanguage.preferenceKey) private var choice = AppLanguage.system.rawValue
    var body: some View {
        HStack(spacing: 8) {
            ForEach([AppLanguage.english, .arabic], id: \.rawValue) { language in
                Button {
                    AppLanguage.choose(language)
                    choice = language.rawValue
                } label: {
                    Text(language == .arabic ? "العربية" : "English")
                        .font(WFont.body(15).weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(AppLanguage.current == language ? Color.white.opacity(0.18) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("setupLanguage-" + language.rawValue)
                    .accessibilityAddTraits(AppLanguage.current == language ? .isSelected : [])
            }
        }.padding(4).background(WColor.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct ProfileDetailsFields: View {
    @Binding var profile: ProfilePersonalization
    @State private var choosingDate = false
    @State private var date = DayCalendar.utc.date(from: DateComponents(year: 2000, month: 1, day: 1))!

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PulseCard {
                Text(L10n.text("DATE OF BIRTH")).font(PulseFont.label(11)).foregroundStyle(PulseColor.muted)
                Button {
                    date = profile.birthDate ?? date
                    choosingDate = true
                } label: {
                    HStack {
                        Text(profile.birthDate.map { utcDateText($0, style: .dateTime.day().month(.wide).year()) } ?? L10n.text("Select your birth date"))
                        Spacer()
                        Image(systemName: "calendar")
                    }.frame(minHeight: 48)
                }.buttonStyle(.plain).accessibilityIdentifier("profileBirthDate")
            }
            PulseCard {
                Text(L10n.text("ABOUT YOU")).font(PulseFont.label(11)).foregroundStyle(PulseColor.muted)
                HStack(spacing: 12) {
                    ForEach(ProfileGender.allCases, id: \.rawValue) { gender in
                        choice(gender == .man ? "Man" : "Woman", selected: profile.gender == gender,
                               identifier: "profileGender-" + gender.rawValue) { profile.gender = gender }
                    }
                }
            }
            PulseCard {
                Text(L10n.text("WHICH WRIST?")).font(PulseFont.label(11)).foregroundStyle(PulseColor.muted)
                HStack(spacing: 12) {
                    ForEach(WearWrist.allCases, id: \.rawValue) { wrist in
                        choice(wrist == .left ? "Left wrist" : "Right wrist", selected: profile.wearWrist == wrist,
                               identifier: "profileWrist-" + wrist.rawValue) { profile.wearWrist = wrist }
                    }
                }
            }
        }.sheet(isPresented: $choosingDate) {
            NavigationStack {
                DatePicker(L10n.text("Date of birth"), selection: $date,
                           in: DayCalendar.utc.date(from: DateComponents(year: 1, month: 1, day: 1))!...DashboardDatePolicy.today(),
                           displayedComponents: .date)
                    .datePickerStyle(.wheel).labelsHidden().padding()
                    .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
                    .environment(\.calendar, DayCalendar.utc)
                    .navigationTitle(L10n.text("Date of birth")).navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L10n.text("Done")) {
                                profile.birthDate = DayCalendar.start(of: date)
                                choosingDate = false
                            }.accessibilityIdentifier("profileBirthDateDone")
                        }
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.text("Cancel")) { choosingDate = false }
                        }
                    }
            }.presentationDetents([.height(340)])
        }
    }

    private func choice(_ title: String, selected: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(L10n.text(title))
                Spacer(minLength: 2)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            }.font(PulseFont.body(16)).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 54)
                .background(selected ? PulseColor.load.opacity(0.22) : Color.white.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? PulseColor.load : .clear))
        }.buttonStyle(.plain).accessibilityIdentifier(identifier)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
