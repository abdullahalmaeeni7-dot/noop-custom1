import Foundation
import WhoopProtocol

/// The two strap generations the connection supports.
public enum StrapModel: String, CaseIterable, Sendable {
    case whoop4 = "WHOOP 4.0"
    case whoop5 = "WHOOP 5.0 / MG"

    public var serviceUUID: String {
        self == .whoop4 ? "61080001-8d6d-82b8-614a-1c8cb0f8dcc6" : "fd4b0001-cce1-4033-93ce-002d5875f58a"
    }
    public var other: StrapModel { self == .whoop4 ? .whoop5 : .whoop4 }
    var family: DeviceFamily { self == .whoop4 ? .whoop4 : .whoop5 }
    var command: StrapChannel { self == .whoop4 ? .whoop4Command : .whoop5Command }

    /// The generation whose service was actually found on a connected strap.
    public init?(serviceUUIDs: [String]) {
        let found = Set(serviceUUIDs.map { $0.lowercased() })
        guard let model = [StrapModel.whoop5, .whoop4].first(where: { found.contains($0.serviceUUID) }) else { return nil }
        self = model
    }
}

/// Every Bluetooth characteristic the connection uses. The raw value is its UUID.
public enum StrapChannel: String, CaseIterable, Sendable {
    case whoop4Command = "61080002-8d6d-82b8-614a-1c8cb0f8dcc6"
    case whoop4Responses = "61080003-8d6d-82b8-614a-1c8cb0f8dcc6"
    case whoop4Events = "61080004-8d6d-82b8-614a-1c8cb0f8dcc6"
    case whoop4Data = "61080005-8d6d-82b8-614a-1c8cb0f8dcc6"
    case whoop5Command = "fd4b0002-cce1-4033-93ce-002d5875f58a"
    case whoop5Responses = "fd4b0003-cce1-4033-93ce-002d5875f58a"
    case whoop5Events = "fd4b0004-cce1-4033-93ce-002d5875f58a"
    case whoop5Data = "fd4b0005-cce1-4033-93ce-002d5875f58a"
    case whoop5Extra = "fd4b0007-cce1-4033-93ce-002d5875f58a"
    case heartRate = "2A37"
    case battery = "2A19"

    public init?(uuid: String) {
        guard let match = Self.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(uuid) == .orderedSame }) else { return nil }
        self = match
    }

    public var serviceUUID: String {
        switch self {
        case .whoop4Command, .whoop4Responses, .whoop4Events, .whoop4Data: return StrapModel.whoop4.serviceUUID
        case .whoop5Command, .whoop5Responses, .whoop5Events, .whoop5Data, .whoop5Extra: return StrapModel.whoop5.serviceUUID
        case .heartRate: return "180D"
        case .battery: return "180F"
        }
    }

    /// WHOOP 5.0 / MG refuses these until the encrypted link exists, and asking early can wedge it.
    var needsBondFirst: Bool {
        switch self {
        case .whoop5Responses, .whoop5Events, .whoop5Data, .whoop5Extra: return true
        default: return false
        }
    }
    var isCommand: Bool { self == .whoop4Command || self == .whoop5Command }
}

public enum StrapWriteFailure: Error, Equatable, Sendable {
    /// The strap refused because the link is not paired.
    case notPaired
    case other(String)
}

/// The Bluetooth operations a session needs. The app implements it with CoreBluetooth; tests
/// implement it with a simulated strap.
@MainActor
public protocol StrapTransport: AnyObject {
    var isLinked: Bool { get }
    func write(_ bytes: [UInt8], to channel: StrapChannel, confirmed: Bool)
    func isNotifying(_ channel: StrapChannel) -> Bool
    func setNotify(_ enabled: Bool, for channel: StrapChannel)
    func read(_ channel: StrapChannel)
    /// Drops the link so the normal reconnect path opens a fresh one.
    func resetLink()
}

@MainActor
public final class StrapTimer {
    private var action: (@MainActor () -> Void)?
    public init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    public func cancel() { action = nil }
    public func fire() { let run = action; action = nil; run?() }
}

@MainActor
public protocol StrapScheduler: AnyObject {
    var now: Date { get }
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> StrapTimer
}

@MainActor
public final class MainQueueScheduler: StrapScheduler {
    public init() {}
    public var now: Date { Date() }
    public func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> StrapTimer {
        let timer = StrapTimer(action)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { timer.fire() } }
        return timer
    }
}
