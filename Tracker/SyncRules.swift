import Foundation
import WhoopProtocol
import WhoopStore

// Decision rules ported from NOOP (`BackfillPolicy`, `BackfillContinuation`, `ClockPolicy`,
// `ClockCorrelation` and the bond detectors in `BLEManager`), PolyForm Noncommercial 1.0.0,
// Copyright 2026 NoopApp. They hold no Bluetooth types so they can be tested on any platform.

public enum SyncTrigger: Equatable, Sendable {
    case periodic, connect, foreground, manual, strap, autoContinue
}

enum SyncPolicy {
    static let periodicFloor: TimeInterval = 900
    static let eventFloor: TimeInterval = 90
    static let emptyBackoffThreshold = 3
    static let maximumBackoff = 4.0

    static func shouldRun(_ trigger: SyncTrigger, now: Date, last: Date?, emptyStreak: Int = 0,
                          clockUntrusted: Bool = false) -> Bool {
        guard let last else { return true }
        let elapsed = now.timeIntervalSince(last)
        // A phone clock moved backwards must not block syncing until it catches up.
        if elapsed < 0 { return true }
        let backoff = emptyStreak >= emptyBackoffThreshold
            ? min(pow(2.0, Double(emptyStreak - emptyBackoffThreshold + 1)), maximumBackoff) : 1.0
        switch trigger {
        case .manual, .autoContinue: return true
        case .connect, .foreground: return elapsed >= eventFloor
        case .strap: return !clockUntrusted && elapsed >= eventFloor * backoff
        case .periodic: return !clockUntrusted && elapsed >= periodicFloor * backoff
        }
    }
}

/// A strap hands history over oldest first and may end a session with more still stored.
enum SyncContinuation {
    static let maximumContinues = 24
    static let behindGapSeconds = 300
    static let futureSkewSeconds = 48 * 3600

    static func isFutureDated(_ newest: Int?, now: Int) -> Bool {
        newest.map { $0 > now + futureSkewSeconds } ?? false
    }

    static func shouldContinue(connected: Bool, strapNewest: Int?, now: Int,
                               savedRows: Bool, cursorAdvanced: Bool, count: Int) -> Bool {
        connected && count < maximumContinues && cursorAdvanced && savedRows && !isFutureDated(strapNewest, now: now)
    }
}

enum StrapClock {
    static func needsSetting(device: Int, now: Int) -> Bool { abs(now - device) >= 2 }

    static func reference(from parsed: ParsedFrame, now: Int) -> ClockRef? {
        guard parsed.ok, parsed.crcOK != false, let device = parsed.parsed["clock"]?.intValue else { return nil }
        return ClockRef(device: device, wall: now)
    }
}

/// Two bonds in a row that die within eight seconds mean the pairing itself is stale.
struct BondLoopDetector {
    private(set) var tripped = false
    private var timeouts = 0
    mutating func connectionEnded(bonded: Bool, secondsSinceBond: TimeInterval?, timedOut: Bool) -> Bool {
        guard bonded, timedOut, let secondsSinceBond, secondsSinceBond <= 8 else { timeouts = 0; return false }
        timeouts += 1
        guard !tripped, timeouts >= 2 else { return false }
        tripped = true
        return true
    }
    mutating func reset() { timeouts = 0; tripped = false }
}

/// Counts consecutive refused or unanswered handshakes until reconnecting stops being useful.
struct BondRefusals {
    static let refusedLimit = 5
    static let unansweredLimit = 3
    private(set) var count = 0
    private(set) var gaveUp = false
    mutating func record(limit: Int) -> Bool {
        count += 1
        guard !gaveUp, count >= limit else { return false }
        gaveUp = true
        return true
    }
    mutating func reset() { count = 0; gaveUp = false }
}

/// When to reissue a reconnect that never times out on its own.
public enum ReconnectStep: Equatable, Sendable {
    case now
    case after(TimeInterval)

    public static func next(secondsSinceLastRequest: TimeInterval?) -> ReconnectStep {
        guard let since = secondsSinceLastRequest, since < 2 else { return .now }
        return .after(30 - max(0, since))
    }
}
