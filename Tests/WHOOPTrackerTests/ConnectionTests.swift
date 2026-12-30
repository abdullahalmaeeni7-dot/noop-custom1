import XCTest
import WhoopProtocol
import WhoopStore
@testable import WHOOPTracker

@MainActor
final class ConnectionTests: XCTestCase {
    private struct Rig {
        let strap: SimulatedStrap
        let session: StrapSession
        let clock: ManualScheduler
        let store: UnreliableStore
        let folder: URL
        let id = TrackerDatabase.deviceID
        @MainActor func rows() async -> [HRSample] {
            await session.flush()
            return (try? await store.store.hrSamples(deviceId: id, from: 0, to: 4_000_000_000, limit: 1_000_000)) ?? []
        }
    }

    private func rig(_ model: StrapModel, preferences: UserDefaults? = nil) async throws -> Rig {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tracker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let clock = ManualScheduler()
        let session = StrapSession(scheduler: clock, preferences: preferences ?? UserDefaults(suiteName: UUID().uuidString)!, log: StrapLog())
        let store = UnreliableStore(try await TrackerDatabase.open(in: folder))
        session.attach(store: store, deviceID: TrackerDatabase.deviceID,
                       archive: RejectedRecordArchive(fileURL: folder.appendingPathComponent("undecoded.jsonl")))
        return Rig(strap: SimulatedStrap(model: model, session: session, scheduler: clock), session: session, clock: clock, store: store, folder: folder)
    }

    private func now(_ rig: Rig) -> Int { Int(rig.clock.now.timeIntervalSince1970) }

    // MARK: Pairing order

    func testWhoop4PairsThenSetsTheClockBeforeAskingForHistory() async throws {
        let rig = try await rig(.whoop4)
        await rig.strap.connect()
        XCTAssertEqual(rig.strap.writes.first, .init(opcode: 26, payload: [0], confirmed: true))
        XCTAssertTrue(rig.session.state.isBonded)
        XCTAssertEqual(Int(rig.strap.clockUnix), now(rig), "a strap without a clock stores nothing overnight")
        XCTAssertFalse(rig.strap.opcodes().contains(22))
        await rig.clock.advance(2)
        let sent = rig.strap.opcodes()
        XCTAssertEqual(sent, [26, 35, 76, 7, 10, 10, 11, 11, 63, 34, 26, 22])
        XCTAssertEqual(rig.strap.notifying, [.heartRate, .battery, .whoop4Responses, .whoop4Events, .whoop4Data])
        XCTAssertEqual(rig.session.state.batteryPercent, 70)
    }

    func testWhoop5AsksForItsChannelsOnlyAfterTheHandshakeIsAccepted() async throws {
        let rig = try await rig(.whoop5)
        await rig.strap.connect()
        XCTAssertTrue(rig.session.state.isBonded)
        let own = rig.strap.log.filter { $0.contains("subscribe whoop5") }
        XCTAssertEqual(own.count, 4)
        XCTAssertFalse(own.contains { $0.contains("before pairing") }, "asking early wedges the strap")
        XCTAssertTrue(rig.strap.log.contains("subscribe heartRate before pairing"))
        XCTAssertEqual(Int(rig.strap.clockUnix), now(rig))
        await rig.clock.advance(2)
        XCTAssertEqual(rig.strap.opcodes().suffix(3), [10, 11, 22])
    }

    func testWhoop4RetriesWhilePairingPromptIsOpen() async throws {
        let rig = try await rig(.whoop4)
        rig.strap.pairing = .refuseOnce
        await rig.strap.connect()
        XCTAssertFalse(rig.session.state.isBonded)
        await rig.clock.advance(5)
        XCTAssertTrue(rig.session.state.isBonded)
        XCTAssertNil(rig.session.state.problem)
    }

    func testRepeatedRefusalExplainsHowToPairAgain() async throws {
        let rig = try await rig(.whoop5)
        rig.strap.pairing = .refuse
        for attempt in 1...5 {
            await rig.strap.connect()
            await rig.strap.disconnect()
            XCTAssertEqual(rig.session.state.reconnectPaused, attempt == 5)
        }
        XCTAssertEqual(rig.session.state.problem, .refusedPairing)
        rig.session.userRequestedConnection()
        XCTAssertFalse(rig.session.state.reconnectPaused)
        rig.strap.pairing = .accept
        await rig.strap.connect()
        XCTAssertTrue(rig.session.state.isBonded)
        XCTAssertNil(rig.session.state.problem)
    }

    func testUnansweredHandshakeKeepsLiveHeartRate() async throws {
        let preferences = UserDefaults(suiteName: UUID().uuidString)!
        let rig = try await rig(.whoop5, preferences: preferences)
        rig.strap.pairing = .silent
        for _ in 0..<3 { await rig.strap.connect(); await rig.strap.disconnect() }
        XCTAssertEqual(rig.session.state.problem, .handshakeUnanswered)
        let hellos = rig.strap.writes.count
        await rig.strap.connect()
        XCTAssertEqual(rig.strap.writes.count, hellos, "automatic reconnects stop provoking the strap")
        rig.strap.heartRate(61)
        XCTAssertEqual(rig.session.state.reading?.bpm, 61)
        await rig.strap.disconnect()
        rig.strap.pairing = .accept
        rig.session.userRequestedConnection()
        await rig.strap.connect()
        XCTAssertTrue(rig.session.state.isBonded, "connecting by hand tries the handshake again")
    }

    func testStalePairingIsRecognisedAfterTwoEarlyTimeouts() async throws {
        let rig = try await rig(.whoop4)
        for _ in 0..<2 {
            await rig.strap.connect()
            await rig.clock.advance(1)
            await rig.strap.disconnect(timedOut: true)
        }
        XCTAssertEqual(rig.session.state.problem, .stalePairing)
        XCTAssertTrue(rig.session.state.reconnectPaused)
    }

    // MARK: Stored nights

    func testStoredNightIsSavedBeforeTheStrapMayDeleteIt() async throws {
        for model in StrapModel.allCases {
            let rig = try await rig(model)
            let start = now(rig) - 8 * 3600
            rig.strap.chunks = (0..<5).map { StoredRecord.chunk(model, trim: UInt32(100 + $0), from: start + $0 * 20) }
            var unsaved = 0
            let path = rig.folder.appendingPathComponent("whoop.sqlite").path
            let reader = try await WhoopStore(path: path)
            var checks: [Task<Void, Never>] = []
            rig.strap.willDelete = { chunk in
                checks.append(Task { @MainActor in
                    let first = start + Int(chunk.trim - 100) * 20
                    let saved = (try? await reader.hrSamples(deviceId: TrackerDatabase.deviceID, from: first, to: first + 19, limit: 100)) ?? []
                    if saved.count != 20 { unsaved += 1 }
                })
            }
            await rig.strap.connect()
            await rig.clock.advance(2)
            let finished = await waitUntil { rig.strap.chunks.isEmpty && !rig.session.state.isSyncing }
            XCTAssertTrue(finished, "\(model)")
            for check in checks { await check.value }
            XCTAssertEqual(unsaved, 0)
            XCTAssertEqual(rig.strap.deleted, [100, 101, 102, 103, 104])
            let rows = await rig.rows()
            XCTAssertEqual(rows.map(\.ts), Array(start..<(start + 100)), "\(model)")
            let id = TrackerDatabase.deviceID
            let motion = try await rig.store.store.gravitySamples(deviceId: id, from: start, to: start + 100, limit: 1000)
            let skin = try await rig.store.store.skinTempSamples(deviceId: id, from: start, to: start + 100, limit: 1000)
            XCTAssertEqual(motion.count, 100, "sleep detection needs motion")
            XCTAssertEqual(skin.count, 100)
            XCTAssertNotNil(rig.session.state.lastSyncedAt)
            XCTAssertNil(rig.session.state.problem)
        }
    }

    func testNothingIsConfirmedWhenSavingFails() async throws {
        let rig = try await rig(.whoop4)
        rig.strap.chunks = [StoredRecord.chunk(.whoop4, trim: 7, from: now(rig) - 7200)]
        rig.store.refusesWrites = true
        await rig.strap.connect()
        await rig.clock.advance(62)
        XCTAssertEqual(rig.strap.deleted, [])
        XCTAssertEqual(rig.session.state.problem, .couldNotSave)
        rig.store.refusesWrites = false
        rig.session.syncNow()
        let finished = await waitUntil { rig.strap.chunks.isEmpty && !rig.session.state.isSyncing }
        XCTAssertTrue(finished)
        XCTAssertEqual(rig.strap.deleted, [7])
        XCTAssertNil(rig.session.state.problem)
    }

    func testUnreadableRecordsAreKeptBeforeConfirming() async throws {
        let rig = try await rig(.whoop5)
        let unknown = StoredRecord.make(.whoop5, unix: now(rig) - 3600, bpm: 60, rr: 1000, version: 99)
        rig.strap.chunks = [.init(trim: 9, records: [unknown])]
        await rig.strap.connect()
        await rig.clock.advance(2)
        let confirmed = await waitUntil { rig.strap.deleted == [9] && !rig.session.state.isSyncing }
        XCTAssertTrue(confirmed)
        let kept = try String(contentsOf: rig.folder.appendingPathComponent("undecoded.jsonl"), encoding: .utf8)
        XCTAssertTrue(kept.contains(unknown.map { String(format: "%02x", $0) }.joined()))
        XCTAssertEqual(rig.session.state.problem, .undecodedRecords)
    }

    func testLongBacklogContinuesAcrossSessions() async throws {
        let rig = try await rig(.whoop5)
        let start = now(rig) - 3 * 86_400
        rig.strap.chunks = (0..<9).map { StoredRecord.chunk(.whoop5, trim: UInt32($0 + 1), from: start + $0 * 20) }
        rig.strap.chunksPerSession = 2
        var finishes: [Bool] = []
        rig.session.onHistorySaved = { finishes.append($0) }
        await rig.strap.connect()
        await rig.clock.advance(2)
        let finished = await waitUntil { rig.strap.chunks.isEmpty && !rig.session.state.isSyncing && !rig.session.state.hasMoreHistory }
        XCTAssertTrue(finished)
        XCTAssertGreaterThanOrEqual(rig.strap.opcodes().filter { $0 == 22 }.count, 5)
        XCTAssertEqual(finishes.last, true)
        let rows = await rig.rows()
        XCTAssertEqual(rows.count, 180)
    }

    func testInterruptedSyncResumesWithoutLosingAnything() async throws {
        let rig = try await rig(.whoop4)
        let start = now(rig) - 7200
        rig.strap.chunks = [StoredRecord.chunk(.whoop4, trim: 1, from: start), StoredRecord.chunk(.whoop4, trim: 2, from: start + 20)]
        rig.strap.stopsMidway = true
        await rig.strap.connect()
        await rig.clock.advance(2)
        XCTAssertTrue(rig.session.state.isSyncing)
        await rig.strap.disconnect()
        XCTAssertFalse(rig.session.state.isSyncing)
        XCTAssertEqual(rig.strap.deleted, [])
        rig.strap.stopsMidway = false
        await rig.clock.advance(100)
        await rig.strap.connect()
        await rig.clock.advance(2)
        let finished = await waitUntil { rig.strap.chunks.isEmpty && !rig.session.state.isSyncing }
        XCTAssertTrue(finished)
        let rows = await rig.rows()
        XCTAssertEqual(rows.map(\.ts), Array(start..<(start + 40)))
    }

    func testSilentStrapEndsTheSync() async throws {
        let rig = try await rig(.whoop4)
        rig.strap.answersHistory = false
        await rig.strap.connect()
        await rig.clock.advance(2)
        XCTAssertTrue(rig.session.state.isSyncing)
        await rig.clock.advance(61)
        XCTAssertFalse(rig.session.state.isSyncing)
        XCTAssertEqual(rig.session.state.problem, .wentQuiet)
    }

    func testStoredReadingsKeepArrivingThroughTheDay() async throws {
        let rig = try await rig(.whoop4)
        await rig.strap.connect()
        await rig.clock.advance(2)
        _ = await waitUntil { !rig.session.state.isSyncing }
        let first = rig.strap.opcodes().filter { $0 == 22 }.count
        for _ in 0..<32 { await rig.clock.advance(30); rig.strap.heartRate(60) }
        XCTAssertEqual(rig.strap.opcodes().filter { $0 == 22 }.count, first + 1, "one automatic sync in 15 minutes")
    }

    // MARK: Live heart rate and supervision

    func testLiveHeartRateIsShownAndSaved() async throws {
        for model in StrapModel.allCases {
            let rig = try await rig(model)
            await rig.strap.connect()
            var shown: [Int] = []
            rig.session.onReading = { shown.append($0.bpm) }
            for second in 0..<40 { rig.strap.heartRate(UInt8(60 + second % 3), rr: [1024]); await rig.clock.advance(1) }
            XCTAssertEqual(shown.count, 40)
            XCTAssertEqual(rig.session.state.isOnWrist, true)
            let rows = await rig.rows()
            XCTAssertEqual(rows.count, 40, "\(model)")
            let beats = try await rig.store.store.rrIntervals(deviceId: TrackerDatabase.deviceID, from: 0, to: 4_000_000_000, limit: 1000)
            XCTAssertEqual(beats.count, 40, "\(model)")
        }
    }

    func testRealtimeFollowsTheOpenScreenAndIsRepeated() async throws {
        let rig = try await rig(.whoop4)
        await rig.strap.connect()
        rig.session.setRealtime(true)
        await settle()
        XCTAssertTrue(rig.strap.realtime)
        let before = rig.strap.opcodes().filter { $0 == 3 }.count
        await rig.clock.advance(2)
        _ = await waitUntil { !rig.session.state.isSyncing }
        rig.strap.heartRate(60)
        await rig.clock.advance(30)
        XCTAssertGreaterThan(rig.strap.opcodes().filter { $0 == 3 }.count, before)
        rig.session.setRealtime(false)
        XCTAssertFalse(rig.strap.realtime)
    }

    func testRestoredLinkAsksForNotificationsAgain() async throws {
        let rig = try await rig(.whoop4)
        let active: Set<StrapChannel> = [.heartRate, .battery, .whoop4Responses, .whoop4Events, .whoop4Data]
        await rig.strap.connect(restored: true, notifying: active)
        for channel in active {
            XCTAssertEqual(rig.strap.log.filter { $0.hasPrefix("unsubscribe \(channel)") }.count, 1, "\(channel)")
        }
        XCTAssertEqual(rig.strap.notifying, active)
        XCTAssertTrue(rig.session.state.canSync)
    }

    func testSilentLinkIsReopened() async throws {
        let rig = try await rig(.whoop4)
        rig.strap.answersHistory = false
        await rig.strap.connect()
        rig.strap.isLinked = false   // nothing gets through any more
        await rig.clock.advance(200)
        XCTAssertGreaterThanOrEqual(rig.strap.resets, 1)
    }

    func testReconnectingDoesNotWaitUnlessTheLastTryFailedAtOnce() {
        XCTAssertEqual(ReconnectStep.next(secondsSinceLastRequest: nil), .now)
        XCTAssertEqual(ReconnectStep.next(secondsSinceLastRequest: 600), .now)
        XCTAssertEqual(ReconnectStep.next(secondsSinceLastRequest: 1), .after(29))
    }
}
