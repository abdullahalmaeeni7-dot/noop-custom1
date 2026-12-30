import Foundation

/// Something the wearer can act on. Messages are plain English keys the app can translate.
public enum StrapProblem: Equatable, Sendable {
    case refusedPairing
    case handshakeUnanswered
    case stalePairing
    case wentQuiet
    case noStoredHistory
    case clockInFuture
    case couldNotSave
    case undecodedRecords

    /// Reconnecting on its own will not fix these.
    public var needsPairingAgain: Bool { self == .refusedPairing || self == .handshakeUnanswered || self == .stalePairing }

    public var message: String {
        switch self {
        case .refusedPairing, .stalePairing:
            return "Your strap is refusing to pair. Close the official WHOOP app, open iPhone Settings › Bluetooth, tap the info button next to your WHOOP and choose Forget This Device. Then tap the top of the strap until its lights flash blue and search again."
        case .handshakeUnanswered:
            return "Live heart rate works, but your strap is not answering the secure handshake, so stored data cannot sync. Put the strap in pairing mode (tap it until the lights flash blue) and connect again."
        case .wentQuiet:
            return "Sync was interrupted because the strap went quiet. It will try again automatically."
        case .noStoredHistory:
            return "Your strap has no stored readings to send. Charge it fully, wear it, and keep the app connected so its clock stays set."
        case .clockInFuture:
            return "Your strap’s clock is set in the future, so its stored readings cannot be placed on the right day. Charge it fully, then reconnect."
        case .couldNotSave:
            return "Readings could not be saved on this iPhone. Free up some storage and sync again. Your strap still has them."
        case .undecodedRecords:
            return "Some stored records use a format this app cannot read yet. Their raw data was kept."
        }
    }
}

public struct StrapReading: Equatable, Sendable {
    public var bpm: Int
    public var date: Date
}

/// Everything a screen may show about the strap.
public struct StrapState: Equatable, Sendable {
    public var model: StrapModel?
    public var isConnected = false
    /// The encrypted link exists, so commands and stored history work.
    public var isBonded = false
    public var canSync = false
    public var isSyncing = false
    public var syncedChunks = 0
    public var lastSyncedAt: Date?
    public var hasMoreHistory = false
    public var strapNewestRecord: Date?
    public var reading: StrapReading?
    public var isOnWrist: Bool?
    public var batteryPercent: Double?
    public var isCharging: Bool?
    public var problem: StrapProblem?
    /// Reconnecting stopped because it cannot succeed until the wearer pairs again.
    public var reconnectPaused = false
    public init() {}
}
