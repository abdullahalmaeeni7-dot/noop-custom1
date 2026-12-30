import Foundation
import WhoopProtocol

/// Bluetooth SIG heart-rate measurement (0x2A37), as parsed by NOOP.
enum StandardHeartRate {
    struct Reading: Equatable {
        var bpm: Int
        var rrMilliseconds: [Int]
        var rrRawTicks: [Int]
        var contact: StandardHRContact

        /// WHOOP 5.0 / MG already sends milliseconds in the interval field; WHOOP 4.0 follows the
        /// profile's 1/1024-second unit.
        func intervals(family: DeviceFamily) -> [Int] { family == .whoop5 ? rrRawTicks : rrMilliseconds }
    }

    static func parse(_ data: [UInt8]) -> Reading? {
        guard let flags = data.first else { return nil }
        var index = 1
        let bpm: Int
        if flags & 0x01 != 0 {
            guard index + 1 < data.count else { return nil }
            bpm = Int(data[index]) | (Int(data[index + 1]) << 8); index += 2
        } else {
            guard index < data.count else { return nil }
            bpm = Int(data[index]); index += 1
        }
        if flags & 0x08 != 0 { index += 2 }
        var milliseconds: [Int] = [], ticks: [Int] = []
        if flags & 0x10 != 0 {
            while index + 1 < data.count {
                let raw = Int(data[index]) | (Int(data[index + 1]) << 8)
                ticks.append(raw)
                milliseconds.append(Int((Double(raw) / 1024.0 * 1000.0).rounded()))
                index += 2
            }
        }
        return Reading(bpm: bpm, rrMilliseconds: milliseconds, rrRawTicks: ticks,
                       contact: .fromMeasurementFlags(flags))
    }

    static func isReadable(bpm: Int, contact: StandardHRContact) -> Bool {
        (30...220).contains(bpm) && contact != .supportedNotDetected
    }
}

/// Holds the shown rate through a momentary dropout and clears it after three in a row.
struct HeartRateDropout {
    private var unreadable = 0
    mutating func shouldClear(bpm: Int, contact: StandardHRContact) -> Bool {
        guard !StandardHeartRate.isReadable(bpm: bpm, contact: contact) else { unreadable = 0; return false }
        unreadable += 1
        return unreadable == 3
    }
}
