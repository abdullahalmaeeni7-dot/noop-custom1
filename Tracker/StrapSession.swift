import Foundation
import WhoopProtocol
import WhoopStore

/// Runs one strap connection: pairing, clock, handshake, live heart rate, stored-history sync and
/// link supervision. The order and timing of every step follow NOOP's `BLEManager`
/// (PolyForm Noncommercial 1.0.0, Copyright 2026 NoopApp).
///
/// WHOOP 4.0 pairs through one confirmed battery request. WHOOP 5.0 / MG pairs through a fixed
/// hello frame, and its own channels are requested only after the strap acknowledges it. Neither
/// generation needs any reply beyond that acknowledgement before history can be requested.
@MainActor
public final class StrapSession {
    public private(set) var state = StrapState() {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    public var onStateChange: ((StrapState) -> Void)?
    /// One value per received reading, stamped with its arrival time.
    public var onReading: ((StrapReading) -> Void)?
    /// Stored readings were saved. `finished` is false while more is still being fetched.
    public var onHistorySaved: ((_ finished: Bool) -> Void)?

    private weak var transport: StrapTransport?
    private let scheduler: StrapScheduler
    private let preferences: UserDefaults
    private let log: StrapLog
    private var receiver: HistoryReceiver?
    private var collector: LiveCollector?

    static let lastAttemptKey = "tracker.lastSyncAttempt"
    static let lastSyncedKey = "tracker.lastSyncedAt"
    static let keepAliveInterval: TimeInterval = 30
    static let syncIdleTimeout: TimeInterval = 60
    static let connectSyncDelay: TimeInterval = 1.5

    // Per connection.
    private var strapID = ""
    private var model = StrapModel.whoop4
    private var channels: Set<StrapChannel> = []
    private var sequence: UInt8 = 0
    private var handshakeDone = false
    private var helloSentAt: Date?
    private var bondedAt: Date?
    private var pairingAttempts = 0
    private var restored = false
    private var requestedChannels: Set<StrapChannel> = []
    private var assemblers: [StrapChannel: Reassembler] = [:]
    private var clock: ClockRef?
    private var clockRequests = 0
    private var strapNewest: Int?
    private var realtimeArmed = false
    private var lastBatteryRead: Date?
    private var receivedSinceTick = false
    private var quietTicks = 0
    private var tick = 0
    private var lastStandardReading: Date?
    private var dropout = HeartRateDropout()
    private var frameQueue: [[UInt8]] = []
    private var draining = false
    private var syncNumber = 0
    private var autoContinues = 0
    private var previousTrim: UInt32?
    private var pendingManualSync = false
    /// The handshake gets a moment to finish before the first sync of a connection.
    private var connectSyncPending = false
    private var keepAliveTimer: StrapTimer?
    private var periodicTimer: StrapTimer?
    private var idleTimer: StrapTimer?
    private var connectSyncTimer: StrapTimer?

    // Across connections.
    private var bondLoop = BondLoopDetector()
    private var refusals = BondRefusals()
    private var helloRequestedByUser = false
    private var emptySyncs = 0
    private var wantsRealtime = false

    public init(scheduler: StrapScheduler, preferences: UserDefaults = .standard, log: StrapLog) {
        self.scheduler = scheduler; self.preferences = preferences; self.log = log
        let saved = preferences.double(forKey: Self.lastSyncedKey)
        if saved > 0 { state.lastSyncedAt = Date(timeIntervalSince1970: saved) }
    }

    public func attach(_ transport: StrapTransport) { self.transport = transport }

    /// Storage opens asynchronously, possibly after the strap connected.
    func attach(store: HistoryWriting, deviceID: String, archive: RejectedRecordArchive) {
        guard receiver == nil else { return }
        let now = { [scheduler] in scheduler.now }
        let write: (String) -> Void = { [weak self] in self?.note($0) }
        let collector = LiveCollector(store: store, deviceID: deviceID, now: now, log: write)
        let receiver = HistoryReceiver(store: store, deviceID: deviceID, now: now,
                                       archive: { archive.archive($0, trim: $1, family: $2) }, log: write) { [weak self] _, confirmation in
            guard let self else { return }
            self.send(.historicalDataResult, [0x01] + confirmation, confirmed: true)
            self.state.syncedChunks += 1
        }
        self.collector = collector; self.receiver = receiver
        configureDecoding()
        if state.canSync { requestSync(.connect) }
    }

    // MARK: Link

    /// The wearer asked to connect, so earlier refusals no longer count.
    public func userRequestedConnection() {
        bondLoop.reset(); refusals.reset(); helloRequestedByUser = true
        state.reconnectPaused = false
        if state.problem?.needsPairingAgain == true { state.problem = nil }
    }

    /// The iPhone itself lost its half of the pairing.
    public func pairingWasRemoved() {
        note("The strap or iPhone removed the pairing")
        state.problem = .stalePairing
        state.reconnectPaused = true
    }

    /// `restored` means iOS relaunched the app with the link already open. Its notifications
    /// look active but deliver nothing until they are requested again.
    public func linkOpened(strapID: String, model: StrapModel, restored: Bool) {
        resetConnection()
        self.strapID = strapID.lowercased(); self.model = model
        self.restored = restored
        configureDecoding()
        state.model = model; state.isConnected = true
        note("Connected (\(model.rawValue)\(restored ? ", restored by iOS" : ""))")
    }

    /// The services found on the strap decide its generation, not what was assumed while searching.
    public func confirmModel(_ found: StrapModel) {
        guard found != model else { return }
        note("The strap is a \(found.rawValue)")
        model = found; state.model = found
        configureDecoding()
    }

    public func linkClosed(intentional: Bool, timedOut: Bool) {
        let wasBonded = state.isBonded, unanswered = helloSentAt != nil && !state.isBonded
        note("Disconnected\(intentional ? " by request" : timedOut ? " (timed out)" : "")")
        if !intentional {
            let sinceBond = bondedAt.map { scheduler.now.timeIntervalSince($0) }
            if bondLoop.connectionEnded(bonded: wasBonded, secondsSinceBond: sinceBond, timedOut: timedOut) {
                note("The link keeps failing right after pairing")
                state.problem = .stalePairing; state.reconnectPaused = true
            }
            if model == .whoop5, unanswered, refusals.record(limit: BondRefusals.unansweredLimit) {
                note("The secure handshake is never answered. Keeping live heart rate only")
                setHelloSuppressed(true)
                state.problem = .handshakeUnanswered
            }
        }
        if state.isSyncing { finishSync(completed: false) }
        if let collector { Task { await collector.flush() } }
        resetConnection()
        log.save()
    }

    private func resetConnection() {
        for timer in [keepAliveTimer, periodicTimer, idleTimer, connectSyncTimer] { timer?.cancel() }
        keepAliveTimer = nil; periodicTimer = nil; idleTimer = nil; connectSyncTimer = nil
        receiver?.cancel()
        channels = []; handshakeDone = false; helloSentAt = nil; bondedAt = nil; pairingAttempts = 0
        restored = false; requestedChannels = []; assemblers = [:]; clock = nil; clockRequests = 0; strapNewest = nil
        realtimeArmed = false; lastBatteryRead = nil; receivedSinceTick = false; quietTicks = 0; tick = 0
        lastStandardReading = nil; dropout = HeartRateDropout(); frameQueue = []
        autoContinues = 0; previousTrim = nil; connectSyncPending = false
        collector?.clock = nil; receiver?.clock = nil
        state.isConnected = false; state.isBonded = false; state.canSync = false; state.isSyncing = false
        state.reading = nil; state.isOnWrist = nil; state.hasMoreHistory = false
    }

    private func configureDecoding() {
        assemblers = [:]
        collector?.family = model.family
        // WHOOP 5.0 / MG stamps records with real time, so no correlation is needed.
        let now = Int(scheduler.now.timeIntervalSince1970)
        collector?.clock = model == .whoop5 ? ClockRef(device: now, wall: now) : clock
        receiver?.clock = model == .whoop5 ? nil : clock
    }

    // MARK: Discovery and pairing

    public func channelsFound(_ found: [StrapChannel]) {
        for channel in found {
            channels.insert(channel)
            switch channel {
            case .whoop4Command: requestWhoop4Bond()
            case .whoop5Command: sendWhoop5Hello()
            case .battery:
                transport?.read(.battery)
                subscribe(channel)
            case .heartRate, .whoop4Responses, .whoop4Events, .whoop4Data: subscribe(channel)
            case .whoop5Responses, .whoop5Events, .whoop5Data, .whoop5Extra:
                if state.isBonded { subscribe(channel) }
            }
        }
    }

    private func requestWhoop4Bond() {
        pairingAttempts += 1
        note("Pairing with a confirmed request")
        sequence &+= 1
        transport?.write(StrapCommand.getBatteryLevel.frame(seq: sequence, payload: [0x00], family: .whoop4), to: .whoop4Command, confirmed: true)
    }

    private func sendWhoop5Hello() {
        let requested = helloRequestedByUser
        helloRequestedByUser = false
        guard requested || !isHelloSuppressed else {
            note("Secure handshake skipped for this strap. Live heart rate only")
            state.problem = .handshakeUnanswered
            return
        }
        guard let hello = DeviceFamily.whoop5.clientHello else { return }
        note("Sending the secure handshake")
        helloSentAt = scheduler.now
        transport?.write(hello, to: .whoop5Command, confirmed: true)
    }

    private var helloKey: String { "tracker.helloUnanswered." + strapID }
    private var isHelloSuppressed: Bool { preferences.bool(forKey: helloKey) }
    private func setHelloSuppressed(_ value: Bool) {
        if value { preferences.set(true, forKey: helloKey) } else { preferences.removeObject(forKey: helloKey) }
    }

    /// The result of a confirmed write.
    public func writeFinished(_ channel: StrapChannel, failure: StrapWriteFailure?) {
        guard channel.isCommand else { return }
        if let failure { writeFailed(failure); return }
        if model == .whoop5 {
            // Only the hello's own completion proves the encrypted link.
            guard helloSentAt != nil else { return }
            helloSentAt = nil
            setHelloSuppressed(false)
        }
        if !state.isBonded {
            note("Paired")
            bondedAt = scheduler.now
            refusals.reset()
            state.isBonded = true; state.reconnectPaused = false
            if state.problem?.needsPairingAgain == true { state.problem = nil }
        }
        guard !handshakeDone else { return }
        handshakeDone = true
        if model == .whoop5 { startWhoop5() } else { startWhoop4() }
        state.canSync = true
        startKeepAlive()
        schedulePeriodicSync()
        connectSyncPending = true
        connectSyncTimer = scheduler.after(Self.connectSyncDelay) { [weak self] in
            guard let self else { return }
            self.connectSyncPending = false
            let trigger: SyncTrigger = self.pendingManualSync ? .manual : .connect
            self.pendingManualSync = false
            self.requestSync(trigger)
        }
        updateRealtime()
    }

    private func writeFailed(_ failure: StrapWriteFailure) {
        helloSentAt = nil
        guard !state.isBonded else { note("A confirmed write failed"); return }
        guard failure == .notPaired else {
            if case .other(let reason) = failure { note("Pairing request failed: \(reason)") }
            return
        }
        let paused = refusals.record(limit: BondRefusals.refusedLimit)
        note("The strap refused to pair (\(refusals.count))")
        if refusals.count >= 2 { state.problem = .refusedPairing }
        if model == .whoop5 {
            if paused { state.reconnectPaused = true }
        } else if pairingAttempts < 3 {
            // iOS may still be showing its pairing prompt; the same request succeeds once accepted.
            connectSyncTimer = scheduler.after(5) { [weak self] in
                guard let self, self.state.isConnected, !self.state.isBonded else { return }
                self.requestWhoop4Bond()
            }
        }
    }

    private func startWhoop4() {
        send(.getHelloHarvard)
        send(.getAdvertisingName)
        send(.reportVersionInfo)
        setStrapClock()
        requestStrapClock()
        send(.sendR10R11Realtime, [0x00])   // stop the raw motion flood; it costs battery and airtime
        send(.getDataRange)
        subscribeAll()
        send(.getBatteryLevel)   // the pairing reply can come before its channel is listening
    }

    private func startWhoop5() {
        subscribeAll()
        setStrapClock()
        send(.getClock, [])
    }

    /// A strap whose clock is not set keeps nothing in its own storage, so this comes before any sync.
    private func setStrapClock() {
        let now = UInt32(clamping: Int(scheduler.now.timeIntervalSince1970))
        send(.setClock, StrapCommand.clockPayload(now))
        if model == .whoop4 { send(.setClock, StrapCommand.legacyClockPayload(now)) }
    }

    private func requestStrapClock() {
        clockRequests += 1
        send(.getClock, [])
        send(.getClock, [0x00])
    }

    // MARK: Channels and commands

    private func subscribeAll() {
        for channel in StrapChannel.allCases where channels.contains(channel) && !channel.isCommand {
            if channel.needsBondFirst && !state.isBonded { continue }
            subscribe(channel)
        }
    }

    private func subscribe(_ channel: StrapChannel) {
        guard let transport else { return }
        let firstRequest = requestedChannels.insert(channel).inserted
        if transport.isNotifying(channel) {
            guard restored, firstRequest else { return }
            transport.setNotify(false, for: channel)
        }
        transport.setNotify(true, for: channel)
    }

    private func send(_ command: StrapCommand, _ payload: [UInt8] = [0x00], confirmed: Bool = false) {
        guard state.isConnected, let transport, transport.isLinked, channels.contains(model.command) else { return }
        guard model == .whoop4 || command.isSupportedOnWhoop5 else { return }
        sequence &+= 1
        transport.write(command.frame(seq: sequence, payload: payload, family: model.family), to: model.command, confirmed: confirmed)
    }

    /// Faster heart rate while a live screen or workout is open.
    public func setRealtime(_ wanted: Bool) {
        wantsRealtime = wanted
        updateRealtime()
    }

    private func updateRealtime() {
        guard state.isBonded, handshakeDone, wantsRealtime != realtimeArmed else { return }
        realtimeArmed = wantsRealtime
        send(.toggleRealtimeHR, [wantsRealtime ? 0x01 : 0x00])
    }

    // MARK: Received data

    public func received(_ bytes: [UInt8], on channel: StrapChannel) {
        receivedSinceTick = true; quietTicks = 0
        switch channel {
        case .heartRate: receivedStandardHeartRate(bytes)
        case .battery:
            // WHOOP 4.0 always reports 100 here; its real level comes from a command reply.
            if model == .whoop5, let level = bytes.first, level <= 100 { state.batteryPercent = Double(level) }
        case .whoop4Command, .whoop5Command: break
        default:
            let assembler = assemblers[channel] ?? Reassembler(family: model.family)
            assemblers[channel] = assembler
            for frame in assembler.feed(bytes) { receivedFrame(frame) }
        }
        // Timers stop while iOS suspends the app, so arriving data also checks whether a sync is due.
        if state.canSync, !state.isSyncing, isPeriodicSyncDue { requestSync(.periodic) }
    }

    private func receivedStandardHeartRate(_ bytes: [UInt8]) {
        guard let reading = StandardHeartRate.parse(bytes) else { return }
        let now = scheduler.now
        lastStandardReading = now
        collector?.add(reading, at: now)
        if StandardHeartRate.isReadable(bpm: reading.bpm, contact: reading.contact) {
            _ = dropout.shouldClear(bpm: reading.bpm, contact: reading.contact)
            show(reading.bpm, at: now)
        } else if dropout.shouldClear(bpm: reading.bpm, contact: reading.contact) {
            state.reading = nil
            if reading.contact == .supportedNotDetected { state.isOnWrist = false }
        }
        // Without the encrypted link there is still live heart rate worth supervising.
        if model == .whoop5, !state.isBonded, keepAliveTimer == nil { startKeepAlive() }
    }

    private func show(_ bpm: Int, at date: Date) {
        let reading = StrapReading(bpm: bpm, date: date)
        state.reading = reading
        if state.isOnWrist != true { state.isOnWrist = true }
        onReading?(reading)
    }

    /// Stored records, events, session markers and strap console output.
    static func isStoredFrame(_ frame: [UInt8], family: DeviceFamily) -> Bool {
        let index = family == .whoop5 ? 8 : 4
        return frame.count > index && [47, 48, 49, 50, 56].contains(frame[index])
    }

    private func receivedFrame(_ frame: [UInt8]) {
        if state.isSyncing, Self.isStoredFrame(frame, family: model.family) {
            restartIdleTimer()
            frameQueue.append(frame)
            if !draining { draining = true; Task { await drainFrames() } }
            let index = model == .whoop5 ? 8 : 4
            if frame[index] == 48 { handle(parseFrame(frame, family: model.family), duringSync: true) }
            return
        }
        let parsed = parseFrame(frame, family: model.family)
        handle(parsed, duringSync: false)
        guard model == .whoop4, parsed.ok else { return }
        if DataRange.acceptsReply(frame, cmdOff: 6, opcode: StrapCommand.getDataRange.rawValue, verdictOK: parsed.ok) {
            receivedDataRange(frame)
        }
        if clock == nil, let reference = StrapClock.reference(from: parsed, now: Int(scheduler.now.timeIntervalSince1970)) {
            clock = reference
            collector?.clock = reference; receiver?.clock = reference
            let drift = reference.wall - reference.device
            note("Strap clock read (\(abs(drift)) s from iPhone time)")
            if StrapClock.needsSetting(device: reference.device, now: reference.wall) { setStrapClock() }
        }
        if !state.isSyncing { collector?.add(parsed) }
    }

    private func receivedDataRange(_ frame: [UInt8]) {
        let now = Int(scheduler.now.timeIntervalSince1970)
        guard let newest = DataRange.newestUnix(from: frame, wallNowUnix: now, futureSkewSeconds: SyncContinuation.futureSkewSeconds) else { return }
        strapNewest = newest
        receiver?.newestStored = newest
        if let oldest = DataRange.oldestUnix(from: frame), oldest < newest { receiver?.oldestStored = oldest }
        state.strapNewestRecord = Date(timeIntervalSince1970: TimeInterval(newest))
    }

    private func handle(_ parsed: ParsedFrame, duringSync: Bool) {
        guard parsed.ok else { return }
        let values = parsed.parsed
        switch parsed.typeName {
        case "REALTIME_DATA", "REALTIME_RAW_DATA":
            guard let bpm = values["heart_rate"]?.intValue, (30...220).contains(bpm) else { return }
            // Both sources describe the same beats; the standard one wins while it is arriving.
            if let last = lastStandardReading, scheduler.now.timeIntervalSince(last) < 5 { return }
            show(bpm, at: scheduler.now)
        case "COMMAND_RESPONSE":
            if let level = values["battery_pct"]?.doubleValue, (0...100).contains(level) { state.batteryPercent = level }
        case "EVENT":
            guard let event = values["event"]?.stringValue else { return }
            // Replayed events describe the past and must not change what is shown now.
            if duringSync {
                guard let time = values["event_timestamp"]?.intValue,
                      abs(Int(scheduler.now.timeIntervalSince1970) - time) <= 45 else { return }
            }
            if event.hasPrefix("WRIST_ON") { state.isOnWrist = true }
            if event.hasPrefix("WRIST_OFF") { state.isOnWrist = false; state.reading = nil }
            if event.hasPrefix("CHARGING_ON") { state.isCharging = true }
            if event.hasPrefix("CHARGING_OFF") { state.isCharging = false }
            if event.hasPrefix("BATTERY_LEVEL") {
                if let level = values["battery_pct"]?.doubleValue, (0...100).contains(level) { state.batteryPercent = level }
                if let charging = values["battery_charging"]?.intValue { state.isCharging = charging != 0 }
            }
            if !duringSync { requestSync(.strap) }
        default: break
        }
    }

    // MARK: Stored history

    public func syncNow() {
        guard state.canSync, !connectSyncPending else { pendingManualSync = true; return }
        requestSync(.manual)
    }

    /// The app came to the foreground.
    public func appBecameActive() { requestSync(.foreground) }

    private var lastAttempt: Date? {
        let saved = preferences.double(forKey: Self.lastAttemptKey)
        return saved > 0 ? Date(timeIntervalSince1970: saved) : nil
    }
    private var isPeriodicSyncDue: Bool {
        SyncPolicy.shouldRun(.periodic, now: scheduler.now, last: lastAttempt, emptyStreak: emptySyncs, clockUntrusted: isClockUntrusted)
    }
    private var isClockUntrusted: Bool {
        SyncContinuation.isFutureDated(strapNewest, now: Int(scheduler.now.timeIntervalSince1970))
    }

    func requestSync(_ trigger: SyncTrigger) {
        guard state.isConnected, state.canSync, !state.isSyncing, !connectSyncPending, let receiver else { return }
        guard SyncPolicy.shouldRun(trigger, now: scheduler.now, last: lastAttempt, emptyStreak: emptySyncs,
                                   clockUntrusted: isClockUntrusted) else { return }
        if trigger != .autoContinue { autoContinues = 0 }
        if model == .whoop4, clock == nil {
            if clockRequests < 4 { requestStrapClock() }
            else if let strapNewest {
                let reference = ClockRef(device: strapNewest, wall: Int(scheduler.now.timeIntervalSince1970))
                clock = reference; collector?.clock = reference; receiver.clock = reference
                note("The strap did not report its clock. Using its newest record instead")
            }
        }
        receiver.begin(family: model.family)
        frameQueue = []; syncNumber += 1
        state.isSyncing = true; state.syncedChunks = 0
        preferences.set(scheduler.now.timeIntervalSince1970, forKey: Self.lastAttemptKey)
        note("Requesting stored readings (\(trigger))")
        send(.sendHistoricalData, [0x00], confirmed: true)
        restartIdleTimer()
    }

    private func restartIdleTimer() {
        idleTimer?.cancel()
        idleTimer = scheduler.after(Self.syncIdleTimeout) { [weak self] in self?.finishSync(completed: false) }
    }

    /// Frames are handled strictly in order, pausing between batches so the screen stays responsive.
    private func drainFrames() async {
        defer { draining = false }
        while !frameQueue.isEmpty {
            let number = syncNumber
            let batch = Array(frameQueue.prefix(12))
            frameQueue.removeFirst(batch.count)
            for frame in batch {
                guard number == syncNumber, state.isSyncing, let receiver else { break }
                await receiver.receive(frame)
                if number == syncNumber, state.isSyncing, !receiver.isReceiving { finishSync(completed: true) }
            }
            await Task.yield()
        }
    }

    private func finishSync(completed: Bool) {
        guard state.isSyncing, let receiver else { return }
        idleTimer?.cancel(); idleTimer = nil
        frameQueue = []
        receiver.cancel()
        state.isSyncing = false
        let totals = receiver.totals, savedRows = totals.rows > 0
        note("Sync \(completed ? "finished" : "stopped"): \(totals.chunks) batches, \(totals.rows) readings, \(totals.motion) with motion, \(totals.undecoded) undecoded")
        let advanced = receiver.lastConfirmedTrim != nil && receiver.lastConfirmedTrim != previousTrim
        previousTrim = receiver.lastConfirmedTrim
        if completed || savedRows {
            state.lastSyncedAt = scheduler.now
            preferences.set(scheduler.now.timeIntervalSince1970, forKey: Self.lastSyncedKey)
        }
        if savedRows { emptySyncs = 0 } else if autoContinues == 0 { emptySyncs += 1 }
        updateSyncProblem(completed: completed, totals: totals, receiver: receiver)

        let now = Int(scheduler.now.timeIntervalSince1970)
        let more = SyncContinuation.shouldContinue(connected: state.isConnected && state.isBonded, strapNewest: strapNewest, now: now,
                                                   savedRows: savedRows, cursorAdvanced: advanced, count: autoContinues)
        state.hasMoreHistory = more
        if savedRows || (autoContinues > 0 && !more) { onHistorySaved?(!more) }
        log.save()
        guard more else { autoContinues = 0; return }
        autoContinues += 1
        Task { [weak self] in self?.requestSync(.autoContinue) }
    }

    private func updateSyncProblem(completed: Bool, totals: HistoryReceiver.Totals, receiver: HistoryReceiver) {
        if state.problem?.needsPairingAgain == true { return }
        if receiver.writeFailed { state.problem = .couldNotSave }
        else if isClockUntrusted { state.problem = .clockInFuture }
        else if totals.undecoded > 0, totals.rows == 0 { state.problem = .undecodedRecords }
        else if totals.rows > 0 || autoContinues > 0 { state.problem = nil }
        else if !completed, totals.chunks == 0 { state.problem = model == .whoop5 && emptySyncs >= 2 ? .noStoredHistory : .wentQuiet }
        else { state.problem = emptySyncs >= 3 ? .noStoredHistory : nil }
    }

    private func schedulePeriodicSync() {
        periodicTimer?.cancel()
        periodicTimer = scheduler.after(SyncPolicy.periodicFloor) { [weak self] in
            guard let self else { return }
            self.requestSync(.periodic)
            self.schedulePeriodicSync()
        }
    }

    // MARK: Supervision

    private func startKeepAlive() {
        keepAliveTimer?.cancel()
        keepAliveTimer = scheduler.after(Self.keepAliveInterval) { [weak self] in self?.keepAlive() }
    }

    private func keepAlive() {
        guard state.isConnected, let transport else { return }
        defer { if state.isConnected { startKeepAlive() } }
        if state.isBonded { subscribeAll() }
        // Counted in ticks, not clock time: time spent suspended by iOS is not silence.
        quietTicks = receivedSinceTick ? 0 : quietTicks + 1
        receivedSinceTick = false
        let limit = model == .whoop5 ? 20 : 4
        if quietTicks >= limit {
            note("Nothing received for \(limit * 30) s. Reopening the link")
            quietTicks = 0
            transport.resetLink()
            return
        }
        tick += 1
        if model == .whoop5 {
            let due = lastBatteryRead.map { scheduler.now.timeIntervalSince($0) >= 60 } ?? true
            if due, channels.contains(.battery) { lastBatteryRead = scheduler.now; transport.read(.battery) }
        }
        guard state.isBonded, !state.isSyncing else { return }
        if model == .whoop4, state.isCharging == true || tick % 2 == 0 { send(.getBatteryLevel, []) }
        if realtimeArmed, model == .whoop4 { send(.toggleRealtimeHR, [0x01]) }   // it lapses otherwise
        updateRealtime()
    }

    /// Saves anything still in memory, for example when the app leaves the screen.
    public func flush() async {
        await collector?.flush()
        log.save()
    }

    func note(_ line: String) { log.add(line, at: scheduler.now) }
}
