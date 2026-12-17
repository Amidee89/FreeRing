import Foundation
import FreeRingProtocol

public struct SleepEpoch: Identifiable, Equatable, Codable, Sendable {
    public var id: Int64 { timestampMs }
    public let timestampMs: Int64
    public let stage: SleepStageCategory
    public let confidence: Float
    public let hrBpm: Float?
    public let rmssdMs: Float?
    public let breathRateRpm: Float?
    public let tempCelsius: Double?
    public let spo2Percent: Float?
    public let apneaProb: Float?

    public init(
        timestampMs: Int64,
        stage: SleepStageCategory,
        confidence: Float = 1.0,
        hrBpm: Float? = nil,
        rmssdMs: Float? = nil,
        breathRateRpm: Float? = nil,
        tempCelsius: Double? = nil,
        spo2Percent: Float? = nil,
        apneaProb: Float? = nil
    ) {
        self.timestampMs = timestampMs
        self.stage = stage
        self.confidence = confidence
        self.hrBpm = hrBpm
        self.rmssdMs = rmssdMs
        self.breathRateRpm = breathRateRpm
        self.tempCelsius = tempCelsius
        self.spo2Percent = spo2Percent
        self.apneaProb = apneaProb
    }
}

public struct StepBucket: Identifiable, Equatable, Codable, Sendable {
    public var id: Int64 { startMs }
    public let startMs: Int64
    public let endMs: Int64
    public let steps: Float

    public init(startMs: Int64, endMs: Int64, steps: Float) {
        self.startMs = startMs
        self.endMs = endMs
        self.steps = steps
    }
}

/// A contiguous time interval attributed to a single sleep stage (`Deep`, `Light/Core`, `REM`, `Awake`).
public struct SleepStageInterval: Identifiable, Equatable, Codable, Sendable {
    public var id: String { "\(Int64((startDate.timeIntervalSince1970 * 1000).rounded()))_\(stage.rawValue)" }
    public let stage: SleepStageCategory
    public let startDate: Date
    public let endDate: Date

    public var durationMinutes: Double {
        max(0, endDate.timeIntervalSince(startDate) / 60.0)
    }

    public init(stage: SleepStageCategory, startDate: Date, endDate: Date) {
        self.stage = stage
        self.startDate = startDate
        self.endDate = endDate
    }
}

/// 1-minute resolution agreement summary comparing Ring vs external (Apple Watch) sleep hypnograms.
public struct HypnogramAgreementResult: Equatable, Sendable {
    public let overlapStart: Date
    public let overlapEnd: Date
    public let comparedMinutes: Int
    public let matchedMinutes: Int
    public let sleepWakeMatchedMinutes: Int

    public var agreementPercent: Double {
        comparedMinutes > 0 ? (Double(matchedMinutes) / Double(comparedMinutes)) * 100.0 : 0
    }

    public var sleepWakeAgreementPercent: Double {
        comparedMinutes > 0 ? (Double(sleepWakeMatchedMinutes) / Double(comparedMinutes)) * 100.0 : 0
    }
}

public struct SleepNapSession: Identifiable, Equatable, Codable, Sendable {
    public var id: Int64 { startMs }
    public let startMs: Int64
    public let endMs: Int64
    public let durationMinutes: Int

    public init(startMs: Int64, endMs: Int64, durationMinutes: Int) {
        self.startMs = startMs
        self.endMs = endMs
        self.durationMinutes = durationMinutes
    }
}

public struct OvernightHrvWindow: Identifiable, Equatable, Sendable {
    public var id: Int64 { timestampMs }
    public let timestampMs: Int64
    public let rmssdMs: Double?
    public let sdnnMs: Double?
    public let hrBpm: Double?

    public var date: Date {
        Date(timeIntervalSince1970: Double(timestampMs) / 1000.0)
    }

    public init(timestampMs: Int64, rmssdMs: Double?, sdnnMs: Double?, hrBpm: Double?) {
        self.timestampMs = timestampMs
        self.rmssdMs = rmssdMs
        self.sdnnMs = sdnnMs
        self.hrBpm = hrBpm
    }
}

public struct PeriodAggregateSummary: Equatable, Sendable {
    public let label: String
    public let startDayKey: String
    public let endDayKey: String
    public let expectedDaysCount: Int
    public let daysWithData: Int
    public let sleepNightsCount: Int
    public let activeDaysCount: Int
    public let totalSteps: Int
    public let averageSteps: Int
    public let averageSleepMinutes: Int
    public let averageDeepMinutes: Int
    public let averageLightMinutes: Int
    public let averageRemMinutes: Int
    public let averageAwakeMinutes: Int
    public let averageEfficiencyPercent: Double?
    public let averageBdi: Double?
    public let averageSleepingHrBpm: Double?
    public let averageRestingHrBpm: Double?
    public let averageHrvMs: Double?
    public let averageBreathRateRpm: Double?
    public let averageSpo2Percent: Double?
    public let averageSkinTempCelsius: Double?
    public let averageTempDeltaCelsius: Double?
    public let averageActiveCaloriesKcal: Double
    public let averageTotalCaloriesKcal: Double
    public let averageMet: Double?
    public let averageSedentaryMinutes: Int
    public let averageLowActivityMinutes: Int
    public let averageMediumActivityMinutes: Int
    public let averageHighActivityMinutes: Int
    public let averageNonWearMinutes: Int
    public let averageDaytimeHrBpm: Double?
    public let averageDaytimeHrvMs: Double?
    public let averageStressedMinutes: Double?
    public let averageRestoredMinutes: Double?
    public let averageStrainScore: Double?
    public let averageCvaPwv: Double?
    public let totalNapsCount: Int
    public let averageNapMinutes: Int
    public let averageHourlySteps: [Int]
    public let daySummaries: [DailyMetricsSummary]
}

/// Rolling personal biomarker baseline aggregated from strictly prior days (standard 3–14 day trailing median).
public struct PersonalBaselines: Equatable, Codable, Sendable {
    public var windowDays: Int = 14
    public var targetCalibrationNights: Int = 7
    public var nightsSampled: Int = 0
    public var restingHrBaselineBpm: Double?
    public var restingHrDeltaBpm: Double?
    public var hrvBaselineMs: Double?
    public var hrvDeltaPercent: Double?
    public var skinTempBaselineCelsius: Double?
    public var breathRateBaselineRpm: Double?
    public var breathRateDeltaRpm: Double?
    public var sleepDurationBaselineMinutes: Double?
    public var sleepDurationDeltaMinutes: Double?

    public init() {}

    public var isCalibrating: Bool { nightsSampled < targetCalibrationNights }
    public var isReadyForComparison: Bool { nightsSampled >= 3 }
}

public struct DailyMetricsSummary: Equatable, Codable, Sendable {
    public let dayKey: String

    // Sleep summary
    public var bedtimeStartMs: Int64?
    public var bedtimeEndMs: Int64?
    public var sleepEpochs: [SleepEpoch] = []
    public var totalSleepMinutes: Int = 0
    public var remMinutes: Int = 0
    public var deepMinutes: Int = 0
    public var lightMinutes: Int = 0
    public var awakeMinutes: Int = 0
    public var averageSleepingHrBpm: Double?
    public var lowestSleepingHrBpm: Double?
    public var averageHrvMs: Double?
    public var averageBreathRateRpm: Double?
    public var averageSpo2Percent: Double?
    public var skinTempDeltaCelsius: Double?
    public var skinTempMedianCelsius: Double?
    public var estimatedBdi: Double?
    public var hrNadirTimestampMs: Int64?
    public var naps: [SleepNapSession] = []

    public var sleepEfficiencyPercent: Double? {
        guard let bs = bedtimeStartMs, let be = bedtimeEndMs, be > bs, totalSleepMinutes > 0 else { return nil }
        let timeInBed = Double(be - bs) / 60_000.0
        return min(100.0, (Double(totalSleepMinutes) / max(1.0, timeInBed)) * 100.0)
    }

    // Activity summary
    public var estimatedSteps: Int = 0
    public var stepBuckets: [StepBucket] = []
    public var metSamplesCount: Int = 0
    public var averageMet: Double?
    public var sedentaryMinutes: Int = 0
    public var lowActivityMinutes: Int = 0
    public var mediumActivityMinutes: Int = 0
    public var highActivityMinutes: Int = 0
    public var nonWearMinutes: Int = 0
    public var activeCaloriesKcal: Double = 0
    public var totalCaloriesKcal: Double = 0

    // Daytime vitals & Stress
    public var daytimeHrMedianBpm: Double?
    public var daytimeHrvMedianMs: Double?
    public var stressedMinutes: Double?
    public var restoredMinutes: Double?
    public var stressResilienceScore: Double?
    public var symptomRadarScore: Double?
    public var dailyCvaPwv: Double?

    // Inference source metadata & personal baseline context
    public var modelUsed: [String] = []
    public var eventCount: Int = 0
    public var schemaVersion: Int?
    public var baselines: PersonalBaselines?

    public static let currentSchemaVersion = 7

    public init(dayKey: String) {
        self.dayKey = dayKey
    }
}

public struct HrExcursion: Identifiable, Equatable, Codable, Sendable {
    public var id: Int64 { startMs }
    public let startMs: Int64
    public let endMs: Int64
    public let kind: ExcursionKind
    public let peakOrNadirBpm: Double
    public let durationMinutes: Int

    public enum ExcursionKind: String, Codable, Sendable {
        case elevatedRestingHr = "Elevated Resting HR"
        case lowRestingHr = "Low Resting HR"
    }

    public init(
        startMs: Int64,
        endMs: Int64,
        kind: ExcursionKind,
        peakOrNadirBpm: Double,
        durationMinutes: Int
    ) {
        self.startMs = startMs
        self.endMs = endMs
        self.kind = kind
        self.peakOrNadirBpm = peakOrNadirBpm
        self.durationMinutes = durationMinutes
    }
}

#if DEBUG
public typealias OpenScienceHrExcursion = HrExcursion
#endif

public struct UserBiometricsProfile: Equatable, Codable, Sendable {
    public var ageYears: Int
    public var biologicalSex: BiologicalSex
    public var heightCm: Double
    public var weightKg: Double
    public var ringGeneration: Int
    public var ringSize: Int

    public init(
        ageYears: Int = 34,
        biologicalSex: BiologicalSex = .male,
        heightCm: Double = 175,
        weightKg: Double = 72,
        ringGeneration: Int = 4,
        ringSize: Int = 10
    ) {
        self.ageYears = ageYears
        self.biologicalSex = biologicalSex
        self.heightCm = heightCm
        self.weightKg = weightKg
        self.ringGeneration = ringGeneration
        self.ringSize = ringSize
    }

    public var bmi: Double {
        let m = max(1.0, heightCm / 100.0)
        return weightKg / (m * m)
    }

    public enum BiologicalSex: Int, Codable, CaseIterable, Sendable {
        case female = -1
        case other = 0
        case male = 1

        public var label: String {
            switch self {
            case .female: return "Female"
            case .other: return "Other"
            case .male: return "Male"
            }
        }
    }
}

/// Computes physiological biomarkers from decoded records cleanly in pure Swift (used as immediate metrics & model fallback).
public enum HealthMetricsEngine {

    private static func singleWindowRMSSD(_ seq: ArraySlice<IbiAmplitudeSample>, minPairs: Int) -> Double? {
        guard seq.count >= 2 else { return nil }
        var sumSqDiff = 0.0
        var pairs = 0
        var prevSample = seq[seq.startIndex]
        for currSample in seq.dropFirst() {
            let dt = currSample.timestampMs - prevSample.timestampMs
            let prev = Double(prevSample.ibiMs)
            let curr = Double(currSample.ibiMs)
            // Only adjacent beats (0 < gap < 2.2s) and < 25% beat-to-beat jump to suppress ectopics/motion artifacts
            if dt > 0 && dt < 2200 && abs(curr - prev) / max(prev, 1) < 0.25 {
                let d = curr - prev
                sumSqDiff += d * d
                pairs += 1
            }
            prevSample = currSample
        }
        guard pairs >= minPairs else { return nil }
        return sqrt(sumSqDiff / Double(pairs))
    }

    private static func singleWindowSDNN(_ arr: [IbiAmplitudeSample], minCount: Int) -> Double? {
        let vals = arr.map { Double($0.ibiMs) }
        guard let med = median(vals), med > 0 else { return nil }
        let clean = vals.filter { abs($0 - med) <= 0.25 * med }
        guard clean.count >= minCount else { return nil }
        let mean = clean.reduce(0, +) / Double(clean.count)
        let varSum = clean.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
        return sqrt(varSum / Double(clean.count - 1))
    }

    /// Computes RMSSD (ms) from a chronologically sorted sequence of valid IBIs (`0x60`/`0x71`/`0x80`) with ectopic filtering.
    /// Uses 5-minute window RMSSD averaging when >= 3 windows have sufficient beat pairs,
    /// falling back cleanly to global beat-pair RMSSD on sparse segments.
    public static func computeRMSSD(ibis: [IbiAmplitudeSample]) -> Double? {
        let valid = ibis
            .filter { $0.ibiMs >= 300 && $0.ibiMs <= 2000 && $0.validity == 1 }
            .sorted { $0.timestampMs < $1.timestampMs }
        guard valid.count >= 2 else { return nil }

        var buckets: [Int64: [IbiAmplitudeSample]] = [:]
        for s in valid {
            buckets[s.timestampMs / 300_000, default: []].append(s)
        }
        let binRmssds = buckets.keys.sorted().compactMap { key -> Double? in
            guard let arr = buckets[key] else { return nil }
            return singleWindowRMSSD(arr[...], minPairs: 15)
        }
        if binRmssds.count >= 3 {
            return binRmssds.reduce(0, +) / Double(binRmssds.count)
        }
        return singleWindowRMSSD(valid[...], minPairs: 1)
    }

    /// Computes clean 5-minute windowed SDNN (ms, +/- 25% local median artifact trimming) for cross-system comparison
    /// against Apple Watch / HealthKit `.heartRateVariabilitySDNN`.
    public static func computeWindowedSDNN(ibis: [IbiAmplitudeSample]) -> Double? {
        let valid = ibis
            .filter { $0.ibiMs >= 300 && $0.ibiMs <= 2000 && $0.validity == 1 }
            .sorted { $0.timestampMs < $1.timestampMs }
        guard valid.count >= 10 else { return nil }

        var buckets: [Int64: [IbiAmplitudeSample]] = [:]
        for s in valid {
            buckets[s.timestampMs / 300_000, default: []].append(s)
        }
        let binSdnns = buckets.keys.sorted().compactMap { key -> Double? in
            guard let arr = buckets[key] else { return nil }
            return singleWindowSDNN(arr, minCount: 20)
        }
        if binSdnns.count >= 3 {
            return binSdnns.reduce(0, +) / Double(binSdnns.count)
        }
        return singleWindowSDNN(valid, minCount: 10)
    }

    /// Computes aligned 5-minute nocturnal RMSSD, SDNN, and HR series across `(bedtimeStartMs, bedtimeEndMs)`
    /// so UI charts and HealthKit sync can toggle seamlessly between both HRV calculation methods.
    public static func computeOvernightHrvSeries(
        from records: [DecodedRingRecord],
        bedtimeStartMs: Int64?,
        bedtimeEndMs: Int64?
    ) -> [OvernightHrvWindow] {
        var validIbis: [IbiAmplitudeSample] = []
        var periodFallback: [Int64: (rmssd: Double?, hr: Double?)] = [:]

        for rec in records {
            switch rec {
            case .ibiAndAmplitude(let s, _):
                guard s.validity == 1 && s.ibiMs >= 300 && s.ibiMs <= 2000 else { continue }
                if let bs = bedtimeStartMs, let be = bedtimeEndMs, be > bs {
                    guard s.timestampMs >= bs - 15 * 60_000 && s.timestampMs <= be + 15 * 60_000 else { continue }
                }
                validIbis.append(s)
            case .sleepPeriodInfo(let sp):
                if let bs = bedtimeStartMs, let be = bedtimeEndMs, be > bs {
                    guard sp.timestampMs >= bs - 15 * 60_000 && sp.timestampMs <= be + 15 * 60_000 else { continue }
                }
                let bin = (sp.timestampMs / 300_000) * 300_000
                let rm = sp.rmssdMs > 0 ? Double(sp.rmssdMs) : nil
                let hr = sp.averageHrBpm >= 30 && sp.averageHrBpm <= 160 ? Double(sp.averageHrBpm) : nil
                periodFallback[bin] = (rm, hr)
            default:
                break
            }
        }

        validIbis.sort { $0.timestampMs < $1.timestampMs }
        var bins: [Int64: [IbiAmplitudeSample]] = [:]
        for s in validIbis {
            bins[(s.timestampMs / 300_000) * 300_000, default: []].append(s)
        }

        let allKeys = Set(bins.keys).union(periodFallback.keys).sorted()
        var series: [OvernightHrvWindow] = []
        series.reserveCapacity(allKeys.count)
        for key in allKeys {
            let ibis = bins[key] ?? []
            let rmssd = ibis.count >= 6
                ? singleWindowRMSSD(ibis[...], minPairs: 5)
                : periodFallback[key]?.rmssd
            let sdnn = ibis.count >= 6
                ? singleWindowSDNN(ibis, minCount: 6)
                : nil
            let hr: Double? = {
                if let medIbi = median(ibis.map { Double($0.ibiMs) }), medIbi > 0 {
                    return 60_000.0 / medIbi
                }
                return periodFallback[key]?.hr
            }()
            if rmssd != nil || sdnn != nil || hr != nil {
                series.append(OvernightHrvWindow(timestampMs: key, rmssdMs: rmssd, sdnnMs: sdnn, hrBpm: hr))
            }
        }
        return series
    }

    /// Detects daytime naps (`>= 15m` and `< 4h`) outside the primary overnight bedtime window.
    public static func detectDaytimeNaps(
        from records: [DecodedRingRecord],
        dayKey: String,
        mainBedtimeStartMs: Int64?,
        mainBedtimeEndMs: Int64?,
        calendar: Calendar = .current
    ) -> [SleepNapSession] {
        guard let dayStartMs = RingTimeResolver.ouraDayStartMs(for: dayKey, calendar: calendar) else { return [] }
        let dayEndMs = dayStartMs + 24 * 3_600_000
        let napEarliestMs = max(dayStartMs, (mainBedtimeEndMs ?? dayStartMs) + 45 * 60_000)
        guard napEarliestMs < dayEndMs else { return [] }

        var naps: [SleepNapSession] = []
        var markers: [Int64] = []

        for rec in records {
            switch rec {
            case .bedtimePeriod(_, let bs, let be):
                let mins = Int(((be - bs) / 60_000))
                if bs >= napEarliestMs && be <= dayEndMs && mins >= 15 && mins <= 240 {
                    if !naps.contains(where: { abs($0.startMs - bs) < 15 * 60_000 }) {
                        naps.append(SleepNapSession(startMs: bs, endMs: be, durationMinutes: mins))
                    }
                }
            case .sleepAcmPeriod(let a):
                if a.timestampMs >= napEarliestMs && a.timestampMs <= dayEndMs {
                    markers.append(a.timestampMs)
                }
            case .sleepTemp(let t, let c):
                if t >= napEarliestMs && t <= dayEndMs && c > 28 && c < 42 {
                    markers.append(t)
                }
            default:
                break
            }
        }

        markers.sort()
        if markers.count >= 6 {
            let maxGapMs: Int64 = 20 * 60_000
            var cStart = markers[0]
            var cEnd = markers[0]
            var count = 1
            for ts in markers.dropFirst() {
                if ts - cEnd <= maxGapMs {
                    cEnd = ts
                    count += 1
                } else {
                    let mins = Int((cEnd - cStart) / 60_000)
                    if mins >= 15 && mins <= 240 && count >= 6,
                       !naps.contains(where: { $0.startMs <= cEnd && $0.endMs >= cStart }) {
                        naps.append(SleepNapSession(startMs: cStart, endMs: cEnd, durationMinutes: mins))
                    }
                    cStart = ts
                    cEnd = ts
                    count = 1
                }
            }
            let mins = Int((cEnd - cStart) / 60_000)
            if mins >= 15 && mins <= 240 && count >= 6,
               !naps.contains(where: { $0.startMs <= cEnd && $0.endMs >= cStart }) {
                naps.append(SleepNapSession(startMs: cStart, endMs: cEnd, durationMinutes: mins))
            }
        }

        return naps.sorted { $0.startMs < $1.startMs }
    }

    /// Aggregates a calendar week or month of daily summaries into clean totals & averages.
    public static func aggregatePeriod(
        summaries: [DailyMetricsSummary],
        label: String,
        startDayKey: String,
        endDayKey: String,
        expectedDaysCount: Int
    ) -> PeriodAggregateSummary {
        let filtered = summaries
            .filter { $0.dayKey >= startDayKey && $0.dayKey <= endDayKey }
            .sorted { $0.dayKey < $1.dayKey }
        let sleepDays = filtered.filter { $0.totalSleepMinutes > 0 }
        let activeDays = filtered.filter { $0.estimatedSteps > 0 || $0.metSamplesCount > 0 || $0.totalCaloriesKcal > 0 }

        func mean(_ vals: [Double]) -> Double? {
            guard !vals.isEmpty else { return nil }
            return vals.reduce(0, +) / Double(vals.count)
        }

        let totalSteps = filtered.reduce(0) { $0 + $1.estimatedSteps }
        let avgSteps = activeDays.isEmpty ? 0 : Int((Double(totalSteps) / Double(activeDays.count)).rounded())
        let avgSleep = sleepDays.isEmpty ? 0 : Int((Double(sleepDays.reduce(0) { $0 + $1.totalSleepMinutes }) / Double(sleepDays.count)).rounded())
        let avgDeep = sleepDays.isEmpty ? 0 : Int((Double(sleepDays.reduce(0) { $0 + $1.deepMinutes }) / Double(sleepDays.count)).rounded())
        let avgLight = sleepDays.isEmpty ? 0 : Int((Double(sleepDays.reduce(0) { $0 + $1.lightMinutes }) / Double(sleepDays.count)).rounded())
        let avgRem = sleepDays.isEmpty ? 0 : Int((Double(sleepDays.reduce(0) { $0 + $1.remMinutes }) / Double(sleepDays.count)).rounded())
        let avgAwake = sleepDays.isEmpty ? 0 : Int((Double(sleepDays.reduce(0) { $0 + $1.awakeMinutes }) / Double(sleepDays.count)).rounded())
        let avgActiveCal = activeDays.isEmpty ? 0 : (activeDays.reduce(0.0) { $0 + $1.activeCaloriesKcal } / Double(activeDays.count))
        let avgTotalCal = filtered.isEmpty ? 0 : (filtered.reduce(0.0) { $0 + $1.totalCaloriesKcal } / Double(filtered.count))
        let avgNonWear = filtered.isEmpty ? 0 : Int((Double(filtered.reduce(0) { $0 + $1.nonWearMinutes }) / Double(filtered.count)).rounded())
        let avgSed = activeDays.isEmpty ? 0 : Int((Double(activeDays.reduce(0) { $0 + $1.sedentaryMinutes }) / Double(activeDays.count)).rounded())
        let avgLow = activeDays.isEmpty ? 0 : Int((Double(activeDays.reduce(0) { $0 + $1.lowActivityMinutes }) / Double(activeDays.count)).rounded())
        let avgMed = activeDays.isEmpty ? 0 : Int((Double(activeDays.reduce(0) { $0 + $1.mediumActivityMinutes }) / Double(activeDays.count)).rounded())
        let avgHigh = activeDays.isEmpty ? 0 : Int((Double(activeDays.reduce(0) { $0 + $1.highActivityMinutes }) / Double(activeDays.count)).rounded())

        let allNaps = filtered.flatMap(\.naps)
        let avgNapMins = allNaps.isEmpty ? 0 : Int((Double(allNaps.reduce(0) { $0 + $1.durationMinutes }) / Double(allNaps.count)).rounded())

        var hourlySums = [Double](repeating: 0, count: 24)
        var hourlyDayCount = 0
        for s in activeDays {
            let buckets = !s.stepBuckets.isEmpty ? s.stepBuckets : []
            guard !buckets.isEmpty || s.estimatedSteps > 0 else { continue }
            let hrs = hourlyStepTotals(from: buckets, dayKey: s.dayKey)
            for h in 0..<24 { hourlySums[h] += Double(hrs[h]) }
            hourlyDayCount += 1
        }
        let avgHourly = hourlySums.map { hourlyDayCount > 0 ? Int(($0 / Double(hourlyDayCount)).rounded()) : 0 }

        return PeriodAggregateSummary(
            label: label,
            startDayKey: startDayKey,
            endDayKey: endDayKey,
            expectedDaysCount: expectedDaysCount,
            daysWithData: filtered.count,
            sleepNightsCount: sleepDays.count,
            activeDaysCount: activeDays.count,
            totalSteps: totalSteps,
            averageSteps: avgSteps,
            averageSleepMinutes: avgSleep,
            averageDeepMinutes: avgDeep,
            averageLightMinutes: avgLight,
            averageRemMinutes: avgRem,
            averageAwakeMinutes: avgAwake,
            averageEfficiencyPercent: mean(sleepDays.compactMap(\.sleepEfficiencyPercent)),
            averageBdi: mean(sleepDays.compactMap(\.estimatedBdi)),
            averageSleepingHrBpm: mean(sleepDays.compactMap(\.averageSleepingHrBpm)),
            averageRestingHrBpm: mean(sleepDays.compactMap(\.lowestSleepingHrBpm)),
            averageHrvMs: mean(sleepDays.compactMap(\.averageHrvMs)),
            averageBreathRateRpm: mean(sleepDays.compactMap(\.averageBreathRateRpm)),
            averageSpo2Percent: mean(sleepDays.compactMap(\.averageSpo2Percent)),
            averageSkinTempCelsius: mean(sleepDays.compactMap(\.skinTempMedianCelsius)),
            averageTempDeltaCelsius: mean(filtered.compactMap(\.skinTempDeltaCelsius)),
            averageActiveCaloriesKcal: avgActiveCal,
            averageTotalCaloriesKcal: avgTotalCal,
            averageMet: mean(activeDays.compactMap(\.averageMet)),
            averageSedentaryMinutes: avgSed,
            averageLowActivityMinutes: avgLow,
            averageMediumActivityMinutes: avgMed,
            averageHighActivityMinutes: avgHigh,
            averageNonWearMinutes: avgNonWear,
            averageDaytimeHrBpm: mean(filtered.compactMap(\.daytimeHrMedianBpm)),
            averageDaytimeHrvMs: mean(filtered.compactMap(\.daytimeHrvMedianMs)),
            averageStressedMinutes: mean(filtered.compactMap(\.stressedMinutes)),
            averageRestoredMinutes: mean(filtered.compactMap(\.restoredMinutes)),
            averageStrainScore: mean(filtered.compactMap(\.symptomRadarScore)),
            averageCvaPwv: mean(filtered.compactMap(\.dailyCvaPwv)),
            totalNapsCount: allNaps.count,
            averageNapMinutes: avgNapMins,
            averageHourlySteps: avgHourly,
            daySummaries: filtered
        )
    }

    /// Expands `ActivityInfo` (`0x4e`) records into chronological per-minute `(timestampMs, met)` points.
    /// Verified from real Gen4 `0x4e` packets that `record.timestampMs` marks the buffer's final minute.
    public static func expandedMetSamples(from records: [DecodedRingRecord]) -> [(timestampMs: Int64, met: Float)] {
        var byMin: [Int64: (Int64, Float)] = [:]
        for rec in records {
            guard case .activityInfo(let ts, _, let mets) = rec, !mets.isEmpty else { continue }
            for (i, m) in mets.enumerated() {
                let t = ts - Int64(mets.count - 1 - i) * 60_000
                let clamped = max(0, min(199, m))
                byMin[t / 60_000] = (t, clamped)
            }
        }
        return byMin.values.sorted { $0.0 < $1.0 }
    }

    /// Pure-Swift MET -> step estimation for a single 1-minute sample (fallback when 0x7a/0x7b step features are absent).
    /// Excludes non-locomotor hand/fidgeting movement (`MET < 1.95`) and uses walking cadence regression
    /// so finger-worn MET amplification stays aligned with actual stride steps.
    public static func estimatedStepsForMet(_ met: Double) -> Double {
        if met < 1.95 { return 0 }
        if met < 3.0 { return max(0, (met - 1.75) * 32.0) }
        if met < 6.0 { return 40.0 + (met - 3.0) * 20.0 }
        return min(175.0, 100.0 + (met - 6.0) * 18.0)
    }

    /// Aggregates 1-minute MET samples into fixed-width step buckets (`bucketMs`, default 15 minutes).
    public static func metStepBuckets(
        from metSamples: [(timestampMs: Int64, met: Float)],
        bucketMs: Int64 = 900_000
    ) -> [StepBucket] {
        guard bucketMs > 0 else { return [] }
        var grouped: [Int64: Double] = [:]
        for s in metSamples {
            let est = estimatedStepsForMet(Double(s.met))
            guard est > 0 else { continue }
            let bucketStart = (s.timestampMs / bucketMs) * bucketMs
            grouped[bucketStart, default: 0] += est
        }
        return grouped.sorted { $0.key < $1.key }.map {
            StepBucket(startMs: $0.key, endMs: $0.key + bucketMs, steps: Float($0.value))
        }
    }

    /// Aggregates `StepBucket`s into local hours `0...23` for a given `YYYY-MM-DD` calendar day,
    /// splitting cross-hour buckets proportionally by time overlap.
    public static func hourlyStepTotals(
        from buckets: [StepBucket],
        dayKey: String,
        calendar: Calendar = .current
    ) -> [Int] {
        var totals = [Double](repeating: 0, count: 24)
        guard let midnight = RingTimeResolver.date(fromDayKey: dayKey, calendar: calendar) else {
            return [Int](repeating: 0, count: 24)
        }
        for b in buckets where b.steps > 0 {
            let startMs = b.startMs
            let endMs = max(b.startMs + 60_000, b.endMs)
            let spanMs = Double(endMs - startMs)
            for h in 0..<24 {
                guard let hStart = calendar.date(byAdding: .hour, value: h, to: midnight),
                      let hEnd = calendar.date(byAdding: .hour, value: h + 1, to: midnight) else { continue }
                let hs = Int64((hStart.timeIntervalSince1970 * 1000.0).rounded())
                let he = Int64((hEnd.timeIntervalSince1970 * 1000.0).rounded())
                let overlap = min(endMs, he) - max(startMs, hs)
                if overlap > 0 {
                    totals[h] += Double(b.steps) * (Double(overlap) / spanMs)
                }
            }
        }
        return totals.map { Int($0.rounded()) }
    }

    /// Merges high-resolution step buckets with `ActivityInfo` MET fallback buckets so periods before high-resolution
    /// capture started (or gaps while offline) preserve step estimates without overwriting or double-counting intervals.
    public static func mergeStepBuckets(
        primaryBuckets: [StepBucket],
        fallbackBuckets: [StepBucket],
        toleranceMs: Int64 = 60_000,
        sessionGapMs: Int64 = 30 * 60_000
    ) -> (buckets: [StepBucket], totalSteps: Int) {
        let validPrimary = primaryBuckets.filter { $0.endMs >= $0.startMs }.sorted { $0.startMs < $1.startMs }
        guard !validPrimary.isEmpty else {
            let kept = fallbackBuckets.sorted { $0.startMs < $1.startMs }
            let total = Int(kept.reduce(0.0) { $0 + Double($1.steps) }.rounded())
            return (kept, total)
        }

        // Cluster contiguous primary coverage sessions so active RealSteps windows supersede fallback estimates.
        var sessions: [(startMs: Int64, endMs: Int64)] = []
        var curStart = validPrimary[0].startMs - toleranceMs
        var curEnd = max(validPrimary[0].startMs + 10_000, validPrimary[0].endMs) + toleranceMs
        for b in validPrimary.dropFirst() {
            let bs = b.startMs - toleranceMs
            let be = max(b.startMs + 10_000, b.endMs) + toleranceMs
            if bs <= curEnd + sessionGapMs {
                curEnd = max(curEnd, be)
            } else {
                sessions.append((curStart, curEnd))
                curStart = bs
                curEnd = be
            }
        }
        sessions.append((curStart, curEnd))

        var merged = validPrimary
        for fb in fallbackBuckets where fb.steps > 0 {
            let fbEnd = max(fb.startMs + 60_000, fb.endMs)
            let span = Double(fbEnd - fb.startMs)
            var coveredMs: Int64 = 0
            for s in sessions {
                let overlap = min(fbEnd, s.endMs) - max(fb.startMs, s.startMs)
                if overlap > 0 { coveredMs += overlap }
            }
            let uncoveredFrac = max(0.0, min(1.0, (span - Double(coveredMs)) / span))
            if uncoveredFrac > 0.05 {
                let scaledSteps = fb.steps * Float(uncoveredFrac)
                if scaledSteps >= 1.0 {
                    merged.append(StepBucket(startMs: fb.startMs, endMs: fbEnd, steps: scaledSteps))
                }
            }
        }
        merged.sort { $0.startMs < $1.startMs }
        let total = Int(merged.reduce(0.0) { $0 + Double($1.steps) }.rounded())
        return (merged, total)
    }

    /// Computes non-wear minutes from explicit firmware `WearEvent` transitions (`1` off-finger, `8` charging, etc.),
    /// explicit `MET <= 0` samples, and silent multi-minute gaps (`>= 15m` without cardiac/activity signals and skin temp `< 29°C`),
    /// while preserving cold-weather outdoor walks and sleep periods accurately.
    public static func computeNonWearMinutes(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)],
        bedtimeStartMs: Int64?,
        bedtimeEndMs: Int64?
    ) -> Int {
        var metByMin: [Int64: Float] = [:]
        for (ts, met) in metSamples where ts > 0 {
            metByMin[ts / 60_000] = met
        }

        var ibiCountByMin: [Int64: Int] = [:]
        var sleepAcmMins = Set<Int64>()
        var tempByMin: [Int64: Double] = [:]
        var wearTransitions: [(ts: Int64, worn: Bool)] = []
        var minTs = Int64.max
        var maxTs = Int64.min

        for rec in records {
            let ts = rec.timestampMs
            if ts > 1_000_000_000_000 {
                if ts < minTs { minTs = ts }
                if ts > maxTs { maxTs = ts }
            }
            switch rec {
            case .wearEvent(let t, _, let raw):
                if t > 1_000_000_000_000, let worn = WearState.isWornFirmwareState(raw) {
                    wearTransitions.append((t, worn))
                }
            case .ibiAndAmplitude(let s, _):
                if s.validity == 1 && s.timestampMs > 1_000_000_000_000 {
                    ibiCountByMin[s.timestampMs / 60_000, default: 0] += 1
                }
            case .sleepAcmPeriod(let a):
                if a.timestampMs > 1_000_000_000_000 {
                    sleepAcmMins.insert(a.timestampMs / 60_000)
                }
            case .sleepTemp(let t, let c):
                if t > 1_000_000_000_000 && c > 0 && c < 45 {
                    tempByMin[t / 60_000] = c
                }
            case .tempPeriod(let tp):
                if tp.timestampMs > 1_000_000_000_000 && tp.temp1Celsius > 0 && tp.temp1Celsius < 45 {
                    tempByMin[tp.timestampMs / 60_000] = tp.temp1Celsius
                }
            default:
                break
            }
        }

        wearTransitions.sort { $0.ts < $1.ts }
        guard minTs < maxTs else {
            return metSamples.filter { $0.met <= 0.0 }.count
        }

        let startMin = minTs / 60_000
        let endMin = maxTs / 60_000
        let sleepStartMin = bedtimeStartMs.map { $0 / 60_000 }
        let sleepEndMin = bedtimeEndMs.map { $0 / 60_000 }
        var nonWearSet = Set<Int64>()
        var transitionIdx = -1

        for m in startMin...endMin {
            let mEndTs = (m + 1) * 60_000
            while transitionIdx + 1 < wearTransitions.count && wearTransitions[transitionIdx + 1].ts <= mEndTs {
                transitionIdx += 1
            }

            let inSleepWindow: Bool = {
                guard let ss = sleepStartMin, let se = sleepEndMin else { return false }
                return m >= ss && m <= se
            }()
            if inSleepWindow && (sleepAcmMins.contains(m) || ibiCountByMin[m, default: 0] > 0) {
                continue
            }

            if let met = metByMin[m], met <= 0.0 {
                nonWearSet.insert(m)
                continue
            }

            let hasActiveMet = (metByMin[m] ?? 0) > 0.5
            let hasIbiNearby = ibiCountByMin[m, default: 0] > 0 || ibiCountByMin[m - 1, default: 0] > 0

            if transitionIdx >= 0, !wearTransitions[transitionIdx].worn, !hasActiveMet, !hasIbiNearby {
                nonWearSet.insert(m)
            }
        }

        // Also detect >= 15-minute silent off-finger stretches when `WearEvent` transitions were absent.
        if wearTransitions.isEmpty {
            var runStart: Int64?
            var minGapTemp = Double.infinity
            func flushGap(_ gapEndExclusive: Int64) {
                guard let gs = runStart else { return }
                if (gapEndExclusive - gs) >= 15 && minGapTemp < 29.0 {
                    for gm in gs..<gapEndExclusive { nonWearSet.insert(gm) }
                }
                runStart = nil
                minGapTemp = Double.infinity
            }
            for m in startMin...endMin {
                let inSleepWindow = (sleepStartMin.map { m >= $0 } ?? false) && (sleepEndMin.map { m <= $0 } ?? false)
                let hasSignal = metByMin[m] != nil || ibiCountByMin[m, default: 0] > 0 || sleepAcmMins.contains(m) || inSleepWindow
                if hasSignal {
                    flushGap(m)
                } else {
                    if runStart == nil { runStart = m }
                    if let t = tempByMin[m] { minGapTemp = min(minGapTemp, t) }
                }
            }
            flushGap(endMin + 1)
        }

        return nonWearSet.count
    }

    /// Computes rolling multi-day baseline medians from up to 14 strictly prior stored days (`dayKey < targetDayKey`).
    public static func computePersonalBaselines(
        priorSummaries: [DailyMetricsSummary],
        forDayKey targetDayKey: String,
        windowDays: Int = 14,
        targetCalibrationNights: Int = 7
    ) -> PersonalBaselines {
        var b = PersonalBaselines()
        b.windowDays = windowDays
        b.targetCalibrationNights = targetCalibrationNights

        let recentPrior = priorSummaries
            .filter { $0.dayKey < targetDayKey && ($0.totalSleepMinutes >= 60 || $0.metSamplesCount >= 30) }
            .sorted { $0.dayKey > $1.dayKey }
            .prefix(windowDays)

        let validNights = recentPrior.filter { $0.totalSleepMinutes >= 60 }
        b.nightsSampled = validNights.count
        b.restingHrBaselineBpm = median(validNights.compactMap(\.lowestSleepingHrBpm))
        b.hrvBaselineMs = median(validNights.compactMap(\.averageHrvMs))
        b.skinTempBaselineCelsius = median(validNights.compactMap(\.skinTempMedianCelsius))
        b.breathRateBaselineRpm = median(validNights.compactMap(\.averageBreathRateRpm))
        b.sleepDurationBaselineMinutes = median(validNights.map { Double($0.totalSleepMinutes) })
        return b
    }

    /// Attaches current-day deltas against the personal baseline (including skin temperature deviation when available).
    public static func applyBaselines(
        _ baselines: PersonalBaselines,
        to summary: inout DailyMetricsSummary
    ) {
        var updated = baselines
        if let medTemp = summary.skinTempMedianCelsius, let baseTemp = updated.skinTempBaselineCelsius {
            summary.skinTempDeltaCelsius = medTemp - baseTemp
        }
        if let rhr = summary.lowestSleepingHrBpm, let baseHr = updated.restingHrBaselineBpm {
            updated.restingHrDeltaBpm = rhr - baseHr
        }
        if let hrv = summary.averageHrvMs, let baseHrv = updated.hrvBaselineMs, baseHrv > 0 {
            updated.hrvDeltaPercent = ((hrv - baseHrv) / baseHrv) * 100.0
        }
        if let br = summary.averageBreathRateRpm, let baseBr = updated.breathRateBaselineRpm {
            updated.breathRateDeltaRpm = br - baseBr
        }
        if summary.totalSleepMinutes >= 60, let baseSleep = updated.sleepDurationBaselineMinutes {
            updated.sleepDurationDeltaMinutes = Double(summary.totalSleepMinutes) - baseSleep
        }
        summary.baselines = updated
    }

    /// Smooths isolated 30-second micro-flicker stage predictions sandwiched between identical surrounding epochs
    /// (when prediction confidence < 0.85), preserving sustained awakenings >= 60s intact.
    public static func smoothTransientSleepFlickers(_ epochs: [SleepEpoch]) -> [SleepEpoch] {
        guard epochs.count >= 3 else { return epochs }
        var smoothed = epochs
        for i in 1..<(smoothed.count - 1) {
            let prev = epochs[i - 1].stage
            let curr = epochs[i]
            let next = epochs[i + 1].stage
            if prev == next && curr.stage != prev && curr.confidence < 0.85 {
                smoothed[i] = SleepEpoch(
                    timestampMs: curr.timestampMs,
                    stage: prev,
                    confidence: curr.confidence,
                    hrBpm: curr.hrBpm,
                    rmssdMs: curr.rmssdMs,
                    breathRateRpm: curr.breathRateRpm,
                    tempCelsius: curr.tempCelsius,
                    spo2Percent: curr.spo2Percent,
                    apneaProb: curr.apneaProb
                )
            }
        }
        return smoothed
    }

    public static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[mid - 1] + sorted[mid]) * 0.5
        }
        return sorted[mid]
    }

    /// Merges adjacent intervals with the exact same sleep stage when separated by <= 1 second.
    public static func mergeSleepIntervals(_ intervals: [SleepStageInterval]) -> [SleepStageInterval] {
        let valid = intervals
            .filter { $0.endDate > $0.startDate }
            .sorted { $0.startDate < $1.startDate }
        guard !valid.isEmpty else { return [] }

        var merged: [SleepStageInterval] = []
        var cur = valid[0]
        for next in valid.dropFirst() {
            if next.stage == cur.stage && next.startDate.timeIntervalSince(cur.endDate) <= 1.0 {
                cur = SleepStageInterval(
                    stage: cur.stage,
                    startDate: cur.startDate,
                    endDate: max(cur.endDate, next.endDate)
                )
            } else {
                merged.append(cur)
                cur = next
            }
        }
        merged.append(cur)
        return merged
    }

    /// Converts discrete point epochs (30s or ring period epochs) into merged contiguous `SleepStageInterval`s.
    public static func buildSleepIntervals(
        from epochs: [SleepEpoch],
        bedtimeEndMs: Int64? = nil
    ) -> [SleepStageInterval] {
        let sorted = epochs.sorted { $0.timestampMs < $1.timestampMs }
        guard !sorted.isEmpty else { return [] }

        var positiveDeltasSec: [Double] = []
        for i in 1..<sorted.count {
            let dt = Double(sorted[i].timestampMs - sorted[i - 1].timestampMs) / 1000.0
            if dt >= 20.0 && dt <= 180.0 {
                positiveDeltasSec.append(dt)
            }
        }
        let nominalStepSec = median(positiveDeltasSec) ?? 30.0

        var raw: [SleepStageInterval] = []
        raw.reserveCapacity(sorted.count)
        for i in 0..<sorted.count {
            let start = Date(timeIntervalSince1970: Double(sorted[i].timestampMs) / 1000.0)
            let maxEnd = start.addingTimeInterval(nominalStepSec)
            let end: Date
            if i + 1 < sorted.count {
                let nextStart = Date(timeIntervalSince1970: Double(sorted[i + 1].timestampMs) / 1000.0)
                end = min(nextStart, maxEnd)
            } else if let btEndMs = bedtimeEndMs {
                let btEnd = Date(timeIntervalSince1970: Double(btEndMs) / 1000.0)
                end = btEnd > start ? min(btEnd, maxEnd) : maxEnd
            } else {
                end = maxEnd
            }
            if end > start {
                raw.append(SleepStageInterval(stage: sorted[i].stage, startDate: start, endDate: end))
            }
        }
        return mergeSleepIntervals(raw)
    }

    /// Evaluates 1-minute stage-for-stage and sleep/wake agreement over the overlapping interval of two hypnograms.
    public static func computeHypnogramAgreement(
        ringIntervals: [SleepStageInterval],
        externalIntervals: [SleepStageInterval]
    ) -> HypnogramAgreementResult? {
        let rSorted = mergeSleepIntervals(ringIntervals)
        let eSorted = mergeSleepIntervals(externalIntervals)
        guard !rSorted.isEmpty, !eSorted.isEmpty else { return nil }

        let overlapStart = max(rSorted[0].startDate, eSorted[0].startDate)
        let overlapEnd = min(rSorted[rSorted.count - 1].endDate, eSorted[eSorted.count - 1].endDate)
        guard overlapEnd > overlapStart else { return nil }

        let stepSeconds: TimeInterval = 60.0
        var current = overlapStart
        var total = 0
        var matched = 0
        var sleepWakeMatched = 0
        var rIdx = 0
        var eIdx = 0

        while current < overlapEnd {
            while rIdx + 1 < rSorted.count && rSorted[rIdx].endDate <= current { rIdx += 1 }
            while eIdx + 1 < eSorted.count && eSorted[eIdx].endDate <= current { eIdx += 1 }

            let rStage = (rSorted[rIdx].startDate <= current && rSorted[rIdx].endDate > current) ? rSorted[rIdx].stage : nil
            let eStage = (eSorted[eIdx].startDate <= current && eSorted[eIdx].endDate > current) ? eSorted[eIdx].stage : nil

            if let r = rStage, let e = eStage {
                total += 1
                if r == e { matched += 1 }
                if (r == .awake) == (e == .awake) { sleepWakeMatched += 1 }
            }
            current = current.addingTimeInterval(stepSeconds)
        }

        guard total > 10 else { return nil }
        return HypnogramAgreementResult(
            overlapStart: overlapStart,
            overlapEnd: overlapEnd,
            comparedMinutes: total,
            matchedMinutes: matched,
            sleepWakeMatchedMinutes: sleepWakeMatched
        )
    }

    /// Aggregates a day's records into a baseline `DailyMetricsSummary` before `PlainAlgorithmEngine` refinement.
    /// When `sleepRecords` (`18:00` prior evening .. `14:00` current day) is supplied separately from `records`
    /// (`04:00..04:00` activity day), full overnight sleep is scored cleanly without splitting at 4:00 AM.
    public static func summarize(
        dayKey: String,
        records: [DecodedRingRecord],
        sleepRecords: [DecodedRingRecord]? = nil,
        profile: UserBiometricsProfile = UserBiometricsProfile(),
        baselineTempCelsius: Double? = nil
    ) -> DailyMetricsSummary {
        var summary = DailyMetricsSummary(dayKey: dayKey)
        summary.schemaVersion = DailyMetricsSummary.currentSchemaVersion
        let sleepSource = sleepRecords ?? records
        summary.eventCount = max(records.count, sleepSource.count)

        var sleepPeriods: [SleepPeriodSample] = []
        var sleepAcmPeriods: [SleepAcmPeriodSample] = []
        var ibis: [IbiAmplitudeSample] = []
        var sleepHrvSamples: [HrvSample] = []
        var daytimeHrvCandidates: [HrvSample] = []
        var daytimeIbis: [IbiAmplitudeSample] = []
        var temps: [(Int64, Double)] = []
        var sleepTemps: [(Int64, Double)] = []
        var spo2s: [Spo2Sample] = []
        var phaseSegments: [(Int64, [UInt8])] = []
        var allMets: [(Int64, [Float])] = []
        var motionPeriods: [MotionPeriodSample] = []
        var bestBedtime: (Int64, Int64)?
        var ringSleepSummaries: [DecodedRingRecord] = []

        for rec in sleepSource {
            switch rec {
            case .sleepPeriodInfo(let s): sleepPeriods.append(s)
            case .sleepAcmPeriod(let a): sleepAcmPeriods.append(a)
            case .ibiAndAmplitude(let s, _): ibis.append(s)
            case .hrvEvent(let s): sleepHrvSamples.append(s)
            case .sleepTemp(let ts, let c):
                temps.append((ts, c))
                sleepTemps.append((ts, c))
            case .tempPeriod(let t): temps.append((t.timestampMs, t.temp1Celsius))
            case .spo2Event(let s): spo2s.append(s)
            case .sleepPhase(let ts, _, let st): phaseSegments.append((ts, st))
            case .bedtimePeriod(_, let bs, let be):
                if let prev = bestBedtime {
                    if (be - bs) > (prev.1 - prev.0) { bestBedtime = (bs, be) }
                } else {
                    bestBedtime = (bs, be)
                }
            case .sleepSummary: ringSleepSummaries.append(rec)
            default: break
            }
        }

        for rec in records {
            switch rec {
            case .activityInfo(let ts, _, let mets): allMets.append((ts, mets))
            case .motionPeriod(let m): motionPeriods.append(m)
            case .hrvEvent(let s): daytimeHrvCandidates.append(s)
            case .ibiAndAmplitude(let s, _): daytimeIbis.append(s)
            default: break
            }
        }

        // Bedtime window estimation: explicit BedtimePeriod, sleepPeriods span, or Gen4 nocturnal cluster detection
        if let bt = bestBedtime, bt.1 > bt.0 {
            summary.bedtimeStartMs = bt.0
            summary.bedtimeEndMs = bt.1
        } else if !sleepPeriods.isEmpty {
            let sorted = sleepPeriods.sorted { $0.timestampMs < $1.timestampMs }
            summary.bedtimeStartMs = sorted.first!.timestampMs - 120_000
            summary.bedtimeEndMs = sorted.last!.timestampMs
        } else if let detected = detectNocturnalBedtimeWindow(
            sleepAcmPeriods: sleepAcmPeriods,
            sleepTemps: sleepTemps,
            ibis: ibis
        ) {
            summary.bedtimeStartMs = detected.startMs
            summary.bedtimeEndMs = detected.endMs
        }

        // Build 30s fallback epochs from sleepPhase packets OR sleepPeriodInfo states
        var epochs: [SleepEpoch] = []
        let sortedPeriods = sleepPeriods.sorted { $0.timestampMs < $1.timestampMs }
        if !sortedPeriods.isEmpty {
            for sp in sortedPeriods {
                // Oura `sleepPeriodInfo` periods are typically 120s (4 x 30s) or 30s; represent each reported state
                epochs.append(SleepEpoch(
                    timestampMs: sp.timestampMs,
                    stage: SleepStageCategory(ringCode: sp.sleepStateCode),
                    confidence: 0.75,
                    hrBpm: sp.averageHrBpm > 25 ? sp.averageHrBpm : nil,
                    rmssdMs: sp.rmssdMs > 0 ? sp.rmssdMs : nil,
                    breathRateRpm: sp.breathRateRpm > 4 ? sp.breathRateRpm : nil,
                    tempCelsius: nil,
                    spo2Percent: nil
                ))
            }
        } else if !phaseSegments.isEmpty {
            let baseTs = summary.bedtimeStartMs ?? (phaseSegments.first?.0 ?? 0)
            var idx = 0
            for seg in phaseSegments {
                for code in seg.1 {
                    epochs.append(SleepEpoch(
                        timestampMs: baseTs + Int64(idx) * 30_000,
                        stage: SleepStageCategory(ringCode: code),
                        confidence: 0.6
                    ))
                    idx += 1
                }
            }
        }
        summary.sleepEpochs = epochs

        // Aggregate sleep durations (check ring SleepSummary first if detailed epochs sparse)
        if let bestSum = ringSleepSummaries.last,
           case .sleepSummary(_, _, let totalM, let remM, let deepM, let lightM, let awakeM, let avgH, let lowH, let avgHrv) = bestSum,
           totalM > 0 {
            summary.totalSleepMinutes = totalM
            summary.remMinutes = remM
            summary.deepMinutes = deepM
            summary.lightMinutes = lightM
            summary.awakeMinutes = awakeM
            if avgH > 0 { summary.averageSleepingHrBpm = Double(avgH) }
            if lowH > 0 { summary.lowestSleepingHrBpm = Double(lowH) }
            if avgHrv > 0 { summary.averageHrvMs = Double(avgHrv) }
        } else if !epochs.isEmpty {
            // Infer step duration between epochs (usually 30s for scored epochs, 120s for ring summary)
            let dtSec: Double
            if epochs.count >= 2 {
                let rawDt = Double(epochs[1].timestampMs - epochs[0].timestampMs) / 1000.0
                dtSec = (rawDt >= 20 && rawDt <= 180) ? rawDt : 30.0
            } else {
                dtSec = 30.0
            }
            let minPerEpoch = dtSec / 60.0
            summary.deepMinutes = Int(round(Double(epochs.filter { $0.stage == .deep }.count) * minPerEpoch))
            summary.lightMinutes = Int(round(Double(epochs.filter { $0.stage == .light }.count) * minPerEpoch))
            summary.remMinutes = Int(round(Double(epochs.filter { $0.stage == .rem }.count) * minPerEpoch))
            summary.awakeMinutes = Int(round(Double(epochs.filter { $0.stage == .awake }.count) * minPerEpoch))
            summary.totalSleepMinutes = summary.deepMinutes + summary.lightMinutes + summary.remMinutes
        }

        // Physiological HR, HRV, Breath, Temp, SpO2
        let validPeriods = sleepPeriods.filter { $0.averageHrBpm >= 30 && $0.averageHrBpm <= 180 }
        let validHrs = validPeriods.map { Double($0.averageHrBpm) }
        if summary.averageSleepingHrBpm == nil && !validHrs.isEmpty {
            summary.averageSleepingHrBpm = validHrs.reduce(0, +) / Double(validHrs.count)
        }
        if summary.lowestSleepingHrBpm == nil, let minPeriod = validPeriods.min(by: { $0.averageHrBpm < $1.averageHrBpm }) {
            summary.lowestSleepingHrBpm = Double(minPeriod.averageHrBpm)
            summary.hrNadirTimestampMs = minPeriod.timestampMs
        }

        let sleepWindowIbis: [IbiAmplitudeSample] = {
            guard let bs = summary.bedtimeStartMs, let be = summary.bedtimeEndMs, be > bs else {
                return ibis
            }
            let sliced = ibis.filter { $0.timestampMs >= bs && $0.timestampMs <= be }
            return sliced.count >= 12 ? sliced : ibis
        }()

        // Gen4 fallback for sleeping HR & lowest HR + nadir time when 0x48/0x6a SleepPeriodInfo is absent
        if (summary.averageSleepingHrBpm == nil || summary.lowestSleepingHrBpm == nil || summary.hrNadirTimestampMs == nil),
           let bs = summary.bedtimeStartMs, let be = summary.bedtimeEndMs, be > bs {
            var bins: [Int64: [Double]] = [:]
            for s in sleepWindowIbis where s.validity == 1 && s.ibiMs >= 300 && s.ibiMs <= 2000 {
                let minuteBin = (s.timestampMs / 60_000) * 60_000
                bins[minuteBin, default: []].append(60_000.0 / Double(s.ibiMs))
            }
            var minuteMedianHrs: [(ts: Int64, bpm: Double)] = bins.compactMap { ts, vals in
                guard vals.count >= 3, let med = median(vals), med >= 30 && med <= 150 else { return nil }
                return (ts, med)
            }
            if minuteMedianHrs.isEmpty {
                minuteMedianHrs = sleepHrvSamples
                    .filter { $0.timestampMs >= bs && $0.timestampMs <= be && $0.averageHrBpm >= 30 && $0.averageHrBpm <= 150 }
                    .map { ($0.timestampMs, Double($0.averageHrBpm)) }
            }
            if !minuteMedianHrs.isEmpty {
                if summary.averageSleepingHrBpm == nil {
                    summary.averageSleepingHrBpm = minuteMedianHrs.map(\.bpm).reduce(0, +) / Double(minuteMedianHrs.count)
                }
                if let nadir = minuteMedianHrs.min(by: { $0.bpm < $1.bpm }) {
                    if summary.lowestSleepingHrBpm == nil {
                        summary.lowestSleepingHrBpm = nadir.bpm
                    }
                    if summary.hrNadirTimestampMs == nil {
                        summary.hrNadirTimestampMs = nadir.ts
                    }
                }
            }
        }

        if summary.averageHrvMs == nil {
            let spHrvs = sleepPeriods.map { Double($0.rmssdMs) }.filter { $0 >= 5 && $0 <= 250 }
            if !spHrvs.isEmpty {
                summary.averageHrvMs = spHrvs.reduce(0, +) / Double(spHrvs.count)
            } else {
                let sleepHrvs: [HrvSample]
                if let bs = summary.bedtimeStartMs, let be = summary.bedtimeEndMs, be > bs {
                    let sliced = sleepHrvSamples.filter { $0.timestampMs >= bs && $0.timestampMs <= be && $0.rmssdMs >= 5 && $0.rmssdMs <= 250 }
                    sleepHrvs = sliced.isEmpty ? sleepHrvSamples : sliced
                } else {
                    sleepHrvs = sleepHrvSamples
                }
                if let rmssd = computeRMSSD(ibis: sleepWindowIbis) {
                    summary.averageHrvMs = rmssd
                } else if !sleepHrvs.isEmpty {
                    let vals = sleepHrvs.map { Double($0.rmssdMs) }.filter { $0 > 0 }
                    if !vals.isEmpty { summary.averageHrvMs = vals.reduce(0, +) / Double(vals.count) }
                }
            }
        }

        let validBreaths = sleepPeriods.map { Double($0.breathRateRpm) }.filter { $0 >= 6 && $0 <= 35 }
        if !validBreaths.isEmpty {
            summary.averageBreathRateRpm = validBreaths.reduce(0, +) / Double(validBreaths.count)
        }

        let validSpo2 = spo2s.map { Double($0.spo2Percent) }.filter { $0 >= 70 && $0 <= 100 }
        if !validSpo2.isEmpty {
            summary.averageSpo2Percent = validSpo2.reduce(0, +) / Double(validSpo2.count)
        }

        // Restrict skin temperature to nocturnal sleep window when available so daytime/desk temps do not dilute it.
        let sleepOnlyTemps: [Double] = {
            if let bs = summary.bedtimeStartMs, let be = summary.bedtimeEndMs, be > bs {
                let win = temps
                    .filter { $0.0 >= bs - 10 * 60_000 && $0.0 <= be + 10 * 60_000 }
                    .map(\.1)
                    .filter { $0 >= 30.0 && $0 <= 42.0 }
                if !win.isEmpty { return win }
            }
            return sleepTemps.map(\.1).filter { $0 >= 30.0 && $0 <= 42.0 }
        }()
        let validTemps = sleepOnlyTemps.isEmpty
            ? temps.map(\.1).filter { $0 >= 30.0 && $0 <= 42.0 }
            : sleepOnlyTemps
        if let medTemp = median(validTemps) {
            summary.skinTempMedianCelsius = medTemp
            if let base = baselineTempCelsius {
                summary.skinTempDeltaCelsius = medTemp - base
            }
        }

        summary.naps = detectDaytimeNaps(
            from: sleepRecords == nil ? records : (sleepSource + records),
            dayKey: dayKey,
            mainBedtimeStartMs: summary.bedtimeStartMs,
            mainBedtimeEndMs: summary.bedtimeEndMs
        )

        // Activity & MET minutes (each MET sample = 1 minute!)
        let metSamples = expandedMetSamples(from: records)
        summary.metSamplesCount = metSamples.count
        if !metSamples.isEmpty {
            var sed = 0, low = 0, med = 0, high = 0, nonWear = 0
            var metSum = 0.0
            var activeKcal = 0.0
            // Schofield BMR approximation kcal/min
            let bmrPerMin = (profile.biologicalSex == .female
                ? (14.818 * profile.weightKg + 486.6)
                : (15.057 * profile.weightKg + 692.2)) / 1440.0
            var estSteps = 0

            for (_, m) in metSamples {
                let d = Double(m)
                metSum += d
                if abs(d - 0.1) < 0.02 || d < 0.2 {
                    nonWear += 1
                } else if d < 1.5 {
                    sed += 1
                } else {
                    if d < 3.0 {
                        low += 1
                    } else if d < 6.0 {
                        med += 1
                    } else {
                        high += 1
                    }
                    activeKcal += (d - 1.0) * bmrPerMin
                    estSteps += Int(estimatedStepsForMet(d))
                }
            }
            summary.sedentaryMinutes = sed
            summary.lowActivityMinutes = low
            summary.mediumActivityMinutes = med
            summary.highActivityMinutes = high
            summary.averageMet = metSum / Double(metSamples.count)
            summary.activeCaloriesKcal = activeKcal
            summary.totalCaloriesKcal = activeKcal + bmrPerMin * Double(metSamples.count)
            summary.estimatedSteps = estSteps
            summary.stepBuckets = metStepBuckets(from: metSamples)
        } else if !motionPeriods.isEmpty {
            // Coarse step heuristic when only motion levels are present (when MET/RealSteps packets are absent)
            let lvls = motionPeriods.flatMap(\.levels)
            summary.estimatedSteps = lvls.reduce(0) { acc, lvl in
                switch lvl {
                case 1: return acc + 8
                case 2: return acc + 25
                case 3: return acc + 42
                default: return acc
                }
            }
        }
        summary.nonWearMinutes = computeNonWearMinutes(
            records: records,
            metSamples: metSamples,
            bedtimeStartMs: summary.bedtimeStartMs,
            bedtimeEndMs: summary.bedtimeEndMs
        )

        // Daytime HR/HRV median from non-sleep `hrvEvent` OR daytime green PPG IBIs (`0x80`/`0x60`)
        let daytimeHrvs = daytimeHrvCandidates.filter { s in
            if let bs = summary.bedtimeStartMs, let be = summary.bedtimeEndMs {
                return s.timestampMs < bs || s.timestampMs > be
            }
            return true
        }
        if !daytimeHrvs.isEmpty {
            summary.daytimeHrMedianBpm = median(daytimeHrvs.map { Double($0.averageHrBpm) }.filter { $0 >= 35 && $0 <= 210 })
            summary.daytimeHrvMedianMs = median(daytimeHrvs.map { Double($0.rmssdMs) }.filter { $0 >= 5 && $0 <= 250 })
        }

        if summary.daytimeHrMedianBpm == nil || summary.daytimeHrvMedianMs == nil {
            let bedEndCut = summary.bedtimeEndMs ?? Int64.min
            var dayBins: [Int64: [IbiAmplitudeSample]] = [:]
            for s in daytimeIbis where s.timestampMs > bedEndCut && s.validity == 1 && s.ibiMs >= 300 && s.ibiMs <= 2000 {
                dayBins[s.timestampMs / 300_000, default: []].append(s)
            }
            var binHrs: [Double] = []
            var binHrvs: [Double] = []
            for samples in dayBins.values where samples.count >= 5 {
                if let medIbi = median(samples.map { Double($0.ibiMs) }), medIbi > 0 {
                    binHrs.append(60_000.0 / medIbi)
                }
                if let rmssd = computeRMSSD(ibis: samples) {
                    binHrvs.append(rmssd)
                }
            }
            if summary.daytimeHrMedianBpm == nil, let medHr = median(binHrs) {
                summary.daytimeHrMedianBpm = medHr
            }
            if summary.daytimeHrvMedianMs == nil, let medHrv = median(binHrvs) {
                summary.daytimeHrvMedianMs = medHrv
            }
        }

        return summary
    }

    /// Detects the primary nocturnal bedtime span `(startMs, endMs)` from Gen4 sleep-mode sensors
    /// (`SleepAcmPeriod 0x72`, `SleepTemp 0x75`, corroborated by adjacent `IBI 0x60`) when on-ring
    /// `BedtimePeriod (0x76)` and `SleepPeriodInfo (0x48/0x6a)` are absent.
    public static func detectNocturnalBedtimeWindow(
        sleepAcmPeriods: [SleepAcmPeriodSample],
        sleepTemps: [(Int64, Double)],
        ibis: [IbiAmplitudeSample]
    ) -> (startMs: Int64, endMs: Int64)? {
        var markers: [Int64] = []
        markers.reserveCapacity(sleepAcmPeriods.count + sleepTemps.count)
        for s in sleepAcmPeriods { markers.append(s.timestampMs) }
        for (ts, temp) in sleepTemps where temp > 20 && temp < 45 {
            markers.append(ts)
        }
        markers.sort()
        guard markers.count >= 8 else { return nil }

        // Split clusters across gaps > 45 minutes
        let maxGapMs: Int64 = 45 * 60_000
        var clusters: [(startMs: Int64, endMs: Int64, count: Int)] = []
        var curStart = markers[0]
        var curEnd = markers[0]
        var curCount = 1

        for ts in markers.dropFirst() {
            if ts - curEnd <= maxGapMs {
                curEnd = ts
                curCount += 1
            } else {
                clusters.append((curStart, curEnd, curCount))
                curStart = ts
                curEnd = ts
                curCount = 1
            }
        }
        clusters.append((curStart, curEnd, curCount))

        // Require at least 45 minutes and >= 8 sleep sensor markers so brief daytime rest is excluded
        let minSpanMs: Int64 = 45 * 60_000
        guard var best = clusters
            .filter({ ($0.endMs - $0.startMs) >= minSpanMs && $0.count >= 8 })
            .max(by: { ($0.endMs - $0.startMs) < ($1.endMs - $1.startMs) }) else {
            return nil
        }

        // Extend boundaries slightly to include contiguous IBI beats right at onset / wake within 5 min steps
        let validIbiTs = ibis
            .filter { $0.validity == 1 && $0.ibiMs >= 300 && $0.ibiMs <= 2200 }
            .map(\.timestampMs)
            .sorted()
        let ibiEdgeGapMs: Int64 = 5 * 60_000
        let maxEdgeExtendMs: Int64 = 20 * 60_000

        if let firstIdx = validIbiTs.firstIndex(where: { $0 >= best.startMs - ibiEdgeGapMs && $0 <= best.endMs }) {
            var idx = firstIdx
            var anchor = best.startMs
            while idx > 0 {
                let prevTs = validIbiTs[idx - 1]
                if anchor - prevTs <= ibiEdgeGapMs && (best.startMs - prevTs) <= maxEdgeExtendMs {
                    anchor = prevTs
                    idx -= 1
                } else {
                    break
                }
            }
            best.startMs = min(best.startMs, anchor)
        }
        if let lastIdx = validIbiTs.lastIndex(where: { $0 <= best.endMs + ibiEdgeGapMs && $0 >= best.startMs }) {
            var idx = lastIdx
            var anchor = best.endMs
            while idx + 1 < validIbiTs.count {
                let nextTs = validIbiTs[idx + 1]
                if nextTs - anchor <= ibiEdgeGapMs && (nextTs - best.endMs) <= maxEdgeExtendMs {
                    anchor = nextTs
                    idx += 1
                } else {
                    break
                }
            }
            best.endMs = max(best.endMs, anchor)
        }

        return best.endMs > best.startMs ? (best.startMs, best.endMs) : nil
    }

    /// Maps each Unix minute key (`timestampMs / 60_000`) to median valid HR (bpm).
    public static func minuteMedianHrMap(from records: [DecodedRingRecord]) -> [Int64: Double] {
        var bins: [Int64: [Double]] = [:]
        for rec in records {
            switch rec {
            case .ibiAndAmplitude(let s, _) where s.validity == 1 && s.ibiMs >= 300 && s.ibiMs <= 2000:
                bins[s.timestampMs / 60_000, default: []].append(60_000.0 / Double(s.ibiMs))
            case .sleepPeriodInfo(let sp) where sp.averageHrBpm >= 30 && sp.averageHrBpm <= 200:
                bins[sp.timestampMs / 60_000, default: []].append(Double(sp.averageHrBpm))
            case .hrvEvent(let h) where h.averageHrBpm >= 30 && h.averageHrBpm <= 200:
                bins[h.timestampMs / 60_000, default: []].append(Double(h.averageHrBpm))
            default:
                break
            }
        }
        var out: [Int64: Double] = [:]
        for (k, vals) in bins {
            if let med = median(vals) {
                out[k] = med
            }
        }
        return out
    }

    /// Schofield RMR + MET compendium + Keytel HR energy expenditure estimator.
    public static func estimateEnergyExpenditure(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)],
        profile: UserBiometricsProfile
    ) -> (activeKcal: Double, totalKcal: Double) {
        guard !metSamples.isEmpty else { return (0, 0) }
        let bmrPerDay = profile.biologicalSex == .female
            ? (14.818 * profile.weightKg + 486.6)
            : (15.057 * profile.weightKg + 692.2)
        let bmrPerMin = bmrPerDay / 1440.0

        let hrByMin = minuteMedianHrMap(from: records)
        var active = 0.0

        for s in metSamples {
            let m = Double(s.met)
            guard m >= 1.5 else { continue }
            let metActivePerMin = (m - 1.0) * bmrPerMin
            let minKey = s.timestampMs / 60_000
            if m >= 3.0, let hr = hrByMin[minKey], hr >= 85 {
                let kjPerMin: Double
                if profile.biologicalSex == .female {
                    kjPerMin = -20.4022 + 0.4472 * hr - 0.1263 * profile.weightKg + 0.074 * Double(profile.ageYears)
                } else {
                    kjPerMin = -55.0969 + 0.6309 * hr + 0.1988 * profile.weightKg + 0.2017 * Double(profile.ageYears)
                }
                let keytelActive = max(0, (kjPerMin / 4.184) - bmrPerMin)
                active += 0.55 * metActivePerMin + 0.45 * keytelActive
            } else {
                active += metActivePerMin
            }
        }

        let total = active + bmrPerMin * Double(metSamples.count)
        return (active, total)
    }

    /// Motion-gated cadence step estimator using sustained MET levels and motion intensity.
    public static func estimateMotionGatedSteps(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)]
    ) -> (buckets: [StepBucket], totalSteps: Int) {
        var motionIntensityByMin: [Int64: Double] = [:]
        for rec in records {
            if case .motionPeriod(let m) = rec, !m.levels.isEmpty {
                let activeLvls = m.levels.filter { $0 >= 1 }.count
                let minKey = m.timestampMs / 60_000
                motionIntensityByMin[minKey] = Double(activeLvls)
            }
        }

        guard !metSamples.isEmpty else { return ([], 0) }
        let sorted = metSamples.sorted { $0.timestampMs < $1.timestampMs }
        var grouped: [Int64: Double] = [:]
        let bucketMs: Int64 = 900_000

        for i in 0..<sorted.count {
            let m = Double(sorted[i].met)
            let prevM = i > 0 ? Double(sorted[i - 1].met) : 0.9
            let nextM = (i + 1 < sorted.count) ? Double(sorted[i + 1].met) : 0.9
            let minKey = sorted[i].timestampMs / 60_000
            let motionLvl = motionIntensityByMin[minKey] ?? 0

            // Reject isolated single-minute non-locomotor finger jitter (< 2.05 MET)
            let sustainedNeighbor = prevM >= 1.85 || nextM >= 1.85 || motionLvl >= 2
            guard m >= 2.05 || (m >= 1.85 && sustainedNeighbor) else { continue }

            let stepsInMin: Double
            if m < 3.0 {
                stepsInMin = 42.0 + (m - 1.85) * 48.0
            } else if m < 6.0 {
                stepsInMin = 97.0 + (m - 3.0) * 16.0
            } else {
                stepsInMin = min(180.0, 145.0 + (m - 6.0) * 9.0)
            }
            let bucketStart = (sorted[i].timestampMs / bucketMs) * bucketMs
            grouped[bucketStart, default: 0] += stepsInMin
        }

        let buckets = grouped.sorted { $0.key < $1.key }.map {
            StepBucket(startMs: $0.key, endMs: $0.key + bucketMs, steps: Float($0.value))
        }
        let total = Int(buckets.reduce(0.0) { $0 + Double($1.steps) }.rounded())
        return (buckets, total)
    }

    /// Computes local artifact-filtered IBI standard deviation (SDNN, ms).
    public static func computeLocalSdnn(_ seq: [IbiAmplitudeSample]) -> Double? {
        let vals = seq.map { Double($0.ibiMs) }
        guard vals.count >= 8, let med = median(vals), med > 0 else { return nil }
        let clean = vals.filter { abs($0 - med) <= 0.25 * med }
        guard clean.count >= 6 else { return nil }
        let mean = clean.reduce(0, +) / Double(clean.count)
        let v = clean.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(clean.count - 1)
        return sqrt(v)
    }

    /// Estimates nocturnal Breathing Disturbances Index (events/hour) from SpO2 desaturations or HR arousal bursts.
    public static func estimateBdiFromTelemetry(
        sleepHours: Double,
        spo2s: [(ts: Int64, pct: Double)],
        epochs: [SleepEpoch],
        epochHr: [Double?],
        epochMad: [Double],
        alignedStartMs: Int64,
        stepMs: Int64
    ) -> Double? {
        guard sleepHours >= 0.5 else { return nil }
        let sortedSpo2 = spo2s.sorted { $0.ts < $1.ts }
        if sortedSpo2.count >= 20 {
            var desatEvents = 0
            var lastEventTs: Int64?
            for (idx, p) in sortedSpo2.enumerated() {
                let winLo = max(0, idx - 12)
                let baseVals = sortedSpo2[winLo..<idx].map(\.pct)
                guard let baseMed = median(baseVals), baseMed > 85 else { continue }
                if (baseMed - p.pct) >= 3.0 && (lastEventTs.map { (p.ts - $0) >= 25_000 } ?? true) {
                    desatEvents += 1
                    lastEventTs = p.ts
                }
            }
            return Double(desatEvents) / sleepHours
        }

        // Cardiorespiratory arousal burst proxy when SpO2 absent
        guard epochs.count >= 4 else { return 0 }
        var burstEvents = 0
        var lastBurstMs: Int64?
        for i in 2..<(epochs.count - 1) where epochs[i].stage != .awake && epochMad[i] < 0.02 {
            if let hCurr = epochHr[i],
               let hPrev = epochHr[i - 2],
               let hNext = epochHr[i + 1],
               (hCurr - hPrev) >= 7.5 && (hCurr - hNext) >= 5.0 {
                let ts = alignedStartMs + Int64(i) * stepMs
                if lastBurstMs.map({ (ts - $0) >= 30_000 }) ?? true {
                    burstEvents += 1
                    lastBurstMs = ts
                }
            }
        }
        return Double(burstEvents) / sleepHours
    }

    /// Nearest-rank percentile over a pre-sorted array of doubles (`p` in `0...1`).
    public static func percentile(_ sorted: [Double], p: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let idx = max(0, min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }
}
