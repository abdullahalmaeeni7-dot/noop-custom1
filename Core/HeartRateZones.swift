import Foundation

/// Time spent in the five usual heart-rate zones: 50, 60, 70, 80 and 90 percent of the maximum.
public enum HeartRateZones {
    /// The common age estimate, or 190 when the age is unknown.
    public static func maximum(age: Int?) -> Double {
        age.map { min(210, max(130, 220 - Double($0))) } ?? 190
    }

    /// Minutes in zones 1 to 5. A gap longer than 90 seconds between readings is not counted.
    public static func minutes(_ samples: [HeartRateSample], maximum: Double) -> [Double] {
        var seconds = [Double](repeating: 0, count: 5)
        guard maximum > 0 else { return seconds }
        for (sample, next) in zip(samples, samples.dropFirst()) {
            let gap = next.timestamp.timeIntervalSince(sample.timestamp), share = sample.bpm / maximum
            guard gap > 0, gap <= 90, share.isFinite, share >= 0.5 else { continue }
            seconds[min(4, Int((share - 0.5) * 10 + 1e-9))] += gap
        }
        return seconds.map { $0 / 60 }
    }
}
