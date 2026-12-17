import XCTest
import Foundation
@testable import FreeRingProtocol
@testable import FreeRingCore

final class AlgorithmEngineTests: XCTestCase {

    @MainActor
    func testPlainAlgorithmPrimaryScoringAndRingStorePersistence() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("freering_algo_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbUrl = tmpDir.appendingPathComponent("test.sqlite3")

        let baseMs: Int64 = 1_796_520_000_000
        var records: [DecodedRingRecord] = [
            .bedtimePeriod(timestampMs: baseMs, bedtimeStartMs: baseMs, bedtimeEndMs: baseMs + 25_200_000)
        ]
        for i in 0..<40 {
            let t = baseMs + Int64(i) * 30_000
            records.append(.sleepPeriodInfo(SleepPeriodSample(
                timestampMs: t,
                averageHrBpm: 56, lowestHrBpm: 52, rmssdMs: 58,
                breathRateRpm: 14.5, motionCount: 0, sleepStateCode: UInt8(i % 4), cv: 0.04
            )))
            records.append(.sleepTemp(timestampMs: t, tempCelsius: 36.25))
            records.append(.ibiAndAmplitude(IbiAmplitudeSample(timestampMs: t, ibiMs: 980, amplitude: 140, validity: 1), isGreen: false))
        }
        records.append(.activityInfo(timestampMs: baseMs + 26_000_000, flags: 0, metValues: [1.3, 1.4, 2.2, 1.1]))

        let store = try RingStore(databaseURL: dbUrl)
        let profile = StoredRingProfile(peripheralId: "TEST-RING-ALGO", serialNumber: "SER-ALGO")
        try await store.db.upsertProfile(profile)

        let items: [(rawBytes: Data, ringTimeMs: Int64, record: DecodedRingRecord)] = records.enumerated().map { idx, rec in
            (Data([0xFD, 0x04, 0x60, UInt8(idx & 0xFF)]), Int64(idx) * 100, rec)
        }
        _ = try await store.db.insertEvents(ringId: "TEST-RING-ALGO", items: items)
        await store.loadInitialDatabaseState()

        let dayKey = RingTimeResolver.ouraDayKey(for: Date(timeIntervalSince1970: Double(baseMs + 26_000_000) / 1000.0))
        await store.loadDay(dayKey)
        let rawSummary = store.selectedDaySummary
        let summary = try XCTUnwrap(rawSummary)
        XCTAssertEqual(summary.dayKey, dayKey)
        XCTAssertGreaterThan(summary.totalSleepMinutes, 0)
        XCTAssertFalse(summary.sleepEpochs.isEmpty)
        XCTAssertEqual(summary.modelUsed, ["FreeRingAlgorithm"])
    }

    func testPlainAlgorithmRealStepsDecodingAndGating() {
        let baseMs: Int64 = 1_796_707_170_000
        let walkVec = [Float](repeating: 0, count: 27)
        var walkQ = walkVec
        walkQ[0] = 750
        for s in 0..<3 {
            let o = 3 + s * 8
            walkQ[o + 0] = 400
            walkQ[o + 1] = 220
            walkQ[o + 2] = 250
            walkQ[o + 5] = 100
            walkQ[o + 6] = 45
            walkQ[o + 7] = 60
        }
        var halfQ = walkQ
        for s in 0..<3 {
            let o = 3 + s * 8
            halfQ[o + 1] = 15
            halfQ[o + 2] = 300
            halfQ[o + 5] = 40
        }

        var jitterNoMetQ = walkQ
        jitterNoMetQ[0] = 350
        for s in 0..<3 {
            let o = 3 + s * 8
            jitterNoMetQ[o + 0] = 180
            jitterNoMetQ[o + 2] = 60
            jitterNoMetQ[o + 5] = 40
        }

        let records: [DecodedRingRecord] = [
            .realStepsCombined(RealStepsRawFeatures(timestampMs: baseMs, quantizedFeatures27: walkQ)),
            .realStepsCombined(RealStepsRawFeatures(timestampMs: baseMs + 30_000, quantizedFeatures27: halfQ)),
            .realStepsCombined(RealStepsRawFeatures(timestampMs: baseMs + 120_000, quantizedFeatures27: walkQ)),
            .realStepsCombined(RealStepsRawFeatures(timestampMs: baseMs + 600_000, quantizedFeatures27: jitterNoMetQ)),
            .realStepsCombined(RealStepsRawFeatures(timestampMs: baseMs + 900_000, quantizedFeatures27: walkQ)),
            .activityInfo(timestampMs: baseMs, flags: 1, metValues: [3.6]),
            .activityInfo(timestampMs: baseMs + 30_000, flags: 1, metValues: [3.2]),
            .activityInfo(timestampMs: baseMs + 120_000, flags: 1, metValues: [1.1])
        ]
        let mets = HealthMetricsEngine.expandedMetSamples(from: records)
        let frames = PlainAlgorithmEngine.decodeRealStepsFrames(records: records, metSamples: mets)
        XCTAssertEqual(frames.count, 15)
        XCTAssertTrue(frames[0].acceptedByGate)
        XCTAssertFalse(frames[0].wasDoubled)
        XCTAssertTrue(frames[3].acceptedByGate)
        XCTAssertTrue(frames[3].wasDoubled, "Subharmonic stride frequency <= 0.8 Hz with low gait/stride ratio should double")
        XCTAssertFalse(frames[6].acceptedByGate, "Sedentary MET < 1.80 should gate out stationary jitter")
        XCTAssertFalse(frames[9].acceptedByGate, "Low-energy jitter without MET context should be rejected")
        XCTAssertTrue(frames[12].acceptedByGate, "Strong walking biomechanics without MET context should remain accepted")
    }

    func testDistilledSleepPlacesDeepEarlyEvenWithDescendingNocturnalHr() {
        let baseMs: Int64 = 1_796_677_560_000
        let totalEpochs = 840
        let endMs = baseMs + Int64(totalEpochs) * 30_000
        var recs: [DecodedRingRecord] = [.bedtimePeriod(timestampMs: endMs, bedtimeStartMs: baseMs, bedtimeEndMs: endMs)]

        for ep in 0..<totalEpochs {
            let t = baseMs + Int64(ep) * 30_000
            let isEarlyDeep = (ep >= 65 && ep < 130) || (ep >= 240 && ep < 290)
            let isLateRem = (ep >= 370 && ep < 425) || (ep >= 530 && ep < 585) || (ep >= 710 && ep < 775)
            let isWake = (ep < 35) || (ep >= totalEpochs - 20)

            let mad: Float = isWake ? 0.045 : 0.0055
            let angIqr: Float = isWake ? 2.8 : (isEarlyDeep ? 0.04 : 0.065)
            recs.append(.sleepAcmPeriod(SleepAcmPeriodSample(
                timestampMs: t,
                fingerAngleMean: 0.2, fingerAngleMax: isWake ? 8.0 : 0.3, fingerAngleIqr: angIqr,
                madTrimmedMean: mad, madMax: mad * 2.0, madIqr: mad * 0.4
            )))
            if ep % 2 == 0 {
                recs.append(.activityInfo(timestampMs: t, flags: 1, metValues: [isWake ? 1.55 : 0.92]))
            }
            let nocturnalDrift = 5.0 * (1.0 - Double(ep) / Double(totalEpochs))
            let slowOsc = isLateRem ? sin(Double(ep) * 0.7) * 5.0 : 0.0
            let baseHr = (isWake ? 60.0 : (isLateRem ? 52.5 : 50.0)) + nocturnalDrift + slowOsc
            let meanIbi = 60_000.0 / baseHr
            let beatJitter = isEarlyDeep ? 22.0 : (isLateRem ? 175.0 : (isWake ? 160.0 : 75.0))
            for b in 0..<5 {
                let ts = t + Int64(b) * 6_000 + 500
                let signedOff: Double = b == 4 ? 0.0 : (b % 2 == 0 ? beatJitter : -beatJitter)
                let ibi = Int((meanIbi + signedOff).rounded())
                recs.append(.ibiAndAmplitude(IbiAmplitudeSample(timestampMs: ts, ibiMs: ibi, amplitude: 340, validity: 1), isGreen: false))
            }
        }

        let res = PlainAlgorithmEngine.scoreSleepNight(records: recs, bedtimeStartMs: baseMs, bedtimeEndMs: endMs)
        let midIdx = res.epochs.count / 2
        let deepFirstHalf = res.epochs.prefix(midIdx).filter { $0.stage == .deep }.count
        let deepSecondHalf = res.epochs.dropFirst(midIdx).filter { $0.stage == .deep }.count
        let remFirstHalf = res.epochs.prefix(midIdx).filter { $0.stage == .rem }.count
        let remSecondHalf = res.epochs.dropFirst(midIdx).filter { $0.stage == .rem }.count

        XCTAssertGreaterThan(res.deepMinutes, 15, "Early Deep should still be detected despite higher Cycle 1 HR")
        XCTAssertGreaterThan(deepFirstHalf, deepSecondHalf, "Deep sleep must concentrate in first half, not late cooling nadir")
        XCTAssertGreaterThan(res.remMinutes, 20, "Late REM bursts should be detected")
        XCTAssertGreaterThanOrEqual(remSecondHalf, remFirstHalf, "REM should increase in second half")

        let intervals = HealthMetricsEngine.buildSleepIntervals(from: res.epochs, bedtimeEndMs: endMs)
        XCTAssertLessThanOrEqual(intervals.count, 26, "Smoothed block consolidation should avoid fragmented slivers; got \(intervals.count) blocks")
    }

    #if DEBUG
    func testDebugSyntheticBenchmarksAcrossAlgorithmAndOpenScience() {
        let scenarios = SyntheticBenchmarkSuite.allScenarios()
        XCTAssertEqual(scenarios.count, 6)

        var byId: [String: (
            scenario: SyntheticBenchmarkScenario,
            open: OpenScienceDayEvaluation,
            algo: PlainAlgorithmDayEvaluation
        )] = [:]

        for scenario in scenarios {
            let base = HealthMetricsEngine.summarize(
                dayKey: scenario.dayKey,
                records: scenario.records,
                sleepRecords: scenario.records,
                profile: scenario.profile
            )
            let openEval = OpenScienceEngine.evaluateDay(
                dayKey: scenario.dayKey,
                records: scenario.records,
                sleepRecords: scenario.records,
                baselineSummary: base,
                priorSummaries: scenario.priorSummaries,
                profile: scenario.profile
            )
            let algoEval = PlainAlgorithmEngine.evaluateDay(
                dayKey: scenario.dayKey,
                records: scenario.records,
                sleepRecords: scenario.records,
                baselineSummary: base,
                priorSummaries: scenario.priorSummaries,
                profile: scenario.profile
            )

            let openInts = HealthMetricsEngine.buildSleepIntervals(from: openEval.sleepEpochs, bedtimeEndMs: openEval.bedtimeEndMs)
            let algoInts = HealthMetricsEngine.buildSleepIntervals(from: algoEval.sleepEpochs, bedtimeEndMs: algoEval.bedtimeEndMs)
            let openVsTruth = HealthMetricsEngine.computeHypnogramAgreement(ringIntervals: openInts, externalIntervals: scenario.groundTruth.sleepIntervals)
            let algoVsTruth = HealthMetricsEngine.computeHypnogramAgreement(ringIntervals: algoInts, externalIntervals: scenario.groundTruth.sleepIntervals)
            let algoVsOpen = HealthMetricsEngine.computeHypnogramAgreement(ringIntervals: algoInts, externalIntervals: openInts)

            XCTAssertGreaterThan(openVsTruth?.sleepWakeAgreementPercent ?? 0, 82.0, "Sleep/wake failed on \(scenario.id)")
            XCTAssertGreaterThan(openVsTruth?.agreementPercent ?? 0, 52.0, "4-stage staging too low on \(scenario.id)")
            XCTAssertGreaterThan(algoVsTruth?.sleepWakeAgreementPercent ?? 0, 82.0, "Algorithm sleep/wake failed on \(scenario.id)")
            XCTAssertGreaterThan(algoVsTruth?.agreementPercent ?? 0, 52.0, "Algorithm 4-stage staging too low on \(scenario.id)")
            XCTAssertGreaterThan(algoVsOpen?.sleepWakeAgreementPercent ?? 0, 82.0, "Algo vs Open sleep/wake diverged on \(scenario.id)")

            byId[scenario.id] = (scenario, openEval, algoEval)
        }

        let fidget = byId["fidget_and_run"]!
        XCTAssertEqual(fidget.open.detectedBouts.count, 1)
        XCTAssertEqual(fidget.open.estimatedSteps, fidget.scenario.groundTruth.expectedSteps, accuracy: 250)
        XCTAssertEqual(fidget.algo.estimatedSteps, fidget.scenario.groundTruth.expectedSteps, accuracy: 250)

        let highHr = byId["high_hr_stress"]!
        XCTAssertEqual(highHr.open.hrExcursions.filter { $0.kind == .elevatedRestingHr }.count, 1)
        XCTAssertGreaterThan(highHr.open.arousedMinutes, 120)
        XCTAssertEqual(highHr.algo.hrExcursions.filter { $0.kind == .elevatedRestingHr }.count, 1)
        XCTAssertGreaterThan(highHr.algo.stressedMinutes, 90)
        XCTAssertGreaterThan(highHr.algo.restoredMinutes, 90)

        let healthy = byId["healthy_night"]!
        let viral = byId["viral_strain"]!
        XCTAssertLessThan(healthy.open.physiologicalStrainScore ?? 1.0, 0.35)
        XCTAssertGreaterThan(viral.open.physiologicalStrainScore ?? 0.0, 0.70)
        XCTAssertLessThan(healthy.algo.symptomStrainScore ?? 1.0, 0.40)
        XCTAssertGreaterThan(viral.algo.symptomStrainScore ?? 0.0, 0.72)

        let apnea = byId["mild_apnea"]!
        XCTAssertGreaterThan(apnea.open.estimatedBdi ?? 0, 8.0)
        XCTAssertLessThan(healthy.open.estimatedBdi ?? 99, 3.0)
        XCTAssertGreaterThan(apnea.algo.estimatedBdi ?? 0, 8.0)
        XCTAssertLessThan(healthy.algo.estimatedBdi ?? 99, 3.0)
    }

    func testOpenScienceSuppressesNoisySleepMicroRollovers() {
        let baseMs: Int64 = 1_796_520_000_000
        let endMs = baseMs + 4 * 3_600_000
        var recs: [DecodedRingRecord] = [.bedtimePeriod(timestampMs: endMs, bedtimeStartMs: baseMs, bedtimeEndMs: endMs)]
        for epoch in 0..<480 {
            let t = baseMs + Int64(epoch) * 30_000
            let isBriefStir = (epoch % 37 == 0)
            let mad: Float = isBriefStir ? 0.22 : 0.045
            let angleIqr: Float = isBriefStir ? 9.0 : 4.2
            recs.append(.sleepAcmPeriod(SleepAcmPeriodSample(
                timestampMs: t,
                fingerAngleMean: 3.0, fingerAngleMax: 6.0, fingerAngleIqr: angleIqr,
                madTrimmedMean: mad, madMax: mad * 2.0, madIqr: mad * 0.6
            )))
            if epoch % 2 == 0 {
                recs.append(.activityInfo(timestampMs: t, flags: 1, metValues: [isBriefStir ? 1.62 : 0.94]))
            }
            var bt = t
            while bt < t + 30_000 {
                let ibi = 1050 + ((bt / 1000) % 2 == 0 ? 22 : -22)
                recs.append(.ibiAndAmplitude(IbiAmplitudeSample(timestampMs: bt, ibiMs: ibi, amplitude: 220, validity: 1), isGreen: false))
                bt += Int64(ibi)
            }
        }
        let res = OpenScienceEngine.scoreSleepNight(records: recs, bedtimeStartMs: baseMs, bedtimeEndMs: endMs)
        XCTAssertGreaterThanOrEqual(res.deepMinutes + res.lightMinutes + res.remMinutes, 225)
        XCTAssertLessThanOrEqual(res.awakeMinutes, 10)
    }

    func testOpenScienceRealSparseIbiAndIsolatedTurnsStayConsolidated() {
        let baseMs: Int64 = 1_796_677_560_000
        let totalEpochs = 480
        let endMs = baseMs + Int64(totalEpochs) * 30_000
        var recs: [DecodedRingRecord] = [.bedtimePeriod(timestampMs: endMs, bedtimeStartMs: baseMs, bedtimeEndMs: endMs)]

        for ep in 0..<totalEpochs {
            let t = baseMs + Int64(ep) * 30_000
            let isRealWake = (ep >= 220 && ep < 230)
            let isSingleTurn = (ep % 45 == 10 && !isRealWake)
            let mad: Float = isRealWake ? 0.08 : (isSingleTurn ? 0.14 : 0.006)
            let angIqr: Float = isRealWake ? 4.5 : (isSingleTurn ? 8.0 : 0.07)

            recs.append(.sleepAcmPeriod(SleepAcmPeriodSample(
                timestampMs: t,
                fingerAngleMean: 0.2, fingerAngleMax: isRealWake ? 18.0 : 0.3, fingerAngleIqr: angIqr,
                madTrimmedMean: mad, madMax: mad * 2.0, madIqr: mad * 0.4
            )))
            if ep % 2 == 0 {
                let met: Float = isRealWake ? 1.55 : 0.92
                recs.append(.activityInfo(timestampMs: t, flags: 1, metValues: [met]))
            }
            let isRemBand = (ep >= 140 && ep < 190) || (ep >= 340 && ep < 410)
            let remPhasicShift = isRemBand ? Int((sin(Double(ep) * 0.75) * 90.0).rounded()) : 0
            for b in 0..<5 {
                let ts = t + Int64(b) * 6_000 + 500
                let baseIbi = isRealWake ? 820 : (isRemBand ? (1020 + remPhasicShift + (b % 2 == 0 ? 115 : -115)) : 1200 + (b % 2 == 0 ? 28 : -28))
                recs.append(.ibiAndAmplitude(IbiAmplitudeSample(timestampMs: ts, ibiMs: baseIbi, amplitude: 550, validity: 1), isGreen: false))
            }
        }

        let res = OpenScienceEngine.scoreSleepNight(records: recs, bedtimeStartMs: baseMs, bedtimeEndMs: endMs)
        let intervals = HealthMetricsEngine.buildSleepIntervals(from: res.epochs, bedtimeEndMs: endMs)
        let wakeBouts = intervals.filter { $0.stage == .awake }
        XCTAssertLessThanOrEqual(wakeBouts.count, 3, "Single-epoch postural turns must not create dozens of wake-ups; got \(wakeBouts.count)")
        XCTAssertTrue(res.awakeMinutes >= 4 && res.awakeMinutes <= 18, "Should preserve real 5-min wake without over-triggering; got \(res.awakeMinutes)m")
        XCTAssertGreaterThan(res.remMinutes, 20, "Sparse-IBI REM detection should remain responsive via 90s SDNN & HR std")
    }

    func testPlainAlgorithmMatchesOpenScienceSleepConsolidation() {
        let baseMs: Int64 = 1_796_677_560_000
        let totalEpochs = 480
        let endMs = baseMs + Int64(totalEpochs) * 30_000
        var recs: [DecodedRingRecord] = [.bedtimePeriod(timestampMs: endMs, bedtimeStartMs: baseMs, bedtimeEndMs: endMs)]

        for ep in 0..<totalEpochs {
            let t = baseMs + Int64(ep) * 30_000
            let isRealWake = (ep >= 220 && ep < 230)
            let isSingleTurn = (ep % 45 == 10 && !isRealWake)
            let mad: Float = isRealWake ? 0.08 : (isSingleTurn ? 0.14 : 0.006)
            let angIqr: Float = isRealWake ? 4.5 : (isSingleTurn ? 8.0 : 0.07)

            recs.append(.sleepAcmPeriod(SleepAcmPeriodSample(
                timestampMs: t,
                fingerAngleMean: 0.2, fingerAngleMax: isRealWake ? 18.0 : 0.3, fingerAngleIqr: angIqr,
                madTrimmedMean: mad, madMax: mad * 2.0, madIqr: mad * 0.4
            )))
            if ep % 2 == 0 {
                recs.append(.activityInfo(timestampMs: t, flags: 1, metValues: [isRealWake ? 1.55 : 0.92]))
            }
            let isRemBand = (ep >= 140 && ep < 190) || (ep >= 340 && ep < 410)
            let remPhasicShift = isRemBand ? Int((sin(Double(ep) * 0.75) * 90.0).rounded()) : 0
            for b in 0..<5 {
                let ts = t + Int64(b) * 6_000 + 500
                let baseIbi = isRealWake ? 820 : (isRemBand ? (1020 + remPhasicShift + (b % 2 == 0 ? 115 : -115)) : 1200 + (b % 2 == 0 ? 28 : -28))
                recs.append(.ibiAndAmplitude(IbiAmplitudeSample(timestampMs: ts, ibiMs: baseIbi, amplitude: 550, validity: 1), isGreen: false))
            }
        }

        let algoRes = PlainAlgorithmEngine.scoreSleepNight(records: recs, bedtimeStartMs: baseMs, bedtimeEndMs: endMs)
        let openRes = OpenScienceEngine.scoreSleepNight(records: recs, bedtimeStartMs: baseMs, bedtimeEndMs: endMs)
        let algoInts = HealthMetricsEngine.buildSleepIntervals(from: algoRes.epochs, bedtimeEndMs: endMs)
        let openInts = HealthMetricsEngine.buildSleepIntervals(from: openRes.epochs, bedtimeEndMs: endMs)
        let agree = HealthMetricsEngine.computeHypnogramAgreement(ringIntervals: algoInts, externalIntervals: openInts)

        XCTAssertTrue(algoRes.awakeMinutes >= 4 && algoRes.awakeMinutes <= 20)
        XCTAssertGreaterThan(algoRes.remMinutes, 20)
        XCTAssertGreaterThan(agree?.sleepWakeAgreementPercent ?? 0, 90.0)
    }

    @MainActor
    func testRingStorePersistsComparisonAndRefreshesDay() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("freering_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbUrl = tmpDir.appendingPathComponent("test.sqlite3")

        let scenarios = SyntheticBenchmarkSuite.allScenarios()
        let day1 = scenarios[0]
        let day2 = scenarios[1]
        let day1Key = "2026-12-07"
        let day2Key = "2026-12-08"

        let store = try RingStore(databaseURL: dbUrl)
        let profile = StoredRingProfile(peripheralId: "TEST-RING-1", serialNumber: "SER1")
        try await store.db.upsertProfile(profile)

        func makeItems(records: [DecodedRingRecord], shiftMs: Int64) -> [(rawBytes: Data, ringTimeMs: Int64, record: DecodedRingRecord)] {
            records.enumerated().map { idx, rec in
                let shifted: DecodedRingRecord = {
                    if shiftMs == 0 { return rec }
                    switch rec {
                    case .bedtimePeriod(let ts, let bs, let be):
                        return .bedtimePeriod(timestampMs: ts + shiftMs, bedtimeStartMs: bs + shiftMs, bedtimeEndMs: be + shiftMs)
                    case .sleepAcmPeriod(let s):
                        return .sleepAcmPeriod(SleepAcmPeriodSample(
                            timestampMs: s.timestampMs + shiftMs,
                            fingerAngleMean: s.fingerAngleMean, fingerAngleMax: s.fingerAngleMax, fingerAngleIqr: s.fingerAngleIqr,
                            madTrimmedMean: s.madTrimmedMean, madMax: s.madMax, madIqr: s.madIqr
                        ))
                    case .activityInfo(let ts, let flags, let vals):
                        return .activityInfo(timestampMs: ts + shiftMs, flags: flags, metValues: vals)
                    case .ibiAndAmplitude(let s, let g):
                        return .ibiAndAmplitude(IbiAmplitudeSample(
                            timestampMs: s.timestampMs + shiftMs, ibiMs: s.ibiMs, amplitude: s.amplitude, validity: s.validity
                        ), isGreen: g)
                    default:
                        return rec
                    }
                }()
                let raw = Data([0xFD, 0x04, 0x60, UInt8(idx & 0xFF)])
                return (raw, Int64(idx) * 100 + shiftMs, shifted)
            }
        }

        _ = try await store.db.insertEvents(ringId: "TEST-RING-1", items: makeItems(records: day1.records, shiftMs: 0))
        _ = try await store.db.insertEvents(ringId: "TEST-RING-1", items: makeItems(records: day2.records, shiftMs: 86_400_000))
        await store.loadInitialDatabaseState()

        await store.loadDay(day1Key)
        XCTAssertEqual(store.selectedDayKey, day1Key)
        let comp1 = try XCTUnwrap(store.selectedDayComparison)
        XCTAssertFalse(comp1.openScience.sleepEpochs.isEmpty)
        XCTAssertFalse(comp1.algorithm.sleepEpochs.isEmpty)

        await store.loadDay(day2Key)
        XCTAssertEqual(store.selectedDayKey, day2Key)
        let comp2 = try XCTUnwrap(store.selectedDayComparison)
        XCTAssertEqual(comp2.dayKey, day2Key)
        XCTAssertFalse(comp2.openScience.sleepEpochs.isEmpty)
        XCTAssertFalse(comp2.algorithm.sleepEpochs.isEmpty)

        await store.loadDay(day1Key)
        let reloadedComp1 = try XCTUnwrap(store.selectedDayComparison)
        XCTAssertEqual(reloadedComp1.computedAtMs, comp1.computedAtMs)

        try await Task.sleep(nanoseconds: 5_000_000)
        await store.refreshDay(day1Key)
        let refreshedComp1 = try XCTUnwrap(store.selectedDayComparison)
        XCTAssertGreaterThan(refreshedComp1.computedAtMs, comp1.computedAtMs)
        let fromDisk = try await store.db.loadDayComparison(dayKey: day1Key, ringId: "TEST-RING-1")
        XCTAssertEqual(fromDisk?.computedAtMs, refreshedComp1.computedAtMs)
    }
    #endif
}
