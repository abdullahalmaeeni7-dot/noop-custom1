import SwiftUI
import Charts
import WHOOPCore
import UIKit

/// Pairing and sync use the same components in setup and Device Settings.
struct PulseTrackerView: View {
    @EnvironmentObject private var tracker: DeviceModel
    @Environment(\.dismiss) private var dismiss
    @State private var advanced = false
    @State private var exporting = false
    @State private var forgetting = false
    @State private var connectionLog: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 30) {
                        sectionTab("STATUS", selected: !advanced) { advanced = false }
                        sectionTab("ADVANCED", selected: advanced) { advanced = true }
                        Spacer()
                    }
                    if advanced {
                        diagnostics
                        pairingHelp
                        if let connectionLog {
                            ShareLink(item: connectionLog) {
                                Label(L10n.text("SHARE CONNECTION LOG"), systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                            }.buttonStyle(WButton(filled: false)).accessibilityIdentifier("trackerShareLog")
                            Text(L10n.text("The log lists connection steps only. It has no heart rate or health values."))
                                .font(PulseFont.body(12)).foregroundStyle(PulseColor.muted)
                        }
                        Button(L10n.text("OPEN BLUETOOTH PERMISSIONS")) {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }.buttonStyle(WButton(filled: false))
                        if tracker.hasSavedTracker {
                            Button(L10n.text("FORGET TRACKER")) { forgetting = true }.buttonStyle(WButton(filled: false))
                        }
                    } else {
                        TrackerHeartRatePanel()
                        TrackerConnectionPanel()
                        TrackerSyncPanel()
                        Button { exporting = true } label: {
                            Label(L10n.text("EXPORT DATA"), systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }.buttonStyle(WButton(filled: false)).accessibilityIdentifier("trackerExportData")
                    }
                }.padding(ReferenceSize.pageInset).frame(maxWidth: 580).frame(maxWidth: .infinity)
            }.scrollIndicators(.hidden)
                .background(LinearGradient(colors: [PulseColor.top, PulseColor.background], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
                .navigationTitle(L10n.text("DEVICE SETTINGS")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.accessibilityLabel(L10n.text("Done"))
                } }
                .toolbarBackground(PulseColor.top, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
        }.font(PulseFont.body(15)).foregroundStyle(PulseColor.text).tint(.white).preferredColorScheme(.dark)
            .sheet(isPresented: $exporting) { MeasurementExportView() }
            .onChange(of: advanced) { _, shown in if shown { connectionLog = tracker.connectionLogFile() } }
            .confirmationDialog(L10n.text("Stop using this tracker?"), isPresented: $forgetting, titleVisibility: .visible) {
                Button(L10n.text("Forget tracker"), role: .destructive) { tracker.disconnect(); advanced = false }
            } message: { Text(L10n.text("The app will not reconnect to it. Your saved readings and scores stay on this iPhone.")) }
            .onDisappear { tracker.stop() }
    }

    private func sectionTab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Text(L10n.text(title)).font(PulseFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 1)
                Rectangle().fill(selected ? PulseColor.text : .clear).frame(height: 2)
            }.fixedSize(horizontal: true, vertical: false).frame(minHeight: 44)
        }.buttonStyle(.plain).foregroundStyle(selected ? PulseColor.text : PulseColor.muted)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var diagnostics: some View {
        PulseCard {
            Text(L10n.text("CONNECTION DETAILS")).font(PulseFont.label(11))
            detail("Tracker", tracker.strap.model?.rawValue)
            detail("Battery", tracker.strap.batteryPercent.map { $0.formatted(.number.precision(.fractionLength(0))) + "%" })
            detail("Heart rate", L10n.text(tracker.strap.isConnected ? "Connected" : tracker.isWaiting ? "Waiting for your tracker" : "Not connected"))
            detail("Stored data", L10n.text(tracker.strap.canSync ? "Ready to sync" : tracker.strap.isConnected ? "Not paired yet" : "Not connected"))
            detail("Newest record on the strap", tracker.strap.strapNewestRecord.map(shortDate))
            detail("Heart-rate readings saved", tracker.totals.heartRates.formatted())
            detail("First saved reading", tracker.totals.oldest.map(shortDate))
            detail("Latest saved reading", tracker.totals.newest.map(shortDate))
        }
    }

    private func detail(_ title: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(L10n.text(title)).font(PulseFont.body(14)).foregroundStyle(PulseColor.muted)
            Spacer(minLength: 12)
            Text(value ?? "—").font(PulseFont.body(14)).multilineTextAlignment(.trailing)
        }.accessibilityElement(children: .combine)
    }
    private func shortDate(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

    private var pairingHelp: some View {
        PulseCard {
            Text(L10n.text("IF YOUR TRACKER WILL NOT PAIR")).font(PulseFont.label(11))
            ForEach(Array([
                "Close the official WHOOP app. A strap talks to one app at a time.",
                "Open iPhone Settings › Bluetooth, tap the info button next to your WHOOP and choose Forget This Device.",
                "Tap the top of the strap until its lights flash blue.",
                "Come back here, search, and accept the pairing request."
            ].enumerated()), id: \.offset) { step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text((step.offset + 1).formatted()).font(PulseFont.number(15)).foregroundStyle(PulseColor.load)
                    Text(L10n.text(step.element)).font(PulseFont.body(14)).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(L10n.text("Data synced here is cleared from the strap, so the official app will not receive it."))
                .font(PulseFont.body(12)).foregroundStyle(PulseColor.muted)
        }
    }
}

/// A single, small pairing surface shared by first launch and device settings.
struct TrackerConnectionPanel: View {
    @EnvironmentObject private var tracker: DeviceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let name = tracker.connectedName {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.text("CONNECTED TO")).font(PulseFont.label(10)).foregroundStyle(PulseColor.mint).tracking(AppLanguage.isArabic ? 0 : 1)
                    Text(name).font(PulseFont.label(20))
                }.accessibilityIdentifier("trackerConnectedName")
            }
            TrackerBandArtwork().frame(height: tracker.connectedName == nil ? 220 : 200).accessibilityHidden(true)
            if tracker.connectedName != nil {
                connectionCheck
                if let trouble = tracker.trouble { TrackerTrouble(message: trouble) }
                if tracker.strap.problem?.needsPairingAgain == true {
                    Button(L10n.text("TRY PAIRING AGAIN")) { tracker.search() }.buttonStyle(WButton())
                }
            } else {
                Text(L10n.text(tracker.isWaiting ? "Your tracker will reconnect by itself when it is close to your iPhone." : "Wear your tracker and keep it near your iPhone."))
                    .font(PulseFont.body(16)).foregroundStyle(PulseColor.muted).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                if tracker.isScanning || tracker.isConnecting || tracker.isWaiting {
                    HStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text(L10n.text(tracker.isConnecting ? "Connecting to your tracker…" : tracker.isWaiting ? "Waiting for your tracker…" : "Searching for your tracker…"))
                    }.font(PulseFont.body(15)).frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("trackerSearchProgress")
                }
                if tracker.isScanning && !tracker.devices.isEmpty {
                    VStack(spacing: 10) {
                        ForEach(tracker.devices) { item in
                            Button { tracker.connect(item) } label: {
                                PulseCard {
                                    HStack(spacing: 12) {
                                        Image(systemName: "sensor.tag.radiowaves.forward").foregroundStyle(PulseColor.sleep)
                                        Text(item.name).font(PulseFont.body(17).weight(.semibold))
                                        Spacer()
                                        Image(systemName: "chevron.forward").font(.system(size: 13, weight: .semibold))
                                    }.frame(minHeight: 44)
                                }
                            }.buttonStyle(.plain).accessibilityLabel(L10n.text("Connect to \(item.name)"))
                        }
                    }
                }
                if tracker.isConnecting {
                    Button(L10n.text("CANCEL CONNECTION")) { tracker.cancelConnecting() }.buttonStyle(WButton(filled: false))
                } else {
                    Button(L10n.text(tracker.isScanning ? "STOP SEARCHING" : "SEARCH FOR MY TRACKER")) {
                        if tracker.isScanning { tracker.stop() } else { tracker.search() }
                    }.buttonStyle(WButton()).accessibilityIdentifier("setupSearchTracker")
                }
                if !tracker.isScanning, let trouble = tracker.trouble {
                    TrackerTrouble(message: trouble).accessibilityIdentifier("setupTrackerStatus")
                }
            }
        }
    }

    private var connectionCheck: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let evidence = TrackerConnectionEvidence(connected: tracker.connectedName != nil, connecting: tracker.isConnecting,
                                                     heartRate: tracker.heartRate, receivedAt: tracker.heartRateReceivedAt, now: timeline.date)
            let offBody = tracker.isOffBody
            PulseCard {
                HStack(spacing: 16) {
                    Image(systemName: evidence.state == .receiving ? "heart.fill" : "waveform.path.ecg")
                        .font(.system(size: 26)).foregroundStyle(evidence.state == .receiving ? PulseColor.load : PulseColor.muted)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.text(offBody ? "Tracker off body" : evidence.state == .receiving ? "RECEIVING DATA" : "WAITING FOR LIVE DATA"))
                            .font(PulseFont.label(11)).foregroundStyle(evidence.state == .receiving ? PulseColor.mint : PulseColor.muted)
                        if let bpm = evidence.liveHeartRate {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text(decimalText(bpm, places: 0)).font(PulseFont.number(40)).monospacedDigit().contentTransition(.numericText())
                                Text(L10n.text("BPM")).font(PulseFont.label(11)).foregroundStyle(PulseColor.muted)
                            }
                        } else {
                            Text(L10n.text(offBody ? "Put your strap back on to resume readings." : "Keep your tracker on your wrist.")).font(PulseFont.body(15))
                        }
                    }
                    Spacer(minLength: 0)
                    if evidence.state == .receiving { Image(systemName: "checkmark.circle.fill").foregroundStyle(PulseColor.mint) }
                    else if offBody { Image(systemName: "exclamationmark.circle").foregroundStyle(WColor.yellow) }
                    else { ProgressView().tint(.white) }
                }.frame(minHeight: 62).accessibilityElement(children: .combine).accessibilityIdentifier("trackerLiveCheck")
                if let battery = tracker.strap.batteryPercent {
                    HStack(spacing: 8) {
                        Image(systemName: tracker.strap.isCharging == true ? "battery.100percent.bolt" : battery < 20 ? "battery.25percent" : "battery.100percent")
                            .foregroundStyle(battery < 20 && tracker.strap.isCharging != true ? WColor.yellow : PulseColor.mint)
                        Text(L10n.text("Battery") + ": " + battery.formatted(.number.precision(.fractionLength(0))) + "%")
                        if tracker.strap.isCharging == true { Text(L10n.text("Charging")).foregroundStyle(PulseColor.muted) }
                    }.font(PulseFont.body(14)).accessibilityElement(children: .combine).accessibilityIdentifier("trackerBattery")
                }
            }
        }
    }
}

private struct TrackerTrouble: View {
    let message: String
    var body: some View {
        Label { Text(L10n.text(message)).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.circle").foregroundStyle(WColor.yellow) }
            .font(PulseFont.body(14)).foregroundStyle(PulseColor.muted).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What has been collected, and how far the first Recovery is.
struct TrackerSyncPanel: View {
    @EnvironmentObject private var tracker: DeviceModel
    var body: some View {
        PulseCard {
            HStack {
                Text(L10n.text("YOUR TRACKER DATA")).font(PulseFont.label(11)).tracking(AppLanguage.isArabic ? 0 : 1)
                Spacer()
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(PulseColor.sleep)
            }
            if tracker.totals.heartRates > 0 {
                HStack {
                    Text(L10n.text("Heart-rate readings saved")).font(PulseFont.body(15))
                    Spacer()
                    Text(tracker.totals.heartRates.formatted()).font(PulseFont.number(24)).lineLimit(1).minimumScaleFactor(0.6)
                }
            }
            if let synced = tracker.strap.lastSyncedAt {
                Text(L10n.text("Last sync") + ": " + synced.formatted(date: .abbreviated, time: .shortened))
                    .font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
            }
            if tracker.strap.isSyncing {
                HStack(spacing: 12) {
                    ProgressView().tint(PulseColor.sleep)
                    Text(L10n.text(tracker.strap.syncedChunks > 0 ? "Syncing stored readings… \(tracker.strap.syncedChunks) batches saved" : "Syncing stored readings…"))
                }.font(PulseFont.body(15)).frame(minHeight: 44).accessibilityElement(children: .combine).accessibilityIdentifier("trackerSyncProgress")
            } else if tracker.strap.canSync {
                Button(L10n.text("SYNC TRACKER")) { tracker.syncNow() }
                    .buttonStyle(WButton()).accessibilityIdentifier("trackerSync")
            } else {
                Text(L10n.text(tracker.connectedName == nil ? "Connect your tracker to sync its stored readings." : "Stored readings sync once your tracker is paired."))
                    .font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
            }
            if tracker.isScoring {
                Text(L10n.text("Working out your sleep, recovery and strain…")).font(PulseFont.body(13)).foregroundStyle(PulseColor.muted)
            }
            CalibrationProgress()
            Text(L10n.text("Your strap keeps recording while this app is closed. Open the app near it and the readings sync by themselves."))
                .font(PulseFont.body(12)).foregroundStyle(PulseColor.muted)
        }
    }
}

/// Recovery compares each night with your own baseline, which takes a few nights to form.
struct CalibrationProgress: View {
    @EnvironmentObject private var tracker: DeviceModel
    var body: some View {
        if tracker.isCalibrating {
            let nights = tracker.calibrationNights
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.text("Learning your baseline")).font(PulseFont.body(15))
                    Spacer()
                    Text(L10n.text("\(nights) of \(DeviceModel.nightsNeeded) nights")).font(PulseFont.label(12)).foregroundStyle(PulseColor.mint)
                }
                HStack(spacing: 5) {
                    ForEach(0..<DeviceModel.nightsNeeded, id: \.self) { index in
                        Capsule().fill(index < nights ? PulseColor.mint : .white.opacity(0.14)).frame(height: 5)
                    }
                }
                Text(L10n.text("Wear your tracker while you sleep. Your first Recovery appears after these nights."))
                    .font(PulseFont.body(12)).foregroundStyle(PulseColor.muted)
            }.accessibilityElement(children: .combine).accessibilityIdentifier("calibrationProgress")
        }
    }
}

/// Lightweight shared vector artwork.
struct TrackerBandArtwork: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                RoundedRectangle(cornerRadius: 78).stroke(Color(white: 0.06), lineWidth: 55).frame(width: 126, height: 230)
                RoundedRectangle(cornerRadius: 78).stroke(Color(white: 0.19), style: StrokeStyle(lineWidth: 49, dash: [1, 3])).frame(width: 126, height: 230)
                RoundedRectangle(cornerRadius: 22)
                    .fill(LinearGradient(colors: [Color(white: 0.32), Color(white: 0.12), Color(white: 0.05)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 153, height: 87)
                    .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.14), lineWidth: 1))
                    .overlay(WhoopWordmark().frame(width: 85, height: 17).opacity(0.55)).offset(y: -59)
            }.rotationEffect(.degrees(-24)).scaleEffect(min(geometry.size.width / 275, geometry.size.height / 310))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}


struct TrackerHeartRatePanel: View {
    @EnvironmentObject private var tracker: DeviceModel
    @State private var latest: HeartRateSample?
    @State private var recorded: [HeartRateSample] = []
    @State private var points: [TrackerChartPoint] = []

    var body: some View {
        PulseCard {
            HStack {
                Text(L10n.text("HEART RATE")).font(PulseFont.label(12))
                Spacer()
                Text(L10n.text("LAST 24 HOURS")).font(PulseFont.label(10)).foregroundStyle(PulseColor.muted)
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let evidence = TrackerConnectionEvidence(connected: tracker.connectedName != nil,
                    connecting: tracker.isConnecting, heartRate: tracker.heartRate,
                    receivedAt: tracker.heartRateReceivedAt, now: context.date)
                if let bpm = evidence.liveHeartRate, !tracker.isOffBody {
                    HStack(alignment: .firstTextBaseline) {
                        Text(decimalText(bpm, places: 0)).font(PulseFont.number(38)).monospacedDigit()
                        Text(L10n.text("BPM")).font(PulseFont.label(11))
                        Spacer()
                        Text(L10n.text("LIVE")).font(PulseFont.label(10)).foregroundStyle(PulseColor.mint)
                    }
                } else {
                    Text(L10n.text(tracker.isOffBody ? "Tracker off body" : tracker.connectedName == nil ? "Tracker disconnected" : "Waiting for a fresh reading"))
                        .font(PulseFont.body(14)).foregroundStyle(PulseColor.muted)
                }
            }
            if points.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "waveform.path.ecg").font(.system(size: 30)).foregroundStyle(PulseColor.load)
                    Text(L10n.text("No tracker readings received in the last 24 hours."))
                        .font(PulseFont.body(14)).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, minHeight: 130).accessibilityIdentifier("trackerChartEmpty")
            } else {
                Chart(points) { point in
                    LineMark(x: .value("Time", point.timestamp), y: .value("BPM", point.bpm),
                             series: .value("Recorded interval", point.segment))
                        .foregroundStyle(PulseColor.load).lineStyle(StrokeStyle(lineWidth: 2))
                    PointMark(x: .value("Time", point.timestamp), y: .value("BPM", point.bpm))
                        .foregroundStyle(PulseColor.load).symbolSize(8)
                }
                .chartYScale(domain: max(0, (points.map(\.bpm).min() ?? 40) - 10)...((points.map(\.bpm).max() ?? 100) + 10))
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) { _ in AxisValueLabel(format: localTimeFormat(.dateTime.hour().minute())) } }
                .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
                .frame(height: 160).accessibilityLabel(L10n.text("Recorded tracker heart rate over the last 24 hours"))
                .accessibilityIdentifier("trackerHeartRateChart")
            }
        }.accessibilityIdentifier("trackerHeartRatePanel")
            .onAppear {
                if let bpm = tracker.heartRate, let timestamp = tracker.heartRateReceivedAt {
                    latest = HeartRateSample(timestamp: timestamp, bpm: bpm, trackerRecorded: true)
                }
                refresh()
            }
            .onReceive(tracker.heartRateSamples) { latest = $0; refresh() }
            // Reloads whenever more readings were saved.
            .task(id: tracker.totals) { recorded = await tracker.recentHeartRates(); refresh() }
    }
    private func refresh() { points = TrackerChartData.points(samples: recorded, live: latest, now: Date()) }
}
