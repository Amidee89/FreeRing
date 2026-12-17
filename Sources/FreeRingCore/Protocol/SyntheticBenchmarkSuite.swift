#if DEBUG
import Foundation
import FreeRingProtocol

public struct SyntheticGroundTruth: Equatable, Sendable {
    public let sleepEpochs: [SleepEpoch]
    public let sleepIntervals: [SleepStageInterval]
    public let totalSleepMinutes: Int
    public let deepMinutes: Int
    public let lightMinutes: Int
    public let remMinutes: Int
    public let awakeMinutes: Int
    public let expectedBdi: Double
    public let expectedSteps: Int
    public let expectedActiveKcal: Double
    public let expectedBoutsCount: Int
    public let expectedStressedMinutes: Double
    public let expectedRestoredMinutes: Double
    public let expectedHighHrExcursions: Int
    public let expectedLowHrExcursions: Int
    public let expectedElevatedStrain: Bool
}

public struct SyntheticBenchmarkScenario: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let description: String
    public let dayKey: String
    public let records: [DecodedRingRecord]
    public let priorSummaries: [DailyMetricsSummary]
    public let profile: UserBiometricsProfile
    public let groundTruth: SyntheticGroundTruth
}

/// Deterministic physiological signal synthesizer for benchmarking sleep staging, step gating,
/// daytime autonomic arousal/restoration, HR excursions, and baseline strain in debug builds.
public enum SyntheticBenchmarkSuite {

    private struct SeededRNG {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed }
        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func uniform() -> Double {
            Double(nextUInt64() >> 11) / Double(1 << 53)
        }
        mutating func gaussian() -> Double {
            let u1 = max(1e-9, uniform())
            let u2 = uniform()
            return sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * u2)
        }
    }

    public static func allScenarios() -> [SyntheticBenchmarkScenario] {
        [
            healthyConsolidatedDay(),
            fragmentedLateEveningDay(),
            autonomicStrainFeverDriftDay(),
            mildApneaEventsNight(),
            deskFidgetAndRunDay(),
            sedentaryStressWithHrExcursionDay()
        ]
    }

    // MARK: - Scenarios

    private static func healthyConsolidatedDay() -> SyntheticBenchmarkScenario {
        buildScenario(
            id: "healthy_night",
            title: "Healthy Night + Brisk Walk",
            description: "7.5h structured Deep/Light/REM cycles, ~8,200 walking steps, calm restorative afternoon.",
            seed: 101,
            sleepSchedule: [
                (.awake, 10), (.light, 25), (.deep, 65), (.light, 35), (.rem, 25),
                (.light, 25), (.deep, 45), (.light, 40), (.rem, 35), (.awake, 5),
                (.light, 35), (.deep, 15), (.light, 45), (.rem, 45), (.awake, 5),
                (.light, 20), (.rem, 15), (.awake, 10)
            ],
            baseRhrBpm: 52,
            baseRmssdMs: 62,
            baseTempC: 35.65,
            baseBreathRpm: 14.0,
            apneaEventsPerHr: 0.4,
            dayProfile: .balancedWalk,
            expectedElevatedStrain: false
        )
    }

    private static func fragmentedLateEveningDay() -> SyntheticBenchmarkScenario {
        buildScenario(
            id: "fragmented_night",
            title: "Fragmented Sleep / Late Stress",
            description: "Multiple nocturnal awakenings, elevated RHR ramp-down, suppressed RMSSD (34 ms), mild residual daytime stress.",
            seed: 202,
            sleepSchedule: [
                (.awake, 20), (.light, 35), (.deep, 25), (.awake, 15), (.light, 50),
                (.rem, 20), (.awake, 20), (.light, 55), (.deep, 15), (.light, 45),
                (.rem, 30), (.awake, 15), (.light, 45), (.rem, 25), (.awake, 20)
            ],
            baseRhrBpm: 61,
            baseRmssdMs: 34,
            baseTempC: 35.95,
            baseBreathRpm: 15.2,
            apneaEventsPerHr: 1.5,
            dayProfile: .deskStressHeavy,
            expectedElevatedStrain: false
        )
    }

    private static func autonomicStrainFeverDriftDay() -> SyntheticBenchmarkScenario {
        buildScenario(
            id: "viral_strain",
            title: "High Autonomic Strain / Temp +0.9°C",
            description: "Compared vs 10 healthy prior nights: +9 bpm RHR, -45% RMSSD, +0.9°C skin temp, +2.1 rpm breath.",
            seed: 303,
            sleepSchedule: [
                (.awake, 18), (.light, 40), (.deep, 20), (.light, 55), (.awake, 12),
                (.rem, 20), (.light, 60), (.awake, 18), (.light, 50), (.rem, 25),
                (.light, 45), (.rem, 20), (.awake, 22)
            ],
            baseRhrBpm: 63,
            baseRmssdMs: 30,
            baseTempC: 36.55,
            baseBreathRpm: 16.4,
            apneaEventsPerHr: 1.8,
            dayProfile: .restingMildStrain,
            priorBaselineOverride: (rhr: 53.0, rmssd: 58.0, temp: 35.65, br: 14.2),
            expectedElevatedStrain: true
        )
    }

    private static func mildApneaEventsNight() -> SyntheticBenchmarkScenario {
        buildScenario(
            id: "mild_apnea",
            title: "Periodic Breathing / ODI ~14/hr",
            description: "Repeated 30–45s SpO2 drops (3–5%) paired with cyclical nocturnal HR arousal bursts.",
            seed: 404,
            sleepSchedule: [
                (.awake, 10), (.light, 40), (.deep, 35), (.light, 50), (.rem, 30),
                (.awake, 10), (.light, 60), (.deep, 20), (.light, 45), (.rem, 40),
                (.light, 50), (.rem, 30), (.awake, 15)
            ],
            baseRhrBpm: 58,
            baseRmssdMs: 42,
            baseTempC: 35.75,
            baseBreathRpm: 15.8,
            apneaEventsPerHr: 14.0,
            dayProfile: .balancedWalk,
            expectedElevatedStrain: false
        )
    }

    private static func deskFidgetAndRunDay() -> SyntheticBenchmarkScenario {
        buildScenario(
            id: "fidget_and_run",
            title: "Desk Typing Spikes + 35m Run",
            description: "High hand-typing jitter spikes (1.6–1.95 MET) that shouldn't inflate steps + one sustained 35m 7.5-MET run.",
            seed: 505,
            sleepSchedule: [
                (.awake, 8), (.light, 22), (.deep, 65), (.light, 40), (.rem, 30),
                (.light, 30), (.deep, 40), (.light, 45), (.rem, 40), (.light, 40), (.rem, 45), (.awake, 10)
            ],
            baseRhrBpm: 49,
            baseRmssdMs: 70,
            baseTempC: 35.55,
            baseBreathRpm: 13.6,
            apneaEventsPerHr: 0.2,
            dayProfile: .typingFidgetAndRun,
            expectedElevatedStrain: false
        )
    }

    private static func sedentaryStressWithHrExcursionDay() -> SyntheticBenchmarkScenario {
        buildScenario(
            id: "high_hr_stress",
            title: "Daytime Stress + Resting HR >105 bpm",
            description: "Sedentary day (MET 1.1) with distinct morning restoration, afternoon acute autonomic stress, and a 20m quiet 108 bpm episode.",
            seed: 606,
            sleepSchedule: [
                (.awake, 10), (.light, 30), (.deep, 50), (.light, 45), (.rem, 30),
                (.light, 35), (.deep, 30), (.light, 50), (.rem, 40), (.light, 45), (.rem, 30), (.awake, 10)
            ],
            baseRhrBpm: 55,
            baseRmssdMs: 52,
            baseTempC: 35.70,
            baseBreathRpm: 14.3,
            apneaEventsPerHr: 0.5,
            dayProfile: .sedentaryStressAndExcursion,
            expectedElevatedStrain: false
        )
    }

    // MARK: - Core Physiological Stream Synthesizer

    private enum DaytimeProfileKind {
        case balancedWalk
        case deskStressHeavy
        case restingMildStrain
        case typingFidgetAndRun
        case sedentaryStressAndExcursion
    }

    private static func buildScenario(
        id: String,
        title: String,
        description: String,
        seed: UInt64,
        sleepSchedule: [(SleepStageCategory, Int)],
        baseRhrBpm: Double,
        baseRmssdMs: Double,
        baseTempC: Double,
        baseBreathRpm: Double,
        apneaEventsPerHr: Double,
        dayProfile: DaytimeProfileKind,
        priorBaselineOverride: (rhr: Double, rmssd: Double, temp: Double, br: Double)? = nil,
        expectedElevatedStrain: Bool
    ) -> SyntheticBenchmarkScenario {
        var rng = SeededRNG(seed: seed)
        let cal = Calendar.current
        let dayKey = "2026-12-07"
        let midnight = RingTimeResolver.date(fromDayKey: dayKey, calendar: cal)!
        let sleepStartMs = Int64((midnight.addingTimeInterval(-1 * 3600).timeIntervalSince1970 * 1000.0).rounded()) // 23:00 prior night

        // Expand schedule into exact 30s ground-truth epochs
        var truthEpochs: [SleepEpoch] = []
        var curMs = sleepStartMs
        for (stage, mins) in sleepSchedule {
            let count = mins * 2
            for _ in 0..<count {
                truthEpochs.append(SleepEpoch(timestampMs: curMs, stage: stage, confidence: 1.0))
                curMs += 30_000
            }
        }
        let sleepEndMs = curMs
        var records: [DecodedRingRecord] = [
            .bedtimePeriod(timestampMs: sleepEndMs, bedtimeStartMs: sleepStartMs, bedtimeEndMs: sleepEndMs)
        ]

        // Plan apnea/desaturation event centers if any
        let sleepHours = Double(sleepEndMs - sleepStartMs) / 3_600_000.0
        let totalApneaCount = Int((apneaEventsPerHr * sleepHours).rounded())
        var apneaCentersMs: [Int64] = []
        if totalApneaCount > 0 {
            let gap = (sleepEndMs - sleepStartMs - 1_800_000) / Int64(max(1, totalApneaCount))
            for idx in 0..<totalApneaCount {
                apneaCentersMs.append(sleepStartMs + 900_000 + Int64(idx) * gap)
            }
        }

        // Synthesize realistic 30s nocturnal IBI beat-by-beat + SleepAcm + SleepTemp + SpO2
        // Note: Intentionally omits `SleepPeriodInfo.sleepStateCode` so evaluators must infer stages from raw telemetry!
        for (idx, ep) in truthEpochs.enumerated() {
            let t = ep.timestampMs
            let normTime = Double(idx) / Double(max(1, truthEpochs.count))

            // Parabolic nocturnal HR dip (earliest in first half if healthy, later if fragmented)
            let dipCurve = -3.0 * sin(.pi * min(1.0, normTime * 1.1))
            let (stageHrOff, targetRmssd, targetLfDrift, madBase, metVal): (Double, Double, Double, Double, Float) = {
                switch ep.stage {
                case .deep:
                    return (-2.0, baseRmssdMs * 1.25, 0.25, 0.002 + abs(rng.gaussian()) * 0.002, 0.90)
                case .light:
                    return (2.0, baseRmssdMs * 0.95, 0.70, 0.005 + abs(rng.gaussian()) * 0.004, 0.94)
                case .rem:
                    return (4.5, baseRmssdMs * 0.80, 2.30, 0.003 + abs(rng.gaussian()) * 0.0025, 0.92)
                case .awake:
                    return (12.0, baseRmssdMs * 0.55, 1.40, 0.045 + abs(rng.gaussian()) * 0.030, 1.75)
                }
            }()

            // Check apnea surge proximity
            let nearApnea = apneaCentersMs.contains { abs($0 - t) <= 22_000 }
            let hrTarget = max(38.0, min(135.0, baseRhrBpm + dipCurve + stageHrOff + (nearApnea ? 11.0 : 0.0) + rng.gaussian() * 1.1))
            let meanIbiMs = 60_000.0 / hrTarget

            // Beat-by-beat synthesis preserving true target RMSSD + slow REM LF oscillations
            var beatT = t
            let windowEnd = t + 30_000
            let rsaPeriodSec = 60.0 / max(8.0, baseBreathRpm)
            var slowPhase = Double(idx) * 0.5 + rng.uniform() * 2.0
            while beatT < windowEnd {
                let secOffset = Double(beatT - t) / 1000.0
                let rsaTerm = sin(2.0 * .pi * secOffset / rsaPeriodSec) * (targetRmssd * 0.45)
                let lfSlowTerm = sin(slowPhase + secOffset * 0.35) * (targetRmssd * targetLfDrift * 0.55)
                let noise = rng.gaussian() * (targetRmssd * 0.50)
                let ibi = Int((meanIbiMs + rsaTerm + lfSlowTerm + noise).rounded().clamped(to: 350...1850))
                let amp = Int((180.0 - madBase * 600.0 + rng.gaussian() * 20.0).rounded().clamped(to: 35...600))
                records.append(.ibiAndAmplitude(
                    IbiAmplitudeSample(timestampMs: beatT, ibiMs: ibi, amplitude: amp, validity: 1),
                    isGreen: false
                ))
                beatT += Int64(ibi)
                slowPhase += 0.04
            }

            // Motion packet every 30s matching `SleepAcmPeriod`
            records.append(.sleepAcmPeriod(SleepAcmPeriodSample(
                timestampMs: t,
                fingerAngleMean: Float(1.0 + madBase * 30.0),
                fingerAngleMax: Float(1.5 + madBase * 50.0),
                fingerAngleIqr: Float(madBase * 90.0),
                madTrimmedMean: Float(madBase),
                madMax: Float(madBase * 2.4),
                madIqr: Float(madBase * 0.8)
            )))

            // 1-minute MET & SleepTemp
            if idx % 2 == 0 {
                records.append(.activityInfo(timestampMs: t, flags: 0, metValues: [metVal]))
                let temp = baseTempC + sin(normTime * .pi) * 0.12 + rng.gaussian() * 0.03
                records.append(.sleepTemp(timestampMs: t, tempCelsius: temp))

                let spo2Drop = apneaCentersMs.contains { abs($0 - t) <= 30_000 } ? (4.0 + abs(rng.gaussian())) : 0.0
                let spo2 = Int((97.5 - spo2Drop + rng.gaussian() * 0.4).rounded().clamped(to: 84...100))
                records.append(.spo2Event(Spo2Sample(timestampMs: t, spo2Percent: spo2, durationSeconds: 60, beatIndex: nil)))
            }
        }

        // Synthesize 14 hours of Daytime Telemetry (`07:00 .. 21:00`) after wake
        let wakeMs = sleepEndMs
        let dayMinutesTotal = 14 * 60
        var metPerMin = [Double](repeating: 1.15, count: dayMinutesTotal)
        var trueDaySteps = 0
        var trueBoutsCount = 0
        var trueStressedMin = 0.0
        var trueRestoredMin = 0.0
        var trueHighHrCount = 0
        var trueLowHrCount = 0

        switch dayProfile {
        case .balancedWalk:
            // Two walks: 30m morning walk (3.4 MET), 30m afternoon walk (3.8 MET) -> ~6,500 steps
            for m in 90..<120 { metPerMin[m] = 3.4 }
            for m in 450..<480 { metPerMin[m] = 3.8 }
            trueBoutsCount = 2
        case .deskStressHeavy:
            // Short 12m walk (3.2 MET), mostly sedentary stressed workday
            for m in 120..<132 { metPerMin[m] = 3.2 }
            trueBoutsCount = 1
        case .restingMildStrain:
            // Mostly resting indoors
            for m in 240..<250 { metPerMin[m] = 2.6 }
        case .typingFidgetAndRun:
            // Inject 25 isolated 1-minute wrist/finger typing spikes at 1.80 MET + one clean 35m 7.5 MET run
            for m in stride(from: 40, to: 420, by: 15) {
                metPerMin[m] = 1.80
            }
            for m in 540..<575 { metPerMin[m] = 7.5 }
            trueBoutsCount = 1
        case .sedentaryStressAndExcursion:
            // Calm morning, acute daytime stress 13:00-15:00, and 20m quiet 108 bpm resting HR excursion
            break
        }

        let bmrPerDay = 15.057 * 72.0 + 692.2
        let bmrPerMin = bmrPerDay / 1440.0
        var trueActiveKcal = 0.0

        // Emit daytime 1m MET chunks (in 5m packets matching firmware) + 5m green daytime IBI bursts + TempPeriod
        for m in 0..<dayMinutesTotal {
            let curTs = wakeMs + Int64(m) * 60_000
            let met = metPerMin[m]
            if met >= 1.5 { trueActiveKcal += (met - 1.0) * bmrPerMin }
            if met >= 2.05 {
                let cadence = met < 3.0 ? (42.0 + (met - 1.85) * 48.0) : (met < 6.0 ? (97.0 + (met - 3.0) * 16.0) : (145.0 + (met - 6.0) * 9.0))
                trueDaySteps += Int(cadence.rounded())
            }

            if m % 5 == 4 {
                let metsSlice = (max(0, m - 4)...m).map { Float(metPerMin[$0]) }
                records.append(.activityInfo(timestampMs: curTs, flags: 1, metValues: metsSlice))
                records.append(.tempPeriod(TempSample(
                    timestampMs: curTs,
                    temp1Celsius: baseTempC - 0.55 + rng.gaussian() * 0.08,
                    temp2Celsius: nil,
                    temp3Celsius: nil
                )))
            }

            // Emit 60s of daytime IBI beats every 5 minutes (bin center) matching daytime ring sampling
            if m % 5 == 0 {
                var hrTarget = baseRhrBpm + 14.0
                var targetRmssd = baseRmssdMs * 0.72

                if met >= 2.5 {
                    hrTarget = min(168.0, baseRhrBpm + (met - 1.0) * 14.5)
                    targetRmssd = max(10.0, baseRmssdMs * 0.25)
                } else {
                    switch dayProfile {
                    case .balancedWalk:
                        // Alternating restored morning & neutral afternoon
                        if m < 360 {
                            hrTarget = baseRhrBpm + 7.0
                            targetRmssd = baseRmssdMs * 1.08
                            trueRestoredMin += 5
                        } else if m >= 360 && m < 420 {
                            hrTarget = baseRhrBpm + 24.0
                            targetRmssd = baseRmssdMs * 0.35
                            trueStressedMin += 5
                        }
                    case .deskStressHeavy:
                        if m < 480 {
                            hrTarget = baseRhrBpm + 25.0
                            targetRmssd = max(12.0, baseRmssdMs * 0.36)
                            trueStressedMin += 5
                        } else {
                            hrTarget = baseRhrBpm + 6.0
                            targetRmssd = baseRmssdMs * 1.05
                            trueRestoredMin += 5
                        }
                    case .restingMildStrain:
                        hrTarget = baseRhrBpm + 18.0
                        targetRmssd = max(12.0, baseRmssdMs * 0.55)
                        trueStressedMin += 5
                    case .typingFidgetAndRun:
                        if m >= 450 && m < 520 {
                            hrTarget = baseRhrBpm + 6.0
                            targetRmssd = baseRmssdMs * 1.10
                            trueRestoredMin += 5
                        }
                    case .sedentaryStressAndExcursion:
                        if m >= 30 && m < 210 {
                            // Morning restored
                            hrTarget = baseRhrBpm + 6.0
                            targetRmssd = baseRmssdMs * 1.15
                            trueRestoredMin += 5
                        } else if m >= 300 && m < 480 {
                            // Afternoon quiet autonomic stress
                            hrTarget = baseRhrBpm + 26.0
                            targetRmssd = max(11.0, baseRmssdMs * 0.35)
                            trueStressedMin += 5
                        } else if m >= 500 && m < 520 {
                            // 20-minute quiet resting tachycardia excursion (108 bpm @ MET 1.1)
                            hrTarget = 108.0
                            targetRmssd = 12.0
                            trueStressedMin += 5
                        }
                    }
                }

                let meanIbiMs = 60_000.0 / hrTarget
                var bt = curTs
                let btEnd = curTs + 60_000
                while bt < btEnd {
                    let ibi = Int((meanIbiMs + rng.gaussian() * (targetRmssd * 0.68)).rounded().clamped(to: 360...1850))
                    records.append(.ibiAndAmplitude(
                        IbiAmplitudeSample(timestampMs: bt, ibiMs: ibi, amplitude: 140, validity: 1),
                        isGreen: true
                    ))
                    bt += Int64(ibi)
                }
                records.append(.hrvEvent(HrvSample(
                    timestampMs: curTs,
                    averageHrBpm: Int(hrTarget.rounded()),
                    rmssdMs: Int(targetRmssd.rounded())
                )))
            }
        }
        if dayProfile == .sedentaryStressAndExcursion { trueHighHrCount = 1 }

        // Prior 10 nights for strain Z-score & baseline comparison
        let priorRef = priorBaselineOverride ?? (rhr: baseRhrBpm, rmssd: baseRmssdMs, temp: baseTempC, br: baseBreathRpm)
        var prior: [DailyMetricsSummary] = []
        for offset in 1...10 {
            let pKey = String(format: "2026-11-%02d", 20 + offset)
            var s = DailyMetricsSummary(dayKey: pKey)
            s.totalSleepMinutes = 435 + (offset % 3) * 15
            s.lowestSleepingHrBpm = priorRef.rhr + Double((offset % 3) - 1) * 1.0
            s.averageSleepingHrBpm = (s.lowestSleepingHrBpm ?? priorRef.rhr) + 3.0
            s.averageHrvMs = priorRef.rmssd + Double((offset % 3) - 1) * 3.0
            s.skinTempMedianCelsius = priorRef.temp + Double((offset % 3) - 1) * 0.08
            s.averageBreathRateRpm = priorRef.br + Double((offset % 3) - 1) * 0.2
            prior.append(s)
        }

        let deepMin = truthEpochs.filter { $0.stage == .deep }.count / 2
        let lightMin = truthEpochs.filter { $0.stage == .light }.count / 2
        let remMin = truthEpochs.filter { $0.stage == .rem }.count / 2
        let awakeMin = truthEpochs.filter { $0.stage == .awake }.count / 2

        let gt = SyntheticGroundTruth(
            sleepEpochs: truthEpochs,
            sleepIntervals: HealthMetricsEngine.buildSleepIntervals(from: truthEpochs, bedtimeEndMs: sleepEndMs),
            totalSleepMinutes: deepMin + lightMin + remMin,
            deepMinutes: deepMin,
            lightMinutes: lightMin,
            remMinutes: remMin,
            awakeMinutes: awakeMin,
            expectedBdi: apneaEventsPerHr,
            expectedSteps: trueDaySteps,
            expectedActiveKcal: trueActiveKcal,
            expectedBoutsCount: trueBoutsCount,
            expectedStressedMinutes: trueStressedMin,
            expectedRestoredMinutes: trueRestoredMin,
            expectedHighHrExcursions: trueHighHrCount,
            expectedLowHrExcursions: trueLowHrCount,
            expectedElevatedStrain: expectedElevatedStrain
        )

        return SyntheticBenchmarkScenario(
            id: id,
            title: title,
            description: description,
            dayKey: dayKey,
            records: records,
            priorSummaries: prior,
            profile: UserBiometricsProfile(),
            groundTruth: gt
        )
    }
}

private extension Comparable {
    func clamped(to limits: ClosedRange<Self>) -> Self {
        min(max(self, limits.lowerBound), limits.upperBound)
    }
}
#endif
