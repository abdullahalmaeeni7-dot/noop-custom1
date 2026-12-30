import Foundation
import WhoopProtocol

/// The commands this app sends to a strap. Opcodes, payloads and framing are NOOP's
/// (`Strand/BLE/Commands.swift`, PolyForm Noncommercial 1.0.0, Copyright 2026 NoopApp).
/// Destructive opcodes (reboot, power cycle, configuration writes) are deliberately absent.
public enum StrapCommand: UInt8, CaseIterable, Sendable {
    case toggleRealtimeHR = 3
    case reportVersionInfo = 7
    case setClock = 10
    case getClock = 11
    case sendHistoricalData = 22
    case historicalDataResult = 23
    case getBatteryLevel = 26
    case getDataRange = 34
    case getHelloHarvard = 35
    case sendR10R11Realtime = 63
    case getAdvertisingName = 76

    /// The subset NOOP has WHOOP 5.0 / MG framing for.
    var isSupportedOnWhoop5: Bool {
        switch self {
        case .toggleRealtimeHR, .setClock, .getClock, .sendHistoricalData, .historicalDataResult: return true
        default: return false
        }
    }

    func frame(seq: UInt8, payload: [UInt8], family: DeviceFamily) -> [UInt8] {
        switch family {
        case .whoop4: return whoop4Frame(seq: seq, payload: payload)
        case .whoop5: return puffinCommandFrame(cmd: rawValue, seq: seq, payload: payload)
        }
    }

    /// `AA`, length, header CRC-8, `[35, seq, opcode, payload…]`, payload CRC-32.
    private func whoop4Frame(seq: UInt8, payload: [UInt8]) -> [UInt8] {
        let inner: [UInt8] = [35, seq, rawValue] + payload
        let length = UInt16(inner.count + 4)
        let lengthBytes = [UInt8(length & 0xFF), UInt8(length >> 8)]
        let checksum = crc32(inner)
        let trailer = (0..<4).map { UInt8((checksum >> (8 * UInt32($0))) & 0xFF) }
        return [0xAA] + lengthBytes + [crc8(lengthBytes)] + inner + trailer
    }

    /// Unix seconds, little endian, then subseconds.
    static func clockPayload(_ unix: UInt32) -> [UInt8] {
        (0..<4).map { UInt8((unix >> (8 * UInt32($0))) & 0xFF) } + [0, 0, 0, 0]
    }

    /// Some WHOOP 4.0 firmware accepts only this nine-byte form, so both are sent.
    static func legacyClockPayload(_ unix: UInt32) -> [UInt8] { clockPayload(unix) + [0] }
}
