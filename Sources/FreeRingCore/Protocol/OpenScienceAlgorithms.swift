#if DEBUG
import Foundation
import FreeRingProtocol

// MARK: - Open-Science Outputs

public struct OpenScienceDetectedBout: Identifiable, Equatable, Codable, Sendable {
    public var id: Int64 { startMs }
    public let startMs: Int64
    public let endMs: Int64
    public let durationMinutes: Int
    public let meanMet: Double
    public let peakMet: Double
    public let estimatedSteps: Int
    public let estimatedKcal: Double
    public let meanHrBpm: Double?
    public let classification: String
}

public struct OpenScienceAutonomicPoint: Identifiable, Equatable, Codable, Sendable {
    public var id: Int64 { timestampMs }
    public let timestampMs: Int64
    public let hrBpm: Double
    public let rmssdMs: Double
    public let baevskyStressIndex: Double
    /// Positive (> 0.5) = autonomic arousal; negative (< -0.5) = parasympathetic recovery
    public let normalizedArousalZ: Double
    public let state: AutonomicState

    public enum AutonomicState: String, Codable, Sendable {
        case restored = "Restored"
        case balanced = "Balanced"
        case aroused = "Aroused"
    }
}

public struct OpenScienceDayEvaluation: Equatable, Codable, Sendable {
    public let dayKey: String
    public let bedtimeStartMs: Int64?
    public let bedtimeEndMs: Int64?

    // 1. Sleep (Open-Science Viterbi + BDI)
    public let sleepEpochs: [SleepEpoch]
    public let totalSleepMinutes: Int
    public let deepMinutes: Int
    public let lightMinutes: Int
    public let remMinutes: Int
    public let awakeMinutes: Int
    public let estimatedBdi: Double?

    // 2. Activity & Energy (Motion-Gated Cadence + Keytel/Schofield + Bout Detector)
    public let estimatedSteps: Int
    public let stepBuckets: [StepBucket]
    public let activeCaloriesKcal: Double
    public let totalCaloriesKcal: Double
    public let detectedBouts: [OpenScienceDetectedBout]
    public let trimpLoad: Double

    // 3. Daytime Vitals, Autonomic Balance & Resting HR Screening
    public let daytimeHrMedianBpm: Double?
    public let daytimeHrvMedianMs: Double?
    public let arousedMinutes: Double
    public let restoredMinutes: Double
    public let autonomicTimeline: [OpenScienceAutonomicPoint]
    public let hrExcursions: [OpenScienceHrExcursion]

    // 4. Multi-Biomarker Strain Z & Resilience (Debug Lab Comparison)
    public let physiologicalStrainScore: Double?
    public let resilienceBalanceScore: Double?
    public let computeTimeMs: Double
}

// MARK: - Open-Science Engine (Debug Reference Evaluator)

public enum OpenScienceEngine {

    public static func evaluateDay(
        dayKey: String,
        records: [DecodedRingRecord],
        sleepRecords: [DecodedRingRecord]? = nil,
        baselineSummary: DailyMetricsSummary? = nil,
        priorSummaries: [DailyMetricsSummary] = [],
        profile: UserBiometricsProfile = UserBiometricsProfile(),
        highHrThresholdBpm: Double = 100.0,
        lowHrThresholdBpm: Double = 45.0
    ) -> OpenScienceDayEvaluation {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let sleepSource = sleepRecords ?? records

        let sleepSummary = baselineSummary ?? HealthMetricsEngine.summarize(
            dayKey: dayKey,
            records: records,
            sleepRecords: sleepSource,
            profile: profile
        )

        // 1. Sleep Staging & BDI (Pure Cardiorespiratory + Actigraphy HMM)
        let sleepRes = scoreSleepNight(
            records: sleepSource,
            bedtimeStartMs: sleepSummary.bedtimeStartMs,
            bedtimeEndMs: sleepSummary.bedtimeEndMs
        )

        // 2. Motion-Gated Step Cadence & Buckets
        let metSamples = HealthMetricsEngine.expandedMetSamples(from: records)
        let stepRes = estimateStepsOpenScience(records: records, metSamples: metSamples)

        // 3. Compendium + Keytel Energy Expenditure
        let eeRes = HealthMetricsEngine.estimateEnergyExpenditure(
            records: records,
            metSamples: metSamples,
            profile: profile
        )

        // 4. Automatic Workout Bout Detector
        let bouts = detectActivityBouts(
            records: records,
            metSamples: metSamples,
            restingHrBpm: sleepSummary.lowestSleepingHrBpm ?? 58.0,
            profile: profile
        )

        // 5. Banister TRIMP Training Load
        let trimp = computeBanisterTrimp(
            records: records,
            metSamples: metSamples,
            restingHrBpm: sleepSummary.lowestSleepingHrBpm ?? 58.0,
            profile: profile
        )

        // 6. Quiet-State Daytime Autonomic Balance (Baevsky SI + Normalized Vagal RMSSD)
        let stressRes = estimateAutonomicStressAndRecovery(
            records: records,
            metSamples: metSamples,
            bedtimeEndMs: sleepSummary.bedtimeEndMs,
            sleepRhrBpm: sleepSummary.lowestSleepingHrBpm ?? sleepSummary.averageSleepingHrBpm ?? 58.0,
            sleepHrvBaselineMs: sleepSummary.averageHrvMs ?? 50.0
        )

        // 7. Stationary Awake High/Low HR Excursion Screening
        let excursions = detectHighLowHrExcursions(
            records: records,
            metSamples: metSamples,
            bedtimeStartMs: sleepSummary.bedtimeStartMs,
            bedtimeEndMs: sleepSummary.bedtimeEndMs,
            highThresholdBpm: highHrThresholdBpm,
            lowThresholdBpm: lowHrThresholdBpm
        )

        // 8. Multi-Biomarker Strain Z-Score & Chronic Resilience Balance
        let strainZ = computePhysiologicalStrainIndex(
            daySummary: sleepSummary,
            priorSummaries: priorSummaries,
            dayKey: dayKey
        )
        let resilience = computeResilienceBalance(
            daySummary: sleepSummary,
            priorSummaries: priorSummaries,
            dayKey: dayKey
        )

        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0

        return OpenScienceDayEvaluation(
            dayKey: dayKey,
            bedtimeStartMs: sleepSummary.bedtimeStartMs,
            bedtimeEndMs: sleepSummary.bedtimeEndMs,
            sleepEpochs: sleepRes.epochs,
            totalSleepMinutes: sleepRes.deepMinutes + sleepRes.lightMinutes + sleepRes.remMinutes,
            deepMinutes: sleepRes.deepMinutes,
            lightMinutes: sleepRes.lightMinutes,
            remMinutes: sleepRes.remMinutes,
            awakeMinutes: sleepRes.awakeMinutes,
            estimatedBdi: sleepRes.estimatedBdi,
            estimatedSteps: stepRes.totalSteps,
            stepBuckets: stepRes.buckets,
            activeCaloriesKcal: eeRes.activeKcal,
            totalCaloriesKcal: eeRes.totalKcal,
            detectedBouts: bouts,
            trimpLoad: trimp,
            daytimeHrMedianBpm: stressRes.daytimeHrMedian,
            daytimeHrvMedianMs: stressRes.daytimeHrvMedian,
            arousedMinutes: stressRes.arousedMinutes,
            restoredMinutes: stressRes.restoredMinutes,
            autonomicTimeline: stressRes.timeline,
            hrExcursions: excursions,
            physiologicalStrainScore: strainZ,
            resilienceBalanceScore: resilience,
            computeTimeMs: elapsedMs
        )
    }

    // MARK: - 1. Open-Science Cardiorespiratory + Actigraphy Sleep Staging & BDI

    /// Classifies 30-second sleep stages strictly from physiological telemetry (`IBI`, `SleepAcmPeriod`/`MET`, `SleepTemp`, `SpO2`)
    /// without reading firmware stage labels (`SleepPeriodInfo.sleepStateCode`) or circadian-clock weighting (`US 12,763,198`).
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
                    if t >= winStart && t <= winEnd {
                        mets.append((t, Double(max(0, min(30, v)))))
                    }
                }
            case .sleepTemp(let ts, let c):
                if ts >= winStart && ts <= winEnd && c > 25 && c < 42 {
                    temps.append((ts, c))
                }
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
            if idx >= 0 && idx < epochCount {
                ibiBins[idx, default: []].append(s)
            }
        }

        var acmBins: [Int: [Double]] = [:]
        var angleBins: [Int: [Double]] = [:]
        for a in acms {
            let idx = Int((a.ts - alignedStart) / stepMs)
            if idx >= 0 && idx < epochCount {
                acmBins[idx, default: []].append(a.mad)
                angleBins[idx, default: []].append(a.angleIqr)
            }
        }

        var metBins: [Int: Double] = [:]
        for m in mets {
            let idxBase = Int((m.ts - alignedStart) / stepMs)
            for off in 0...1 {
                let idx = idxBase + off
                if idx >= 0 && idx < epochCount {
                    metBins[idx] = max(metBins[idx] ?? 0, m.met)
                }
            }
        }

        var tempBins: [Int: Double] = [:]
        for t in temps {
            let idx = Int((t.ts - alignedStart) / stepMs)
            if idx >= 0 && idx < epochCount { tempBins[idx] = t.c }
        }

        // Per-30s raw features with +/-1 epoch (90s) overlapping IBI context.
        // Note: Ring IR PPG often sends subsampled IBI packets (~5 beats / 30s, ~6.5s apart) rather than every beat,
        // so consecutive-pair RMSSD can be sparse while 90s IQR-trimmed SDNN & sliding HR variability remain dense.
        struct EpochFeat {
            let hr: Double?
            let rmssd: Double?
            let sdnn: Double?
            let mad: Double
            let angleIqr: Double
            let met: Double
            let amp: Double?
            let validBeats: Int
        }

        var rawFeats: [EpochFeat] = []
        rawFeats.reserveCapacity(epochCount)
        for i in 0..<epochCount {
            let centerIbis = ibiBins[i] ?? []
            var ctxIbis: [IbiAmplitudeSample] = []
            for j in max(0, i - 1)...min(epochCount - 1, i + 1) {
                if let arr = ibiBins[j] { ctxIbis.append(contentsOf: arr) }
            }
            ctxIbis.sort { $0.timestampMs < $1.timestampMs }

            let medIbi = HealthMetricsEngine.median(centerIbis.map { Double($0.ibiMs) })
                ?? HealthMetricsEngine.median(ctxIbis.map { Double($0.ibiMs) })
            let hr = medIbi.flatMap { $0 > 0 ? (60_000.0 / $0) : nil }
            let rmssd = computeLocalRmssd(ctxIbis)
            let sdnn = computeLocalSdnn(ctxIbis)
            let amp = HealthMetricsEngine.median(centerIbis.map { Double($0.amplitude) })

            let madList = acmBins[i] ?? []
            let mad = madList.isEmpty ? 0.0 : (madList.max() ?? 0.0)
            let angleIqr = (angleBins[i] ?? []).max() ?? 0.0
            let met = metBins[i] ?? 0.92
            rawFeats.append(EpochFeat(
                hr: hr, rmssd: rmssd, sdnn: sdnn,
                mad: mad, angleIqr: angleIqr, met: met, amp: amp, validBeats: centerIbis.count
            ))
        }

        // Intra-night quiet reference baselines (self-calibrated to hardware MAD & finger-angle noise floor)
        let nonZeroMads = rawFeats.map(\.mad).filter { $0 > 0 }.sorted()
        let quietMadRef = max(0.006, percentile(nonZeroMads, p: 0.40) ?? 0.008)
        let nonZeroAngles = rawFeats.map(\.angleIqr).filter { $0 > 0 }.sorted()
        let quietAngleRef = max(0.10, percentile(nonZeroAngles, p: 0.50) ?? 0.15)

        let quietHrs = rawFeats.filter { $0.mad <= quietMadRef * 2.2 && $0.met < 1.35 }.compactMap(\.hr).sorted()
        guard let nightHrBase = quietHrs.isEmpty ? HealthMetricsEngine.median(rawFeats.compactMap(\.hr)) : percentile(quietHrs, p: 0.30) else {
            return ([], 0, 0, 0, 0, nil)
        }
        let quietSdnnVals = rawFeats.filter { $0.mad <= quietMadRef * 2.2 && $0.met < 1.35 }.compactMap(\.sdnn)
        let nightSdnnBase = max(15.0, HealthMetricsEngine.median(quietSdnnVals) ?? 65.0)
        let quietRmssds = rawFeats.filter { $0.mad <= quietMadRef * 2.2 && $0.met < 1.35 }.compactMap(\.rmssd)
        let nightRmssdBase = max(12.0, HealthMetricsEngine.median(quietRmssds) ?? 45.0)
        let rmssdCoverage = Double(rawFeats.filter { $0.rmssd != nil }.count) / Double(max(1, epochCount))
        let denseIbiMode = rmssdCoverage >= 0.35
        let quietDispersion = rawFeats.compactMap { f -> Double? in
            guard let r = f.rmssd, let s = f.sdnn, r > 1 else { return nil }
            return s / r
        }
        let medianDispersion = HealthMetricsEngine.median(quietDispersion) ?? 1.15

        // Per-epoch multiscale rolling HR std (+/-2m short & +/-5m medium), smoothed 90s SDNN (+/-2m),
        // local quiet baseline HR/temp (+/-37m, no circadian clock), and UNSMOOTHED motion flag.
        let validTemps = (0..<epochCount).compactMap { tempBins[$0] }
        let nightTempBase = HealthMetricsEngine.median(validTemps)

        var hrStdShort = [Double](repeating: 1.8, count: epochCount)
        var hrStdMed = [Double](repeating: 1.8, count: epochCount)
        var sdnnMed = [Double](repeating: nightSdnnBase, count: epochCount)
        var hrLocalBases = [Double](repeating: nightHrBase, count: epochCount)
        var hrLocalNremBases = [Double](repeating: nightHrBase, count: epochCount)
        var tempSmooth = [Double?](repeating: nil, count: epochCount)
        var rawMoved = [Bool](repeating: false, count: epochCount)
        let madMoveGate = max(0.020, quietMadRef * 2.8)
        let angleMoveGate = max(1.0, quietAngleRef * 8.0)

        for i in 0..<epochCount {
            let winHrs4 = (max(0, i - 4)...min(epochCount - 1, i + 4)).compactMap { rawFeats[$0].hr }
            if winHrs4.count >= 4 {
                let m = winHrs4.reduce(0, +) / Double(winHrs4.count)
                let v = winHrs4.reduce(0.0) { $0 + ($1 - m) * ($1 - m) } / Double(winHrs4.count)
                hrStdShort[i] = sqrt(v)
            }
            let winHrs10 = (max(0, i - 10)...min(epochCount - 1, i + 10)).compactMap { idx -> Double? in
                let feat = rawFeats[idx]
                guard feat.mad <= madMoveGate, feat.met < 1.55 else { return nil }
                return feat.hr
            }
            if winHrs10.count >= 6 {
                let m = winHrs10.reduce(0, +) / Double(winHrs10.count)
                let v = winHrs10.reduce(0.0) { $0 + ($1 - m) * ($1 - m) } / Double(winHrs10.count)
                hrStdMed[i] = sqrt(v)
            } else {
                hrStdMed[i] = hrStdShort[i]
            }

            let winSdnns = (max(0, i - 4)...min(epochCount - 1, i + 4)).compactMap { rawFeats[$0].sdnn }
            if let medS = HealthMetricsEngine.median(winSdnns) {
                sdnnMed[i] = medS
            }

            let localQuietHrs = (max(0, i - 75)...min(epochCount - 1, i + 75)).compactMap { idx -> Double? in
                let feat = rawFeats[idx]
                guard feat.mad <= quietMadRef * 2.2, feat.met < 1.35 else { return nil }
                return feat.hr
            }.sorted()
            if let localBase = percentile(localQuietHrs, p: 0.35) {
                hrLocalBases[i] = localBase
            }

            let localNremHrs = (max(0, i - 35)...min(epochCount - 1, i + 35)).compactMap { idx -> Double? in
                let feat = rawFeats[idx]
                guard feat.mad <= quietMadRef * 2.2 else { return nil }
                return feat.hr
            }.sorted()
            if let nremBase = percentile(localNremHrs, p: 0.30) {
                hrLocalNremBases[i] = nremBase
            }

            let winTemps = (max(0, i - 15)...min(epochCount - 1, i + 15)).compactMap { tempBins[$0] }
            tempSmooth[i] = HealthMetricsEngine.median(winTemps)

            let f = rawFeats[i]
            rawMoved[i] = (f.mad > madMoveGate) || (f.angleIqr > angleMoveGate) || (f.met >= 1.50)
        }

        // Viterbi HMM across 4 states: 0 = Deep, 1 = Light, 2 = REM, 3 = Awake
        let states: [SleepStageCategory] = [.deep, .light, .rem, .awake]
        var emitLogs = [[Double]](repeating: [0, 0, 0, 0], count: epochCount)
        var lastKnownHr = nightHrBase

        for i in 0..<epochCount {
            let f = rawFeats[i]
            let prevF = i > 0 ? rawFeats[i - 1] : f
            let effHr = f.hr ?? lastKnownHr
            lastKnownHr = effHr
            let triHrs = (max(0, i - 1)...min(epochCount - 1, i + 1)).compactMap { rawFeats[$0].hr }
            let med3Hr = HealthMetricsEngine.median(triHrs) ?? effHr
            let win5Hrs = (max(0, i - 2)...min(epochCount - 1, i + 2)).compactMap { rawFeats[$0].hr }
            let med5Hr = HealthMetricsEngine.median(win5Hrs) ?? med3Hr

            let hrDeltaGlobal = med3Hr - nightHrBase
            let hrDelta5 = med5Hr - nightHrBase
            let hrDeltaLocal = med3Hr - hrLocalBases[i]
            let hrVsNrem = med3Hr - hrLocalNremBases[i]

            let smoothSdnn = sdnnMed[i]
            let sdnnRatio = smoothSdnn / nightSdnnBase
            let rawSdnnRatio = f.sdnn.map { $0 / nightSdnnBase } ?? sdnnRatio
            let effHrStd = 0.55 * hrStdShort[i] + 0.45 * hrStdMed[i]

            let vagalRatio = (f.rmssd ?? nightRmssdBase) / nightRmssdBase
            let dispRatio: Double = {
                guard let r = f.rmssd, let s = f.sdnn, r > 1 else { return 1.0 }
                return (s / r) / max(0.5, medianDispersion)
            }()
            let hrJump = abs(effHr - (prevF.hr ?? effHr))

            let moveCount5 = (max(0, i - 2)...min(epochCount - 1, i + 2)).filter { rawMoved[$0] }.count
            let moveAdj3 = (max(0, i - 1)...min(epochCount - 1, i + 1)).filter { rawMoved[$0] }.count
            let curMadRatio = f.mad / quietMadRef
            let curAngleRatio = f.angleIqr / quietAngleRef

            // Still requires quiet epoch + no adjacent movement burst (single-epoch turns remain sleep, not awake)
            let still = !rawMoved[i] && curMadRatio < 1.8 && f.met < 1.28 && moveAdj3 == 0
            let veryStill = still && curMadRatio < 1.35 && curAngleRatio < 2.2
            let strongSustainedWake = (moveCount5 >= 3 && rawMoved[i])
                || (f.met >= 1.80 && moveAdj3 >= 2)
                || (moveAdj3 >= 2 && hrDeltaGlobal >= 6.5)
                || (hrDelta5 >= 10.5)
            let moderateSustainedWake = (moveAdj3 >= 2 && (curMadRatio > 2.6 || curAngleRatio > 10.0 || hrDeltaGlobal >= 4.0))
                || (rawMoved[i] && (f.mad >= 0.055 || f.angleIqr >= 10.0) && (hrDeltaGlobal >= 4.0 || f.met >= 1.25))
                || (hrDelta5 >= 8.0 && (rawMoved[i] || f.met >= 1.15))

            var sDeep: Double
            var sLight: Double
            var sRem: Double

            if denseIbiMode {
                // Continuous beat-by-beat IBI mode: high-SNR LF/HF dispersion (SDNN/RMSSD) + vagal RMSSD + HR dip
                sDeep = -0.35
                if !still { sDeep -= 6.5 }
                else if curMadRatio < 1.2 { sDeep += 0.9 }

                if hrDeltaGlobal <= -0.3 { sDeep += 2.2 }
                else if hrDeltaGlobal <= 1.0 { sDeep += 1.0 }
                else if hrDeltaGlobal <= 2.4 { sDeep -= 0.7 }
                else { sDeep -= min(5.5, (hrDeltaGlobal - 1.5) * 1.1) }

                if vagalRatio >= 1.12 && dispRatio <= 0.92 { sDeep += 2.2 }
                else if vagalRatio >= 1.00 && dispRatio <= 1.02 { sDeep += 0.9 }
                else { sDeep -= 1.4 }

                if hrJump < 1.5 { sDeep += 0.5 }
                else if hrJump > 3.0 { sDeep -= 1.5 }

                sLight = 1.65
                if !still {
                    sLight -= (moveAdj3 == 1 ? 1.8 : 4.2)
                } else {
                    sLight += 0.7
                }
                sLight -= abs(hrDeltaGlobal - 1.8) * 0.20
                if dispRatio >= 0.75 && dispRatio <= 1.15 { sLight += 0.7 }
                if vagalRatio >= 0.75 && vagalRatio <= 1.15 { sLight += 0.4 }

                sRem = -0.75
                if !still {
                    sRem -= 5.5
                } else if curMadRatio < 1.5 && f.met < 1.25 {
                    sRem += 0.9
                }
                if dispRatio >= 1.28 { sRem += 2.6 }
                else if dispRatio >= 1.12 { sRem += 1.2 }
                else if dispRatio < 1.02 { sRem -= 2.0 }

                if hrDeltaGlobal >= 2.0 && hrDeltaGlobal <= 8.0 { sRem += 1.6 }
                else if hrDeltaGlobal >= 1.0 && hrDeltaGlobal < 2.0 { sRem += 0.3 }
                else if hrDeltaGlobal < 0.8 { sRem -= 2.2 }
                else if hrDeltaGlobal > 9.5 { sRem -= 1.8 }

                if hrJump >= 1.8 && still { sRem += 0.7 }
                if vagalRatio <= 0.92 && still { sRem += 0.5 }
            } else {
                // Sparse IR PPG mode (~5 beats / 30s): multiscale SDNN + HR std + warm skin temp vasodilation + NREM HR contrast
                sDeep = -0.50
                if !still {
                    sDeep -= 6.5
                } else if veryStill {
                    sDeep += 1.1
                } else {
                    sDeep -= 0.5
                }
                if sdnnRatio <= 0.62 || smoothSdnn <= 62.0 { sDeep += 2.2 }
                else if sdnnRatio <= 0.80 || smoothSdnn <= 72.0 { sDeep += 0.9 }
                else { sDeep -= 2.2 }

                if effHrStd <= 1.30 { sDeep += 2.2 }
                else if effHrStd <= 1.75 { sDeep += 0.8 }
                else { sDeep -= 2.4 }

                if hrDeltaLocal <= 0.7 { sDeep += 1.0 }
                else if hrDeltaLocal > 3.2 { sDeep -= 2.0 }

                if let tb = nightTempBase, let ts = tempSmooth[i] {
                    let td = ts - tb
                    if td >= 0.12 { sDeep += 1.1 }
                    else if td <= -0.18 { sDeep -= 1.0 }
                }

                if hrJump < 1.2 { sDeep += 0.5 }
                else if hrJump > 2.6 { sDeep -= 1.5 }

                sLight = 1.80
                if !still {
                    sLight -= (moveAdj3 == 1 ? 1.6 : 4.2)
                } else {
                    sLight += 0.7
                }
                if sdnnRatio >= 0.65 && sdnnRatio <= 1.35 { sLight += 0.7 }
                if effHrStd <= 2.6 { sLight += 0.7 }
                sLight -= abs(hrDeltaLocal - 0.5) * 0.14

                sRem = -0.45
                if !still {
                    sRem -= (rawMoved[i] && moveAdj3 == 1 && curMadRatio < 4.0) ? 1.5 : 5.2
                } else {
                    sRem += 0.8
                }
                if sdnnRatio >= 1.38 || rawSdnnRatio >= 1.55 { sRem += 2.1 }
                else if sdnnRatio >= 1.15 { sRem += 1.0 }
                else { sRem -= 1.3 }

                if effHrStd >= 2.85 { sRem += 2.3 }
                else if effHrStd >= 2.20 { sRem += 1.2 }
                else { sRem -= 1.6 }

                if hrVsNrem >= 1.0 && hrVsNrem <= 9.5 { sRem += 1.2 }
                else if hrVsNrem < 0.0 { sRem -= 1.2 }
                if hrJump >= 1.6 && still { sRem += 0.6 }
            }

            // 3: Awake — captures genuine multi-epoch wake-ups & quiet sleep-onset latency while filtering single turns
            var sAwake = -2.9
            if strongSustainedWake {
                sAwake += 8.6
            } else if moderateSustainedWake {
                sAwake += 5.4
            } else if still && hrDelta5 < 6.0 {
                sAwake -= 3.8
            } else if hrDelta5 >= 7.0 {
                sAwake += 2.8
            }
            if hrDeltaGlobal >= 12.0 && (rawMoved[i] || moveCount5 >= 2) { sAwake += 2.6 }
            if f.validBeats == 0 && rawMoved[i] && moveAdj3 >= 2 { sAwake += 1.8 }

            emitLogs[i] = [sDeep, sLight, sRem, sAwake]
        }

        // Transition log-probability matrix between [Deep, Light, REM, Awake]
        let transLogs: [[Double]] = [
            // To: Deep   Light  REM    Awake
            /* From Deep  */ [-0.06, -2.8,  -5.8,  -6.2],
            /* From Light */ [-2.8,  -0.08, -2.5,  -4.4],
            /* From REM   */ [-5.2,  -2.3,  -0.06, -4.8],
            /* From Awake */ [-5.8,  -2.3,  -5.0,  -0.10]
        ]

        var dp = [[Double]](repeating: [0, 0, 0, 0], count: epochCount)
        var back = [[Int]](repeating: [1, 1, 1, 1], count: epochCount)
        // Initial sleep-onset bias favors Awake/Light over direct REM without using time-of-day clock weights
        let initBias = [-2.5, -0.2, -3.5, 0.8]
        for s in 0..<4 {
            dp[0][s] = emitLogs[0][s] + initBias[s]
        }
        for i in 1..<epochCount {
            for nextS in 0..<4 {
                var bestVal = -Double.infinity
                var bestPrev = 1
                for prevS in 0..<4 {
                    let cand = dp[i - 1][prevS] + transLogs[prevS][nextS]
                    if cand > bestVal {
                        bestVal = cand
                        bestPrev = prevS
                    }
                }
                dp[i][nextS] = bestVal + emitLogs[i][nextS]
                back[i][nextS] = bestPrev
            }
        }

        var path = [Int](repeating: 1, count: epochCount)
        var curBest = 1
        var bestFinal = -Double.infinity
        for s in 0..<4 where dp[epochCount - 1][s] > bestFinal {
            bestFinal = dp[epochCount - 1][s]
            curBest = s
        }
        path[epochCount - 1] = curBest
        if epochCount >= 2 {
            for i in stride(from: epochCount - 2, through: 0, by: -1) {
                curBest = back[i + 1][curBest]
                path[i] = curBest
            }
        }

        var epochs: [SleepEpoch] = []
        epochs.reserveCapacity(epochCount)
        for i in 0..<epochCount {
            let ts = alignedStart + Int64(i) * stepMs
            let st = states[path[i]]
            let exps = emitLogs[i].map { exp($0 - (emitLogs[i].max() ?? 0)) }
            let sumE = max(1e-6, exps.reduce(0, +))
            let conf = Float(exps[path[i]] / sumE)
            epochs.append(SleepEpoch(
                timestampMs: ts,
                stage: st,
                confidence: conf,
                hrBpm: rawFeats[i].hr.map(Float.init),
                rmssdMs: rawFeats[i].rmssd.map(Float.init),
                breathRateRpm: nil,
                tempCelsius: tempBins[i],
                spo2Percent: nil
            ))
        }
        epochs = HealthMetricsEngine.smoothTransientSleepFlickers(epochs)

        // Post-Viterbi sustained-wake hysteresis: absorb isolated 30s single-epoch turns and brief 60s quiet
        // micro-stirrings without strong arousal, while keeping genuine >= 90s awakenings & high-arousal wakes intact.
        var idxMerge = 0
        while idxMerge < epochs.count {
            if epochs[idxMerge].stage == .awake {
                var endRun = idxMerge
                while endRun + 1 < epochs.count && epochs[endRun + 1].stage == .awake {
                    endRun += 1
                }
                let runLen = endRun - idxMerge + 1
                let isBoundary = (idxMerge == 0 || endRun == epochs.count - 1)
                let maxMet = (idxMerge...endRun).map { rawFeats[$0].met }.max() ?? 0.92
                let peakHrDelta = (idxMerge...endRun).compactMap { rawFeats[$0].hr.map { $0 - nightHrBase } }.max() ?? 0.0
                let shouldAbsorb = !isBoundary && (runLen == 1 || (runLen == 2 && maxMet < 1.35 && peakHrDelta < 8.5))
                if shouldAbsorb && maxMet < 1.85 {
                    let fillStage: SleepStageCategory = {
                        if idxMerge > 0 && epochs[idxMerge - 1].stage != .awake {
                            return epochs[idxMerge - 1].stage
                        }
                        if endRun + 1 < epochs.count && epochs[endRun + 1].stage != .awake {
                            return epochs[endRun + 1].stage
                        }
                        return .light
                    }()
                    for k in idxMerge...endRun {
                        let old = epochs[k]
                        epochs[k] = SleepEpoch(
                            timestampMs: old.timestampMs,
                            stage: fillStage,
                            confidence: old.confidence,
                            hrBpm: old.hrBpm,
                            rmssdMs: old.rmssdMs,
                            breathRateRpm: old.breathRateRpm,
                            tempCelsius: old.tempCelsius,
                            spo2Percent: old.spo2Percent,
                            apneaProb: old.apneaProb
                        )
                    }
                }
                idxMerge = endRun + 1
            } else {
                idxMerge += 1
            }
        }

        let deep30 = epochs.filter { $0.stage == .deep }.count
        let light30 = epochs.filter { $0.stage == .light }.count
        let rem30 = epochs.filter { $0.stage == .rem }.count
        let awake30 = epochs.filter { $0.stage == .awake }.count
        let sleepHours = Double(deep30 + light30 + rem30) / 120.0

        let bdi = estimateBdiFromTelemetry(
            sleepHours: sleepHours,
            spo2s: spo2s,
            epochs: epochs,
            epochHr: rawFeats.map(\.hr),
            epochMad: rawFeats.map(\.mad),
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

    // MARK: - 2. Motion-Gated Step Counter

    public static func estimateStepsOpenScience(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)]
    ) -> (buckets: [StepBucket], totalSteps: Int) {
        HealthMetricsEngine.estimateMotionGatedSteps(records: records, metSamples: metSamples)
    }

    // MARK: - 3. Energy Expenditure (Shared Helper)

    public static func estimateEnergyExpenditure(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)],
        profile: UserBiometricsProfile
    ) -> (activeKcal: Double, totalKcal: Double) {
        HealthMetricsEngine.estimateEnergyExpenditure(
            records: records,
            metSamples: metSamples,
            profile: profile
        )
    }

    // MARK: - 4. Automatic Workout Bout Detector

    public static func detectActivityBouts(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)],
        restingHrBpm: Double,
        profile: UserBiometricsProfile
    ) -> [OpenScienceDetectedBout] {
        guard metSamples.count >= 8 else { return [] }
        let hrMax = 208.0 - 0.7 * Double(profile.ageYears) // Tanaka et al. (2001)
        let hrReserve = max(30.0, hrMax - restingHrBpm)
        let hrByMin = HealthMetricsEngine.minuteMedianHrMap(from: records)
        let sorted = metSamples.sorted { $0.timestampMs < $1.timestampMs }

        var bouts: [OpenScienceDetectedBout] = []
        var activeRun: [(ts: Int64, met: Double)] = []
        var dipCount = 0

        func flushRun() {
            // Trim trailing dip samples
            var trimmed = activeRun
            while let last = trimmed.last, last.met < 2.7 { trimmed.removeLast() }
            guard let first = trimmed.first, let last = trimmed.last else {
                activeRun.removeAll()
                dipCount = 0
                return
            }
            let activeCount = trimmed.filter { $0.met >= 2.7 }.count
            if activeCount >= 8 {
                let durMin = max(activeCount, Int((last.ts - first.ts) / 60_000) + 1)
                let mets = trimmed.map(\.met)
                let meanMet = mets.reduce(0, +) / Double(mets.count)
                let peakMet = mets.max() ?? meanMet
                let steps = trimmed.reduce(0.0) { acc, item in
                    acc + (item.met < 3.0 ? 75.0 : (item.met < 6.0 ? 110.0 : 155.0))
                }
                let bmrPerMin = (profile.biologicalSex == .female
                    ? (14.818 * profile.weightKg + 486.6)
                    : (15.057 * profile.weightKg + 692.2)) / 1440.0
                let kcal = trimmed.reduce(0.0) { $0 + max(0, $1.met - 1.0) * bmrPerMin }

                let hrs = trimmed.compactMap { hrByMin[$0.ts / 60_000] }
                let meanHr = hrs.isEmpty ? nil : (hrs.reduce(0, +) / Double(hrs.count))
                let hrrPct = meanHr.map { ($0 - restingHrBpm) / hrReserve } ?? ((meanMet - 1.0) / 8.0)
                let label: String = {
                    if peakMet >= 6.0 || hrrPct >= 0.70 { return "Vigorous Cardio / Run" }
                    if meanMet >= 4.0 || hrrPct >= 0.48 { return "Brisk Walk / Moderate" }
                    return "Light Walk"
                }()

                bouts.append(OpenScienceDetectedBout(
                    startMs: first.ts,
                    endMs: last.ts + 60_000,
                    durationMinutes: durMin,
                    meanMet: meanMet,
                    peakMet: peakMet,
                    estimatedSteps: Int(steps.rounded()),
                    estimatedKcal: kcal,
                    meanHrBpm: meanHr,
                    classification: label
                ))
            }
            activeRun.removeAll()
            dipCount = 0
        }

        for s in sorted {
            let m = Double(s.met)
            if activeRun.isEmpty {
                if m >= 2.7 {
                    activeRun.append((s.timestampMs, m))
                    dipCount = 0
                }
            } else {
                let dtMin = Int((s.timestampMs - activeRun.last!.ts) / 60_000)
                if dtMin > 3 {
                    flushRun()
                    if m >= 2.7 { activeRun.append((s.timestampMs, m)) }
                    continue
                }
                if m >= 2.7 {
                    activeRun.append((s.timestampMs, m))
                    dipCount = 0
                } else if dipCount < 2 {
                    dipCount += 1
                    activeRun.append((s.timestampMs, m))
                } else {
                    flushRun()
                }
            }
        }
        flushRun()
        return bouts
    }

    // MARK: - 5. Banister TRIMP Load

    public static func computeBanisterTrimp(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)],
        restingHrBpm: Double,
        profile: UserBiometricsProfile
    ) -> Double {
        let hrMax = 208.0 - 0.7 * Double(profile.ageYears)
        let hrReserve = max(30.0, hrMax - restingHrBpm)
        let kSex = profile.biologicalSex == .female ? 1.67 : 1.92
        let hrByMin = HealthMetricsEngine.minuteMedianHrMap(from: records)
        var trimp = 0.0

        for s in metSamples where s.met >= 2.0 {
            let hrr: Double
            if let hr = hrByMin[s.timestampMs / 60_000], hr > restingHrBpm {
                hrr = min(1.0, max(0.0, (hr - restingHrBpm) / hrReserve))
            } else {
                hrr = min(0.95, max(0.05, (Double(s.met) - 1.5) / 9.0))
            }
            trimp += hrr * 0.64 * exp(kSex * hrr)
        }
        return trimp
    }

    // MARK: - 6. Quiet Autonomic Arousal & Recovery (Baevsky SI + Normalized Vagal RMSSD)

    public static func estimateAutonomicStressAndRecovery(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)],
        bedtimeEndMs: Int64?,
        sleepRhrBpm: Double,
        sleepHrvBaselineMs: Double
    ) -> (
        daytimeHrMedian: Double?,
        daytimeHrvMedian: Double?,
        arousedMinutes: Double,
        restoredMinutes: Double,
        timeline: [OpenScienceAutonomicPoint]
    ) {
        let cutMs = bedtimeEndMs ?? Int64.min
        var metByMin: [Int64: Double] = [:]
        for s in metSamples { metByMin[s.timestampMs / 60_000] = Double(s.met) }

        var ibiBins: [Int64: [IbiAmplitudeSample]] = [:]
        var explicitBins: [Int64: (hr: Double, rmssd: Double)] = [:]

        for rec in records {
            switch rec {
            case .ibiAndAmplitude(let s, _) where s.timestampMs > cutMs && s.validity == 1 && s.ibiMs >= 300 && s.ibiMs <= 2000:
                ibiBins[(s.timestampMs / 300_000) * 300_000, default: []].append(s)
            case .hrvEvent(let h) where h.timestampMs > cutMs && h.averageHrBpm > 30 && h.rmssdMs > 0:
                explicitBins[(h.timestampMs / 300_000) * 300_000] = (Double(h.averageHrBpm), Double(h.rmssdMs))
            default:
                break
            }
        }

        let binKeys = Set(ibiBins.keys).union(explicitBins.keys).sorted()
        guard !binKeys.isEmpty else {
            return (nil, nil, 0, 0, [])
        }

        // Calibrated around physiological seated upright shift vs supine sleep (~0.72x nocturnal RMSSD, RHR + 16 bpm)
        let seatedHrvRef = max(10.0, sleepHrvBaselineMs * 0.72)
        let seatedHrRef = sleepRhrBpm + 16.0
        var rawPoints: [OpenScienceAutonomicPoint] = []

        for binTs in binKeys {
            // Strictly filter out active exercise windows (`MET >= 1.55`) so locomotion isn't mislabeled as stress
            let minStart = binTs / 60_000
            let binMets = (minStart..<(minStart + 5)).compactMap { metByMin[$0] }
            let meanMet = binMets.isEmpty ? 1.15 : (binMets.reduce(0, +) / Double(binMets.count))
            guard meanMet < 1.55 else { continue }

            let hr: Double
            let rmssd: Double
            let si: Double
            if let samples = ibiBins[binTs], samples.count >= 8,
               let r = HealthMetricsEngine.computeRMSSD(ibis: samples),
               let medIbi = HealthMetricsEngine.median(samples.map { Double($0.ibiMs) }), medIbi > 0 {
                hr = 60_000.0 / medIbi
                rmssd = r
                si = computeBaevskyStressIndex(samples)
            } else if let exp = explicitBins[binTs] {
                hr = exp.hr
                rmssd = exp.rmssd
                si = max(20.0, min(600.0, 2200.0 / max(8.0, rmssd) * max(0.7, hr / max(45.0, sleepRhrBpm))))
            } else {
                continue
            }

            let lnDropZ = (log(seatedHrvRef) - log(max(5.0, rmssd))) / 0.30
            let hrRiseZ = (hr - seatedHrRef) / 8.0
            let siZ = (log(max(15.0, si)) - log(150.0)) / 0.65
            let arousalZ = 0.50 * lnDropZ + 0.35 * hrRiseZ + 0.15 * siZ

            let state: OpenScienceAutonomicPoint.AutonomicState
            if arousalZ >= 0.75 || (rmssd < sleepHrvBaselineMs * 0.50 && hr >= sleepRhrBpm + 20.0) {
                state = .aroused
            } else if rmssd >= sleepHrvBaselineMs * 0.90 && hr <= sleepRhrBpm + 14.0 {
                state = .restored
            } else {
                state = .balanced
            }

            rawPoints.append(OpenScienceAutonomicPoint(
                timestampMs: binTs,
                hrBpm: hr,
                rmssdMs: rmssd,
                baevskyStressIndex: si,
                normalizedArousalZ: arousalZ,
                state: state
            ))
        }

        guard !rawPoints.isEmpty else {
            return (nil, nil, 0, 0, [])
        }

        // Smooth isolated 5-minute spikes with 3-point median state stabilization
        var smoothed = rawPoints
        if rawPoints.count >= 3 {
            for i in 1..<(rawPoints.count - 1) {
                let p = rawPoints[i - 1], c = rawPoints[i], n = rawPoints[i + 1]
                if p.state == n.state && c.state != p.state && abs(n.timestampMs - p.timestampMs) <= 900_000 {
                    smoothed[i] = OpenScienceAutonomicPoint(
                        timestampMs: c.timestampMs,
                        hrBpm: c.hrBpm,
                        rmssdMs: c.rmssdMs,
                        baevskyStressIndex: c.baevskyStressIndex,
                        normalizedArousalZ: c.normalizedArousalZ,
                        state: p.state
                    )
                }
            }
        }

        let arousedMin = Double(smoothed.filter { $0.state == .aroused }.count * 5)
        let restoredMin = Double(smoothed.filter { $0.state == .restored }.count * 5)
        let medHr = HealthMetricsEngine.median(smoothed.map(\.hrBpm))
        let medHrv = HealthMetricsEngine.median(smoothed.map(\.rmssdMs))
        return (medHr, medHrv, arousedMin, restoredMin, smoothed)
    }

    // MARK: - 7. Stationary High/Low HR Excursion Screening

    public static func detectHighLowHrExcursions(
        records: [DecodedRingRecord],
        metSamples: [(timestampMs: Int64, met: Float)],
        bedtimeStartMs: Int64? = nil,
        bedtimeEndMs: Int64? = nil,
        highThresholdBpm: Double = 100.0,
        lowThresholdBpm: Double = 45.0
    ) -> [OpenScienceHrExcursion] {
        var metByMin: [Int64: Double] = [:]
        for s in metSamples { metByMin[s.timestampMs / 60_000] = Double(s.met) }

        var binHrs: [Int64: [Double]] = [:]
        for rec in records {
            if case .ibiAndAmplitude(let s, _) = rec, s.validity == 1 && s.ibiMs >= 300 && s.ibiMs <= 2000 {
                if let bs = bedtimeStartMs, let be = bedtimeEndMs, be > bs,
                   s.timestampMs >= bs && s.timestampMs <= be {
                    continue // Exclude normal nocturnal sleeping bradycardia/arousals
                }
                binHrs[(s.timestampMs / 300_000) * 300_000, default: []].append(60_000.0 / Double(s.ibiMs))
            }
        }
        let sortedBins = binHrs.keys.sorted()
        var quietHighs: [(ts: Int64, hr: Double)] = []
        var quietLows: [(ts: Int64, hr: Double)] = []

        for b in sortedBins {
            guard let vals = binHrs[b], vals.count >= 10,
                  let med = HealthMetricsEngine.median(vals) else { continue }
            let mStart = b / 60_000
            let mets = (mStart..<(mStart + 5)).compactMap { metByMin[$0] }
            let maxMet = mets.max() ?? 1.1
            guard maxMet < 1.8 else { continue }
            if med >= highThresholdBpm { quietHighs.append((b, med)) }
            else if med <= lowThresholdBpm { quietLows.append((b, med)) }
        }

        func cluster(_ pts: [(ts: Int64, hr: Double)], kind: OpenScienceHrExcursion.ExcursionKind) -> [OpenScienceHrExcursion] {
            guard pts.count >= 2 else { return [] }
            var out: [OpenScienceHrExcursion] = []
            var run = [pts[0]]
            func flush() {
                if run.count >= 2 {
                    let s = run.first!.ts
                    let e = run.last!.ts + 300_000
                    let extreme = kind == .elevatedRestingHr ? (run.map(\.hr).max() ?? 0) : (run.map(\.hr).min() ?? 0)
                    out.append(OpenScienceHrExcursion(
                        startMs: s, endMs: e, kind: kind,
                        peakOrNadirBpm: extreme, durationMinutes: run.count * 5
                    ))
                }
                run.removeAll()
            }
            for p in pts.dropFirst() {
                if p.ts - run.last!.ts <= 600_000 { run.append(p) }
                else { flush(); run = [p] }
            }
            flush()
            return out
        }

        return (cluster(quietHighs, kind: .elevatedRestingHr) + cluster(quietLows, kind: .lowRestingHr))
            .sorted { $0.startMs < $1.startMs }
    }

    // MARK: - 8. Multi-Biomarker Strain Z-Score & Resilience Balance

    public static func computePhysiologicalStrainIndex(
        daySummary: DailyMetricsSummary,
        priorSummaries: [DailyMetricsSummary],
        dayKey: String
    ) -> Double? {
        let validPrior = priorSummaries
            .filter { $0.dayKey < dayKey && $0.totalSleepMinutes >= 60 }
            .sorted { $0.dayKey > $1.dayKey }
            .prefix(14)
        guard validPrior.count >= 3 else { return nil }

        func robustZ(_ value: Double?, series: [Double], higherIsStrain: Bool, floorScale: Double) -> Double? {
            guard let value, series.count >= 3, let med = HealthMetricsEngine.median(series) else { return nil }
            let devs = series.map { abs($0 - med) }
            let mad = (HealthMetricsEngine.median(devs) ?? floorScale) * 1.4826
            let scale = max(floorScale, mad)
            let z = (value - med) / scale
            return higherIsStrain ? z : -z
        }

        var weightedSum = 0.0
        var totalWeight = 0.0

        if let zHr = robustZ(daySummary.lowestSleepingHrBpm, series: validPrior.compactMap(\.lowestSleepingHrBpm), higherIsStrain: true, floorScale: 1.5) {
            weightedSum += 0.32 * max(-2.0, min(5.0, zHr))
            totalWeight += 0.32
        }
        if let hrv = daySummary.averageHrvMs {
            let lnPrior = validPrior.compactMap(\.averageHrvMs).filter { $0 > 1 }.map { log($0) }
            if let zHrv = robustZ(log(max(1.0, hrv)), series: lnPrior, higherIsStrain: false, floorScale: 0.14) {
                weightedSum += 0.30 * max(-2.0, min(5.0, zHrv))
                totalWeight += 0.30
            }
        }
        if let zTemp = robustZ(daySummary.skinTempMedianCelsius, series: validPrior.compactMap(\.skinTempMedianCelsius), higherIsStrain: true, floorScale: 0.18) {
            weightedSum += 0.24 * max(-2.0, min(5.0, zTemp))
            totalWeight += 0.24
        }
        if let zBr = robustZ(daySummary.averageBreathRateRpm, series: validPrior.compactMap(\.averageBreathRateRpm), higherIsStrain: true, floorScale: 0.45) {
            weightedSum += 0.14 * max(-2.0, min(5.0, zBr))
            totalWeight += 0.14
        }

        guard totalWeight >= 0.40 else { return nil }
        let combinedZ = weightedSum / totalWeight
        // Logistic transform centered around +1.25 SD so baseline = ~0.22 and +2.5 SD multi-signal strain = ~0.78
        return 1.0 / (1.0 + exp(-(combinedZ - 1.25) * 1.1))
    }

    public static func computeResilienceBalance(
        daySummary: DailyMetricsSummary,
        priorSummaries: [DailyMetricsSummary],
        dayKey: String
    ) -> Double? {
        let prior = priorSummaries
            .filter { $0.dayKey < dayKey && $0.totalSleepMinutes >= 60 }
            .sorted { $0.dayKey > $1.dayKey }
        guard prior.count >= 5 else { return nil }

        let acute = [daySummary] + Array(prior.prefix(6))
        let chronic = Array(prior.prefix(21))

        let acHrv = HealthMetricsEngine.median(acute.compactMap(\.averageHrvMs))
        let chHrv = HealthMetricsEngine.median(chronic.compactMap(\.averageHrvMs))
        let acRhr = HealthMetricsEngine.median(acute.compactMap(\.lowestSleepingHrBpm))
        let chRhr = HealthMetricsEngine.median(chronic.compactMap(\.lowestSleepingHrBpm))

        guard let aH = acHrv, let cH = chHrv, cH > 0, let aR = acRhr, let cR = chRhr else { return nil }
        let hrvRatio = (aH - cH) / cH
        let rhrBonus = (cR - aR) * 2.5
        let sleepHours = Double(daySummary.totalSleepMinutes) / 60.0
        let sleepAdj = (sleepHours - 7.0) * 5.0
        return max(0.0, min(100.0, 68.0 + hrvRatio * 45.0 + rhrBonus + sleepAdj))
    }

    // MARK: - Math Helpers

    private static func computeLocalRmssd(_ seq: [IbiAmplitudeSample]) -> Double? {
        guard seq.count >= 8 else { return nil }
        var sumSq = 0.0
        var n = 0
        var prev = seq[0]
        for cur in seq.dropFirst() {
            let dt = cur.timestampMs - prev.timestampMs
            let p = Double(prev.ibiMs), c = Double(cur.ibiMs)
            if dt > 0 && dt < 2200 && abs(c - p) / max(p, 1) < 0.25 {
                let d = c - p
                sumSq += d * d
                n += 1
            }
            prev = cur
        }
        guard n >= 5 else { return nil }
        return sqrt(sumSq / Double(n))
    }

    internal static func estimateBdiFromTelemetry(
        sleepHours: Double,
        spo2s: [(ts: Int64, pct: Double)],
        epochs: [SleepEpoch],
        epochHr: [Double?],
        epochMad: [Double],
        alignedStartMs: Int64,
        stepMs: Int64
    ) -> Double? {
        HealthMetricsEngine.estimateBdiFromTelemetry(
            sleepHours: sleepHours,
            spo2s: spo2s,
            epochs: epochs,
            epochHr: epochHr,
            epochMad: epochMad,
            alignedStartMs: alignedStartMs,
            stepMs: stepMs
        )
    }

    internal static func computeLocalSdnn(_ seq: [IbiAmplitudeSample]) -> Double? {
        HealthMetricsEngine.computeLocalSdnn(seq)
    }

    /// Classical Baevsky's Stress Index: `SI = AMo(%) / (2 * Mo(s) * MxDMn(s))` over 50ms histogram bins.
    public static func computeBaevskyStressIndex(_ samples: [IbiAmplitudeSample]) -> Double {
        let ibis = samples.map { Double($0.ibiMs) }.filter { $0 >= 300 && $0 <= 2000 }
        guard ibis.count >= 10, let minV = ibis.min(), let maxV = ibis.max() else { return 100.0 }
        let rangeSec = max(0.05, (maxV - minV) / 1000.0)

        var bins: [Int: Int] = [:]
        for v in ibis {
            bins[Int(v / 50.0), default: 0] += 1
        }
        let best = bins.max { $0.value < $1.value }
        let modeSec = max(0.35, Double((best?.key ?? 16) * 50 + 25) / 1000.0)
        let amoPct = Double(best?.value ?? 1) / Double(ibis.count) * 100.0
        return amoPct / (2.0 * modeSec * rangeSec)
    }

    internal static func percentile(_ sorted: [Double], p: Double) -> Double? {
        HealthMetricsEngine.percentile(sorted, p: p)
    }
}
#endif
