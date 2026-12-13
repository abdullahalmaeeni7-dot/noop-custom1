import Foundation
import Combine
import UIKit
@preconcurrency import CoreBluetooth
import WHOOPCore

struct NearbyDevice: Identifiable {
    let id: UUID
    let name: String
    let rssi: Int
}

/// Main-queue Bluetooth client. Typed Hello/HR and user-initiated history reads.
/// A complete batch is durably archived before its receipt is acknowledged.
@MainActor
final class DeviceModel: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    @Published private(set) var devices: [NearbyDevice] = []
    @Published private(set) var status = "Find a nearby sensor to see live heart rate."
    let heartRateSamples = PassthroughSubject<HeartRateSample, Never>()
    @Published private(set) var wearState: TrackerWearState = .unknown
    @Published private(set) var heartRate: Double?
    @Published private(set) var heartRateReceivedAt: Date?
    @Published private(set) var isScanning = false
    @Published private(set) var connectedName: String?
    @Published private(set) var validFrames = 0
    @Published private(set) var historicalFrames = 0
    @Published private(set) var lastHistoryRecord: WhoopHistoryRecord?
    @Published private(set) var canStartCustomStream = false
    @Published private(set) var startingCustomStream = false
    @Published private(set) var canDownloadHistory = false
    @Published private(set) var isDownloadingHistory = false
    @Published private(set) var historyStatus = "Download stored records from your tracker."
    @Published private(set) var savedDeviceHistory = DeviceHistoryArchiveSummary()
    @Published private(set) var historyPreviewError: String?
    @Published private(set) var historyExportURL: URL?
    @Published private(set) var isExportingHistory = false
    private var lastHistoryAttempt: (device: UUID, date: Date)?
    var automaticHistoryEnabled: Bool {
        guard let id = active?.identifier else { return false }
        return UserDefaults.standard.object(forKey: "whoop.tracker.autoHistory." + id.uuidString) as? Bool ?? true
    }

    func setAutomaticHistory(_ enabled: Bool) {
        guard let id = active?.identifier else { return }
        objectWillChange.send()
        UserDefaults.standard.set(enabled, forKey: "whoop.tracker.autoHistory." + id.uuidString)
        if enabled { syncStoredReadingsIfDue() }
    }

    func syncStoredReadingsIfDue() {
        guard canDownloadHistory, let id = active?.identifier, automaticHistoryEnabled,
              let store = historyAppStore, !store.isLoadingSavedData, !store.isImporting, !store.isExampleMode else { return }
        if let lastHistoryAttempt, lastHistoryAttempt.device == id,
           Date().timeIntervalSince(lastHistoryAttempt.date) < 1800 { return }
        downloadDeviceHistory()
    }

    private var historyTransfer: WhoopHistoryTransfer?
    private weak var historyAppStore: AppStore?
    private var historyStoreGeneration: UUID?
    private var historyOperation = UUID()
    private var historyTimeout = UUID()
    private var lastHistoryActivity = Date()
    private var receivedFrameTotal = 0
    private var receivedHistoryTotal = 0
    private var lastStatsPublished = Date.distantPast
    private var latestHistoryRecord: WhoopHistoryRecord?
    private let historyArchive = DeviceHistoryArchiveStore(directory: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("whoop-device-history", isDirectory: true))
    private var customSession: WhoopLiveSession?
    private var customCommandCharacteristic: CBCharacteristic?
    private var requiredNotifications: Set<CBUUID> = []
    private var readyNotifications: Set<CBUUID> = []
    private var requestTimeoutToken = UUID()
    private var heartRateToken = UUID()
    private var restoredPeripheralNeedsDiscovery = false
    /// Last time a live heart-rate reading or stream restart happened on this connection.
    private var lastLiveHeartRateAt: Date?
    private var lastStreamRestartAt = Date.distantPast
    private var customDecoders: [CBUUID: WhoopFrameDecoder] = [:]
    private lazy var central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: "local.whoop.tracker.central"])
    private var discovered: [UUID: CBPeripheral] = [:]
    private var active: CBPeripheral?
    var isConnecting: Bool { active != nil && connectedName == nil }
    private var broadScan = false
    /// Automatic stream requests made on the current connection. A request that times
    /// out or fails in transport is retried; an explicit device refusal is not.
    private var automaticStreamAttempts = 0
    private static let maximumAutomaticStreamAttempts = 3
    /// Keeps the app running briefly while a reconnected strap restarts its stream.
    /// Without it, iOS can suspend the app before the request timeout or retry runs.
    private var streamBackgroundTask = UIBackgroundTaskIdentifier.invalid
    private var reconnectDelay = 2.0
    private var waitingForSavedDevice = false
    private var pendingScan = false
    private var pendingReconnectID: UUID?
    private var scanToken = UUID()
    private var connectionToken = UUID()
    private let heartService = CBUUID(string: "180D")
    private let heartMeasurement = CBUUID(string: "2A37")
    private var scanServices: [CBUUID] {
        [heartService,
         CBUUID(string: "61080001-8D6D-82B8-614A-1C8CB0F8DCC6"),
         CBUUID(string: "FD4B0001-CCE1-4033-93CE-002D5875F58A")]
    }

    /// Only restores a sensor this app previously connected to; never scans automatically.
    func reconnectSavedDevice() {
        guard active == nil, !pendingScan,
              let saved = UserDefaults.standard.string(forKey: "whoop.tracker.identifier"),
              let identifier = UUID(uuidString: saved) else { return }
        pendingReconnectID = identifier
        if central.state == .poweredOn { reconnectPendingDevice() }
    }
    private func reconnectPendingDevice() {
        guard let identifier = pendingReconnectID else { return }
        pendingReconnectID = nil
        guard let peripheral = central.retrievePeripherals(withIdentifiers: [identifier]).first else {
            status = "Search again to reconnect your tracker."; return
        }
        discovered[identifier] = peripheral
        beginConnection(peripheral, name: peripheral.name ?? "Your tracker", automatic: true)
    }

    func scan() {
        guard !isConnecting else { return }
        reconnectDelay = 2
        connectionToken = UUID()
        pendingReconnectID = nil
        pendingScan = true
        switch central.state {
        case .poweredOn: startScan()
        case .poweredOff: status = "Turn on Bluetooth to find your device."
        case .unauthorized: status = "Allow Bluetooth access in Settings to find your device."
        case .unsupported: pendingScan = false; status = "Bluetooth sensors aren’t supported on this device."
        default: status = "Preparing Bluetooth…"
        }
    }
    func stop() {
        // Do not initialize CoreBluetooth (or prompt for access) just to leave a screen.
        guard pendingScan || isScanning else { return }
        pendingScan = false
        scanToken = UUID()
        central.stopScan()
        isScanning = false
        if active == nil { status = devices.isEmpty ? "No sensors found. Keep your sensor nearby and try again." : "Choose a sensor below." }
    }
    private func startScan() {
        devices = []
        discovered = [:]
        isScanning = true
        status = "Looking for nearby sensors…"
        let token = UUID(); scanToken = token
        broadScan = false
        central.scanForPeripherals(withServices: scanServices, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        // Some straps advertise their name without advertising the heart-rate service.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.scanToken == token, self.isScanning, self.central.state == .poweredOn else { return }
            self.central.stopScan(); self.broadScan = true
            self.central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.scanToken == token else { return }
            self.stop()
        }
    }
    func connect(_ device: NearbyDevice) {
        guard central.state == .poweredOn, let peripheral = discovered[device.id] else {
            status = "Scan again to find this sensor."; return
        }
        beginConnection(peripheral, name: device.name, automatic: false)
    }

    private func beginConnection(_ peripheral: CBPeripheral, name: String, automatic: Bool) {
        stop()
        waitingForSavedDevice = automatic
        if let previous = active, previous.identifier != peripheral.identifier { central.cancelPeripheralConnection(previous) }
        active = peripheral
        heartRate = nil; heartRateReceivedAt = nil; connectedName = nil; validFrames = 0; historicalFrames = 0; lastHistoryRecord = nil; resetCustomState()
        peripheral.delegate = self
        status = automatic ? "Waiting for your saved tracker to come back in range…" : "Connecting to \(name)…"
        let token = UUID(); connectionToken = token
        central.connect(peripheral)
        // CoreBluetooth holds this request while a saved strap is out of range,
        // including while iOS suspends the app. Only a first-time pairing times out.
        guard !automatic else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.connectionToken == token, self.connectedName == nil, self.active != nil else { return }
            self.cancelConnection(forgetSaved: false)
            self.status = "Connection timed out. Keep the sensor nearby and try again."
        }
    }
    func disconnect() { cancelConnection(forgetSaved: true) }

    private func cancelConnection(forgetSaved: Bool) {
        if forgetSaved, let active, UserDefaults.standard.string(forKey: "whoop.tracker.identifier") == active.identifier.uuidString {
            UserDefaults.standard.removeObject(forKey: "whoop.tracker.identifier")
        }
        waitingForSavedDevice = false
        pendingReconnectID = nil
        connectionToken = UUID()
        if let active { central.cancelPeripheralConnection(active) }
        active = nil; connectedName = nil; heartRate = nil; heartRateReceivedAt = nil; resetCustomState()
        status = "Disconnected."
    }

    func centralManager(_ central: CBCentralManager, willRestoreState state: [String: Any]) {
        guard let peripherals = state[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let saved = UserDefaults.standard.string(forKey: "whoop.tracker.identifier"),
              let peripheral = peripherals.first(where: { $0.identifier.uuidString == saved }) else { return }
        resetWearState()
        discovered[peripheral.identifier] = peripheral; active = peripheral
        pendingReconnectID = nil
        waitingForSavedDevice = true
        peripheral.delegate = self
        if peripheral.state == .connected {
            connectedName = peripheral.name ?? "Sensor"
            // iOS restores state before Bluetooth reports powered on. A GATT request
            // made now is dropped, so discovery waits for the powered-on callback.
            if central.state == .poweredOn { peripheral.discoverServices(scanServices) }
            else { restoredPeripheralNeedsDiscovery = true }
            status = "Restored tracker connection. Waiting for fresh heart rate…"
        } else if peripheral.state == .connecting { status = "Restoring tracker connection…" }
        else { active = nil; reconnectSavedDevice() }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .resetting, .poweredOff, .unauthorized, .unsupported:
            // CoreBluetooth invalidates peripheral objects when the radio resets.
            // Drop the old handle so the next powered-on event can restore it.
            connectionToken = UUID()
            scanToken = UUID()
            isScanning = false
            connectedName = nil
            active = nil
            restoredPeripheralNeedsDiscovery = false
            discovered.removeAll()
            resetCustomState()
        default: break
        }
        switch central.state {
        case .poweredOn:
            if restoredPeripheralNeedsDiscovery, let active, active.state == .connected {
                restoredPeripheralNeedsDiscovery = false
                active.discoverServices(scanServices)
            } else if pendingScan { startScan() }
            else if active == nil { reconnectSavedDevice() }
        case .poweredOff:
            status = "Bluetooth is off. Turn it on to connect a sensor."
        case .unauthorized:
            status = "Bluetooth access is off. Allow access in Settings."
        case .unsupported:
            isScanning = false; pendingScan = false; status = "Bluetooth sensors aren’t supported on this device."
        case .resetting: status = "Bluetooth is restarting. Please try again."
        case .unknown: status = "Preparing Bluetooth…"
        @unknown default: status = "Bluetooth is unavailable."
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard isScanning, (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue != false else { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "Heart-rate sensor"
        if broadScan {
            let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []) + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
            let wearableName = ["whoop", "polar", "garmin", "wahoo", "suunto", "coros", "myzone", "heart", "hrm", "fitbit"].contains { name.localizedCaseInsensitiveContains($0) }
            guard wearableName || services.contains(where: { scanServices.contains($0) }) else { return }
        }
        discovered[peripheral.identifier] = peripheral
        devices.removeAll { $0.id == peripheral.identifier }
        devices.append(NearbyDevice(id: peripheral.identifier, name: name, rssi: RSSI.intValue))
        devices.sort { $0.rssi > $1.rssi }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard active?.identifier == peripheral.identifier else { return }
        connectionToken = UUID()
        reconnectDelay = 2
        waitingForSavedDevice = true
        connectedName = peripheral.name ?? "Sensor"
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: "whoop.tracker.identifier")
        status = "Connected. Checking for heart-rate broadcast…"
        peripheral.discoverServices(scanServices)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard active?.identifier == peripheral.identifier else { return }
        connectionToken = UUID(); active = nil; connectedName = nil; heartRate = nil; heartRateReceivedAt = nil; resetCustomState()
        status = "Couldn’t connect. \(error?.localizedDescription ?? "Keep the sensor nearby and try again.")"
        if waitingForSavedDevice { queueSavedReconnect(peripheral) }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard active?.identifier == peripheral.identifier else { return }
        active = nil; connectedName = nil; heartRate = nil; heartRateReceivedAt = nil; resetCustomState()
        status = error == nil ? "Disconnected." : "Connection lost. Scan again to reconnect."
        queueSavedReconnect(peripheral)
    }

    private func queueSavedReconnect(_ peripheral: CBPeripheral) {
        guard central.state == .poweredOn,
              UserDefaults.standard.string(forKey: "whoop.tracker.identifier") == peripheral.identifier.uuidString else { return }
        let token = UUID()
        connectionToken = token
        let delay = reconnectDelay
        reconnectDelay = min(60, delay * 2)
        status = "Waiting for your saved tracker to come back in range…"
        // Submit the first system-managed reconnect immediately, while the
        // disconnect callback still has background execution time. iOS does not
        // run timers while the app is suspended, so a delayed retry would wait
        // until the app is reopened. In the background, resubmit at once: the
        // system holds a pending connection without a timeout.
        if delay == 2 || UIApplication.shared.applicationState != .active { reconnectSavedDevice(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.connectionToken == token, !self.isScanning, !self.pendingScan else { return }
            self.reconnectSavedDevice()
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard active?.identifier == peripheral.identifier else { return }
        if let error { status = "Couldn’t read sensor services: \(error.localizedDescription)"; return }
        var found = false
        for service in peripheral.services ?? [] {
            if service.uuid == heartService {
                peripheral.discoverCharacteristics([heartMeasurement], for: service); found = true
            } else if let family = customFamily(service.uuid) {
                let ids = [2, 3, 4, 5].map { customCharacteristic($0, family: family) }
                peripheral.discoverCharacteristics(ids, for: service); found = true
            }
        }
        if !found { status = "Connected. No supported heart-rate service is available." }
    }
    private func customFamily(_ service: CBUUID) -> String? {
        if service == CBUUID(string: "61080001-8D6D-82B8-614A-1C8CB0F8DCC6") { return "6108" }
        if service == CBUUID(string: "FD4B0001-CCE1-4033-93CE-002D5875F58A") { return "FD4B" }
        return nil
    }
    private func customCharacteristic(_ number: Int, family: String) -> CBUUID {
        let suffix = family == "6108" ? "8D6D-82B8-614A-1C8CB0F8DCC6" : "CCE1-4033-93CE-002D5875F58A"
        return CBUUID(string: String(format: "%@%04X-%@", family, number, suffix))
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard active?.identifier == peripheral.identifier else { return }
        if let error { status = "Couldn’t read heart rate: \(error.localizedDescription)"; return }
        if let family = customFamily(service.uuid) {
            let generation: WhoopGeneration = family == "6108" ? .gen4 : .maverick
            if let current = customSession, current.generation != generation { return }
            if customSession == nil { customSession = WhoopLiveSession(generation: generation) }
            customCommandCharacteristic = service.characteristics?.first {
                $0.uuid == customCharacteristic(2, family: family) &&
                ($0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse))
            }
            requiredNotifications = Set([3, 4, 5].map { customCharacteristic($0, family: family) })
            var listening = 0
            for item in service.characteristics ?? [] {
                if [3, 4, 5].map({ customCharacteristic($0, family: family) }).contains(item.uuid),
                   item.properties.contains(.notify) || item.properties.contains(.indicate) {
                    // GOOSE's framing constants are independently proven equal to MAVERICK;
                    // this selects a wire layout, not an inferred device model identity.
                    customDecoders[item.uuid] = WhoopFrameDecoder(generation: family == "6108" ? .gen4 : .maverick)
                    if item.isNotifying {
                        readyNotifications.insert(item.uuid)
                    } else {
                        readyNotifications.remove(item.uuid)
                        peripheral.setNotifyValue(true, for: item)
                    }
                    listening += 1
                }
            }
            status = listening > 0 ? "Listening for WHOOP device data…" : "Connected, but device notifications are unavailable."
            startStreamIfReady()
            return
        }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == heartMeasurement }) else {
            status = "No heart-rate broadcast found on this sensor."; return
        }
        if characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
            peripheral.setNotifyValue(true, for: characteristic)
        } else if characteristic.properties.contains(.read) {
            peripheral.readValue(for: characteristic)
        } else { status = "This sensor isn’t sharing heart rate." }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard active?.identifier == peripheral.identifier else { return }
        if customDecoders[characteristic.uuid] != nil {
            if error == nil && characteristic.isNotifying { readyNotifications.insert(characteristic.uuid) }
            else {
                readyNotifications.remove(characteristic.uuid)
                if customSession?.isWaiting == true {
                    customSession?.transportFailed(); requestTimeoutToken = UUID()
                }
            }
            status = error == nil ? "Listening for WHOOP device data…" : "Device sharing couldn’t start: \(error!.localizedDescription)"
            startStreamIfReady()
            return
        }
        guard characteristic.uuid == heartMeasurement else { return }
        if let error { status = "Heart-rate sharing couldn’t start: \(error.localizedDescription)" }
        else { status = characteristic.isNotifying ? "Waiting for live heart rate…" : "Heart-rate broadcast stopped." }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard active?.identifier == peripheral.identifier else { return }
        if var decoder = customDecoders[characteristic.uuid] {
            guard error == nil, let data = characteristic.value else { return }
            let frames = decoder.append(data)
            customDecoders[characteristic.uuid] = decoder
            receivedFrameTotal += frames.count
            let isEventCharacteristic = characteristic.uuid == customCharacteristic(4, family: "6108") ||
                characteristic.uuid == customCharacteristic(4, family: "FD4B")
            for frame in frames {
                if let history = WhoopHistoryRecord(frame: frame) {
                    receivedHistoryTotal += 1; latestHistoryRecord = history
                }
                handleHistoryFrame(frame)
                handleCustomFrame(frame)
                if let wear = frame.reportedWearState(isEventCharacteristic: isEventCharacteristic) {
                    applyWearState(wear)
                }
                if let bpm = frame.realtimeHeartRate, wearState != .offBody {
                    publishHeartRate(bpm)
                    status = "Receiving WHOOP live heart rate."
                }
            }
            restartStalledStreamIfNeeded()
            if Date().timeIntervalSince(lastStatsPublished) >= 0.5 {
                validFrames = receivedFrameTotal; historicalFrames = receivedHistoryTotal; lastHistoryRecord = latestHistoryRecord; lastStatsPublished = Date()
            }
            return
        }
        guard characteristic.uuid == heartMeasurement else { return }
        if let error { status = "Couldn’t read heart rate: \(error.localizedDescription)"; return }
        guard let data = characteristic.value, let reading = HeartRateMeasurement.parse(data) else {
            status = "Waiting for a valid heart-rate reading…"; return
        }
        applyWearState(reading.wearState)
        guard wearState != .offBody, let bpm = reading.bpm else { return }
        publishHeartRate(bpm)
        status = "Heart rate received."
    }

    private func applyWearState(_ reported: TrackerWearState) {
        // Unsupported contact flags and HR-only frames cannot override an explicit report.
        guard reported != .unknown, wearState != reported else { return }
        wearState = reported
        if reported == .offBody {
            invalidateLiveHeartRate()
            status = "Tracker off body"
        } else {
            status = "Tracker on body"
        }
    }

    private func invalidateLiveHeartRate() {
        heartRateToken = UUID()
        heartRate = nil
        heartRateReceivedAt = nil
    }

    private func resetWearState() {
        if wearState != .unknown { wearState = .unknown }
        invalidateLiveHeartRate()
    }

    private func publishHeartRate(_ bpm: Double) {
        let received = Date()
        lastLiveHeartRateAt = received
        heartRate = bpm
        heartRateReceivedAt = received
        heartRateSamples.send(HeartRateSample(timestamp: received, bpm: bpm, trackerContactReading: wearState == .onBody ? true : nil, trackerRecorded: true))
        let token = UUID(); heartRateToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.heartRateToken == token, self.active != nil else { return }
            self.heartRate = nil; self.heartRateReceivedAt = nil
            self.status = "No recent heart-rate signal. Check your sensor connection."
        }
    }

    /// A successful matching Hello acknowledgement must precede enabling HR.
    func startCustomStream() {
        guard canStartCustomStream, var session = customSession else { return }
        do {
            let bytes = try session.begin()
            customSession = session
            beginStreamBackgroundTime()
            updateCustomAvailability()
            status = "Requesting a device connection check…"
            if writeCustom(bytes) { scheduleRequestTimeout() }
        } catch { status = "A device request is already in progress." }
    }
    private func writeCustom(_ bytes: Data) -> Bool {
        guard let peripheral = active, let characteristic = customCommandCharacteristic else {
            customSession?.transportFailed(); updateCustomAvailability(); return false
        }
        let type: CBCharacteristicWriteType
        if characteristic.properties.contains(.write) { type = .withResponse }
        else if characteristic.properties.contains(.writeWithoutResponse), peripheral.canSendWriteWithoutResponse { type = .withoutResponse }
        else {
            customSession?.transportFailed(); updateCustomAvailability()
            status = "The device isn’t ready for this request. Try again shortly."; return false
        }
        peripheral.writeValue(bytes, for: characteristic, type: type)
        return true
    }
    private func handleCustomFrame(_ frame: WhoopFrame) {
        guard var session = customSession, session.isWaiting else { return }
        let previous = session.state
        do {
            let next = try session.receive(frame)
            customSession = session
            updateCustomAvailability()
            if let next {
                status = "Device check accepted. Requesting live heart rate…"
                if writeCustom(next) { scheduleRequestTimeout() }
            } else if session.state != previous {
                requestTimeoutToken = UUID()
                switch session.state {
                case .streaming:
                    lastLiveHeartRateAt = Date()
                    status = "The device accepted live heart rate. Waiting for readings…"
                    syncStoredReadingsIfDue()
                case .failed(.unsupported): status = "This device doesn’t support the request. Try heart-rate broadcasting instead."
                case .failed: status = "The device declined the request. No further initialization commands were sent."
                default: break
                }
            }
        } catch {
            customSession?.transportFailed(); updateCustomAvailability()
            status = "The live heart-rate request couldn’t be prepared."
        }
    }
    private func scheduleRequestTimeout() {
        let token = UUID(); requestTimeoutToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.requestTimeoutToken == token, self.customSession?.isWaiting == true else { return }
            self.customSession?.expire(); self.updateCustomAvailability()
            self.status = "The device did not confirm the request. Try reconnecting or heart-rate broadcasting."
            self.startStreamIfReady()
        }
    }
    /// The strap can stay connected and keep sending other packets after its live
    /// heart-rate stream stops. Ask again, at most every five minutes, while worn.
    private func restartStalledStreamIfNeeded() {
        guard let session = customSession, session.state == .streaming, wearState != .offBody,
              !isDownloadingHistory, let last = lastLiveHeartRateAt else { return }
        let now = Date()
        guard now.timeIntervalSince(last) >= 90, now.timeIntervalSince(lastStreamRestartAt) >= 300 else { return }
        lastStreamRestartAt = now
        customSession = WhoopLiveSession(generation: session.generation)
        automaticStreamAttempts = 0
        status = "Live heart rate stopped. Asking the tracker to resume…"
        startStreamIfReady()
    }
    private func startStreamIfReady() {
        updateCustomAvailability()
        guard canStartCustomStream, automaticStreamAttempts < Self.maximumAutomaticStreamAttempts else { return }
        if case .failed(let failure) = customSession?.state, failure == .rejected || failure == .unsupported { return }
        automaticStreamAttempts += 1
        if automaticStreamAttempts > 1 { status = "Retrying the live heart-rate request…" }
        startCustomStream()
    }
    private func updateCustomAvailability() {
        canDownloadHistory = !isDownloadingHistory && historyAppStore != nil && customSession?.state == .streaming &&
            customCommandCharacteristic?.properties.contains(.write) == true && requiredNotifications.isSubset(of: readyNotifications)
        startingCustomStream = customSession?.isWaiting ?? false
        if !startingCustomStream { endStreamBackgroundTime() }
        canStartCustomStream = connectedName != nil && customCommandCharacteristic != nil &&
            requiredNotifications.count == 3 && requiredNotifications.isSubset(of: readyNotifications) &&
            (customSession?.canBegin ?? false)
    }
    private func resetCustomState() {
        resetWearState()
        historyOperation = UUID(); historyTimeout = UUID()
        receivedFrameTotal = 0; receivedHistoryTotal = 0; latestHistoryRecord = nil; lastStatsPublished = .distantPast
        if isDownloadingHistory { historyStatus = "History download interrupted. Saved batches remain available; unsaved batches were not acknowledged." }
        isDownloadingHistory = false; canDownloadHistory = false; historyTransfer = nil
        customDecoders = [:]; customSession = nil; customCommandCharacteristic = nil; heartRateToken = UUID()
        requiredNotifications = []; readyNotifications = []; requestTimeoutToken = UUID()
        automaticStreamAttempts = 0
        lastLiveHeartRateAt = nil
        startingCustomStream = false; canStartCustomStream = false
        endStreamBackgroundTime()
    }

    private func beginStreamBackgroundTime() {
        guard streamBackgroundTask == .invalid else { return }
        streamBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Restart tracker heart rate") { [weak self] in
            self?.endStreamBackgroundTime()
        }
    }

    private func endStreamBackgroundTime() {
        guard streamBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(streamBackgroundTask)
        streamBackgroundTask = .invalid
    }
    private var restoredArchiveGeneration: UUID?

    func restoreArchivedMeasurements() async {
        guard let store = historyAppStore, !store.isLoadingSavedData, !store.isImporting, !store.isExampleMode,
              restoredArchiveGeneration != store.trackerDataGeneration else { return }
        let generation = store.trackerDataGeneration
        restoredArchiveGeneration = generation
        do {
            let days = try await historyArchive.savedMeasurements()
            guard store.trackerDataGeneration == generation, !store.isImporting else {
                restoredArchiveGeneration = nil
                return
            }
            if !days.isEmpty { try store.mergeMeasurements(days, selectToday: false) }
        } catch {
            restoredArchiveGeneration = nil
            historyPreviewError = error.localizedDescription
        }
    }

    func bindHistory(to store: AppStore) {
        historyAppStore = store; updateCustomAvailability(); refreshHistorySummary()
    }
    func refreshHistorySummary() {
        Task {
            do { savedDeviceHistory = try await historyArchive.summary() }
            catch { historyStatus = error.localizedDescription }
        }
    }
    func downloadDeviceHistory() {
        guard canDownloadHistory, let id = active?.identifier, let generation = customSession?.generation else { return }
        lastHistoryAttempt = (id, Date())
        historyOperation = UUID(); historyExportURL = nil; historyPreviewError = nil
        historyStoreGeneration = historyAppStore?.trackerDataGeneration
        var transfer = WhoopHistoryTransfer(generation: generation)
        do {
            let request = try transfer.begin(); historyTransfer = transfer
            isDownloadingHistory = true; updateCustomAvailability()
            historyStatus = "Requesting stored tracker records…"
            try writeHistoryRequest(request); scheduleHistoryTimeout()
        } catch { failHistory(error) }
    }
    func stopHistoryDownload() {
        // Disconnect halts the transfer without confirming any unsaved batch.
        disconnect(); historyStatus = "History download stopped. Saved batches are kept."
    }
    private func writeHistoryRequest(_ data: Data) throws {
        guard let active, let characteristic = customCommandCharacteristic,
              characteristic.properties.contains(.write), active.state == .connected else { throw WhoopHistoryTransferError.notReady }
        active.writeValue(data, for: characteristic, type: .withResponse)
    }
    private func handleHistoryFrame(_ frame: WhoopFrame) {
        guard isDownloadingHistory, var transfer = historyTransfer else { return }
        do {
            let batch = try transfer.receive(frame); historyTransfer = transfer
            if transfer.state == .completed {
                isDownloadingHistory = false; historyTimeout = UUID(); updateCustomAvailability()
                historyStatus = historyPreviewError == nil ? "Tracker history download complete. Raw records are saved on this iPhone." : "Raw tracker history is saved. The chart preview needs attention."
            } else if let batch, let identifier = active?.identifier {
                historyStatus = "Saving a complete tracker batch before acknowledgement…"
                let operation = historyOperation
                Task {
                    do {
                        let saved = try await historyArchive.save(batch, deviceIdentifier: identifier)
                        self.savedDeviceHistory = saved.summary
                        guard self.historyOperation == operation, self.active?.identifier == identifier,
                              self.isDownloadingHistory, var pending = self.historyTransfer,
                              let store = self.historyAppStore else { return }
                        guard store.trackerDataGeneration == self.historyStoreGeneration else {
                            self.failHistory(WhoopHistoryTransferError.notReady); return
                        }
                        do { try store.mergeMeasurements(saved.days, selectToday: false) }
                        catch { self.historyPreviewError = error.localizedDescription }
                        // The complete lossless raw batch is durable even if the bounded
                        // dashboard preview cannot be indexed. Never lose the raw transfer.

                        let acknowledgement = try pending.confirmDurablySaved(saved.receipt)
                        self.historyTransfer = pending
                        try self.writeHistoryRequest(acknowledgement)
                        self.historyStatus = "Batch saved. Waiting for the next tracker batch…"
                        self.scheduleHistoryTimeout()
                    } catch {
                        guard self.historyOperation == operation else { return }
                        self.failHistory(error)
                    }
                }
            } else if transfer.state == .receiving && (WhoopHistoryTransfer.isHistoryPacket(frame.packetTypeCode) || frame.packetType == .metadata) {
                lastHistoryActivity = Date()
            }
        } catch { failHistory(error) }
    }
    private func scheduleHistoryTimeout() {
        let token = UUID(); historyTimeout = token; lastHistoryActivity = Date()
        monitorHistory(token)
    }
    private func monitorHistory(_ token: UUID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.historyTimeout == token, self.isDownloadingHistory else { return }
            if self.historyTransfer?.state == .receiving && Date().timeIntervalSince(self.lastHistoryActivity) >= 30 {
                self.failHistory(WhoopHistoryTransferError.expired)
            } else { self.monitorHistory(token) }
        }
    }
    private func failHistory(_ error: Error) {
        historyTransfer?.fail(); isDownloadingHistory = false; historyTimeout = UUID()
        historyStatus = error.localizedDescription; updateCustomAvailability()
    }
    func exportDeviceHistory() {
        guard !isExportingHistory else { return }
        isExportingHistory = true; historyExportURL = nil
        Task {
            defer { isExportingHistory = false }
            do {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("WHOOP-device-history-" + UUID().uuidString + ".zip")
                historyExportURL = try await historyArchive.export(to: url)
            } catch { historyStatus = error.localizedDescription }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard active?.identifier == peripheral.identifier,
              characteristic.uuid == customCommandCharacteristic?.uuid, let error else { return }
        if isDownloadingHistory { failHistory(error) }
        requestTimeoutToken = UUID(); customSession?.transportFailed(); updateCustomAvailability()
        status = "The device request could not be written: \(error.localizedDescription)"
    }

}
