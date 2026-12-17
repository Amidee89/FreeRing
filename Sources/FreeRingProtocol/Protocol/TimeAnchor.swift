import Foundation

/// A `(ringTime, utc)` clock correlation point, optionally bounded by reboot epochs.
public struct RingTimeAnchor: Codable, Equatable, Sendable {
    public let ringTimeMs: Int64
    public let utcMs: Int64
    public let bootEpoch: Int
    public let lowBatteryReboot: Bool
    public let source: String

    public init(
        ringTimeMs: Int64,
        utcMs: Int64,
        bootEpoch: Int = 0,
        lowBatteryReboot: Bool = false,
        source: String = "sync"
    ) {
        self.ringTimeMs = ringTimeMs
        self.utcMs = utcMs
        self.bootEpoch = bootEpoch
        self.lowBatteryReboot = lowBatteryReboot
        self.source = source
    }

    public func resolveUTCDate(forRingTimeMs eventRingTimeMs: Int64) -> Date {
        let deltaMs = eventRingTimeMs - ringTimeMs
        return Date(timeIntervalSince1970: Double(utcMs + deltaMs) / 1000.0)
    }
}

/// Resolves ring monotonic clock timestamps (deciseconds or milliseconds) into UTC dates across syncs & reboots.
public struct RingTimeResolver: Codable, Sendable {
    public private(set) var anchors: [RingTimeAnchor] = []
    public private(set) var currentBootEpoch: Int = 0

    public init(anchors: [RingTimeAnchor] = []) {
        self.anchors = anchors
    }

    public mutating func recordAnchor(_ anchor: RingTimeAnchor) {
        // Deduplicate closely matching anchors within the same epoch
        if let last = anchors.last,
           last.bootEpoch == anchor.bootEpoch,
           abs(last.ringTimeMs - anchor.ringTimeMs) < 1000,
           abs(last.utcMs - anchor.utcMs) < 2000 {
            anchors[anchors.count - 1] = anchor
            return
        }
        anchors.append(anchor)
        anchors.sort {
            if $0.utcMs != $1.utcMs { return $0.utcMs < $1.utcMs }
            return $0.ringTimeMs < $1.ringTimeMs
        }
    }

    public mutating func noteRebootDetected() {
        currentBootEpoch += 1
    }

    /// Converts raw decisecond ring timestamp (`u32 * 100` ms) using the closest valid anchor.
    public func resolveDate(deciseconds: UInt32, fallbackUtcMs: Int64? = nil) -> Date? {
        resolveDate(ringTimeMs: Int64(deciseconds) * 100, fallbackUtcMs: fallbackUtcMs)
    }

    public func resolveDate(ringTimeMs: Int64, fallbackUtcMs: Int64? = nil) -> Date? {
        guard !anchors.isEmpty else {
            if let fallbackUtcMs {
                return Date(timeIntervalSince1970: Double(fallbackUtcMs) / 1000.0)
            }
            return nil
        }

        // Prefer anchors whose ringTimeMs is close & sane relative to the event
        // Specifically avoid anchors separated by a ring reboot where delta exceeds ±45 days.
        let maxPlausibleSpanMs: Int64 = 45 * 24 * 3600 * 1000
        var bestAnchor = anchors.last!
        var bestDistance = abs(ringTimeMs - bestAnchor.ringTimeMs)

        for candidate in anchors.reversed() {
            let diff = abs(ringTimeMs - candidate.ringTimeMs)
            if diff <= maxPlausibleSpanMs && diff <= bestDistance {
                bestAnchor = candidate
                bestDistance = diff
            }
        }

        // Handle 32-bit decisecond wrap (~4971 days, rare) or boot-reset fallback
        let resolvedMs = bestAnchor.utcMs + (ringTimeMs - bestAnchor.ringTimeMs)
        let date = Date(timeIntervalSince1970: Double(resolvedMs) / 1000.0)
        // Sanity check date year bounds (2018..2040)
        let ts = date.timeIntervalSince1970
        if ts >= 1_514_764_800 && ts <= 2_208_988_800 {
            return date
        }
        if let fallbackUtcMs {
            return Date(timeIntervalSince1970: Double(fallbackUtcMs) / 1000.0)
        }
        return nil
    }

    /// Oura's physiological day key (`YYYY-MM-DD`) shifts midnight to `04:00` local time
    /// so daytime activity up to 4am belongs cleanly to the waking day.
    public static func ouraDayKey(for date: Date, calendar: Calendar = .current) -> String {
        let shifted = date.addingTimeInterval(-4 * 3600)
        let comps = calendar.dateComponents([.year, .month, .day], from: shifted)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    /// Parses a `YYYY-MM-DD` day key into local midnight `Date`.
    public static func date(fromDayKey dayKey: String, calendar: Calendar = .current) -> Date? {
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var comps = DateComponents()
        comps.year = parts[0]
        comps.month = parts[1]
        comps.day = parts[2]
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        return calendar.date(from: comps)
    }

    /// Overnight sleep capture window matching HealthKit (`18:00` prior evening through `14:00` on `dayKey`).
    /// Prevents Oura's `04:00 AM` activity boundary from splitting a night's sleep in half.
    public static func sleepWindowBoundsMs(for dayKey: String, calendar: Calendar = .current) -> (startMs: Int64, endMs: Int64)? {
        guard let midnight = date(fromDayKey: dayKey, calendar: calendar),
              let start = calendar.date(byAdding: .hour, value: -6, to: midnight),
              let end = calendar.date(byAdding: .hour, value: 14, to: midnight) else {
            return nil
        }
        return (
            Int64((start.timeIntervalSince1970 * 1000.0).rounded()),
            Int64((end.timeIntervalSince1970 * 1000.0).rounded())
        )
    }

    /// Start of the `04:00 AM` local Oura activity day in Unix epoch ms.
    public static func ouraDayStartMs(for dayKey: String, calendar: Calendar = .current) -> Int64? {
        guard let midnight = date(fromDayKey: dayKey, calendar: calendar),
              let start = calendar.date(byAdding: .hour, value: 4, to: midnight) else {
            return nil
        }
        return Int64((start.timeIntervalSince1970 * 1000.0).rounded())
    }

    /// Maps an evening or overnight timestamp (`18:00..17:59`) to the morning sleep day key (`YYYY-MM-DD`).
    public static func sleepDayKey(for date: Date, calendar: Calendar = .current) -> String {
        let shifted = date.addingTimeInterval(6 * 3600)
        let comps = calendar.dateComponents([.year, .month, .day], from: shifted)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }
}

/// Evaluates whether user inactivity has exceeded the auto-return-to-today threshold (> 10 minutes by default).
public enum InactivityResetPolicy {
    public static let defaultThresholdSeconds: TimeInterval = 10 * 60
    public static let lastActivityDefaultsKey = "freering.lastUserActivityEpoch"

    /// Returns `true` when `lastActivity` is missing or elapsed inactivity strictly exceeds `thresholdSeconds`.
    public static func shouldResetToToday(
        lastActivity: Date?,
        now: Date = Date(),
        thresholdSeconds: TimeInterval = defaultThresholdSeconds
    ) -> Bool {
        guard let lastActivity else { return true }
        return now.timeIntervalSince(lastActivity) > thresholdSeconds
    }
}
