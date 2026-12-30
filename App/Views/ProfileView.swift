import SwiftUI
import WHOOPCore

/// Personalization and saved-data highlights in the supplied Profile layout.
struct WHOOPProfileView: View {
    var fallbackName = "Your Profile"
    var fallbackInitials = "AA"
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var exporting = false
    @State private var period = "ALL TIME"
    @State private var draft = ProfilePersonalization()
    @State private var customStreak = false
    @State private var streakText = ""
    @State private var error: String?
    private var range: ClosedRange<Date>? {
        guard period != "ALL TIME" else { return nil }
        let end = DashboardDatePolicy.today()
        let start = DayCalendar.utc.date(byAdding: .month, value: period == "1M" ? -1 : -3, to: end) ?? end
        return start...end
    }
    private var name: String { store.profile.displayName.isEmpty ? fallbackName : store.profile.displayName }
    var body: some View {
        NavigationStack {
            ScrollView { content.padding(.horizontal, 15).padding(.top, 22).padding(.bottom, 40) }
                .background(LinearGradient(colors: [Color(red: 0.35, green: 0.27, blue: 0.24), PulseColor.top, PulseColor.background], startPoint: .top, endPoint: .bottom))
                .navigationTitle(L10n.text("PROFILE")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }.accessibilityLabel(L10n.text("Close profile")) }
                    ToolbarItem(placement: .topBarTrailing) { Button(action: edit) { Image(systemName: "gearshape").font(.system(size: 23, weight: .light)).frame(width: 44, height: 44) }.accessibilityLabel(L10n.text("Personalize profile")) }
                }
        }.font(PulseFont.body(15)).foregroundStyle(PulseColor.text).tint(.white).preferredColorScheme(.dark)
            .sheet(isPresented: $editing) { editor }
            .sheet(isPresented: $exporting) { MeasurementExportView(initialRange: range) }
    }
    private var content: some View {
        let now = Date()
        let all = ProfileHighlightsCalculator.calculate(days: store.days, asOf: now)
        let selected = (try? MeasurementExport.selectedDays(store.days, range: range)) ?? []
        let highlights = ProfileHighlightsCalculator.calculate(days: selected, asOf: now)
        let streak = store.profile.dayStreakOverride ?? all.currentLoggedDayStreak
        return VStack(alignment: .leading, spacing: 26) {
            Circle().fill(LinearGradient(colors: [Color(red: 1, green: 0.7, blue: 0.43), Color(red: 1, green: 0.53, blue: 0.47)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 92, height: 92).overlay(Text(store.profile.initials(fallback: fallbackInitials)).font(PulseFont.body(36)).foregroundStyle(.black))
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(name).font(PulseFont.body(24).weight(.semibold)).accessibilityIdentifier("profileName")
                    HStack(spacing: 6) {
                        if !store.profile.username.isEmpty { Text("@" + store.profile.username) }
                        if !store.profile.age.isEmpty { Text(L10n.text(store.profile.age + " years")).lineLimit(1).minimumScaleFactor(0.5) }
                    }.font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
                }
                Spacer(minLength: 4)
                Button(action: edit) { Label(L10n.text("EDIT"), systemImage: "pencil").font(PulseFont.label(10)).tracking(AppLanguage.isArabic ? 0 : 1).padding(.horizontal, 14).frame(minHeight: 44).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12)) }
                    .accessibilityIdentifier("profileEdit")
            }
            HStack(spacing: 8) {
                WhoopMonogram().environment(\.layoutDirection, .leftToRight).frame(width: 15, height: 13)
                Text(L10n.text("PERSONAL PROFILE")).font(PulseFont.label(10)).tracking(AppLanguage.isArabic ? 0 : 1)
                Spacer(); Text(L10n.text("ON THIS IPHONE")).font(PulseFont.label(8)).foregroundStyle(PulseColor.muted)
            }.padding(12).background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 11) {
                PulseCard {
                    VStack(spacing: 12) {
                        ZStack { Circle().stroke(PulseColor.yellow.opacity(0.5), lineWidth: 1).frame(width: 65, height: 65); Text(L10n.text(all.savedDays.formatted())).font(PulseFont.number(28)) }
                        Text(L10n.text("SAVED DAYS")).font(PulseFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 1)
                        Text(L10n.text("From measurements")).font(PulseFont.body(11)).foregroundStyle(PulseColor.muted)
                    }.frame(maxWidth: .infinity, minHeight: 112)
                }
                PulseCard {
                    VStack(spacing: 12) {
                        ZStack {
                            Circle().fill(RadialGradient(colors: [.black, Color(red: 0.35, green: 0.24, blue: 0.04), PulseColor.yellow.opacity(0.65)], center: .center, startRadius: 16, endRadius: 35))
                            Canvas { context, size in
                                for index in 0..<45 {
                                    let angle = Double(index) * 2.39996, radius = CGFloat(13 + (index * 17) % 21)
                                    let x = size.width / 2 + CGFloat(cos(angle)) * radius, y = size.height / 2 + CGFloat(sin(angle)) * radius
                                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: index % 4 == 0 ? 1.4 : 0.7, height: index % 4 == 0 ? 1.4 : 0.7)), with: .color(.yellow.opacity(0.75)))
                                }
                            }
                            Text(L10n.text(store.profile.whoopAge.isEmpty ? "Set age" : store.profile.whoopAge))
                                .font(PulseFont.number(store.profile.whoopAge.isEmpty ? 17 : 24)).lineLimit(1).minimumScaleFactor(0.2).padding(7)
                        }.frame(width: 67, height: 67)
                        Text(L10n.text("WHOOP AGE")).font(PulseFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 1)
                        Text(L10n.text("Personalized display")).font(PulseFont.body(11)).foregroundStyle(PulseColor.muted)
                    }.frame(maxWidth: .infinity, minHeight: 112)
                }
            }
            PulseCard {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.text("DAY STREAK")).font(PulseFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 1)
                        Text(L10n.text(store.profile.dayStreakOverride == nil ? "Saved days" : "Personalized"))
                            .font(PulseFont.body(9)).foregroundStyle(PulseColor.muted)
                    }
                    Spacer(); Image(systemName: "flame.fill").foregroundStyle(.orange)
                    Text(L10n.text("\(streak.formatted()) Days")).font(PulseFont.number(17)).lineLimit(1).minimumScaleFactor(0.6)
                }.frame(minHeight: 23)
            }
            Text(L10n.text("Data Highlights")).font(PulseFont.body(24).weight(.semibold))
            PulseCard(padding: 15) {
                Picker(L10n.text("Highlight period"), selection: $period) {
                    ForEach(["1M", "3M", "ALL TIME"], id: \.self) { Text(L10n.text($0)).tag($0) }
                }.pickerStyle(.segmented).frame(minHeight: 44)
                HStack(alignment: .top, spacing: 6) {
                    ProfileHighlightDial(record: highlights.bestSleepPerformance, title: "Best Sleep", suffix: "%", maximum: 100, tint: PulseColor.sleep)
                    ProfileHighlightDial(record: highlights.peakRecovery, title: "Peak Recovery", suffix: "%", maximum: 100, tint: PulseColor.recoveryScore(highlights.peakRecovery?.value))
                    ProfileHighlightDial(record: highlights.peakStrain, title: "Max Strain", suffix: "", maximum: 21, tint: PulseColor.load)
                }.padding(.vertical, 10)
                Text(L10n.text("STREAKS")).font(PulseFont.label(10)).tracking(AppLanguage.isArabic ? 0 : 1).foregroundStyle(PulseColor.muted).padding(.top, 10)
                HStack(alignment: .top) {
                    streakBadge(highlights.longestSleep70Streak, title: "70%+ Sleep", symbol: "moon", tint: PulseColor.sleep)
                    streakBadge(highlights.longestGreenRecoveryStreak, title: "Green Recovery", symbol: "heart", tint: PulseColor.readiness)
                    streakBadge(highlights.longestStrain10Streak, title: "10+ Strain", symbol: "dumbbell", tint: PulseColor.load)
                }.padding(.vertical, 12)
                if highlights.savedDays == 0 {
                    Label(L10n.text("Sync or import measurements to see records. You can still personalize and export your profile now."), systemImage: "tray").font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
                }
                Text(L10n.text("NOTABLE STATS")).font(PulseFont.label(10)).tracking(AppLanguage.isArabic ? 0 : 1).foregroundStyle(PulseColor.muted).padding(.top, 12)
                recordRow("Lowest RHR", record: highlights.lowestRestingHeartRate, unit: "bpm", symbol: "heart")
                recordRow("Highest RHR", record: highlights.highestRestingHeartRate, unit: "bpm", symbol: "heart")
                recordRow("Lowest HRV", record: highlights.lowestHRV, unit: "ms", symbol: "waveform.path.ecg")
                recordRow("Highest HRV", record: highlights.highestHRV, unit: "ms", symbol: "waveform.path.ecg")
                recordRow("Max Heart Rate", record: highlights.maxHeartRate, unit: "bpm", symbol: "heart.fill")
                recordRow("Longest Sleep", record: highlights.longestSleepMinutes, unit: "hours", symbol: "moon", duration: true)
                recordRow("Lowest Recovery", record: highlights.lowestRecovery, unit: "%", symbol: "arrow.triangle.2.circlepath")
            }
            Button { exporting = true } label: {
                Label(L10n.text("EXPORT PROFILE & HIGHLIGHTS"), systemImage: "square.and.arrow.up").font(PulseFont.label(12)).tracking(AppLanguage.isArabic ? 0 : 0.7)
                    .frame(maxWidth: .infinity, minHeight: 52).background(PulseColor.elevated, in: RoundedRectangle(cornerRadius: 11))
            }.accessibilityIdentifier("profileExport")
        }
    }
    private func edit() {
        error = nil
        draft = store.profile; customStreak = draft.dayStreakOverride != nil
        streakText = draft.dayStreakOverride.map(String.init) ?? String(ProfileHighlightsCalculator.calculate(days: store.days).currentLoggedDayStreak)
        editing = true
    }
    private var editor: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PulseCard {
                        profileField("Display name", text: $draft.displayName)
                        profileField("Username", text: $draft.username)
                    }
                    PulseCard {
                        ProfileDetailsFields(profile: $draft)
                        profileField("WHOOP Age · custom display", text: $draft.whoopAge, decimal: true)
                        Text(L10n.text("Your age follows your date of birth. WHOOP Age is your custom display value.")).font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
                    }
                    PulseCard {
                        Toggle(L10n.text("Choose my displayed day streak"), isOn: $customStreak).frame(minHeight: 44)
                        if customStreak { TextField(L10n.text("Number of days"), text: $streakText).keyboardType(.numberPad).frame(minHeight: 48).accessibilityLabel(L10n.text("Chosen day streak")) }
                        Text(L10n.text("Turn off to show the streak calculated from saved days. This setting does not replace measured records.")).font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
                    }
                    if let error { Label(error, systemImage: "exclamationmark.circle").font(PulseFont.body(13)).foregroundStyle(PulseColor.yellow) }
                    Button(L10n.text("SAVE PROFILE")) {
                        do {
                            if customStreak {
                                guard let value = Int(AppLanguage.canonicalDigits(streakText).trimmingCharacters(in: .whitespacesAndNewlines)), value >= 0 else {
                                    throw ProfilePersonalizationError.invalid("Enter a whole-number streak of zero or greater.")
                                }
                                draft.dayStreakOverride = value
                            } else { draft.dayStreakOverride = nil }
                            draft.age = AppLanguage.canonicalDigits(draft.age); draft.whoopAge = AppLanguage.canonicalDigits(draft.whoopAge)
                            try store.updateProfile(draft.validatedForSetup()); error = nil; editing = false
                        } catch { self.error = error.localizedDescription }
                    }.font(PulseFont.label(12)).frame(maxWidth: .infinity, minHeight: 52).background(PulseColor.elevated, in: RoundedRectangle(cornerRadius: 11)).disabled(store.isImporting)
                }.padding(20)
            }.background(PulseColor.background).navigationTitle(L10n.text("Personalize Profile")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L10n.text("Cancel")) { editing = false }.frame(minWidth: 44, minHeight: 44) } }
        }.font(PulseFont.body(15)).foregroundStyle(PulseColor.text).tint(PulseColor.sleep).preferredColorScheme(.dark)
    }
    private func profileField(_ label: String, text: Binding<String>, decimal: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text(label)).font(PulseFont.label(11)).foregroundStyle(PulseColor.muted)
            TextField(L10n.text(label), text: text).keyboardType(decimal ? .decimalPad : .default).textInputAutocapitalization(.never)
                .autocorrectionDisabled().frame(minHeight: 48).accessibilityLabel(L10n.text(label))
        }
    }
    private func streakBadge(_ count: Int, title: String, symbol: String, tint: Color) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 22, weight: .light)).foregroundStyle(tint).frame(height: 28)
            Text(L10n.text("\(count) Days")).font(PulseFont.number(16))
            Text(L10n.text(title)).font(PulseFont.body(11)).foregroundStyle(PulseColor.muted).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity)
    }
    private func recordRow(_ title: String, record: ProfileRecord?, unit: String, symbol: String, duration: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(PulseColor.yellow.opacity(0.7)).frame(width: 26)
            Text(L10n.text(title)).font(PulseFont.body(14)); Spacer(minLength: 4)
            if let record {
                Text(L10n.text(duration ? "\(Int(record.value) / 60):\(String(format: "%02d", Int(record.value) % 60))" : record.value.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0...1)))))
                    .font(PulseFont.number(20))
                if !duration { Text(L10n.text(unit)).font(PulseFont.body(11)).foregroundStyle(PulseColor.muted) }
            } else { Text(L10n.text("No saved data")).font(PulseFont.body(12)).foregroundStyle(PulseColor.muted) }
        }.frame(minHeight: 44).padding(.vertical, 6).overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.08)).frame(height: 0.5) }
    }
}

private struct ProfileHighlightDial: View {
    let record: ProfileRecord?
    let title: String
    let suffix: String
    let maximum: Double
    let tint: Color
    var body: some View {
        VStack(spacing: 9) {
            ZStack {
                Circle().stroke(.white.opacity(0.12), lineWidth: 3.4)
                if let record { Circle().trim(from: 0, to: min(1, max(0, record.value / maximum))).stroke(tint, style: StrokeStyle(lineWidth: 3.4, lineCap: .round)).rotationEffect(.degrees(-90)).environment(\.layoutDirection, .leftToRight) }
                Text(L10n.text(record.map { $0.value.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(maximum == 21 ? 1 : 0))) + suffix } ?? "Sync"))
                    .font(PulseFont.number(record == nil ? 16 : 20)).lineLimit(1).minimumScaleFactor(0.7)
            }.environment(\.layoutDirection, .leftToRight).frame(width: 65, height: 65)
            Text(L10n.text(title)).font(PulseFont.body(12)).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .ignore)
            .accessibilityLabel(title + ", " + (record.map { $0.value.formatted() + suffix } ?? "No saved data"))
    }
}
