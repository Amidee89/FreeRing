import Foundation
import FreeRingProtocol

// MARK: - Plain Algorithm Evaluation Outputs

public struct DecodedRealStepsFrame: Equatable, Sendable {
    public let timestampMs: Int64
    public let sumAccelMgStd: Double
    public let yAccelStdRatio: Double
    public let zAccelStdRatio: Double
    public let totalAmplitudeMg: Double
    public let strideFrequencyHz: Double
    public let strideAmplitudeFrac: Double
    public let firstNonLocomotorFreqHz: Double
    public let firstNonLocomotorAmpFrac: Double
    public let gaitAmplitudeFrac: Double
    public let freqBinHighFrac: Double
    public let freqBinMidFrac: Double
    public let estimatedSteps: Double
    public let wasDoubled: Bool
    public let acceptedByGate: Bool
    public let rejectionReason: String?
}

public struct PlainAlgorithmStressPoint: Identifiable, Equatable, Codable, Sendable {
    public var id: Int64 { timestampMs }
    public let timestampMs: Int64
    public let hrBpm: Double
    public let rmssdMs: Double
    public let scaledScore: Double
    public let state: ZoneState

    public enum ZoneState: String, Codable, Sendable {
        case restored = "Restored"
        case neutral = "Balanced"
        case stressed = "Stressed"
    }
}

public struct PlainAlgorithmStageSummary: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let stageName: String
    public let ruleSummary: String
    public let resultSummary: String
}

#if DEBUG
public struct AlgorithmCrossCheckItem: Identifiable, Equatable, Codable, Sendable {
    public enum Status: String, Codable, Sendable {
        case aligned = "Aligned"
        case expectedDiff = "Expected Diff"
        case diverged = "Check"
    }

    public let id: String
    public let metric: String
    public let algorithmValue: String
    public let openScienceValue: String
    public let deltaSummary: String
    public let status: Status
    public let note: String
}
#endif

public struct PlainAlgorithmDayEvaluation: Equatable, Codable, Sendable {
    public let dayKey: String
    public let bedtimeStartMs: Int64?
    public let bedtimeEndMs: Int64?

    // 1. Sleep Staging & BDI
    public let sleepEpochs: [SleepEpoch]
    public let totalSleepMinutes: Int
    public let deepMinutes: Int
    public let lightMinutes: Int
    public let remMinutes: Int
    public let awakeMinutes: Int
    public let estimatedBdi: Double?

    // 2. RealSteps Decoded + MET Fallback Steps & Energy
    public let estimatedSteps: Int
    public let stepBuckets: [StepBucket]
    public let realStepsDecodedFrames: Int
    public let realStepsAcceptedFrames: Int
    public let realStepsTotal: Int
    public let activeCaloriesKcal: Double
    public let totalCaloriesKcal: Double

    // 3. Medians, Baselines, Stress Sensing & ASTD Events
    public let daytimeHrMedianBpm: Double?
    public let daytimeHrvMedianMs: Double?
    public let daytimeHrvBaselineMs: Double?
    public let nightHrvBaselineMs: Double?
    public let stressedMinutes: Double
    public let restoredMinutes: Double
    public let stressTimeline: [PlainAlgorithmStressPoint]

    // 4. Stationary High/Low HR Excursions
    public let hrExcursions: [HrExcursion]
    public let evaluatedHrWindows: Int

    // 5. Biomarker Symptom / Strain Index
    public let symptomStrainScore: Double?
    public let topStrainContributors: [String]

    // Transparency metadata
    public let stageSummaries: [PlainAlgorithmStageSummary]
    public let computeTimeMs: Double
}

#if DEBUG
public struct StoredDayComparisonBundle: Equatable, Codable, Sendable {
    public static let currentVersion = 4

    public let version: Int
    public let dayKey: String
    public let computedAtMs: Int64
    public let openScience: OpenScienceDayEvaluation
    public let algorithm: PlainAlgorithmDayEvaluation
    public let crossChecks: [AlgorithmCrossCheckItem]

    public init(
        version: Int = StoredDayComparisonBundle.currentVersion,
        dayKey: String,
        computedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        openScience: OpenScienceDayEvaluation,
        algorithm: PlainAlgorithmDayEvaluation,
        crossChecks: [AlgorithmCrossCheckItem]
    ) {
        self.version = version
        self.dayKey = dayKey
        self.computedAtMs = computedAtMs
        self.openScience = openScience
        self.algorithm = algorithm
        self.crossChecks = crossChecks
    }
}
#endif

// MARK: - Pure-Swift Plain Algorithm Engine

public enum PlainAlgorithmEngine {

    public static func evaluateDay(
        dayKey: String,
        records: [DecodedRingRecord],
        sleepRecords: [DecodedRingRecord]? = nil,
        baselineSummary: DailyMetricsSummary? = nil,
        priorSummaries: [DailyMetricsSummary] = [],
        profile: UserBiometricsProfile = UserBiometricsProfile(),
        highHrThresholdBpm: Double = 100.0,
        lowHrThresholdBpm: Double = 45.0
    ) -> PlainAlgorithmDayEvaluation {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let sleepSource = sleepRecords ?? records

        let baseSummary = baselineSummary ?? HealthMetricsEngine.summarize(
            dayKey: dayKey,
            records: records,
            sleepRecords: sleepSource,
            profile: profile
        )

        // 1. Sleep Staging & BDI (Interpretable Cardiorespiratory + Actigraphy + Skin Temp Viterbi HMM)
        let sleepRes = scoreSleepNight(
            records: sleepSource,
            bedtimeStartMs: baseSummary.bedtimeStartMs,
            bedtimeEndMs: baseSummary.bedtimeEndMs
        )
        let totalSleepMin = sleepRes.deepMinutes + sleepRes.lightMinutes + sleepRes.remMinutes

        // 2. RealSteps Exact Bit Decoder + Kinematic Walking Gate + MET Merge
        let metSamples = HealthMetricsEngine.expandedMetSamples(from: records)
        let stepRes = estimateSteps(records: records, metSamples: metSamples)

        // 3. Energy Expenditure (Compendium MET + Schofield RMR + Keytel HR)
        let eeRes = HealthMetricsEngine.estimateEnergyExpenditure(
            records: records,
            metSamples: metSamples,
            profile: profile
        )

        // 4. Daytime Medians + Gaussian Baselines + HRV Stress Sensing + 15m Event Segmentation
        let stressRes = evaluateDaytimeStress(
            dayKey: dayKey,
            records: records,
            metSamples: metSamples,
            bedtimeStartMs: baseSummary.bedtimeStartMs,
            bedtimeEndMs: baseSummary.bedtimeEndMs,
            sleepHrvMs: baseSummary.averageHrvMs,
            priorSummaries: priorSummaries
        )

        // 5. Stationary High/Low HR Screening
        let hiloRes = detectHighLowHrExcursions(
            records: records,
            metSamples: metSamples,
            bedtimeStartMs: baseSummary.bedtimeStartMs,
            bedtimeEndMs: baseSummary.bedtimeEndMs,
            highThresholdBpm: highHrThresholdBpm,
            lowThresholdBpm: lowHrThresholdBpm
        )

        // 6. Multi-Biomarker Symptom / Strain Z-Score
        let strainRes = computeSymptomStrainScore(
            daySummary: baseSummary,
            priorSummaries: priorSummaries,
            dayKey: dayKey
        )

        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0

        let stages = buildStageSummaries(
            sleepRes: sleepRes,
            stepRes: stepRes,
            stressRes: stressRes,
            hiloRes: hiloRes,
            strainRes: strainRes,
            highHrBpm: highHrThresholdBpm,
            lowHrBpm: lowHrThresholdBpm
        )

        return PlainAlgorithmDayEvaluation(
            dayKey: dayKey,
            bedtimeStartMs: baseSummary.bedtimeStartMs,
            bedtimeEndMs: baseSummary.bedtimeEndMs,
            sleepEpochs: sleepRes.epochs,
            totalSleepMinutes: totalSleepMin,
            deepMinutes: sleepRes.deepMinutes,
            lightMinutes: sleepRes.lightMinutes,
            remMinutes: sleepRes.remMinutes,
            awakeMinutes: sleepRes.awakeMinutes,
            estimatedBdi: sleepRes.estimatedBdi,
            estimatedSteps: stepRes.totalSteps,
            stepBuckets: stepRes.buckets,
            realStepsDecodedFrames: stepRes.decodedFrames,
            realStepsAcceptedFrames: stepRes.acceptedFrames,
            realStepsTotal: stepRes.realStepsOnly,
            activeCaloriesKcal: eeRes.activeKcal,
            totalCaloriesKcal: eeRes.totalKcal,
            daytimeHrMedianBpm: stressRes.daytimeHrMedian,
            daytimeHrvMedianMs: stressRes.daytimeHrvMedian,
            daytimeHrvBaselineMs: stressRes.daytimeHrvBaseline,
            nightHrvBaselineMs: stressRes.nightHrvBaseline,
            stressedMinutes: stressRes.stressedMinutes,
            restoredMinutes: stressRes.restoredMinutes,
            stressTimeline: stressRes.timeline,
            hrExcursions: hiloRes.excursions,
            evaluatedHrWindows: hiloRes.windowCount,
            symptomStrainScore: strainRes.score,
            topStrainContributors: strainRes.contributors,
            stageSummaries: stages,
            computeTimeMs: elapsedMs
        )
    }

    /// Applies this evaluation's sleep staging, BDI, steps, energy, daytime vitals,
    /// stress/restored durations, and strain index onto `summary`.
    public static func apply(_ eval: PlainAlgorithmDayEvaluation, to summary: inout DailyMetricsSummary) {
        if !eval.sleepEpochs.isEmpty {
            summary.sleepEpochs = eval.sleepEpochs
            summary.deepMinutes = eval.deepMinutes
            summary.lightMinutes = eval.lightMinutes
            summary.remMinutes = eval.remMinutes
            summary.awakeMinutes = eval.awakeMinutes
            summary.totalSleepMinutes = eval.totalSleepMinutes
        }
        if let bdi = eval.estimatedBdi {
            summary.estimatedBdi = bdi
        }
        if !eval.stepBuckets.isEmpty || eval.estimatedSteps > 0 {
            summary.stepBuckets = eval.stepBuckets
            summary.estimatedSteps = eval.estimatedSteps
        }
        if eval.activeCaloriesKcal > 0 {
            summary.activeCaloriesKcal = eval.activeCaloriesKcal
            summary.totalCaloriesKcal = eval.totalCaloriesKcal
        }
        if let dhr = eval.daytimeHrMedianBpm {
            summary.daytimeHrMedianBpm = dhr
        }
        if let dhrv = eval.daytimeHrvMedianMs {
            summary.daytimeHrvMedianMs = dhrv
        }
        summary.stressedMinutes = eval.stressedMinutes
        summary.restoredMinutes = eval.restoredMinutes
        if let strain = eval.symptomStrainScore {
            summary.symptomRadarScore = strain
        }
        summary.modelUsed = ["FreeRingAlgorithm"]
    }

    // MARK: - 1. RealSteps Bit Decoder + Kinematic Step Counter

    private enum DecoderTransform {
        case none
        case log10
        case sqrt
    }

    private struct FeatureScale {
        let low: Double
        let high: Double
        let bits: Int
        let encodeZero: Bool
        let transform: DecoderTransform
    }

    private static let scaleSumStd = FeatureScale(low: 0, high: 8000, bits: 10, encodeZero: false, transform: .log10)
    private static let scaleRatio = FeatureScale(low: 0, high: 0.85, bits: 8, encodeZero: false, transform: .none)
    private static let scaleTotalAmp = FeatureScale(low: 0, high: 8000, bits: 9, encodeZero: false, transform: .log10)
    private static let scaleStrideFreq = FeatureScale(low: 0.68, high: 3.4, bits: 9, encodeZero: true, transform: .none)
    private static let scaleStrideAmp = FeatureScale(low: 0, high: 1.0, bits: 9, encodeZero: false, transform: .sqrt)
    private static let scaleNonLocFreq = FeatureScale(low: 0, high: 24.8046875, bits: 7, encodeZero: false, transform: .none)
    private static let scaleNonLocAmp = FeatureScale(low: 0, high: 0.65, bits: 8, encodeZero: false, transform: .sqrt)
    private static let scaleGaitAmp = FeatureScale(low: 0, high: 0.75, bits: 8, encodeZero: false, transform: .sqrt)
    private static let scaleFreqFrac = FeatureScale(low: 0, high: 1.0, bits: 8, encodeZero: false, transform: .none)

    private static func dequantize(_ quantized: Float, scale: FeatureScale) -> Double {
        let q = Double(quantized)
        var avail = pow(2.0, Double(scale.bits))
        var x = q
        if scale.encodeZero {
            avail -= 1.0
            x = max(0.0, q - 1.0)
        }
        let lo: Double
        let hi: Double
        switch scale.transform {
        case .none:
            lo = scale.low
            hi = scale.high
        case .log10:
            lo = log10(scale.low + 1.0)
            hi = log10(scale.high + 1.0)
        case .sqrt:
            lo = sqrt(scale.low)
            hi = sqrt(scale.high)
        }
        let interp = (x / avail) * (hi - lo) + lo
        let unscaled: Double
        switch scale.transform {
        case .none: unscaled = interp
        case .log10: unscaled = pow(10.0, interp) - 1.0
        case .sqrt: unscaled = interp * interp
        }
        return scale.encodeZero && q <= 0 ? 0.0 : unscaled
    }

    /// Decodes 27-column quantized `0x7a`/`0x7b` gait features combined with transparent kinematic
    /// gait rules and subharmonic stride correction.
    public static func decodeRealStepsFrames(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)]
    ) -> [DecodedRealStepsFrame] {
        var paired: [RealStepsRawFeatures] = []
        var pendingF1: (ts: Int64, bytes: Data)?

        for rec in records.sorted(by: { $0.timestampMs < $1.timestampMs }) {
            switch rec {
            case .realStepsCombined(let item):
                paired.append(item)
            case .realStepsFeature1(let ts, let raw):
                pendingF1 = (ts, raw)
            case .realStepsFeature2(let ts, let raw2):
                if let f1 = pendingF1, abs(ts - f1.ts) < 120_000,
                   let combined = RingRecordDecoder.combineRealSteps(f1: f1.bytes, f2: raw2, timestampMs: ts) {
                    paired.append(combined)
                }
                pendingF1 = nil
            default:
                break
            }
        }
        guard !paired.isEmpty else { return [] }

        // Index per-minute MET lookup for rejecting sedentary hand/wrist jitter (`MET < 1.80`).
        var metByMin: [Int64: Double] = [:]
        for m in metSamples {
            metByMin[m.timestampMs / 60_000] = Double(m.met)
        }

        var frames: [DecodedRealStepsFrame] = []
        frames.reserveCapacity(paired.count * 3)

        for idx in 0..<paired.count {
            let item = paired[idx]
            let q = item.quantizedFeatures27
            guard q.count >= 27 else { continue }

            let rawDt: Int64 = {
                if paired.count <= 1 { return 30_000 }
                if idx == 0 { return paired[1].timestampMs - paired[0].timestampMs }
                return paired[idx].timestampMs - paired[idx - 1].timestampMs
            }()
            let spanMs = (rawDt >= 25_500 && rawDt <= 34_500) ? rawDt : 30_000
            let deltaMs = spanMs / 3

            let sumStd = dequantize(q[0], scale: scaleSumStd)
            let yRatio = dequantize(q[1], scale: scaleRatio)
            let zRatio = dequantize(q[2], scale: scaleRatio)

            for sub in 0..<3 {
                let o = 3 + sub * 8
                let frameTs = item.timestampMs - Int64(2 - sub) * deltaMs
                let totAmp = dequantize(q[o + 0], scale: scaleTotalAmp)
                let sf = dequantize(q[o + 1], scale: scaleStrideFreq)
                let sa = dequantize(q[o + 2], scale: scaleStrideAmp)
                let nlf = dequantize(q[o + 3], scale: scaleNonLocFreq)
                let nla = dequantize(q[o + 4], scale: scaleNonLocAmp)
                let ga = dequantize(q[o + 5], scale: scaleGaitAmp)
                let fh = dequantize(q[o + 6], scale: scaleFreqFrac)
                let fm = dequantize(q[o + 7], scale: scaleFreqFrac)

                let sgFrac = sa + ga
                let sgMg = totAmp * sgFrac
                let minKey = frameTs / 60_000
                let nearMet = metByMin[minKey] ?? metByMin[minKey - 1] ?? metByMin[minKey + 1]

                var reject: String? = nil
                if sf < 0.68 {
                    reject = "Below min stride frequency (0.68 Hz)"
                } else if sgFrac < 0.03 || sgMg < 10.0 {
                    reject = "Below stride+gait amplitude floor"
                } else if let m = nearMet, m < 1.80 {
                    reject = "Sedentary MET (<1.80) suppresses hand fidgeting"
                } else if nearMet == nil && (sumStd < 180.0 || sgMg < 25.0 || sgFrac < 0.08) {
                    reject = "Missing MET context with sub-walking acceleration"
                } else if (nearMet ?? 0) < 2.0 && sa > 0.55 && fh < 0.05 && sumStd < 650.0 {
                    reject = "Stationary narrowband hum (high single-tone ratio, low harmonics)"
                }

                var effSf = sf
                var doubled = false
                if reject == nil {
                    // Exact L-shaped half-cadence correction from `StepCounterModule`
                    let ratio = ga / max(1e-6, sa)
                    let slope = (0.11 - 1.2) / (1.25 - 0.8)
                    let rLine = 1.2 + slope * (sf - 0.8)
                    let inL = (sf <= 0.8 && ratio <= 1.2) || (sf > 0.8 && sf <= 1.25 && ratio <= rLine)
                    if inL {
                        effSf *= 2.0
                        doubled = true
                    }
                }

                let rawSteps = reject == nil ? (effSf * 10.0) : 0.0
                let finalSteps = rawSteps >= 0.39 ? rawSteps : 0.0
                if reject == nil && finalSteps == 0 {
                    reject = "Below 0.39 min step threshold"
                }

                frames.append(DecodedRealStepsFrame(
                    timestampMs: frameTs,
                    sumAccelMgStd: sumStd,
                    yAccelStdRatio: yRatio,
                    zAccelStdRatio: zRatio,
                    totalAmplitudeMg: totAmp,
                    strideFrequencyHz: sf,
                    strideAmplitudeFrac: sa,
                    firstNonLocomotorFreqHz: nlf,
                    firstNonLocomotorAmpFrac: nla,
                    gaitAmplitudeFrac: ga,
                    freqBinHighFrac: fh,
                    freqBinMidFrac: fm,
                    estimatedSteps: finalSteps,
                    wasDoubled: doubled,
                    acceptedByGate: finalSteps > 0,
                    rejectionReason: reject
                ))
            }
        }

        return frames
    }

    public static func estimateSteps(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)]
    ) -> (buckets: [StepBucket], totalSteps: Int, decodedFrames: Int, acceptedFrames: Int, realStepsOnly: Int) {
        let frames = decodeRealStepsFrames(records: records, metSamples: metSamples)
        let metBuckets = HealthMetricsEngine.estimateMotionGatedSteps(records: records, metSamples: metSamples).buckets

        guard !frames.isEmpty else {
            let total = Int(metBuckets.reduce(0.0) { $0 + Double($1.steps) }.rounded())
            return (metBuckets, total, 0, 0, 0)
        }

        let bucketMs: Int64 = 900_000
        var rsGrouped: [Int64: Double] = [:]
        var rsTotal = 0.0
        var accepted = 0
        for f in frames {
            if f.acceptedByGate { accepted += 1 }
            let key = (f.timestampMs / bucketMs) * bucketMs
            rsGrouped[key, default: 0] += f.estimatedSteps
            rsTotal += f.estimatedSteps
        }

        let rsBuckets = rsGrouped.sorted { $0.key < $1.key }.map {
            StepBucket(startMs: $0.key, endMs: $0.key + bucketMs, steps: Float($0.value))
        }
        let merged = HealthMetricsEngine.mergeStepBuckets(primaryBuckets: rsBuckets, fallbackBuckets: metBuckets)
        return (merged.buckets, merged.totalSteps, frames.count, accepted, Int(rsTotal.rounded()))
    }

    // MARK: - 2. Distilled Sleep Architecture + Bout-Dwell Physiological Sleep Stager & BDI

    /// Classifies 30-second sleep epochs with explicit, readable circadian/autonomic rules:
    /// 1) Local 60m quiet HR median & 30th-pct NREM floor (avoids early-night HR cooling bias).
    /// 2) Process-S early Deep window (first ~48% / <=165m): stillness + flat trimmed HR std + low SDNN + quiet finger angle.
    /// 3) Process-C progressive REM propensity (after >=48m): high SDNN / HR variability + local HR lift, with bout hysteresis.
    /// 4) Awake: onset/offset arousal or sustained motion (`MAD` / `angleIQR` / `MET`), smoothed via 9-epoch mode.
    public static func scoreSleepNight(
        records: [DecodedRingRecord],
        bedtimeStartMs: Int64?,
        bedtimeEndMs: Int64?
    ) -> (
        epochs: [SleepEpoch],
        deepMinutes: Int,
        lightMinutes: Int,
        remMinutes: Int,
        awakeMinutes: Int,
        estimatedBdi: Double?
    ) {
        guard let bs = bedtimeStartMs, let be = bedtimeEndMs, be > bs + 120_000 else {
            return ([], 0, 0, 0, 0, nil)
        }

        let winStart = bs - 10 * 60_000
        let winEnd = be + 10 * 60_000

        var ibis: [IbiAmplitudeSample] = []
        var acms: [(ts: Int64, mad: Double, angleIqr: Double)] = []
        var mets: [(ts: Int64, met: Double)] = []
        var temps: [(ts: Int64, c: Double)] = []
        var spo2s: [(ts: Int64, pct: Double)] = []

        for rec in records {
            switch rec {
            case .ibiAndAmplitude(let s, _):
                if s.validity == 1 && s.ibiMs >= 300 && s.ibiMs <= 2000 && s.timestampMs >= winStart && s.timestampMs <= winEnd {
                    ibis.append(s)
                }
            case .sleepAcmPeriod(let a):
                if a.timestampMs >= winStart && a.timestampMs <= winEnd {
                    acms.append((a.timestampMs, Double(a.madTrimmedMean), Double(a.fingerAngleIqr)))
                }
            case .activityInfo(let ts, _, let vals):
                for (i, v) in vals.enumerated() {
                    let t = ts - Int64(vals.count - 1 - i) * 60_000
                    if t >= winStart && t <= winEnd { mets.append((t, Double(max(0, min(30, v))))) }
                }
            case .sleepTemp(let ts, let c):
                if ts >= winStart && ts <= winEnd && c > 25 && c < 42 { temps.append((ts, c)) }
            case .tempPeriod(let t):
                if t.timestampMs >= winStart && t.timestampMs <= winEnd && t.temp1Celsius > 25 && t.temp1Celsius < 42 {
                    temps.append((t.timestampMs, t.temp1Celsius))
                }
            case .spo2Event(let s):
                if s.timestampMs >= winStart && s.timestampMs <= winEnd && s.spo2Percent >= 60 && s.spo2Percent <= 100 {
                    spo2s.append((s.timestampMs, Double(s.spo2Percent)))
                }
            default:
                break
            }
        }

        let stepMs: Int64 = 30_000
        let alignedStart = (bs / stepMs) * stepMs
        let epochCount = max(1, Int((be - alignedStart) / stepMs))
        guard epochCount >= 4 else { return ([], 0, 0, 0, 0, nil) }

        var ibiBins: [Int: [IbiAmplitudeSample]] = [:]
        for s in ibis.sorted(by: { $0.timestampMs < $1.timestampMs }) {
            let idx = Int((s.timestampMs - alignedStart) / stepMs)
            if idx >= 0 && idx < epochCount { ibiBins[idx, default: []].append(s) }
        }
        var acmBins: [Int: [(Double, Double)]] = [:]
        for a in acms {
            let idx = Int((a.ts - alignedStart) / stepMs)
            if idx >= 0 && idx < epochCount { acmBins[idx, default: []].append((a.mad, a.angleIqr)) }
        }
        var metBins: [Int: Double] = [:]
        for m in mets {
            let idxBase = Int((m.ts - alignedStart) / stepMs)
            for off in 0...1 {
                let idx = idxBase + off
                if idx >= 0 && idx < epochCount { metBins[idx] = max(metBins[idx] ?? 0, m.met) }
            }
        }
        var tempBins: [Int: Double] = [:]
        for t in temps {
            let idx = Int((t.ts - alignedStart) / stepMs)
            if idx >= 0 && idx < epochCount { tempBins[idx] = t.c }
        }

        var hrs = [Double?](repeating: nil, count: epochCount)
        var rmssds = [Double?](repeating: nil, count: epochCount)
        var sdnns = [Double?](repeating: nil, count: epochCount)
        var mads = [Double](repeating: 0, count: epochCount)
        var angles = [Double](repeating: 0, count: epochCount)
        var epMets = [Double](repeating: 0.92, count: epochCount)

        for i in 0..<epochCount {
            let center = ibiBins[i] ?? []
            var ctx: [IbiAmplitudeSample] = []
            for j in max(0, i - 1)...min(epochCount - 1, i + 1) {
                if let arr = ibiBins[j] { ctx.append(contentsOf: arr) }
            }
            ctx.sort { $0.timestampMs < $1.timestampMs }
            let medIbi = HealthMetricsEngine.median(center.map { Double($0.ibiMs) })
                ?? HealthMetricsEngine.median(ctx.map { Double($0.ibiMs) })
            hrs[i] = medIbi.flatMap { $0 > 0 ? 60_000.0 / $0 : nil }
            rmssds[i] = HealthMetricsEngine.computeRMSSD(ibis: ctx)
            sdnns[i] = HealthMetricsEngine.computeLocalSdnn(ctx)
            mads[i] = (acmBins[i] ?? []).map(\.0).max() ?? 0
            angles[i] = (acmBins[i] ?? []).map(\.1).max() ?? 0
            epMets[i] = metBins[i] ?? 0.92
        }

        let hasMotion = !acms.isEmpty
        let hasAngleData = acms.contains { $0.angleIqr > 0 }
        let quietMadRef = max(0.006, HealthMetricsEngine.percentile(mads.filter { $0 > 0 }.sorted(), p: 0.40) ?? 0.008)
        let quietAngleRef = max(0.10, HealthMetricsEngine.percentile(angles.filter { $0 > 0 }.sorted(), p: 0.50) ?? 0.15)

        let quietHrs = (0..<epochCount).compactMap { i -> Double? in
            guard (!hasMotion || mads[i] <= quietMadRef * 2.2) && epMets[i] < 1.35 else { return nil }
            return hrs[i]
        }.sorted()
        guard let nightHrBase = (quietHrs.isEmpty ? HealthMetricsEngine.median(hrs.compactMap { $0 }) : HealthMetricsEngine.percentile(quietHrs, p: 0.30)) else {
            return ([], 0, 0, 0, 0, nil)
        }
        let quietSdnns = (0..<epochCount).compactMap {
            (!hasMotion || mads[$0] <= quietMadRef * 2.2) && epMets[$0] < 1.35 ? sdnns[$0] : nil
        }.sorted()
        let nightSdnnBase = max(22.0, HealthMetricsEngine.median(quietSdnns) ?? 65.0)
        // 35th-pct quiet SDNN tracks calm NREM tone even on REM-heavy nights
        let quietNremSdnn = max(22.0, HealthMetricsEngine.percentile(quietSdnns, p: 0.35) ?? 55.0)
        let nightRmssdBase = max(12.0, HealthMetricsEngine.median((0..<epochCount).compactMap {
            (!hasMotion || mads[$0] <= quietMadRef * 2.2) && epMets[$0] < 1.35 ? rmssds[$0] : nil
        }) ?? 45.0)
        let nightTempBase = HealthMetricsEngine.median((0..<epochCount).compactMap { tempBins[$0] })
        let denseIbiMode = Double(rmssds.compactMap { $0 }.count) / Double(epochCount) >= 0.42
        let medianDisp: Double = {
            let vals = (0..<epochCount).compactMap { idx -> Double? in
                guard let r = rmssds[idx], let s = sdnns[idx], r > 1 else { return nil }
                return s / r
            }
            return HealthMetricsEngine.median(vals) ?? 1.15
        }()

        func clamp01(_ x: Double) -> Double {
            max(0.0, min(1.0, x))
        }

        func sampleStd(_ arr: [Double]) -> Double {
            guard arr.count >= 3 else { return 1.8 }
            let mean = arr.reduce(0, +) / Double(arr.count)
            return sqrt(arr.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(arr.count))
        }

        func smoothTriangular(_ values: [Double], radius: Int) -> [Double] {
            guard values.count > 1 && radius > 0 else { return values }
            var out = [Double](repeating: 0, count: values.count)
            for i in 0..<values.count {
                var wSum = 0.0
                var num = 0.0
                for k in max(0, i - radius)...min(values.count - 1, i + radius) {
                    let w = Double(radius + 1 - abs(k - i))
                    num += w * values[k]
                    wSum += w
                }
                out[i] = wSum > 0 ? (num / wSum) : values[i]
            }
            return out
        }

        // 1. Compute continuous per-epoch stage evidence curves (`Awake`, `Light`, `Deep`, `REM`)
        var sAwake = [Double](repeating: 0, count: epochCount)
        var sLight = [Double](repeating: 0, count: epochCount)
        var sDeep = [Double](repeating: 0, count: epochCount)
        var sRem = [Double](repeating: 0, count: epochCount)
        var lastHr = nightHrBase

        for i in 0..<epochCount {
            let effHr = hrs[i] ?? lastHr
            lastHr = effHr
            let winHrs5 = (max(0, i - 2)...min(epochCount - 1, i + 2)).compactMap { hrs[$0] }
            let med5Hr = HealthMetricsEngine.median(winHrs5) ?? effHr
            let winHrs9 = (max(0, i - 4)...min(epochCount - 1, i + 4)).compactMap { hrs[$0] }.sorted()
            let trimmedHrs9 = winHrs9.count >= 7 ? Array(winHrs9.dropFirst().dropLast()) : winHrs9
            let robustHrStd = sampleStd(trimmedHrs9)
            let winHrs11 = (max(0, i - 5)...min(epochCount - 1, i + 5)).compactMap { hrs[$0] }
            let hrStd11 = sampleStd(winHrs11)

            let winSdnns = (max(0, i - 4)...min(epochCount - 1, i + 4)).compactMap { sdnns[$0] }
            let smoothSdnn = HealthMetricsEngine.median(winSdnns) ?? sdnns[i] ?? nightSdnnBase
            let sdRatioNrem = smoothSdnn / quietNremSdnn

            // Local ~60m quiet HR window (avoids nocturnal HR cooling bias vs whole-night nadir)
            let locQuiet = (max(0, i - 60)...min(epochCount - 1, i + 60)).compactMap { idx -> Double? in
                (!hasMotion || mads[idx] <= quietMadRef * 2.2) && epMets[idx] < 1.35 ? hrs[idx] : nil
            }.sorted()
            let localQuietMed = HealthMetricsEngine.median(locQuiet) ?? nightHrBase
            let localNremHr = HealthMetricsEngine.percentile(locQuiet, p: 0.30) ?? nightHrBase
            let hrAboveLocalMed = med5Hr - localQuietMed
            let hrAboveLocalNrem = med5Hr - localNremHr

            let madLevel = clamp01((mads[i] - max(0.022, quietMadRef * 3.2)) / max(0.030, quietMadRef * 5.0))
            let angLevel = hasAngleData
                ? clamp01((angles[i] - max(1.0, quietAngleRef * 10.0)) / max(2.0, quietAngleRef * 20.0))
                : 0.0
            let metLevel = epMets[i] >= 1.48 ? min(1.25, (epMets[i] - 1.38) * 2.2) : 0.0
            let moveLevel = madLevel + angLevel + metLevel
            let stillFactor = 1.0 - clamp01(moveLevel)

            let elapsedMin = Double(i) * 0.5
            let nightFrac = Double(i) / Double(max(1, epochCount - 1))

            let onsetWake = clamp01((24.0 - elapsedMin) / 24.0)
                * ((hrAboveLocalNrem >= 2.2 || (hasAngleData && angles[i] > quietAngleRef * 1.8) || epMets[i] >= 1.45) ? 1.35 : 0.35)
            // Morning wakeup requires movement/arousal (keeps quiet morning REM from being mislabeled Awake)
            let hasOffsetMovement = (hasAngleData && angles[i] > max(0.4, quietAngleRef * 3.5))
                || mads[i] > max(0.010, quietMadRef * 1.8)
                || epMets[i] >= 1.45
                || hrAboveLocalNrem >= 3.5
            let offsetWake = clamp01((elapsedMin - (Double(epochCount) * 0.5 - 12.0)) / 12.0) * (hasOffsetMovement ? 1.45 : 0.0)
            sAwake[i] = moveLevel * 1.35
                + clamp01((hrAboveLocalNrem - 5.0) / 5.0) * (moveLevel > 0.10 ? 0.95 : 0.20)
                + onsetWake
                + offsetWake

            let tempBonus: Double = {
                guard let tb = nightTempBase else { return 0.0 }
                let nearTemps = (max(0, i - 10)...min(epochCount - 1, i + 10)).compactMap { tempBins[$0] }
                guard let tm = HealthMetricsEngine.median(nearTemps) else { return 0.0 }
                return clamp01((tm - tb) / 0.25) * 0.25
            }()

            let vagalRatio = (rmssds[i] ?? nightRmssdBase) / nightRmssdBase
            let dispRatio = (rmssds[i].map { ($0 > 1 ? (smoothSdnn / $0) : medianDisp) / max(0.5, medianDisp) }) ?? 1.0

            // Process-S Deep evidence: selective slow-wave stability (avoids inflating calm early Light)
            let rampIn = clamp01((elapsedMin - 12.0) / 14.0)
            let procSAdditive: Double = {
                if elapsedMin < 14.0 { return -0.50 }
                let lateDrop = (nightFrac > 0.51 || elapsedMin > 205.0) ? 0.55 : 0.0
                if denseIbiMode {
                    return -0.05 - 0.12 * clamp01(max(0.0, elapsedMin - 85.0) / 100.0) - lateDrop
                }
                return -0.15 - 0.12 * clamp01(max(0.0, elapsedMin - 85.0) / 95.0) - lateDrop
            }()
            let deepSdnn = denseIbiMode
                ? (clamp01((0.96 - dispRatio) / 0.22) * 0.45 + clamp01((0.99 - sdRatioNrem) / 0.35) * 0.55)
                : clamp01((0.88 - sdRatioNrem) / 0.25)
            let deepHrFlat = denseIbiMode
                ? clamp01((1.24 - robustHrStd) / 0.58)
                : clamp01((1.14 - robustHrStd) / 0.52)
            let deepAngle = hasAngleData
                ? clamp01((max(0.16, quietAngleRef * 1.35) - angles[i]) / max(0.09, quietAngleRef * 1.00))
                : 0.55
            let deepHrCalm = clamp01((0.68 - hrAboveLocalMed) / 0.95)
            let deepVagal = denseIbiMode ? clamp01((vagalRatio - 0.93) / 0.24) * 0.30 : 0.0
            let rawDeepPhys = denseIbiMode
                ? (0.56 * deepSdnn + 0.48 * deepHrFlat + 0.15 * deepAngle + 0.16 * deepHrCalm + deepVagal + (tempBonus * 0.72))
                : (0.52 * deepSdnn + 0.54 * deepHrFlat + 0.18 * deepAngle + 0.16 * deepHrCalm + (tempBonus * 0.72))
            sDeep[i] = stillFactor * rampIn * max(0.0, rawDeepPhys + procSAdditive)

            // Process-C REM evidence: active after 45m, scales smoothly into late morning without cold-HR penalty
            let procC = elapsedMin < 45.0 ? 0.0 : (0.82 + 0.24 * clamp01((nightFrac - 0.15) / 0.65))
            let remCardio = denseIbiMode
                ? max(clamp01((dispRatio - 1.01) / 0.22), clamp01((sdRatioNrem - 1.28) / 0.80))
                : clamp01((sdRatioNrem - 1.32) / 0.92)
            let remStd = clamp01((hrStd11 - 2.30) / 1.60)
            let remHrLift = denseIbiMode
                ? clamp01((hrAboveLocalNrem + 0.2) / 2.2) * 0.45
                : clamp01((hrAboveLocalNrem + 0.2) / 2.4) * 0.34
            let denseRemGate = !denseIbiMode || dispRatio >= 1.05 || sdRatioNrem >= 1.45
            sRem[i] = stillFactor * (denseRemGate ? 1.0 : 0.15) * procC * (0.76 * remCardio + 0.64 * remStd + remHrLift)

            sLight[i] = stillFactor * 0.96
        }

        // 2. Smooth continuous evidence curves (~5-6m receptive field)
        let smAwake = smoothTriangular(sAwake, radius: 4)
        let smLight = smoothTriangular(sLight, radius: 5)
        let smDeep = smoothTriangular(sDeep, radius: 5)
        let smRem = smoothTriangular(sRem, radius: 5)

        // 3. Sticky state decoding with balanced transition inertia
        let stageOrder: [SleepStageCategory] = [.awake, .light, .deep, .rem]
        var decodedStages = [SleepStageCategory](repeating: .light, count: epochCount)
        var confidences = [Float](repeating: 0.78, count: epochCount)
        var currentIdx = smAwake[0] >= 0.85 ? 0 : 1

        for i in 0..<epochCount {
            var cand = [smAwake[i], smLight[i], smDeep[i], smRem[i]]
            let maxOther = cand.max() ?? 1.0
            cand[currentIdx] += 0.12
            var bestIdx = currentIdx
            var bestVal = cand[currentIdx]
            for c in 0..<4 where cand[c] > bestVal {
                bestVal = cand[c]
                bestIdx = c
            }
            currentIdx = bestIdx
            decodedStages[i] = stageOrder[bestIdx]
            let margin = maxOther > 0 ? min(0.96, max(0.55, cand[bestIdx] / (maxOther + 0.35))) : 0.75
            confidences[i] = Float(margin)
        }

        // 4. Clean wearable bout consolidation:
        //    (a) Absorb mid-sleep micro-Awake flickers <= 6 epochs (<= 3.0m) unless MET >= 1.85
        var wIdx = 0
        while wIdx < epochCount {
            if decodedStages[wIdx] == .awake {
                var endRun = wIdx
                while endRun + 1 < epochCount && decodedStages[endRun + 1] == .awake { endRun += 1 }
                let runLen = endRun - wIdx + 1
                let isBoundary = (wIdx == 0 || endRun == epochCount - 1)
                let maxMet = (wIdx...endRun).map { epMets[$0] }.max() ?? 0.92
                if ((!isBoundary && runLen <= 6) || (isBoundary && runLen < 2)) && maxMet < 1.85 {
                    let prevSt = wIdx > 0 ? decodedStages[wIdx - 1] : .light
                    let nextSt = endRun + 1 < epochCount ? decodedStages[endRun + 1] : .light
                    let fill: SleepStageCategory = prevSt != .awake ? prevSt : (nextSt != .awake ? nextSt : .light)
                    for k in wIdx...endRun { decodedStages[k] = fill }
                }
                wIdx = endRun + 1
            } else {
                wIdx += 1
            }
        }

        //    (b) Bridge short Light interruptions (<= 10 epochs = 5m) flanked by the same Deep or REM block
        func bridgeSameFlankedGaps(maxGapEpochs: Int) {
            var idx = 0
            while idx < epochCount {
                if decodedStages[idx] == .light {
                    var endRun = idx
                    while endRun + 1 < epochCount && decodedStages[endRun + 1] == .light { endRun += 1 }
                    if (endRun - idx + 1) <= maxGapEpochs && idx > 0 && endRun + 1 < epochCount {
                        let left = decodedStages[idx - 1]
                        let right = decodedStages[endRun + 1]
                        if (left == .deep || left == .rem) && left == right {
                            for k in idx...endRun { decodedStages[k] = left }
                        }
                    }
                    idx = endRun + 1
                } else {
                    idx += 1
                }
            }
        }

        bridgeSameFlankedGaps(maxGapEpochs: 10)

        //    (c) Absorb isolated Deep/REM micro-slivers (< 8 epochs = 4m) into Light, then bridge cleanly
        var pIdx = 0
        while pIdx < epochCount {
            let st = decodedStages[pIdx]
            var endIdx = pIdx
            while endIdx + 1 < epochCount && decodedStages[endIdx + 1] == st {
                endIdx += 1
            }
            if (st == .deep || st == .rem) && (endIdx - pIdx + 1) < 8 {
                for k in pIdx...endIdx { decodedStages[k] = .light }
            }
            pIdx = endIdx + 1
        }
        bridgeSameFlankedGaps(maxGapEpochs: 10)

        var epochs: [SleepEpoch] = (0..<epochCount).map { i in
            SleepEpoch(
                timestampMs: alignedStart + Int64(i) * stepMs,
                stage: decodedStages[i],
                confidence: confidences[i],
                hrBpm: hrs[i].map(Float.init),
                rmssdMs: rmssds[i].map(Float.init),
                breathRateRpm: nil,
                tempCelsius: tempBins[i],
                spo2Percent: nil
            )
        }
        epochs = HealthMetricsEngine.smoothTransientSleepFlickers(epochs)

        let deep30 = epochs.filter { $0.stage == .deep }.count
        let light30 = epochs.filter { $0.stage == .light }.count
        let rem30 = epochs.filter { $0.stage == .rem }.count
        let awake30 = epochs.filter { $0.stage == .awake }.count
        let sleepHours = Double(deep30 + light30 + rem30) / 120.0

        let bdi = HealthMetricsEngine.estimateBdiFromTelemetry(
            sleepHours: sleepHours,
            spo2s: spo2s,
            epochs: epochs,
            epochHr: hrs,
            epochMad: mads,
            alignedStartMs: alignedStart,
            stepMs: stepMs
        )

        return (
            epochs: epochs,
            deepMinutes: (deep30 + 1) / 2,
            lightMinutes: (light30 + 1) / 2,
            remMinutes: (rem30 + 1) / 2,
            awakeMinutes: (awake30 + 1) / 2,
            estimatedBdi: bdi
        )
    }

    // MARK: - 3. Medians + Baselines + Stress Sensing + 15m Event Segmentation

    /// Evaluates quiet daytime medians, trailing Gaussian HRV baselines,
    /// piecewise autonomic arousal/recovery intensity, and 15-minute bout segmentation.
    public static func evaluateDaytimeStress(
        dayKey: String,
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)],
        bedtimeStartMs: Int64?,
        bedtimeEndMs: Int64?,
        sleepHrvMs: Double?,
        priorSummaries: [DailyMetricsSummary]
    ) -> (
        daytimeHrMedian: Double?,
        daytimeHrvMedian: Double?,
        daytimeHrvBaseline: Double?,
        nightHrvBaseline: Double?,
        stressedMinutes: Double,
        restoredMinutes: Double,
        timeline: [PlainAlgorithmStressPoint]
    ) {
        let cutMs = bedtimeEndMs ?? Int64.min
        var explicitByBin: [Int64: (hr: Double, rmssd: Double)] = [:]
        var ibiBins: [Int64: [IbiAmplitudeSample]] = [:]

        for rec in records {
            switch rec {
            case .hrvEvent(let h) where h.timestampMs > cutMs && h.averageHrBpm > 30 && h.rmssdMs > 0:
                explicitByBin[(h.timestampMs / 300_000) * 300_000] = (Double(h.averageHrBpm), Double(h.rmssdMs))
            case .ibiAndAmplitude(let s, _) where s.timestampMs > cutMs && s.validity == 1 && s.ibiMs >= 300 && s.ibiMs <= 2000:
                ibiBins[(s.timestampMs / 300_000) * 300_000, default: []].append(s)
            default:
                break
            }
        }

        let allBinKeys = Set(explicitByBin.keys).union(ibiBins.keys).sorted()
        guard !allBinKeys.isEmpty else {
            return (nil, nil, nil, sleepHrvMs, 0, 0, [])
        }

        // Quiet-daytime MET exclusion: reject observations within [metTs, metTs + 60_000] where MET > 1.8
        let highMetTimestamps = metSamples.filter { $0.met > 1.8 }.map(\.timestampMs)
        var quietWindows: [(ts: Int64, hr: Double, rmssd: Double)] = []
        for binTs in allBinKeys {
            if let bs = bedtimeStartMs, let be = bedtimeEndMs, binTs >= bs && binTs <= be { continue }
            let overlapsHighMet = highMetTimestamps.contains { binTs >= $0 && binTs <= $0 + 60_000 }
            if overlapsHighMet { continue }

            if let exp = explicitByBin[binTs] {
                quietWindows.append((binTs, exp.hr, exp.rmssd))
            } else if let samples = ibiBins[binTs], samples.count >= 5,
                      let r = HealthMetricsEngine.computeRMSSD(ibis: samples),
                      let medIbi = HealthMetricsEngine.median(samples.map { Double($0.ibiMs) }), medIbi > 0 {
                quietWindows.append((binTs, 60_000.0 / medIbi, r))
            }
        }

        guard !quietWindows.isEmpty else {
            return (nil, nil, nil, sleepHrvMs, 0, 0, [])
        }

        let dhrvMedian = HealthMetricsEngine.median(quietWindows.map(\.rmssd))
        let dhrMedian = HealthMetricsEngine.median(quietWindows.map(\.hr))

        // Gaussian weights + filtered nocturnal HRV median over trailing 21 days
        let validPrior = priorSummaries
            .filter { $0.dayKey < dayKey }
            .sorted { $0.dayKey < $1.dayKey }
            .suffix(21)

        let nightHrvCandidates = validPrior.compactMap { s -> Double? in
            guard s.totalSleepMinutes >= 240,
                  let hr = s.lowestSleepingHrBpm, hr >= 30 && hr <= 200,
                  let hrv = s.averageHrvMs, hrv >= 5 && hrv <= 150 else { return nil }
            if let temp = s.skinTempMedianCelsius, !(temp >= 28 && temp <= 40) { return nil }
            return hrv
        }
        let nightHrvBase = HealthMetricsEngine.median(nightHrvCandidates) ?? sleepHrvMs ?? dhrvMedian ?? 45.0

        let priorDaytimeMedians = validPrior.compactMap(\.daytimeHrvMedianMs).filter { $0 > 1 }
        let dhrvBaseline: Double = {
            if priorDaytimeMedians.count >= 2 {
                return gaussianWeightedAverage(priorDaytimeMedians)
            }
            // When historical daytime HRV baselines aren't accumulated yet, anchor seated reference to trailing nocturnal baseline (~0.72x)
            return max(10.0, nightHrvBase * 0.72)
        }()

        // Piecewise saturation & equalization for daytime autonomic stress/recovery score
        var timeline: [PlainAlgorithmStressPoint] = []
        timeline.reserveCapacity(quietWindows.count)
        for w in quietWindows {
            let scaled = scoreDaytimeStressPoint(
                dhrv: w.rmssd,
                dhrvBaseline: dhrvBaseline,
                nightHrvBaseline: nightHrvBase
            )
            let state: PlainAlgorithmStressPoint.ZoneState
            if scaled <= -0.4 { state = .stressed }
            else if scaled >= 0.4 { state = .restored }
            else { state = .neutral }

            timeline.append(PlainAlgorithmStressPoint(
                timestampMs: w.ts,
                hrBpm: w.hr,
                rmssdMs: w.rmssd,
                scaledScore: scaled,
                state: state
            ))
        }

        // Aggregate to 15-minute bins (900_000 ms) then run N=4, rule=2 dwell segmentation
        let binMs: Int64 = 900_000
        var binnedScores: [Int64: [Double]] = [:]
        for p in timeline {
            let binTs = (p.timestampMs / binMs) * binMs
            binnedScores[binTs, default: []].append(p.scaledScore)
        }
        let sortedBins = binnedScores.keys.sorted().map { ts -> (ts: Int64, val: Double) in
            let vals = binnedScores[ts]!
            return (ts, vals.reduce(0, +) / Double(vals.count))
        }

        let (stressedMin, restoredMin) = detectAstdEvents(bins15m: sortedBins, binWidthMs: binMs)

        return (dhrMedian, dhrvMedian, dhrvBaseline, nightHrvBase, stressedMin, restoredMin, timeline)
    }

    private static func gaussianWeightedAverage(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let n = Double(values.count)
        let std = n / 2.5
        let mid = (n - 1.0) / 2.0
        var wSum = 0.0
        var vSum = 0.0
        for (idx, val) in values.enumerated() {
            let d = Double(idx) - mid
            let w = exp(-(d * d) / (2.0 * std * std))
            vSum += val * w
            wSum += w
        }
        return wSum > 0 ? vSum / wSum : values[0]
    }

    private static func scoreDaytimeStressPoint(
        dhrv: Double,
        dhrvBaseline: Double,
        nightHrvBaseline: Double
    ) -> Double {
        let intensity = dhrv - dhrvBaseline
        let stressSat = lookupSaturation(
            nightHrvBaseline: nightHrvBaseline,
            limits: [10, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60, 65, 70, 75, 90, 120],
            values: [12, 13, 15, 16, 18, 20, 22, 24, 25, 27, 28, 29, 30, 31, 33, 34],
            fallback: 35.0
        ) * -1.0
        let recovSat = lookupSaturation(
            nightHrvBaseline: nightHrvBaseline,
            limits: [15, 20, 25, 30, 35, 40, 45, 50, 55, 60, 65, 70, 75, 95, 110, 120],
            values: [18, 19, 21, 24, 26, 27, 30, 32, 34, 35, 37, 38, 39, 42, 44, 45],
            fallback: 46.0
        )

        let rawScaled: Double
        if intensity < stressSat {
            rawScaled = -1.0
        } else if intensity < 0 {
            rawScaled = -intensity / stressSat // stressSat is negative, so result in [-1, 0)
        } else if intensity > recovSat {
            rawScaled = 1.0
        } else {
            rawScaled = intensity / recovSat
        }

        // `equalize_scaled_levels` with `scaled_level_limit = 0.4`, `target_level_limit = 0.5`
        let scaledLimit = 0.4
        let targetLimit = 0.5
        if abs(rawScaled) <= scaledLimit {
            return rawScaled * (targetLimit / scaledLimit)
        } else {
            let k = targetLimit / (1.0 - scaledLimit)
            let sign = rawScaled >= 0 ? 1.0 : -1.0
            return sign * (abs(rawScaled) * k + (1.0 - k))
        }
    }

    private static func lookupSaturation(
        nightHrvBaseline: Double,
        limits: [Double],
        values: [Double],
        fallback: Double
    ) -> Double {
        for i in 0..<min(limits.count, values.count) where nightHrvBaseline < limits[i] {
            return values[i]
        }
        return fallback
    }

    /// 15-minute dwell hysteresis detector (`extreme = 0.5`, `relaxed = 0.4`, `N = 4`, `rule = 2`, `allowed_merge_gap = 30m`).
    private static func detectAstdEvents(
        bins15m: [(ts: Int64, val: Double)],
        binWidthMs: Int64
    ) -> (stressedMinutes: Double, restoredMinutes: Double) {
        let minBins = 4
        guard bins15m.count >= minBins else { return (0, 0) }

        let extremeThr = 0.5
        let relaxedThr = 0.4
        let minWindowDeltaMs: Int64 = 3_300_000
        let maxWindowDeltaMs: Int64 = 3_900_000
        let allowedMergeGapMs: Int64 = 1_800_000

        let n = bins15m.count
        let isFinite = bins15m.map { $0.val.isFinite }
        let fullStressed = bins15m.map { $0.val <= -extremeThr }
        let borderStressed = bins15m.map { $0.val > -extremeThr && $0.val <= -relaxedThr }
        let fullRestored = bins15m.map { $0.val >= extremeThr }
        let borderRestored = bins15m.map { $0.val >= relaxedThr && $0.val < extremeThr }

        struct EventSpan {
            var typeId: Int // -1 stressed, +1 restored
            var startMs: Int64
            var endMs: Int64
        }

        func collectPass(typeId: Int, fully: [Bool], borderline: [Bool]) -> [EventSpan] {
            var out: [EventSpan] = []
            for i in 0...(n - minBins) {
                let jLast = i + minBins - 1
                guard isFinite[i] && isFinite[jLast] else { continue }
                let coveredMs = (bins15m[jLast].ts - bins15m[i].ts) + binWidthMs
                guard coveredMs >= minWindowDeltaMs && coveredMs <= maxWindowDeltaMs else { continue }
                // rule 2: both endpoints fully in zone, zero neutral/opposite samples, <= 1 borderline/NaN interior
                guard fully[i] && fully[jLast] else { continue }
                let sliceF = fully[i...jLast]
                let sliceB = borderline[i...jLast]
                let sliceFin = isFinite[i...jLast]
                let nFin = sliceFin.filter { $0 }.count
                let nFull = sliceF.filter { $0 }.count
                let nBorder = sliceB.filter { $0 }.count
                let nNan = minBins - nFin
                let nOther = nFin - nFull - nBorder
                if nOther == 0 && (nNan + nBorder) <= 1 && nFull >= 1 {
                    out.append(EventSpan(typeId: typeId, startMs: bins15m[i].ts, endMs: bins15m[jLast].ts))
                }
            }
            return out
        }

        func mergeSameType(_ spans: [EventSpan]) -> [EventSpan] {
            var merged: [EventSpan] = []
            for s in spans {
                if let last = merged.last, last.typeId == s.typeId, (s.startMs - last.endMs) <= allowedMergeGapMs {
                    if s.endMs > last.endMs { merged[merged.count - 1].endMs = s.endMs }
                } else {
                    merged.append(s)
                }
            }
            return merged
        }

        var combined = (collectPass(typeId: -1, fully: fullStressed, borderline: borderStressed)
            + collectPass(typeId: 1, fully: fullRestored, borderline: borderRestored))
            .sorted { $0.startMs < $1.startMs }
        guard !combined.isEmpty else { return (0, 0) }

        combined = mergeSameType(combined)
        var tsToIdx: [Int64: Int] = [:]
        for (i, b) in bins15m.enumerated() { tsToIdx[b.ts] = i }

        for k in 0..<combined.count {
            let zone = combined[k].typeId == -1 ? fullStressed : fullRestored
            let prevTs = combined[k].startMs - binWidthMs
            if let idx = tsToIdx[prevTs], zone[idx] { combined[k].startMs = prevTs }
            let nextTs = combined[k].endMs + binWidthMs
            if let idx = tsToIdx[nextTs], zone[idx] { combined[k].endMs = nextTs }
        }
        combined = mergeSameType(combined)

        var stressedMin = 0.0
        var restoredMin = 0.0
        for sp in combined {
            let durMin = Double((sp.endMs - (sp.startMs - binWidthMs))) / 60_000.0
            if sp.typeId == -1 { stressedMin += durMin }
            else if sp.typeId == 1 { restoredMin += durMin }
        }
        return (stressedMin, restoredMin)
    }

    // MARK: - 4. High / Low HR Excursion Screening

    public static func detectHighLowHrExcursions(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)],
        bedtimeStartMs: Int64?,
        bedtimeEndMs: Int64?,
        highThresholdBpm: Double = 100.0,
        lowThresholdBpm: Double = 45.0,
        avgIbiq: Double = 0.9
    ) -> (excursions: [HrExcursion], windowCount: Int) {
        var ibis: [IbiAmplitudeSample] = []
        for rec in records {
            if case .ibiAndAmplitude(let s, _) = rec {
                if let bs = bedtimeStartMs, let be = bedtimeEndMs, be > bs,
                   s.timestampMs >= bs && s.timestampMs <= be {
                    continue
                }
                ibis.append(s)
            }
        }
        ibis.sort { $0.timestampMs < $1.timestampMs }
        let sortedMet = metSamples.sorted { $0.timestampMs < $1.timestampMs }
        guard !ibis.isEmpty && !sortedMet.isEmpty else { return ([], 0) }

        // Mask non-wear (0.10) and keep >= 0
        let validMetPts = sortedMet.filter { $0.met >= 0 && abs(Double($0.met) - 0.10) > 1.01e-6 }
        guard let firstValidMet = validMetPts.first?.timestampMs,
              let lastValidMet = validMetPts.last?.timestampMs,
              let firstAnyMet = sortedMet.first?.timestampMs else {
            return ([], 0)
        }

        let windowSizeMs: Int64 = 600_000
        let stepMs: Int64 = 300_000
        let lookbackMs: Int64 = 300_000
        let ibiqThr = max(0.2, avgIbiq * 0.5)
        let n1IbiqThr = max(0.4, avgIbiq)

        let endMs = lastValidMet - windowSizeMs
        var curMs = firstValidMet
        var windowCount = 0
        var rawEvents: [HrExcursion] = []

        while curMs <= endMs {
            let winEndMs = curMs + windowSizeMs
            let lookStartMs = curMs - lookbackMs
            defer { curMs += stepMs }

            guard lookStartMs >= firstAnyMet else { continue }
            let metSlice = sortedMet.filter { $0.timestampMs >= lookStartMs && $0.timestampMs < winEndMs }
            guard !metSlice.isEmpty,
                  metSlice.allSatisfy({ $0.met >= 0 && abs(Double($0.met) - 0.10) > 1.01e-6 }),
                  let maxMet = metSlice.map({ Double($0.met) }).max(),
                  maxMet < 1.8 else {
                continue
            }

            let winIbis = ibis.filter { $0.timestampMs >= curMs && $0.timestampMs < winEndMs }
            guard !winIbis.isEmpty else { continue }

            // Segment periods separated by >= 60s gap; keep periods 30s..120s with >= 4 valid beats
            var periodHrs: [Double] = []
            var periodIbiqs: [Double] = []
            var segStart = 0
            for i in 1...winIbis.count {
                let isEnd = (i == winIbis.count) || ((winIbis[i].timestampMs - winIbis[i - 1].timestampMs) >= 60_000)
                if isEnd && i > segStart {
                    let seg = Array(winIbis[segStart..<i])
                    let durMs = seg.last!.timestampMs - seg.first!.timestampMs
                    if durMs >= 30_000 && durMs <= 120_000 {
                        let validVals = seg.filter { $0.validity == 1 && $0.ibiMs >= 300 && $0.ibiMs <= 2000 }.map { Double($0.ibiMs) }
                        let sampIbiq = Double(validVals.count) / Double(seg.count)
                        if validVals.count >= 4, let medIbi = HealthMetricsEngine.median(validVals), medIbi > 0, sampIbiq >= ibiqThr {
                            periodHrs.append(60_000.0 / medIbi)
                            periodIbiqs.append(sampIbiq)
                        }
                    }
                    segStart = i
                }
            }

            guard !periodHrs.isEmpty else { continue }
            windowCount += 1
            let meanHr = periodHrs.reduce(0, +) / Double(periodHrs.count)
            let passN1 = (periodHrs.count > 1) || (periodIbiqs[0] > n1IbiqThr)
            guard passN1 else { continue }

            if meanHr > highThresholdBpm {
                rawEvents.append(HrExcursion(
                    startMs: curMs, endMs: winEndMs,
                    kind: .elevatedRestingHr, peakOrNadirBpm: meanHr, durationMinutes: 10
                ))
            } else if meanHr < lowThresholdBpm {
                rawEvents.append(HrExcursion(
                    startMs: curMs, endMs: winEndMs,
                    kind: .lowRestingHr, peakOrNadirBpm: meanHr, durationMinutes: 10
                ))
            }
        }

        // Merge overlapping/adjacent 10m windows of identical type
        var merged: [HrExcursion] = []
        for ev in rawEvents {
            if let last = merged.last, last.kind == ev.kind, ev.startMs <= last.endMs {
                let peak = ev.kind == .elevatedRestingHr ? max(last.peakOrNadirBpm, ev.peakOrNadirBpm) : min(last.peakOrNadirBpm, ev.peakOrNadirBpm)
                let newEnd = max(last.endMs, ev.endMs)
                merged[merged.count - 1] = HrExcursion(
                    startMs: last.startMs,
                    endMs: newEnd,
                    kind: last.kind,
                    peakOrNadirBpm: peak,
                    durationMinutes: Int((newEnd - last.startMs) / 60_000)
                )
            } else {
                merged.append(ev)
            }
        }

        return (merged, windowCount)
    }

    // MARK: - 5. Biomarker Symptom / Strain Z-Score

    /// Evaluates multi-biomarker deviation Z-scores against 3–30 prior nights,
    /// calibrated around `0.78` (minor signs) and `0.85` (major signs).
    public static func computeSymptomStrainScore(
        daySummary: DailyMetricsSummary,
        priorSummaries: [DailyMetricsSummary],
        dayKey: String
    ) -> (score: Double?, contributors: [String]) {
        let validPrior = priorSummaries
            .filter { $0.dayKey < dayKey && $0.totalSleepMinutes >= 60 }
            .sorted { $0.dayKey > $1.dayKey }
            .prefix(30)
        guard validPrior.count >= 3 else { return (nil, []) }

        func biomarkerZ(
            label: String,
            current: Double?,
            series: [Double],
            sign: Double, // +1 higher=strain, -1 lower=strain, 0 either
            thresholdZ: Double,
            floorStd: Double
        ) -> (z: Double, weightedContrib: Double, desc: String)? {
            guard let current, series.count >= 3, let med = HealthMetricsEngine.median(series) else { return nil }
            let mean = series.reduce(0, +) / Double(series.count)
            let varSum = series.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
            let std = max(floorStd, sqrt(varSum / Double(series.count - 1)))
            let rawZ = (current - med) / std
            let directedZ = sign == 0 ? abs(rawZ) : (rawZ * sign)
            let clipped = max(-1.5, min(5.0, directedZ))
            let ratio = directedZ / thresholdZ
            let signTxt = rawZ >= 0 ? "+" : ""
            return (clipped, ratio, "\(label) \(signTxt)\(String(format: "%.1f", rawZ)) SD")
        }

        var sumZ = 0.0
        var sumW = 0.0
        var activeContributors: [(ratio: Double, desc: String)] = []

        if let lowHr = biomarkerZ(label: "Lowest HR", current: daySummary.lowestSleepingHrBpm, series: validPrior.compactMap(\.lowestSleepingHrBpm), sign: 1.0, thresholdZ: 1.30, floorStd: 1.5) {
            sumZ += 0.28 * lowHr.z; sumW += 0.28
            if lowHr.weightedContrib >= 1.0 { activeContributors.append((lowHr.weightedContrib, lowHr.desc)) }
        }
        if let avgHr = biomarkerZ(label: "Avg Sleep HR", current: daySummary.averageSleepingHrBpm, series: validPrior.compactMap(\.averageSleepingHrBpm), sign: 1.0, thresholdZ: 1.457, floorStd: 1.8) {
            sumZ += 0.14 * avgHr.z; sumW += 0.14
            if avgHr.weightedContrib >= 1.0 { activeContributors.append((avgHr.weightedContrib, avgHr.desc)) }
        }
        if let hrv = daySummary.averageHrvMs {
            let lnPrior = validPrior.compactMap(\.averageHrvMs).filter { $0 > 1 }.map { log($0) }
            if let hrvRes = biomarkerZ(label: "HRV", current: log(max(1.0, hrv)), series: lnPrior, sign: -1.0, thresholdZ: 1.11, floorStd: 0.15) {
                sumZ += 0.26 * hrvRes.z; sumW += 0.26
                if hrvRes.weightedContrib >= 1.0 { activeContributors.append((hrvRes.weightedContrib, hrvRes.desc)) }
            }
        }
        if let temp = biomarkerZ(label: "Skin Temp", current: daySummary.skinTempMedianCelsius, series: validPrior.compactMap(\.skinTempMedianCelsius), sign: 1.0, thresholdZ: 1.00, floorStd: 0.20) {
            sumZ += 0.22 * temp.z; sumW += 0.22
            if temp.weightedContrib >= 1.0 { activeContributors.append((temp.weightedContrib, temp.desc)) }
        }
        if let br = biomarkerZ(label: "Breath Rate", current: daySummary.averageBreathRateRpm, series: validPrior.compactMap(\.averageBreathRateRpm), sign: 0.0, thresholdZ: 1.457, floorStd: 0.45) {
            sumZ += 0.10 * br.z; sumW += 0.10
            if br.weightedContrib >= 1.0 { activeContributors.append((br.weightedContrib, br.desc)) }
        }

        guard sumW >= 0.40 else { return (nil, []) }
        let combinedZ = sumZ / sumW
        // Centered so normal ~0.22, minor strain (+1.5 SD) ~0.78, major multi-vital strain (+2.2 SD) ~0.88
        let score = 1.0 / (1.0 + exp(-(combinedZ - 0.85) * 1.95))
        let top = activeContributors.sorted { $0.ratio > $1.ratio }.map(\.desc)
        return (score, top)
    }

    // MARK: - Cross-Check Against OpenScienceEngine

    #if DEBUG
    public static func buildCrossChecks(
        algorithm: PlainAlgorithmDayEvaluation,
        openScience: OpenScienceDayEvaluation,
        sleepAgreement: HypnogramAgreementResult?
    ) -> [AlgorithmCrossCheckItem] {
        var items: [AlgorithmCrossCheckItem] = []

        // 1. Sleep Total & Stage Match
        let sleepDiff = algorithm.totalSleepMinutes - openScience.totalSleepMinutes
        let agreePct = sleepAgreement.map { Int($0.agreementPercent.rounded()) }
        let swPct = sleepAgreement.map { Int($0.sleepWakeAgreementPercent.rounded()) }
        let sleepStatus: AlgorithmCrossCheckItem.Status = {
            if algorithm.totalSleepMinutes == 0 && openScience.totalSleepMinutes == 0 { return .aligned }
            if let ag = agreePct, ag >= 80 && abs(sleepDiff) <= 20 { return .aligned }
            if let ag = agreePct, ag >= 65 && abs(sleepDiff) <= 35 { return .expectedDiff }
            return .diverged
        }()
        items.append(AlgorithmCrossCheckItem(
            id: "sleep",
            metric: "Sleep Staging",
            algorithmValue: "\(algorithm.totalSleepMinutes)m (\(algorithm.deepMinutes)/\(algorithm.lightMinutes)/\(algorithm.remMinutes)/\(algorithm.awakeMinutes))",
            openScienceValue: "\(openScience.totalSleepMinutes)m (\(openScience.deepMinutes)/\(openScience.lightMinutes)/\(openScience.remMinutes)/\(openScience.awakeMinutes))",
            deltaSummary: agreePct.map { "\($0)% match (SW \(swPct ?? 0)%)" } ?? "\(sleepDiff >= 0 ? "+" : "")\(sleepDiff)m",
            status: sleepStatus,
            note: "Algorithm models early homeostatic Deep + late REM hysteresis over a 60m local HR baseline; Open-Science uses a 4-state whole-night Viterbi HMM."
        ))

        // 2. BDI
        let bdiNote: String
        let bdiStatus: AlgorithmCrossCheckItem.Status
        let bdiDelta: String
        if let aBdi = algorithm.estimatedBdi, let oBdi = openScience.estimatedBdi {
            let d = abs(aBdi - oBdi)
            bdiDelta = String(format: "%.1f /hr diff", d)
            bdiStatus = d <= 1.5 ? .aligned : .diverged
            bdiNote = "Both count >=3% SpO2 desaturations (or cyclic HR bursts) per sleep hour."
        } else {
            bdiDelta = "--"
            bdiStatus = .aligned
            bdiNote = "Requires >= 30m of scored sleep telemetry."
        }
        items.append(AlgorithmCrossCheckItem(
            id: "bdi",
            metric: "Breathing Disturbances (BDI)",
            algorithmValue: algorithm.estimatedBdi.map { String(format: "%.1f /hr", $0) } ?? "--",
            openScienceValue: openScience.estimatedBdi.map { String(format: "%.1f /hr", $0) } ?? "--",
            deltaSummary: bdiDelta,
            status: bdiStatus,
            note: bdiNote
        ))

        // 3. Steps
        let stepDiff = algorithm.estimatedSteps - openScience.estimatedSteps
        let maxSteps = max(1, max(algorithm.estimatedSteps, openScience.estimatedSteps))
        let stepPctDiff = Double(abs(stepDiff)) / Double(maxSteps)
        let stepStatus: AlgorithmCrossCheckItem.Status = {
            if abs(stepDiff) <= 350 || stepPctDiff <= 0.15 { return .aligned }
            if algorithm.realStepsDecodedFrames > 0 { return .expectedDiff }
            return .diverged
        }()
        items.append(AlgorithmCrossCheckItem(
            id: "steps",
            metric: "Daily Steps",
            algorithmValue: "\(algorithm.estimatedSteps) (\(algorithm.realStepsDecodedFrames) 0x7a/7b bins)",
            openScienceValue: "\(openScience.estimatedSteps) (MET gated)",
            deltaSummary: "\(stepDiff >= 0 ? "+" : "")\(stepDiff)",
            status: stepStatus,
            note: algorithm.realStepsDecodedFrames > 0
                ? "Algorithm decodes 0x7a/0x7b stride cadence + L-shape doubling (`\(algorithm.realStepsTotal)` RS steps) merged with MET fallback."
                : "No 0x7a/0x7b packets present; both use motion-gated 1m MET cadence."
        ))

        // 4. Daytime Stress & Restoration
        let stressDiff = Int((algorithm.stressedMinutes - openScience.arousedMinutes).rounded())
        let restDiff = Int((algorithm.restoredMinutes - openScience.restoredMinutes).rounded())
        let stressAligned = abs(stressDiff) <= 35 && abs(restDiff) <= 35
        items.append(AlgorithmCrossCheckItem(
            id: "stress",
            metric: "Daytime Stress / Restored",
            algorithmValue: "\(Int(algorithm.stressedMinutes.rounded()))m / \(Int(algorithm.restoredMinutes.rounded()))m",
            openScienceValue: "\(Int(openScience.arousedMinutes.rounded()))m / \(Int(openScience.restoredMinutes.rounded()))m",
            deltaSummary: "Stress \(stressDiff >= 0 ? "+" : "")\(stressDiff)m · Rest \(restDiff >= 0 ? "+" : "")\(restDiff)m",
            status: stressAligned ? .aligned : .expectedDiff,
            note: "Algorithm uses 15m dwell hysteresis (55–65m runs); Open-Science uses 5m Baevsky SI + RMSSD windows."
        ))

        // 5. High/Low HR
        let algoH = algorithm.hrExcursions.filter { $0.kind == .elevatedRestingHr }.count
        let algoL = algorithm.hrExcursions.filter { $0.kind == .lowRestingHr }.count
        let osH = openScience.hrExcursions.filter { $0.kind == .elevatedRestingHr }.count
        let osL = openScience.hrExcursions.filter { $0.kind == .lowRestingHr }.count
        items.append(AlgorithmCrossCheckItem(
            id: "hilo",
            metric: "High / Low Resting HR",
            algorithmValue: "\(algoH)H / \(algoL)L (\(algorithm.evaluatedHrWindows)w)",
            openScienceValue: "\(osH)H / \(osL)L",
            deltaSummary: (algoH == osH && algoL == osL) ? "Exact match" : "H:\(algoH - osH) L:\(algoL - osL)",
            status: (algoH == osH && algoL == osL) ? .aligned : .expectedDiff,
            note: "Algorithm uses 10m sliding windows with 5m MET lookback & IBIQ gating."
        ))

        // 6. Strain / Symptom Index
        let strainStatus: AlgorithmCrossCheckItem.Status
        let strainDelta: String
        if let aS = algorithm.symptomStrainScore, let oS = openScience.physiologicalStrainScore {
            let d = abs(aS - oS)
            strainDelta = String(format: "%.2f diff", d)
            strainStatus = d <= 0.18 ? .aligned : .expectedDiff
        } else {
            strainDelta = "--"
            strainStatus = .aligned
        }
        items.append(AlgorithmCrossCheckItem(
            id: "strain",
            metric: "Biomarker Strain Index",
            algorithmValue: algorithm.symptomStrainScore.map { String(format: "%.2f", $0) } ?? "--",
            openScienceValue: openScience.physiologicalStrainScore.map { String(format: "%.2f", $0) } ?? "--",
            deltaSummary: strainDelta,
            status: strainStatus,
            note: "Algorithm uses directed biomarker Z-thresholds (0.78 minor / 0.85 major) vs Stouffer MAD Z-score."
        ))

        return items
    }
    #endif

    // MARK: - Helpers

    private static func buildStageSummaries(
        sleepRes: (epochs: [SleepEpoch], deepMinutes: Int, lightMinutes: Int, remMinutes: Int, awakeMinutes: Int, estimatedBdi: Double?),
        stepRes: (buckets: [StepBucket], totalSteps: Int, decodedFrames: Int, acceptedFrames: Int, realStepsOnly: Int),
        stressRes: (daytimeHrMedian: Double?, daytimeHrvMedian: Double?, daytimeHrvBaseline: Double?, nightHrvBaseline: Double?, stressedMinutes: Double, restoredMinutes: Double, timeline: [PlainAlgorithmStressPoint]),
        hiloRes: (excursions: [HrExcursion], windowCount: Int),
        strainRes: (score: Double?, contributors: [String]),
        highHrBpm: Double,
        lowHrBpm: Double
    ) -> [PlainAlgorithmStageSummary] {
        [
            PlainAlgorithmStageSummary(
                id: "realsteps",
                stageName: "1. RealSteps Bit Decoder & Gate",
                ruleSummary: "Unpacks 27 bit-quantized 10s features (log/sqrt), rejects MET < 1.80 or low amplitude (<0.03 frac / <10 mg), applies L-shape 2× stride doubling, merges MET fallback.",
                resultSummary: stepRes.decodedFrames > 0
                    ? "\(stepRes.acceptedFrames)/\(stepRes.decodedFrames) active 10s bins -> \(stepRes.realStepsOnly) RS + fallback = \(stepRes.totalSteps) steps"
                    : "No 0x7a/0x7b packets; \(stepRes.totalSteps) steps via motion-gated MET cadence"
            ),
            PlainAlgorithmStageSummary(
                id: "sleep",
                stageName: "2. Smoothed Process-S/C Sleep Blocks",
                ruleSummary: "Scores continuous Awake/Light/Deep/REM evidence (60m local HR floor, ~3.4h Process-S Deep decay, late-night Process-C REM), applies ~5–6m temporal smoothing, and bridges short micro-wakes/gaps into solid blocks.",
                resultSummary: "\(sleepRes.deepMinutes + sleepRes.lightMinutes + sleepRes.remMinutes)m sleep (D:\(sleepRes.deepMinutes) L:\(sleepRes.lightMinutes) R:\(sleepRes.remMinutes) W:\(sleepRes.awakeMinutes))" + (sleepRes.estimatedBdi.map { String(format: " · BDI %.1f", $0) } ?? "")
            ),
            PlainAlgorithmStageSummary(
                id: "stress",
                stageName: "3. Medians, Baselines & Dwell Stress",
                ruleSummary: "Excludes MET > 1.8 within 60s, computes Gaussian trailing baseline, scales intensity via HRV lookup tables, segments 15m bins via N=4 rule=2 hysteresis.",
                resultSummary: "HRV med \(stressRes.daytimeHrvMedian.map { "\(Int($0.rounded()))ms" } ?? "--") (base \(stressRes.daytimeHrvBaseline.map { "\(Int($0.rounded()))ms" } ?? "--")) -> \(Int(stressRes.stressedMinutes.rounded()))m stressed / \(Int(stressRes.restoredMinutes.rounded()))m restored"
            ),
            PlainAlgorithmStageSummary(
                id: "hilo",
                stageName: "4. Quiet High/Low HR Windows",
                ruleSummary: "Slides 10m windows (5m step, 5m MET < 1.8 lookback), requires valid 30–120s IBI bursts >= threshold quality, flags mean HR > \(Int(highHrBpm)) or < \(Int(lowHrBpm)) bpm.",
                resultSummary: "\(hiloRes.windowCount) valid quiet windows -> \(hiloRes.excursions.filter { $0.kind == .elevatedRestingHr }.count) high / \(hiloRes.excursions.filter { $0.kind == .lowRestingHr }.count) low bouts"
            ),
            PlainAlgorithmStageSummary(
                id: "strain",
                stageName: "5. Multi-Biomarker Strain Z-Score",
                ruleSummary: "Evaluates RHR (+), Avg HR (+), ln(RMSSD) (-), Skin Temp (+), and Breath Rate (±) Z-scores against 3–30 prior nights.",
                resultSummary: strainRes.score.map {
                    let extras = strainRes.contributors.isEmpty ? "within baseline" : strainRes.contributors.joined(separator: ", ")
                    return String(format: "%.2f (%@)", $0, extras)
                } ?? "Needs >= 3 prior nights"
            )
        ]
    }

}
