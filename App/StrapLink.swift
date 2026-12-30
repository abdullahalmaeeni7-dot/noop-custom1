import Foundation
@preconcurrency import CoreBluetooth
import WHOOPTracker

struct NearbyDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
}

/// The Bluetooth half of the strap connection: finding, connecting, restoring and reconnecting.
/// It follows NOOP's `BLEManager` (PolyForm Noncommercial 1.0.0, Copyright 2026 NoopApp) and hands
/// every byte to `StrapSession`, which decides what to say to the strap.
@MainActor
final class StrapLink: NSObject, StrapTransport, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    enum Phase: Equatable {
        case idle, searching, connecting, connected
        /// A saved strap is out of reach. iOS holds the request and connects when it returns.
        case waiting
    }
    enum Notice: Equatable {
        case bluetoothOff, notAllowed, unsupported, preparing, notFound, slowConnection, notAStrap

        var message: String {
            switch self {
            case .bluetoothOff: return "Bluetooth is off. Turn it on to connect your tracker."
            case .notAllowed: return "Bluetooth access is off. Allow it for this app in iPhone Settings."
            case .unsupported: return "This device does not support Bluetooth sensors."
            case .preparing: return "Preparing Bluetooth…"
            case .notFound: return "No tracker found. Close the official WHOOP app, keep the strap next to your iPhone, then tap the top of the strap until its lights flash blue and search again."
            case .slowConnection: return "Still trying to connect. Keep the strap next to your iPhone and close the official WHOOP app."
            case .notAStrap: return "Connected, but this device has no WHOOP data service. Disconnect and search again."
            }
        }
    }

    private(set) var phase = Phase.idle { didSet { if phase != oldValue { onChange?() } } }
    private(set) var notice: Notice? { didSet { if notice != oldValue { onChange?() } } }
    private(set) var found: [NearbyDevice] = [] { didSet { if found != oldValue { onChange?() } } }
    private(set) var name = "WHOOP"
    var onChange: (() -> Void)?

    private let engine: TrackerEngine
    private var session: StrapSession { engine.session }
    private let preferences = UserDefaults.standard
    static let savedKey = "whoop.tracker.identifier"
    static let savedNameKey = "whoop.tracker.name"

    // iOS relaunches the app for this identifier when a saved strap comes back in range.
    private lazy var central = CBCentralManager(delegate: self, queue: .main,
                                                options: [CBCentralManagerOptionRestoreIdentifierKey: "local.whoop.tracker.central"])
    private var peripheral: CBPeripheral?
    private var characteristics: [StrapChannel: CBCharacteristic] = [:]
    private var discovered: [UUID: CBPeripheral] = [:]
    private var wantsSearch = false
    private var anyName = false
    private var intentional = false
    private var restored = false
    private var lastRequest: Date?
    private var searchToken = UUID()
    private var connectToken = UUID()

    private static let strapServices = StrapModel.allCases.map { CBUUID(string: $0.serviceUUID) }
    private static let allServices = strapServices + ["180D", "180F", "180A"].map { CBUUID(string: $0) }

    init(engine: TrackerEngine) {
        self.engine = engine
        super.init()
        session.attach(self)
    }

    var savedID: UUID? { preferences.string(forKey: Self.savedKey).flatMap(UUID.init(uuidString:)) }
    private func log(_ line: String) { engine.log.add(line) }

    // MARK: Requests from the app

    /// Reopens the saved strap without scanning. Safe to call at any time, including at launch,
    /// when it also recreates the central manager so iOS can hand back a live connection.
    func reconnectSaved() {
        guard savedID != nil, phase != .connected, phase != .searching, !session.state.reconnectPaused else { return }
        guard central.state == .poweredOn, peripheral?.state != .connecting else { return }
        connectSaved()
    }

    /// The wearer asked to find a strap.
    func search() {
        session.userRequestedConnection()
        wantsSearch = true
        guard central.state == .poweredOn else { updateNotice(for: central.state); return }
        startSearch()
    }

    func stopSearching() {
        wantsSearch = false
        guard phase == .searching else { return }
        searchToken = UUID()
        central.stopScan()
        phase = peripheral?.state == .connecting ? .waiting : .idle
    }

    func connect(_ id: UUID) {
        guard central.state == .poweredOn, let strap = discovered[id] else { search(); return }
        session.userRequestedConnection()
        open(strap, byWearer: true)
    }

    /// Stops the attempt the wearer started. A saved strap keeps reconnecting on its own.
    func cancelConnecting() {
        guard phase == .connecting else { return }
        if let strap = peripheral, strap.identifier == savedID { connectToken = UUID(); notice = nil; phase = .waiting } else { forget() }
    }

    /// Lets go of the strap and stops reconnecting to it.
    func forget() {
        preferences.removeObject(forKey: Self.savedKey)
        preferences.removeObject(forKey: Self.savedNameKey)
        wantsSearch = false; searchToken = UUID(); connectToken = UUID(); lastRequest = nil
        found = []; discovered = [:]
        if central.isScanning { central.stopScan() }
        guard let strap = peripheral else { phase = .idle; return }
        if phase == .connected {
            intentional = true
        } else {
            peripheral = nil; phase = .idle
        }
        central.cancelPeripheralConnection(strap)
        session.userRequestedConnection()
    }

    // MARK: Finding and connecting

    private func startSearch() {
        notice = nil
        if let strap = peripheral, strap.state == .connected {
            // Already linked: ask for everything again instead of dropping a working connection.
            wantsSearch = false
            if phase == .connected { strap.discoverServices(Self.allServices) } else { attachToOpenLink(strap) }
            return
        }
        // A strap that iOS already holds stops advertising, so a scan alone would never find it.
        let held = central.retrieveConnectedPeripherals(withServices: Self.strapServices)
        if let strap = held.first(where: { $0.identifier == savedID }) ?? held.first {
            log("Found a strap iOS is already connected to")
            open(strap, byWearer: true)
            return
        }
        found = []; discovered = [:]; anyName = false
        phase = .searching
        log("Searching for a strap")
        let token = UUID(); searchToken = token
        let options: [String: Any] = [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        central.scanForPeripherals(withServices: Self.strapServices, options: options)
        after(8) { [weak self] in
            guard let self, self.searchToken == token, self.phase == .searching, self.found.isEmpty else { return }
            self.log("Nothing yet. Searching by name as well")
            self.anyName = true
            self.central.stopScan()
            self.central.scanForPeripherals(withServices: nil, options: options)
        }
        after(40) { [weak self] in
            guard let self, self.searchToken == token, self.phase == .searching else { return }
            let empty = self.found.isEmpty
            self.stopSearching()
            if empty { self.log("No strap found"); self.notice = .notFound }
        }
    }

    private func connectSaved() {
        if let strap = peripheral, strap.state == .connected { attachToOpenLink(strap); return }
        guard let savedID else { phase = .idle; return }
        let held = central.retrieveConnectedPeripherals(withServices: Self.strapServices)
        guard let strap = held.first(where: { $0.identifier == savedID })
                ?? central.retrievePeripherals(withIdentifiers: [savedID]).first else {
            log("iOS no longer knows the saved strap")
            phase = .idle; notice = .notFound
            return
        }
        open(strap, byWearer: false)
    }

    /// Always asks for a connection of our own, even when the strap already reads as connected:
    /// that link can belong to another app, and then delivers nothing here.
    private func open(_ strap: CBPeripheral, byWearer: Bool) {
        wantsSearch = false; searchToken = UUID()
        if central.isScanning { central.stopScan() }
        if let previous = peripheral, previous.identifier != strap.identifier { central.cancelPeripheralConnection(previous) }
        peripheral = strap
        strap.delegate = self
        characteristics = [:]
        lastRequest = Date()
        notice = nil
        phase = byWearer ? .connecting : .waiting
        log(byWearer ? "Connecting" : "Waiting for the saved strap")
        central.connect(strap, options: nil)
        let token = UUID(); connectToken = token
        guard byWearer else { return }
        after(20) { [weak self] in
            guard let self, self.connectToken == token, self.phase == .connecting else { return }
            self.notice = .slowConnection
        }
    }

    private func reconnect() {
        guard central.state == .poweredOn, let strap = peripheral else { return }
        switch ReconnectStep.next(secondsSinceLastRequest: lastRequest.map { Date().timeIntervalSince($0) }) {
        case .now:
            open(strap, byWearer: false)
        case .after(let seconds):
            phase = .waiting
            log("Reconnecting in \(Int(seconds)) s")
            let token = UUID(); connectToken = token
            after(seconds) { [weak self] in
                guard let self, self.connectToken == token, self.phase == .waiting, let strap = self.peripheral else { return }
                self.open(strap, byWearer: false)
            }
        }
    }

    private func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { action() } }
    }

    private func attachToOpenLink(_ strap: CBPeripheral) {
        wantsSearch = false; searchToken = UUID(); connectToken = UUID()
        remember(strap)
        phase = .connected; notice = nil
        session.linkOpened(strapID: strap.identifier.uuidString, model: engine.lastModel, restored: restored)
        restored = false
        strap.discoverServices(Self.allServices)
    }

    private func remember(_ strap: CBPeripheral) {
        name = strap.name ?? preferences.string(forKey: Self.savedNameKey) ?? "WHOOP"
        preferences.set(strap.identifier.uuidString, forKey: Self.savedKey)
        preferences.set(name, forKey: Self.savedNameKey)
    }

    private func updateNotice(for state: CBManagerState) {
        switch state {
        case .poweredOn: notice = nil
        case .poweredOff: notice = .bluetoothOff
        case .unauthorized: notice = .notAllowed
        case .unsupported: notice = .unsupported
        default: notice = .preparing
        }
    }

    // MARK: Central manager

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let straps = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        guard let strap = straps.first(where: { $0.identifier == savedID }) else { return }
        log("iOS restored the strap (\(strap.state == .connected ? "connected" : "not connected"))")
        peripheral = strap
        strap.delegate = self
        restored = strap.state == .connected
        // Requests made before Bluetooth reports powered on are dropped, so the rest waits for that.
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        updateNotice(for: central.state)
        guard central.state == .poweredOn else {
            // iOS invalidates its objects when the radio resets.
            if phase == .connected { session.linkClosed(intentional: true, timedOut: false) }
            log("Bluetooth is not available")
            searchToken = UUID(); connectToken = UUID()
            peripheral = nil; characteristics = [:]; restored = false; lastRequest = nil
            phase = .idle
            return
        }
        if wantsSearch { startSearch() }
        else if savedID != nil { connectSaved() }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard phase == .searching else { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "WHOOP"
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        guard !anyName || name.uppercased().contains("WHOOP") || services.contains(where: Self.strapServices.contains) else { return }
        discovered[peripheral.identifier] = peripheral
        if peripheral.identifier == savedID { open(peripheral, byWearer: true); return }
        guard !found.contains(where: { $0.id == peripheral.identifier }) else { return }
        log("Found a strap (signal \(RSSI.intValue))")
        found = (found + [NearbyDevice(id: peripheral.identifier, name: name, rssi: RSSI.intValue)]).sorted { $0.rssi > $1.rssi }
        // With one strap around there is nothing to choose.
        let token = searchToken
        after(2.5) { [weak self] in
            guard let self, self.searchToken == token, self.phase == .searching, self.found.count == 1,
                  let only = self.found.first, let strap = self.discovered[only.id] else { return }
            self.open(strap, byWearer: true)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        if central.isScanning { central.stopScan() }
        restored = false
        attachToOpenLink(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        log("Could not connect: \(error?.localizedDescription ?? "no reason given")")
        phase = .idle
        if removedPairing(error) { session.pairingWasRemoved(); return }
        if savedID == peripheral.identifier { reconnect() } else { notice = .slowConnection }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        let byRequest = intentional
        intentional = false
        characteristics = [:]
        session.linkClosed(intentional: byRequest, timedOut: (error as? CBError)?.code == .connectionTimeout)
        if let error { log("Link lost: \(error.localizedDescription)") }
        phase = .idle
        if byRequest { self.peripheral = nil; return }
        if removedPairing(error) { session.pairingWasRemoved(); return }
        guard savedID == peripheral.identifier, !session.state.reconnectPaused else { return }
        reconnect()
    }

    private func removedPairing(_ error: Error?) -> Bool { (error as? CBError)?.code == .peerRemovedPairingInformation }

    // MARK: Peripheral

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        if let error {
            log("Services could not be read: \(error.localizedDescription)")
            resetLink()
            return
        }
        let services = peripheral.services ?? []
        if let model = StrapModel(serviceUUIDs: services.map(\.uuid.uuidString)) {
            session.confirmModel(model)
        } else {
            log("No WHOOP service on this device")
            notice = .notAStrap
        }
        for service in services where Self.allServices.contains(service.uuid) { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral.identifier == self.peripheral?.identifier, peripheral.state == .connected else { return }
        log("The strap changed its services")
        peripheral.discoverServices(Self.allServices)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        if let error { log("Channels could not be read: \(error.localizedDescription)"); return }
        let channels = (service.characteristics ?? []).compactMap { characteristic -> StrapChannel? in
            guard let channel = StrapChannel(uuid: characteristic.uuid.uuidString) else { return nil }
            characteristics[channel] = characteristic
            return channel
        }
        if !channels.isEmpty { session.channelsFound(channels) }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier, let channel = StrapChannel(uuid: characteristic.uuid.uuidString) else { return }
        session.writeFinished(channel, failure: error.map(Self.failure))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        if let error { log("Channel \(characteristic.uuid.uuidString.prefix(8)) refused: \(error.localizedDescription)") }
        else { log("Channel \(characteristic.uuid.uuidString.prefix(8)) \(characteristic.isNotifying ? "on" : "off")") }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier, error == nil, let value = characteristic.value,
              let channel = StrapChannel(uuid: characteristic.uuid.uuidString) else { return }
        session.received([UInt8](value), on: channel)
    }

    private static func failure(_ error: Error) -> StrapWriteFailure {
        let codes: [CBATTError.Code] = [.insufficientAuthentication, .insufficientEncryption, .insufficientEncryptionKeySize]
        if let error = error as? CBATTError, codes.contains(error.code) { return .notPaired }
        let text = error.localizedDescription.lowercased()
        return text.contains("encryption") || text.contains("authentication") ? .notPaired : .other(error.localizedDescription)
    }

    // MARK: StrapTransport

    var isLinked: Bool { peripheral?.state == .connected }

    func write(_ bytes: [UInt8], to channel: StrapChannel, confirmed: Bool) {
        guard let peripheral, peripheral.state == .connected, let characteristic = characteristics[channel] else { return }
        peripheral.writeValue(Data(bytes), for: characteristic, type: confirmed ? .withResponse : .withoutResponse)
    }

    func isNotifying(_ channel: StrapChannel) -> Bool { characteristics[channel]?.isNotifying ?? false }

    func setNotify(_ enabled: Bool, for channel: StrapChannel) {
        guard let peripheral, peripheral.state == .connected, let characteristic = characteristics[channel] else { return }
        peripheral.setNotifyValue(enabled, for: characteristic)
    }

    func read(_ channel: StrapChannel) {
        guard let peripheral, peripheral.state == .connected, let characteristic = characteristics[channel] else { return }
        peripheral.readValue(for: characteristic)
    }

    func resetLink() {
        guard let peripheral else { return }
        central.cancelPeripheralConnection(peripheral)
    }
}
