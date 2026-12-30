import XCTest
import WHOOPCore

final class HeartRateZonesTests: XCTestCase {
    private func samples(_ rates: [Double], every seconds: Double = 60) -> [HeartRateSample] {
        rates.enumerated().map { HeartRateSample(timestamp: Date(timeIntervalSince1970: 1_000_000 + Double($0.offset) * seconds), bpm: $0.element) }
    }

    func testEachMinuteCountsTowardTheZoneOfItsReading() {
        // Of a 200 bpm maximum: resting, then the lower edge of zones 1 to 5.
        XCTAssertEqual(HeartRateZones.minutes(samples([60, 100, 120, 140, 160, 180, 60]), maximum: 200), [1, 1, 1, 1, 1])
        XCTAssertEqual(HeartRateZones.minutes(samples([230, 230]), maximum: 200), [0, 0, 0, 0, 1])
    }

    func testGapsAndMissingDataAddNothing() {
        XCTAssertEqual(HeartRateZones.minutes(samples([150, 150], every: 600), maximum: 200), [0, 0, 0, 0, 0])
        XCTAssertEqual(HeartRateZones.minutes([], maximum: 200), [0, 0, 0, 0, 0])
        XCTAssertEqual(HeartRateZones.minutes(samples([150, 150]), maximum: 0), [0, 0, 0, 0, 0])
    }

    func testMaximumFollowsAge() {
        XCTAssertEqual(HeartRateZones.maximum(age: 30), 190)
        XCTAssertEqual(HeartRateZones.maximum(age: nil), 190)
        XCTAssertEqual(HeartRateZones.maximum(age: 5), 210)
    }
}
