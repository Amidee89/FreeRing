import XCTest
import Foundation
@testable import FreeRingProtocol
@testable import FreeRingCore

final class RecordDecoderTests: XCTestCase {

    private func makeClassicFrame(tag: UInt8, ringDs: UInt32, payload: [UInt8]) -> Data {
        var d = Data([tag, UInt8(4 + payload.count)])
        var ds = ringDs.littleEndian
        withUnsafeBytes(of: &ds) { d.append(contentsOf: $0) }
        d.append(contentsOf: payload)
        return d
    }

    private func makeTimeSyncResolver() -> (RingTimeResolver, Int64) {
        var resolver = RingTimeResolver()
        let utcSec: UInt64 = 1_733_450_000
        let ringDs: UInt32 = 100_000 // 10_000_000 ms
        var payload: [UInt8] = []
        var le = utcSec.littleEndian
        withUnsafeBytes(of: &le) { payload.append(contentsOf: $0) }
        payload.append(UInt8(bitPattern: Int8(4))) // +2h TZ
        let syncFrame = makeClassicFrame(tag: RingEventType.apiTimeSyncInd.rawValue, ringDs: ringDs, payload: payload)
        let rec = RingRecordDecoder.decode(rawBytes: syncFrame, resolver: &resolver, receiveUtcMs: Int64(utcSec) * 1000)
        if case .timeSync(_, let s, let tz, let skipped)? = rec {
            XCTAssertEqual(s, utcSec)
            XCTAssertEqual(tz, 4)
            XCTAssertFalse(skipped)
        } else {
            XCTFail("Expected .timeSync")
        }
        return (resolver, Int64(utcSec) * 1000)
    }

    func testActivityInfoMetThresholds() {
        var (resolver, baseUtcMs) = makeTimeSyncResolver()
        // ringDs = 100_050 (+5 sec relative to anchor at 100_000)
        // MET bytes: 0 -> 0.0, 127 -> 12.7, 128 -> 12.8, 138 -> 14.8
        let frame = makeClassicFrame(tag: RingEventType.apiActivityInfo.rawValue, ringDs: 100_050, payload: [0x01, 0, 127, 128, 138])
        let rec = RingRecordDecoder.decode(rawBytes: frame, resolver: &resolver)
        guard case .activityInfo(let tsMs, let flags, let mets)? = rec else {
            return XCTFail("Expected .activityInfo")
        }
        XCTAssertEqual(tsMs, baseUtcMs + 5000)
        XCTAssertEqual(flags, 0x01)
        XCTAssertEqual(mets.count, 4)
        XCTAssertEqual(mets[0], 0.0, accuracy: 0.01)
        XCTAssertEqual(mets[1], 12.7, accuracy: 0.01)
        XCTAssertEqual(mets[2], 12.8, accuracy: 0.01)
        XCTAssertEqual(mets[3], 14.8, accuracy: 0.01)
    }

    func testIbi6BeatUnpackingWithUpperBits() {
        // 11-bit IBI = (bLo << 3) | (bHi & 0x01) | bits[2:1] from b12/b13 (masked & 0x06)
        // Beat 0: 805ms = (100 << 3) | 1 | 4 -> bLo=100, bHi[0]=1, b12=(4<<5)=0x80
        // Amplitude: shiftNibble = 7 -> ampShift = 0, (bHi >> 1) = 42 -> bHi = (42<<1)|1 = 85
        var p = [UInt8](repeating: 0, count: 14)
        for i in 0..<6 {
            p[i] = 100
            p[6 + i] = UInt8(((40 + i) << 1) | 1)
        }
        p[12] = 0b1000_0000 // Beat 0 bits[2:1] = 0b10 -> value 4 -> total IBI = 805ms
        p[13] = 0x07        // shiftNibble = 7 -> ampShift = 0

        let baseTs: Int64 = 1_733_450_000_000
        let burst = RingRecordDecoder.decodeIbiBurst(payload: Data(p), utcMs: baseTs)
        XCTAssertEqual(burst.count, 6)
        XCTAssertEqual(burst[0].ibiMs, 805)
        XCTAssertEqual(burst[0].amplitude, 40)
        XCTAssertEqual(burst[1].ibiMs, 801)
        XCTAssertEqual(burst[1].amplitude, 41)
    }

    func testSleepTempSpo2RPiAndAohrDecoders() {
        let baseTs: Int64 = 1_733_450_000_000
        // Sleep temp 0x75: two samples -> 36.12 C (3612 = 0x0E1C) and 36.50 C (3650 = 0x0E42)
        let stPayload = Data([0x1c, 0x0e, 0x42, 0x0e])
        let temps = RingRecordDecoder.decodeSleepTempBurst(payload: stPayload, utcMs: baseTs)
        XCTAssertEqual(temps.count, 2)
        XCTAssertEqual(temps[0].celsius, 36.12, accuracy: 0.001)
        XCTAssertEqual(temps[1].celsius, 36.50, accuracy: 0.001)
        XCTAssertEqual(temps[1].timestampMs - temps[0].timestampMs, 30_000)

        // SpO2 R/PI 0x8b: [flags, r_hi, r_lo, pi, r_hi2, r_lo2, pi2]
        // rRaw = 8192 (0x2000) -> R = 0.5; pi = 255 -> PI = 0.05
        let spo2Payload = Data([0x00, 0x20, 0x00, 255])
        let spo2s = RingRecordDecoder.decodeSpo2RPiBurst(payload: spo2Payload, utcMs: baseTs)
        XCTAssertEqual(spo2s.count, 1)
        XCTAssertEqual(spo2s[0].ratioR, 0.5, accuracy: 0.001)
        XCTAssertEqual(spo2s[0].perfusionIndex, 0.05, accuracy: 0.0001)

        // AOHR 0x86: [flags=0x03 (mode=1, ch=1), seq, count=2, b0, b1, b0_2, b1_2]
        let aohrPayload = Data([0x03, 0x00, 0x02, 0x44, 0x10, 0x45, 0x12])
        let aohr = RingRecordDecoder.decodeAohrBurst(payload: aohrPayload, utcMs: baseTs)
        XCTAssertEqual(aohr.count, 2)
        XCTAssertEqual(aohr[0].modeFlag, 1)
        XCTAssertEqual(aohr[0].channel, 1)
        XCTAssertEqual(aohr[1].timestampMs - aohr[0].timestampMs, 1920)
    }

    func testGen4ExtendedFrameAndRealStepsCombine() {
        var (resolver, baseUtcMs) = makeTimeSyncResolver()
        // 0xfd Gen4 extended header: [0xfd, crc8, tag=0x75, payloadLen+8=0x0a, ts8_LE (=10_010_000 ms), payload(2B)]
        var frame = Data([0xfd, 0x00, RingEventType.apiSleepTempEvent.rawValue, 0x0a])
        var ts8 = UInt64(10_010_000).littleEndian
        withUnsafeBytes(of: &ts8) { frame.append(contentsOf: $0) }
        frame.append(contentsOf: [0x2c, 0x0e]) // 3628 -> 36.28 C
        let env = RingRecordDecoder.parseEnvelope(from: frame)
        XCTAssertEqual(env?.isExtendedHeader, true)
        XCTAssertEqual(env?.rawTag, 0x75)
        XCTAssertEqual(env?.ringTimeMs, 10_010_000)
        let rec = RingRecordDecoder.decode(rawBytes: frame, resolver: &resolver)
        guard case .sleepTemp(let tsMs, let celsius)? = rec else {
            return XCTFail("Expected .sleepTemp from 0xfd frame")
        }
        XCTAssertEqual(tsMs, baseUtcMs + 10_000)
        XCTAssertEqual(celsius, 36.28, accuracy: 0.001)

        // combineRealSteps (0x7a + 0x7b -> 27 quantized floats)
        let f1 = Data([10, 20, 30, 0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a])
        let f2 = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e])
        let combined = RingRecordDecoder.combineRealSteps(f1: f1, f2: f2, timestampMs: 1_733_450_000_000)
        XCTAssertEqual(combined?.quantizedFeatures27.count, 27)
    }

    func testBuildSleepIntervalsAndHypnogramAgreement() {
        let baseMs: Int64 = 1_733_450_000_000
        // 30s epochs: 10m Deep (20 epochs), 10m Light (20 epochs), 10m REM (20 epochs), 5m Awake (10 epochs) = 35m total
        var epochs: [SleepEpoch] = []
        for i in 0..<70 {
            let stage: SleepStageCategory
            switch i {
            case 0..<20: stage = .deep
            case 20..<40: stage = .light
            case 40..<60: stage = .rem
            default: stage = .awake
            }
            epochs.append(SleepEpoch(timestampMs: baseMs + Int64(i) * 30_000, stage: stage))
        }

        let intervals = HealthMetricsEngine.buildSleepIntervals(from: epochs, bedtimeEndMs: baseMs + 70 * 30_000)
        XCTAssertEqual(intervals.count, 4)
        XCTAssertEqual(intervals.map(\.stage), [.deep, .light, .rem, .awake])
        XCTAssertEqual(intervals[0].durationMinutes, 10.0, accuracy: 0.01)
        XCTAssertEqual(intervals[3].durationMinutes, 5.0, accuracy: 0.01)

        // Compare against Watch intervals: first 25m match (.deep, .light, 5m of .rem); last 10m differ (.light instead of .rem/.awake)
        let t0 = Date(timeIntervalSince1970: Double(baseMs) / 1000.0)
        let watch: [SleepStageInterval] = [
            SleepStageInterval(stage: .deep, startDate: t0, endDate: t0.addingTimeInterval(600)),
            SleepStageInterval(stage: .light, startDate: t0.addingTimeInterval(600), endDate: t0.addingTimeInterval(1200)),
            SleepStageInterval(stage: .rem, startDate: t0.addingTimeInterval(1200), endDate: t0.addingTimeInterval(1500)),
            SleepStageInterval(stage: .light, startDate: t0.addingTimeInterval(1500), endDate: t0.addingTimeInterval(2100))
        ]
        let agreement = HealthMetricsEngine.computeHypnogramAgreement(ringIntervals: intervals, externalIntervals: watch)
        XCTAssertNotNil(agreement)
        XCTAssertEqual(agreement?.comparedMinutes, 35)
        XCTAssertEqual(agreement?.matchedMinutes, 25)
        XCTAssertEqual(agreement?.sleepWakeMatchedMinutes, 30)
        XCTAssertEqual(agreement?.agreementPercent ?? 0, (25.0 / 35.0) * 100.0, accuracy: 0.5)

        // Short overlap <= 10 min yields nil
        let shortWatch = [SleepStageInterval(stage: .deep, startDate: t0, endDate: t0.addingTimeInterval(300))]
        XCTAssertNil(HealthMetricsEngine.computeHypnogramAgreement(ringIntervals: intervals, externalIntervals: shortWatch))
    }

    func testGen4EventTagRawValuesAndExpandedBursts() {
        XCTAssertEqual(RingEventType.apiSelftestDataEvent.rawValue, 0x79)
        XCTAssertEqual(RingEventType.apiTagEvent.rawValue, 0x7a)
        XCTAssertEqual(RingEventType.apiRealStepEventFeatureOne.rawValue, 0x7e)
        XCTAssertEqual(RingEventType.apiRealStepEventFeatureTwo.rawValue, 0x7f)
        XCTAssertEqual(RingEventType.apiGreenIbiQualityEvent.rawValue, 0x80)
        XCTAssertEqual(RingEventType.apiCvaRawPpgData.rawValue, 0x81)
        XCTAssertEqual(RingEventType.apiScanStart.rawValue, 0x82)
        XCTAssertEqual(RingEventType.apiScanEnd.rawValue, 0x83)
        XCTAssertEqual(RingEventType.apiAmbientEvent.rawValue, 0x84)
        XCTAssertEqual(RingEventType.apiTimeSyncIndSkipped.rawValue, 0x85)

        // Expand 6-beat 0x60 IBI row + 7-sample 0x75 SleepTemp row + 0x80 GreenIbiQuality + 0x84 AmbientEvent
        let baseTs: Int64 = 1_796_590_000_000
        var ibiPayload = [UInt8](repeating: 0, count: 14)
        for i in 0..<6 {
            ibiPayload[i] = 100 // 800ms
            ibiPayload[6 + i] = UInt8((40 << 1) | 1)
        }
        ibiPayload[13] = 0x07
        let ibiFrame = Data([0xfd, 0x00, 0x60, 0x16]) + withUnsafeBytes(of: UInt64(10_000).littleEndian) { Data($0) } + Data(ibiPayload)

        var stPayload = Data()
        for tempCenti in [3480, 3482, 3484, 3485, 3486, 3488, 3490] {
            var le = UInt16(tempCenti).littleEndian
            withUnsafeBytes(of: &le) { stPayload.append(contentsOf: $0) }
        }
        let stFrame = Data([0xfd, 0x00, 0x75, 0x16]) + withUnsafeBytes(of: UInt64(20_000).littleEndian) { Data($0) } + stPayload
        let giqFrame = Data([0xfd, 0x00, 0x80, 0x10]) + withUnsafeBytes(of: UInt64(30_000).littleEndian) { Data($0) } + Data([1, 2, 3, 4, 5, 6, 7, 8])
        let ambFrame = Data([0xfd, 0x00, 0x84, 0x10]) + withUnsafeBytes(of: UInt64(40_000).littleEndian) { Data($0) } + Data([10, 11, 12, 13, 14, 15, 16, 17])

        let rows: [StoredEventRow] = [
            StoredEventRow(id: 1, ringId: "r", dayKey: "2026-12-07", timestampMs: baseTs, ringTimeMs: 10_000, tag: 0x60, rawBytes: ibiFrame, record: .rawEvent(tag: 0x60, name: "legacy", timestampMs: baseTs, payload: Data())),
            StoredEventRow(id: 2, ringId: "r", dayKey: "2026-12-07", timestampMs: baseTs + 180_000, ringTimeMs: 20_000, tag: 0x75, rawBytes: stFrame, record: .rawEvent(tag: 0x75, name: "legacy", timestampMs: baseTs + 180_000, payload: Data())),
            StoredEventRow(id: 3, ringId: "r", dayKey: "2026-12-07", timestampMs: baseTs + 200_000, ringTimeMs: 30_000, tag: 0x80, rawBytes: giqFrame, record: .ambientEvent(timestampMs: baseTs + 200_000, rawPayload: Data())),
            StoredEventRow(id: 4, ringId: "r", dayKey: "2026-12-07", timestampMs: baseTs + 210_000, ringTimeMs: 40_000, tag: 0x84, rawBytes: ambFrame, record: .rawEvent(tag: 0x84, name: "Unknown_0x84", timestampMs: baseTs + 210_000, payload: Data()))
        ]

        let expanded = RingRecordDecoder.expandStoredRecords(rows)
        let expandedIbis = expanded.compactMap { rec -> IbiAmplitudeSample? in
            if case .ibiAndAmplitude(let s, _) = rec { return s }
            return nil
        }
        XCTAssertEqual(expandedIbis.count, 6)
        XCTAssertEqual(expandedIbis.first?.timestampMs, baseTs)

        let expandedTemps = expanded.compactMap { rec -> Double? in
            if case .sleepTemp(_, let c) = rec { return c }
            return nil
        }
        XCTAssertEqual(expandedTemps.count, 7)
        XCTAssertEqual(expandedTemps.first ?? 0, 34.80, accuracy: 0.01)
        XCTAssertEqual(expandedTemps.last ?? 0, 34.90, accuracy: 0.01)

        XCTAssertTrue(expanded.contains(where: { if case .greenIbiQuality = $0 { return true }; return false }))
        XCTAssertTrue(expanded.contains(where: { if case .ambientEvent = $0 { return true }; return false }))
    }

    func testGen4NocturnalBedtimeDetectionAndSleepVitalsWithoutOnRingPeriodInfo() {
        let sleepStartMs: Int64 = 1_796_590_800_000 // Night start
        var records: [DecodedRingRecord] = []

        // 5 hours of Gen4 SleepAcmPeriod (0x72), SleepTemp (0x75), and 1Hz IBIs (0x60) with zero 0x76/0x6a
        for minIdx in 0..<300 {
            let ts = sleepStartMs + Int64(minIdx) * 60_000
            if minIdx % 2 == 0 {
                records.append(.sleepAcmPeriod(SleepAcmPeriodSample(
                    timestampMs: ts,
                    fingerAngleMean: 0.1,
                    fingerAngleMax: 0.2,
                    fingerAngleIqr: 0.05,
                    madTrimmedMean: 0.008,
                    madMax: 0.015,
                    madIqr: 0.004
                )))
                records.append(.sleepTemp(timestampMs: ts, tempCelsius: 34.85))
            }
            for beat in 0..<4 {
                let ibi = (beat % 2 == 0) ? 980 : 1020 // ~60 bpm, RMSSD ~40ms
                records.append(.ibiAndAmplitude(
                    IbiAmplitudeSample(timestampMs: ts + Int64(beat) * 1000, ibiMs: ibi, amplitude: 250, validity: 1),
                    isGreen: false
                ))
            }
        }

        let summary = HealthMetricsEngine.summarize(dayKey: "2026-12-07", records: records)
        XCTAssertNotNil(summary.bedtimeStartMs)
        XCTAssertNotNil(summary.bedtimeEndMs)
        XCTAssertGreaterThan(summary.bedtimeEndMs! - summary.bedtimeStartMs!, 4 * 3600 * 1000)
        XCTAssertEqual(summary.averageSleepingHrBpm ?? 0, 60.0, accuracy: 2.0)
        XCTAssertNotNil(summary.lowestSleepingHrBpm)
        XCTAssertEqual(summary.averageHrvMs ?? 0, 40.0, accuracy: 2.0)
        XCTAssertEqual(summary.skinTempMedianCelsius ?? 0, 34.85, accuracy: 0.05)

        // Short 25-min daytime stillness must NOT fabricate an overnight bedtime window
        var shortOnly: [DecodedRingRecord] = []
        for minIdx in 0..<10 {
            let ts = sleepStartMs + Int64(minIdx) * 150_000 // ~22.5 min total span
            shortOnly.append(.sleepAcmPeriod(SleepAcmPeriodSample(
                timestampMs: ts, fingerAngleMean: 0, fingerAngleMax: 0, fingerAngleIqr: 0,
                madTrimmedMean: 0.01, madMax: 0.01, madIqr: 0.01
            )))
            shortOnly.append(.sleepTemp(timestampMs: ts, tempCelsius: 34.8))
        }
        let shortSummary = HealthMetricsEngine.summarize(dayKey: "2026-12-07", records: shortOnly)
        XCTAssertNil(shortSummary.bedtimeStartMs)
    }

    func testHrvBothSystemsAndBackwardActivityMetStepBuckets() {
        // 4 x 5-min windows with slow HR drift (900ms -> 1150ms), alternating +-35ms RSA (RMSSD ~70ms),
        // inserted out of order plus an artifact glitch (1900ms) that both systems should reject cleanly.
        let t0: Int64 = 1_796_600_000_000
        var ibis: [IbiAmplitudeSample] = []
        for w in 0..<4 {
            let baseIbi = 900 + w * 80
            for b in 0..<24 {
                let ts = t0 + Int64(w) * 300_000 + Int64(b) * 1000
                let delta = (b % 2 == 0) ? -35 : 35
                ibis.append(IbiAmplitudeSample(timestampMs: ts, ibiMs: baseIbi + delta, amplitude: 300, validity: 1))
            }
        }
        // Inject one artifact spike & shuffle order to verify sorting + artifact suppression
        ibis.append(IbiAmplitudeSample(timestampMs: t0 + 12_500, ibiMs: 1900, amplitude: 50, validity: 1))
        let shuffled = ibis.reversed()

        let rmssd = HealthMetricsEngine.computeRMSSD(ibis: Array(shuffled))
        let sdnn = HealthMetricsEngine.computeWindowedSDNN(ibis: Array(shuffled))
        XCTAssertNotNil(rmssd)
        XCTAssertNotNil(sdnn)
        // Successive diffs are +-70ms cleanly; windowed SD is ~35ms (drift excluded by 5-min windows & local median trim)
        XCTAssertEqual(rmssd ?? 0, 70.0, accuracy: 3.0)
        XCTAssertEqual(sdnn ?? 0, 35.8, accuracy: 3.0)

        // ActivityInfo backward stepping (`utcMs` is buffer end) and 15m step buckets (walking >= 1.95 MET)
        let actEndMs = t0 + 3_600_000 // +60m
        let summary = HealthMetricsEngine.summarize(
            dayKey: "2026-12-07",
            records: [
                .activityInfo(timestampMs: actEndMs, flags: 1, metValues: [1.7, 2.5, 1.0, 3.2])
            ]
        )
        let expanded = HealthMetricsEngine.expandedMetSamples(from: [
            .activityInfo(timestampMs: actEndMs, flags: 1, metValues: [1.7, 2.5, 1.0, 3.2])
        ])
        XCTAssertEqual(expanded.count, 4)
        XCTAssertEqual(expanded[0].timestampMs, actEndMs - 180_000)
        XCTAssertEqual(expanded[3].timestampMs, actEndMs)
        XCTAssertGreaterThan(summary.estimatedSteps, 0)
        XCTAssertFalse(summary.stepBuckets.isEmpty)
    }

    func testGreenIbiQualityBurstAndDaytimeVitalsFallback() {
        var (resolver, baseUtcMs) = makeTimeSyncResolver()

        func encodeGreenPair(ibi: Int, validity: Int, quality: Int) -> [UInt8] {
            let b0 = UInt8((ibi >> 3) & 0xff)
            let b1 = UInt8(((quality & 0x07) << 5) | ((validity & 0x03) << 3) | (ibi & 0x07))
            return [b0, b1]
        }

        // 8 beats inside one 0x80 burst: 6 usable (validity=1 alternating 805/865ms) + 2 invalid (validity=2)
        var payload: [UInt8] = []
        let beatInputs: [(Int, Int, Int)] = [
            (805, 1, 5), (865, 1, 6), (805, 1, 5),
            (865, 1, 6), (805, 1, 6), (865, 1, 7),
            (840, 2, 1), (820, 2, 0) // invalid beats should unpack with validity=2 and be excluded from daytime HR/HRV
        ]
        for (ibi, val, qual) in beatInputs {
            payload.append(contentsOf: encodeGreenPair(ibi: ibi, validity: val, quality: qual))
        }

        // Build extended 0xfd frame for tag 0x80 (+120 minutes after base sync anchor)
        let ringMs = UInt64(10_000_000 + 7_200_000)
        var frame = Data([0xfd, 0x00, RingEventType.apiGreenIbiQualityEvent.rawValue, UInt8(8 + payload.count)])
        var tsLe = ringMs.littleEndian
        withUnsafeBytes(of: &tsLe) { frame.append(contentsOf: $0) }
        frame.append(contentsOf: payload)

        let decoded = RingRecordDecoder.decode(rawBytes: frame, resolver: &resolver, receiveUtcMs: baseUtcMs + 7_200_000)
        guard case .greenIbiQuality(let tsMs, let bytes)? = decoded else {
            return XCTFail("Expected .greenIbiQuality")
        }
        XCTAssertEqual(bytes.count, 16)

        let directBeats = RingRecordDecoder.decodeGreenIbiQualityBurst(payload: Data(payload), utcMs: tsMs)
        XCTAssertEqual(directBeats.count, 8)
        XCTAssertEqual(directBeats[0].ibiMs, 805)
        XCTAssertEqual(directBeats[0].validity, 1)
        XCTAssertEqual(directBeats[0].amplitude, 5)
        XCTAssertEqual(directBeats[6].ibiMs, 840)
        XCTAssertEqual(directBeats[6].validity, 2)
        XCTAssertEqual(directBeats[6].amplitude, 1)

        // Expanding persisted 0x80 row should emit `.ibiAndAmplitude(..., isGreen: true)` and populate daytime HR/HRV
        let row = StoredEventRow(
            id: 1,
            ringId: "ring-test",
            dayKey: "2024-12-06",
            timestampMs: tsMs,
            ringTimeMs: Int64(ringMs),
            tag: RingEventType.apiGreenIbiQualityEvent.rawValue,
            rawBytes: frame,
            record: decoded!
        )
        let expanded = RingRecordDecoder.expandStoredRecords([row])
        let greenBeats = expanded.compactMap { rec -> IbiAmplitudeSample? in
            if case .ibiAndAmplitude(let s, let isGreen) = rec, isGreen { return s }
            return nil
        }
        XCTAssertEqual(greenBeats.count, 8)

        let bedtimeStartMs = baseUtcMs
        let bedtimeEndMs = baseUtcMs + 3_600_000 // wake 1 hour before daytime 0x80 burst
        let summary = HealthMetricsEngine.summarize(
            dayKey: "2024-12-06",
            records: expanded,
            sleepRecords: [.bedtimePeriod(timestampMs: bedtimeEndMs, bedtimeStartMs: bedtimeStartMs, bedtimeEndMs: bedtimeEndMs)]
        )
        XCTAssertNotNil(summary.daytimeHrMedianBpm)
        XCTAssertNotNil(summary.daytimeHrvMedianMs)
        // Median IBI across validity==1 beats (3x 805ms, 3x 865ms) is 835ms -> ~71.86 bpm
        XCTAssertEqual(summary.daytimeHrMedianBpm ?? 0, 60_000.0 / 835.0, accuracy: 0.5)
        // Consecutive validity==1 pairs differ by 60ms -> RMSSD = 60ms
        XCTAssertEqual(summary.daytimeHrvMedianMs ?? 0, 60.0, accuracy: 2.0)
    }

    func testCalibratedMetStepsHourlyTotalsAndSleepFlickerSmoothing() {
        // Sedentary / hand motion below 1.95 MET produces 0 steps; walking produces realistic cadence
        XCTAssertEqual(HealthMetricsEngine.estimatedStepsForMet(1.6), 0.0, accuracy: 0.001)
        XCTAssertEqual(HealthMetricsEngine.estimatedStepsForMet(1.85), 0.0, accuracy: 0.001)
        let walkSteps = HealthMetricsEngine.estimatedStepsForMet(2.5)
        XCTAssertGreaterThan(walkSteps, 20)
        XCTAssertLessThan(walkSteps, 45)
        let briskSteps = HealthMetricsEngine.estimatedStepsForMet(5.0)
        XCTAssertEqual(briskSteps, 80.0, accuracy: 0.1)

        // Hourly bucket aggregation across an hour boundary (09:30 -> 10:30 split 50/50)
        let dayKey = "2026-12-07"
        let cal = Calendar(identifier: .gregorian)
        var tzCal = cal
        tzCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = RingTimeResolver.date(fromDayKey: dayKey, calendar: tzCal)!
        let midnightMs = Int64(midnight.timeIntervalSince1970 * 1000.0)
        let crossHourBucket = StepBucket(
            startMs: midnightMs + 9 * 3_600_000 + 1_800_000,
            endMs: midnightMs + 10 * 3_600_000 + 1_800_000,
            steps: 1000
        )
        let hourly = HealthMetricsEngine.hourlyStepTotals(from: [crossHourBucket], dayKey: dayKey, calendar: tzCal)
        XCTAssertEqual(hourly.count, 24)
        XCTAssertEqual(hourly[9], 500)
        XCTAssertEqual(hourly[10], 500)
        XCTAssertEqual(hourly.reduce(0, +), 1000)

        // Transient 30s flicker smoothing: low-confidence single-epoch spike is smoothed, >=60s or high-conf preserved
        let t0: Int64 = 1_796_600_000_000
        let rawEpochs: [SleepEpoch] = [
            SleepEpoch(timestampMs: t0, stage: .light, confidence: 0.8),
            SleepEpoch(timestampMs: t0 + 30_000, stage: .awake, confidence: 0.55, tempCelsius: 36.2), // 30s low-conf flicker -> smoothed to .light
            SleepEpoch(timestampMs: t0 + 60_000, stage: .light, confidence: 0.8),
            SleepEpoch(timestampMs: t0 + 90_000, stage: .awake, confidence: 0.92), // high-conf 30s -> kept
            SleepEpoch(timestampMs: t0 + 120_000, stage: .light, confidence: 0.8),
            SleepEpoch(timestampMs: t0 + 150_000, stage: .awake, confidence: 0.60), // 60s sustained wake -> kept
            SleepEpoch(timestampMs: t0 + 180_000, stage: .awake, confidence: 0.60),
            SleepEpoch(timestampMs: t0 + 210_000, stage: .light, confidence: 0.8)
        ]
        let smoothed = HealthMetricsEngine.smoothTransientSleepFlickers(rawEpochs)
        XCTAssertEqual(smoothed[1].stage, .light)
        XCTAssertEqual(smoothed[1].tempCelsius ?? 0, 36.2, accuracy: 0.001)
        XCTAssertEqual(smoothed[3].stage, .awake)
        XCTAssertEqual(smoothed[5].stage, .awake)
        XCTAssertEqual(smoothed[6].stage, .awake)
    }

    func testAutoSyncCooldownPolicy() {
        let nowMs: Int64 = 1_796_660_000_000
        XCTAssertTrue(RingStore.shouldAutoSync(lastSyncUtcMs: 0, nowMs: nowMs))
        XCTAssertFalse(RingStore.shouldAutoSync(lastSyncUtcMs: nowMs - 5 * 60_000, nowMs: nowMs, minIntervalSeconds: 15 * 60))
        XCTAssertTrue(RingStore.shouldAutoSync(lastSyncUtcMs: nowMs - 16 * 60_000, nowMs: nowMs, minIntervalSeconds: 15 * 60))
    }

    func testWearEventDecodingAndNonWearMinutesDetection() {
        XCTAssertEqual(WearState(firmwareByte: 1), .notWorn)
        XCTAssertEqual(WearState(firmwareByte: 2), .notWorn)
        XCTAssertEqual(WearState(firmwareByte: 3), .worn)
        XCTAssertEqual(WearState(firmwareByte: 6), .worn)
        XCTAssertEqual(WearState(firmwareByte: 8), .charging)
        XCTAssertEqual(WearState(firmwareByte: 12), .invalid)

        var (resolver, baseUtcMs) = makeTimeSyncResolver()
        let wearOffFrame = makeClassicFrame(tag: RingEventType.apiWearEvent.rawValue, ringDs: 100_100, payload: [0x01])
        let wearOnFrame = makeClassicFrame(tag: RingEventType.apiWearEvent.rawValue, ringDs: 100_200, payload: [0x03])
        if case .wearEvent(_, let stOff, let rawOff)? = RingRecordDecoder.decode(rawBytes: wearOffFrame, resolver: &resolver, receiveUtcMs: baseUtcMs) {
            XCTAssertEqual(stOff, .notWorn)
            XCTAssertEqual(rawOff, 1)
        } else {
            XCTFail("Expected decoded off-finger WearEvent")
        }
        if case .wearEvent(_, let stOn, let rawOn)? = RingRecordDecoder.decode(rawBytes: wearOnFrame, resolver: &resolver, receiveUtcMs: baseUtcMs) {
            XCTAssertEqual(stOn, .worn)
            XCTAssertEqual(rawOn, 3)
        } else {
            XCTFail("Expected decoded on-finger WearEvent")
        }

        // Minute-aligned timeline:
        // 04:00..07:00 sleep (worn), 08:00..10:00 cold outdoor walk (worn even at 16C),
        // 10:30..17:00 desk non-wear (390m, state=1), 18:00..19:00 charger non-wear (60m, state=8).
        let dayBaseMs: Int64 = 1_796_601_600_000 // exact multiple of 60_000
        let bedEndMs = dayBaseMs + 3 * 3_600_000
        var recs: [DecodedRingRecord] = [
            .bedtimePeriod(timestampMs: bedEndMs, bedtimeStartMs: dayBaseMs, bedtimeEndMs: bedEndMs)
        ]
        for m in stride(from: 0, to: 180, by: 5) {
            recs.append(.sleepAcmPeriod(SleepAcmPeriodSample(
                timestampMs: dayBaseMs + Int64(m) * 60_000,
                fingerAngleMean: 1, fingerAngleMax: 2, fingerAngleIqr: 0.2,
                madTrimmedMean: 0.01, madMax: 0.02, madIqr: 0.01
            )))
        }
        // Cold outdoor walk 08:00..10:00 (must stay worn even when temp1 == 16C)
        let walkStartMs = dayBaseMs + 4 * 3_600_000
        recs.append(.wearEvent(timestampMs: walkStartMs, state: .worn, rawState: 3))
        for m in stride(from: 5, through: 120, by: 5) {
            let t = walkStartMs + Int64(m) * 60_000
            recs.append(.activityInfo(timestampMs: t, flags: 1, metValues: [2.4, 2.5, 2.4, 2.6, 2.5]))
            recs.append(.tempPeriod(TempSample(timestampMs: t, temp1Celsius: 16.0, temp2Celsius: nil, temp3Celsius: nil)))
        }
        // Desk off-finger 10:30..17:00 -> 390 min
        let deskOffMs = dayBaseMs + 6 * 3_600_000 + 30 * 60_000
        let deskOnMs = dayBaseMs + 13 * 3_600_000
        recs.append(.wearEvent(timestampMs: deskOffMs, state: .notWorn, rawState: 1))
        recs.append(.wearEvent(timestampMs: deskOnMs, state: .worn, rawState: 3))
        // Charger off-finger 18:00..19:00 -> 60 min
        let chgOffMs = dayBaseMs + 14 * 3_600_000
        let chgOnMs = dayBaseMs + 15 * 3_600_000
        recs.append(.wearEvent(timestampMs: chgOffMs, state: .charging, rawState: 8))
        recs.append(.wearEvent(timestampMs: chgOnMs, state: .worn, rawState: 3))

        let summary = HealthMetricsEngine.summarize(dayKey: "2026-12-07", records: recs, sleepRecords: recs)
        XCTAssertEqual(summary.nonWearMinutes, 450)
    }

    func testMergeStepBucketsPreservesFallbackBeforePartialRealSteps() {
        let baseMs: Int64 = 1_796_620_000_000
        let fallback = [
            StepBucket(startMs: baseMs, endMs: baseMs + 900_000, steps: 800),
            StepBucket(startMs: baseMs + 3_600_000, endMs: baseMs + 4_500_000, steps: 1200)
        ]
        // Partial evening RealSteps (well after morning fallback) reporting 0 resting steps + 15 late steps
        let lateStart = baseMs + 10 * 3_600_000
        let partialPrimary = [
            StepBucket(startMs: lateStart, endMs: lateStart + 10_000, steps: 0),
            StepBucket(startMs: lateStart + 10_000, endMs: lateStart + 20_000, steps: 15)
        ]
        let merged = HealthMetricsEngine.mergeStepBuckets(primaryBuckets: partialPrimary, fallbackBuckets: fallback)
        XCTAssertEqual(merged.totalSteps, 2015)

        // When RealSteps covers the morning bucket directly, fallback must be superseded (zero double-counting)
        let coveringPrimary = [
            StepBucket(startMs: baseMs, endMs: baseMs + 900_000, steps: 760)
        ]
        let superseded = HealthMetricsEngine.mergeStepBuckets(primaryBuckets: coveringPrimary, fallbackBuckets: [fallback[0]])
        XCTAssertEqual(superseded.totalSteps, 760)
    }

    func testMultiDayPersonalBaselineCalibrationAndDeltas() {
        var prior: [DailyMetricsSummary] = []
        for day in 1...7 {
            var s = DailyMetricsSummary(dayKey: String(format: "2026-12-%02d", day))
            s.totalSleepMinutes = 450
            s.lowestSleepingHrBpm = 48.0
            s.averageHrvMs = 60.0
            s.skinTempMedianCelsius = 35.0
            s.averageBreathRateRpm = 14.0
            prior.append(s)
        }
        // Future day MUST be ignored when computing baseline for 2026-12-08
        var futureDay = DailyMetricsSummary(dayKey: "2026-12-09")
        futureDay.totalSleepMinutes = 600
        futureDay.lowestSleepingHrBpm = 90.0
        prior.append(futureDay)

        let baselines = HealthMetricsEngine.computePersonalBaselines(priorSummaries: prior, forDayKey: "2026-12-08")
        XCTAssertEqual(baselines.nightsSampled, 7)
        XCTAssertFalse(baselines.isCalibrating)
        XCTAssertTrue(baselines.isReadyForComparison)

        var target = DailyMetricsSummary(dayKey: "2026-12-08")
        target.totalSleepMinutes = 420
        target.lowestSleepingHrBpm = 52.0
        target.averageHrvMs = 45.0
        target.skinTempMedianCelsius = 35.4
        target.averageBreathRateRpm = 15.0

        HealthMetricsEngine.applyBaselines(baselines, to: &target)
        XCTAssertEqual(target.skinTempDeltaCelsius ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(target.baselines?.restingHrDeltaBpm ?? 0, 4.0, accuracy: 0.001)
        XCTAssertEqual(target.baselines?.hrvDeltaPercent ?? 0, -25.0, accuracy: 0.1)
        XCTAssertEqual(target.baselines?.breathRateDeltaRpm ?? 0, 1.0, accuracy: 0.001)
        XCTAssertEqual(target.baselines?.sleepDurationDeltaMinutes ?? 0, -30.0, accuracy: 0.001)
    }

    func testOvernightHrvSeriesBothMethodsAndHrNadir() {
        let bs: Int64 = 1_796_601_600_000
        let be: Int64 = bs + 2 * 3_600_000
        var recs: [DecodedRingRecord] = [
            .bedtimePeriod(timestampMs: be, bedtimeStartMs: bs, bedtimeEndMs: be)
        ]
        // 4 separate 5-minute windows with alternating 900 +- 30ms beats -> RMSSD ~ 60ms, SDNN ~ 30ms
        for w in 0..<4 {
            let winStart = bs + Int64(w) * 1_800_000 + 60_000
            let meanIbi = 920 + (w == 1 ? 120 : 0) // lowest HR nadir falls in window 1 (~57.7 bpm)
            for b in 0..<24 {
                let ibi = meanIbi + (b % 2 == 0 ? -30 : 30)
                recs.append(.ibiAndAmplitude(IbiAmplitudeSample(
                    timestampMs: winStart + Int64(b) * 1000,
                    ibiMs: ibi,
                    amplitude: 400,
                    validity: 1
                ), isGreen: false))
            }
        }
        // Inject pre-bedtime evening temp (18:00 prior) & post-wake desk temp (11:00) + true sleep temp (35.2C)
        recs.append(.tempPeriod(TempSample(timestampMs: bs - 3 * 3_600_000, temp1Celsius: 31.0, temp2Celsius: nil, temp3Celsius: nil)))
        recs.append(.sleepTemp(timestampMs: bs + 1_800_000, tempCelsius: 35.2))
        recs.append(.tempPeriod(TempSample(timestampMs: be + 3 * 3_600_000, temp1Celsius: 30.2, temp2Celsius: nil, temp3Celsius: nil)))

        let windows = HealthMetricsEngine.computeOvernightHrvSeries(from: recs, bedtimeStartMs: bs, bedtimeEndMs: be)
        XCTAssertEqual(windows.count, 4)
        XCTAssertEqual(windows[0].rmssdMs ?? 0, 60.0, accuracy: 2.0)
        XCTAssertEqual(windows[0].sdnnMs ?? 0, 30.6, accuracy: 2.0)
        XCTAssertNotNil(windows[0].hrBpm)

        let summary = HealthMetricsEngine.summarize(dayKey: "2026-12-07", records: recs, sleepRecords: recs)
        XCTAssertNotNil(summary.hrNadirTimestampMs)
        XCTAssertEqual(summary.skinTempMedianCelsius ?? 0, 35.2, accuracy: 0.01)
    }

    func testDaytimeNapDetectionAndPeriodAggregate() {
        let cal = Calendar.current
        let midnight = RingTimeResolver.date(fromDayKey: "2026-12-07", calendar: cal)!
        let bedStartMs = Int64(midnight.timeIntervalSince1970 * 1000.0)
        let bedEndMs = bedStartMs + 7 * 3_600_000 // 07:00
        let napStartMs = bedStartMs + 14 * 3_600_000 // 14:00 (outside bedtime)

        var recs: [DecodedRingRecord] = [
            .bedtimePeriod(timestampMs: bedEndMs, bedtimeStartMs: bedStartMs, bedtimeEndMs: bedEndMs)
        ]
        // 35-minute nap with 10 sleepAcmPeriod markers
        for i in 0..<10 {
            recs.append(.sleepAcmPeriod(SleepAcmPeriodSample(
                timestampMs: napStartMs + Int64(i) * 4 * 60_000,
                fingerAngleMean: 1, fingerAngleMax: 2, fingerAngleIqr: 0.1,
                madTrimmedMean: 0.01, madMax: 0.02, madIqr: 0.01
            )))
        }
        let naps = HealthMetricsEngine.detectDaytimeNaps(
            from: recs,
            dayKey: "2026-12-07",
            mainBedtimeStartMs: bedStartMs,
            mainBedtimeEndMs: bedEndMs,
            calendar: cal
        )
        XCTAssertEqual(naps.count, 1)
        XCTAssertEqual(naps[0].durationMinutes, 36)

        var d1 = DailyMetricsSummary(dayKey: "2026-12-06")
        d1.totalSleepMinutes = 420
        d1.estimatedSteps = 6000
        d1.lowestSleepingHrBpm = 50
        d1.averageHrvMs = 50
        var d2 = DailyMetricsSummary(dayKey: "2026-12-07")
        d2.totalSleepMinutes = 480
        d2.estimatedSteps = 8000
        d2.lowestSleepingHrBpm = 54
        d2.averageHrvMs = 60
        var outOfRange = DailyMetricsSummary(dayKey: "2026-11-28")
        outOfRange.estimatedSteps = 99_999

        let agg = HealthMetricsEngine.aggregatePeriod(
            summaries: [outOfRange, d1, d2],
            label: "Dec 1–Dec 7",
            startDayKey: "2026-12-01",
            endDayKey: "2026-12-07",
            expectedDaysCount: 7
        )
        XCTAssertEqual(agg.daysWithData, 2)
        XCTAssertEqual(agg.totalSteps, 14_000)
        XCTAssertEqual(agg.averageSteps, 7_000)
        XCTAssertEqual(agg.averageSleepMinutes, 450)
        XCTAssertEqual(agg.averageRestingHrBpm ?? 0, 52.0, accuracy: 0.01)
        XCTAssertEqual(agg.averageHrvMs ?? 0, 55.0, accuracy: 0.01)
    }

    @MainActor
    func testRingStoreSynchronousStartupSnapshot() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freering-snap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("test.sqlite3")

        let todayKey = RingTimeResolver.ouraDayKey(for: Date())
        let db = try SQLiteStore(databaseURL: dbURL)
        let profile = StoredRingProfile(
            peripheralId: UUID().uuidString,
            serialNumber: "SN123456",
            displayName: "Ring Test",
            hardwareType: "Gen 4",
            firmwareVersion: "2.3.1",
            lastSyncUtcMs: Int64(Date().timeIntervalSince1970 * 1000.0)
        )
        try await db.upsertProfile(profile)
        var bio = UserBiometricsProfile()
        bio.ageYears = 29
        try await db.saveBiometricsProfile(bio)
        var summary = DailyMetricsSummary(dayKey: todayKey)
        summary.schemaVersion = DailyMetricsSummary.currentSchemaVersion
        summary.estimatedSteps = 6543
        summary.totalSleepMinutes = 435
        try await db.saveDailySummary(summary, ringId: profile.peripheralId)

        let store = try RingStore(databaseURL: dbURL)
        XCTAssertEqual(store.savedProfiles.count, 1)
        XCTAssertEqual(store.activeProfile?.serialNumber, "SN123456")
        XCTAssertEqual(store.biometricsProfile.ageYears, 29)
        XCTAssertEqual(store.selectedDaySummary?.estimatedSteps, 6543)
        XCTAssertEqual(store.selectedDaySummary?.totalSleepMinutes, 435)
        XCTAssertEqual(store.allCachedSummaries.count, 1)

        // Ensure autoSyncIfNeeded waits cleanly without failing on cold launch
        let didSync = await store.autoSyncIfNeeded(minIntervalSeconds: 15 * 60, isBackground: true)
        XCTAssertFalse(didSync)
        XCTAssertTrue(store.hasLoadedInitialState)
    }
}
