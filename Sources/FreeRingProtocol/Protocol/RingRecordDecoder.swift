import Foundation

/// Pure Swift 1:1 decoder for Oura Ring event envelopes (`0x41..0x8c`), `0xfd` extended headers, and `0x61` debug data.
public enum RingRecordDecoder {

    /// Parses a raw BLE event frame into a `RingEventEnvelope`.
    /// Supports both classic packets (`[tag, payloadLen, ts4_LE, payload...]`) and Gen4 `0xfd` long-event headers.
    public static func parseEnvelope(
        from rawBytes: Data,
        resolver: RingTimeResolver? = nil,
        fallbackUtcMs: Int64? = nil
    ) -> RingEventEnvelope? {
        guard rawBytes.count >= 2 else { return nil }
        let b0 = rawBytes[rawBytes.startIndex]

        if b0 == 0xfd {
            // Extended Gen4 long-event frame: [0xfd, crc8_or_flags, tag, payloadLen+8, ts8_LE (ms), payload...]
            // Extended `0xfd` headers always carry timestamps directly in milliseconds.
            guard rawBytes.count >= 12 else { return nil }
            let tag = rawBytes[rawBytes.startIndex + 2]
            let headerTsMs = RingCommands.readUInt64LE(rawBytes, at: 4)
            let ringMs = Int64(min(headerTsMs, UInt64(Int64.max)))
            let headerDs = UInt32(clamping: ringMs / 100)
            let declaredLen = Int(rawBytes[rawBytes.startIndex + 3])
            let payloadEnd = (declaredLen >= 8 && (4 + declaredLen) <= rawBytes.count) ? (4 + declaredLen) : rawBytes.count
            let payload = Data(rawBytes[(rawBytes.startIndex + 12)..<(rawBytes.startIndex + payloadEnd)])
            return RingEventEnvelope(
                rawTag: tag,
                ringTimeDeciseconds: headerDs,
                ringTimeMs: ringMs,
                isExtendedHeader: true,
                rawBytes: rawBytes,
                payload: payload
            )
        } else {
            // Classic frame: [tag, payloadLen, ts4_LE (deciseconds), payload...]
            // Need at least 6 bytes when timestamp is present; handle short control notifications gracefully.
            guard rawBytes.count >= 6 else { return nil }
            let tag = b0
            let lenByte = Int(rawBytes[rawBytes.startIndex + 1])
            let tsDs = RingCommands.readUInt32LE(rawBytes, at: 2)
            let ringMs = Int64(tsDs) * 100
            let declaredEnd = min(rawBytes.count, 2 + lenByte)
            let payload: Data
            if declaredEnd >= 6 {
                payload = Data(rawBytes[(rawBytes.startIndex + 6)..<(rawBytes.startIndex + declaredEnd)])
            } else {
                payload = Data(rawBytes.dropFirst(6))
            }
            return RingEventEnvelope(
                rawTag: tag,
                ringTimeDeciseconds: tsDs,
                ringTimeMs: ringMs,
                isExtendedHeader: false,
                rawBytes: rawBytes,
                payload: payload
            )
        }
    }

    /// Resolves UTC millisecond timestamp for an envelope and decodes it into structured `DecodedRingRecord` items.
    /// Note that packed packets (like `0x60` IBI or `0x46` temp or `0x8b` SpO2 R/PI) expand into one typed record containing all samples,
    /// or individual timestamped records.
    public static func decode(
        rawBytes: Data,
        resolver: inout RingTimeResolver,
        receiveUtcMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> DecodedRingRecord? {
        guard let env = parseEnvelope(from: rawBytes, resolver: resolver, fallbackUtcMs: receiveUtcMs) else {
            return nil
        }

        // Handle anchors first (`0x41` start / reboot, `0x42` time sync ind)
        if env.rawTag == RingEventType.apiRingStartInd.rawValue {
            resolver.noteRebootDetected()
            let p = env.payload
            let resetType = p.count > 0 ? p[p.startIndex] : 0
            let reason = p.count > 1 ? p[p.startIndex + 1] : 0
            let utcDate = resolver.resolveDate(ringTimeMs: env.ringTimeMs, fallbackUtcMs: receiveUtcMs)
            let tsMs = Int64((utcDate?.timeIntervalSince1970 ?? (Double(receiveUtcMs) / 1000.0)) * 1000.0)
            return .ringStart(timestampMs: tsMs, resetType: resetType, reason: reason)
        }

        if env.rawTag == RingEventType.apiTimeSyncInd.rawValue || env.rawTag == RingEventType.apiTimeSyncIndSkipped.rawValue {
            let p = env.payload
            let skipped = env.rawTag == RingEventType.apiTimeSyncIndSkipped.rawValue
            if p.count >= 8 {
                let utcSeconds = RingCommands.readUInt64LE(p, at: 0)
                let tzHalfHours = p.count >= 9 ? Int8(bitPattern: p[p.startIndex + 8]) : 0
                let utcMs = Int64(utcSeconds) * 1000
                if !skipped && utcMs > 1_514_764_800_000 {
                    resolver.recordAnchor(RingTimeAnchor(
                        ringTimeMs: env.ringTimeMs,
                        utcMs: utcMs,
                        bootEpoch: resolver.currentBootEpoch,
                        lowBatteryReboot: false,
                        source: "event_0x42"
                    ))
                }
                return .timeSync(timestampMs: utcMs, utcSeconds: utcSeconds, tzHalfHours: tzHalfHours, isSkipped: skipped)
            }
        }

        let resolvedDate = resolver.resolveDate(ringTimeMs: env.ringTimeMs, fallbackUtcMs: receiveUtcMs)
        let utcMs = Int64((resolvedDate?.timeIntervalSince1970 ?? (Double(receiveUtcMs) / 1000.0)) * 1000.0)
        return decode(envelope: env, utcMs: utcMs, resolver: resolver)
    }

    public static func decode(
        envelope env: RingEventEnvelope,
        utcMs: Int64,
        resolver: RingTimeResolver? = nil
    ) -> DecodedRingRecord {
        let p = env.payload
        guard let eventType = env.knownType else {
            return .rawEvent(
                tag: env.rawTag,
                name: String(format: "Unknown_0x%02X", env.rawTag),
                timestampMs: utcMs,
                payload: p
            )
        }

        switch eventType {
        case .apiRingStartInd:
            let resetType = p.count > 0 ? p[p.startIndex] : 0
            let reason = p.count > 1 ? p[p.startIndex + 1] : 0
            return .ringStart(timestampMs: utcMs, resetType: resetType, reason: reason)

        case .apiTimeSyncInd, .apiTimeSyncIndSkipped:
            let utcSec = p.count >= 8 ? RingCommands.readUInt64LE(p, at: 0) : 0
            let tzHalf = p.count >= 9 ? Int8(bitPattern: p[p.startIndex + 8]) : 0
            return .timeSync(
                timestampMs: utcSec > 0 ? Int64(utcSec) * 1000 : utcMs,
                utcSeconds: utcSec,
                tzHalfHours: tzHalf,
                isSkipped: eventType == .apiTimeSyncIndSkipped
            )

        case .apiDebugEventInd:
            let text = String(data: p, encoding: .utf8)?
                .trimmingCharacters(in: .controlCharacters) ?? FramingHelpers.spacedHexString(p)
            return .debugEventInd(timestampMs: utcMs, text: text)

        case .apiDebugData:
            return .debugData(decodeDebugData(payload: p, utcMs: utcMs))

        case .apiStateChangeInd:
            let st = p.count > 0 ? p[p.startIndex] : 0
            let sub = p.count > 1 ? p[p.startIndex + 1] : 0
            return .stateChange(timestampMs: utcMs, state: st, substate: sub)

        case .apiWearEvent:
            let raw = p.count > 0 ? p[p.startIndex] : 0
            return .wearEvent(timestampMs: utcMs, state: WearState(firmwareByte: raw), rawState: raw)

        case .apiBleConnectionInd:
            let connected = (p.first ?? 0) != 0
            return .bleConnection(timestampMs: utcMs, connected: connected, peerInfo: p)

        case .apiActivityInfo:
            // MET decoding verified from EventParser::parse_api_activity_info_event:
            // byte < 128 => raw * 0.1 ; byte >= 128 => (raw - 128) * 0.2 + 12.8
            let flags = p.first ?? 0
            var mets: [Float] = []
            for idx in 1..<p.count {
                let b = p[p.startIndex + idx]
                if b < 128 {
                    mets.append(Float(b) * 0.1)
                } else {
                    mets.append(Float(b - 128) * 0.2 + 12.8)
                }
            }
            return .activityInfo(timestampMs: utcMs, flags: flags, metValues: mets)

        case .apiMotionEvent:
            let orientation = p.first ?? 0
            let counts = p.count > 1 ? Array(p.dropFirst()) : []
            return .motionEvent(timestampMs: utcMs, orientation: orientation, motionCounts: counts)

        case .apiMotionPeriod:
            guard p.count >= 2 else {
                return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)
            }
            let hdr = p[p.startIndex]
            let seqType = hdr >> 6
            let finalByteSamples = Int((hdr >> 4) & 0x03)
            let lowNibble = hdr & 0x0f
            var levels: [UInt8] = []
            let byteCount = p.count - 1
            for bi in 0..<byteCount {
                let val = p[p.startIndex + 1 + bi]
                let isLast = (bi == byteCount - 1)
                let countThisByte = (isLast && finalByteSamples > 0) ? finalByteSamples : 4
                for shift in stride(from: 6, through: 0, by: -2).prefix(countThisByte) {
                    levels.append((val >> UInt8(shift)) & 0x03)
                }
            }
            return .motionPeriod(MotionPeriodSample(timestampMs: utcMs, sequenceType: seqType, lowNibble: lowNibble, levels: levels))

        case .apiSleepPeriodInfo, .apiSleepPeriodInfo2:
            guard p.count >= 8 else {
                return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)
            }
            let sIdx = p.startIndex
            let avgHr = Float(p[sIdx]) * 0.5
            let hrTrend = Float(Int8(bitPattern: p[sIdx + 1])) / 16.0
            let mzOrLowest = Float(p[sIdx + 2]) / 16.0
            let breathRate = Float(p[sIdx + 3]) / 16.0
            let rmssd = Float(p[sIdx + 4]) / 8.0
            let motion = Int(p[sIdx + 6])
            let stateCode = p[sIdx + 7]
            let cv: Float = p.count >= 10 ? Float(RingCommands.readUInt16LE(p, at: 8)) / 65536.0 : 0
            return .sleepPeriodInfo(SleepPeriodSample(
                timestampMs: utcMs,
                averageHrBpm: avgHr,
                lowestHrBpm: avgHr + hrTrend,
                rmssdMs: rmssd,
                breathRateRpm: breathRate > 0 ? breathRate : mzOrLowest,
                motionCount: motion,
                sleepStateCode: stateCode,
                cv: cv
            ))

        case .apiSleepAcmPeriod:
            guard p.count >= 12 else {
                return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)
            }
            let s = p.startIndex
            let angleMean = Float(p[s + 1]) + Float(p[s]) / 255.0
            let angleMax = Float(p[s + 3]) + Float(p[s + 2]) / 255.0
            let angleIqr = Float(p[s + 5]) + Float(p[s + 4]) / 255.0
            let madMean = Float(p[s + 7] >> 4) + Float(((Int(p[s + 7]) & 0x0f) << 8) | Int(p[s + 6])) / 4095.0
            let madMax = Float(p[s + 9] >> 4) + Float(((Int(p[s + 9]) & 0x0f) << 8) | Int(p[s + 8])) / 4095.0
            let madIqr = Float(p[s + 11] >> 4) + Float(((Int(p[s + 11]) & 0x0f) << 8) | Int(p[s + 10])) / 4095.0
            return .sleepAcmPeriod(SleepAcmPeriodSample(
                timestampMs: utcMs,
                fingerAngleMean: angleMean,
                fingerAngleMax: angleMax,
                fingerAngleIqr: angleIqr,
                madTrimmedMean: madMean,
                madMax: madMax,
                madIqr: madIqr
            ))

        case .apiSleepPhaseDetails, .apiSleepPhaseData, .apiSleepPhaseInfo:
            var stages: [UInt8] = []
            let startOffset = eventType == .apiSleepPhaseInfo ? 0 : 1
            for idx in startOffset..<p.count {
                let b = p[p.startIndex + idx]
                stages.append((b >> 6) & 0x03)
                stages.append((b >> 4) & 0x03)
                stages.append((b >> 2) & 0x03)
                stages.append(b & 0x03)
            }
            return .sleepPhase(timestampMs: utcMs, isDetails: eventType == .apiSleepPhaseDetails, stages: stages)

        case .apiSleepSummary1, .apiSleepSummary2, .apiSleepSummary3, .apiSleepSummary4:
            return decodeSleepSummary(tag: env.rawTag, payload: p, utcMs: utcMs)

        case .apiBedtimePeriod:
            guard p.count >= 8 else {
                return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)
            }
            let startDs = RingCommands.readUInt32LE(p, at: 0)
            let endDs = RingCommands.readUInt32LE(p, at: 4)
            let startMs: Int64
            let endMs: Int64
            if let resolver, let dStart = resolver.resolveDate(deciseconds: startDs), let dEnd = resolver.resolveDate(deciseconds: endDs) {
                startMs = Int64(dStart.timeIntervalSince1970 * 1000)
                endMs = Int64(dEnd.timeIntervalSince1970 * 1000)
            } else {
                startMs = Int64(startDs) * 100
                endMs = Int64(endDs) * 100
            }
            return .bedtimePeriod(timestampMs: utcMs, bedtimeStartMs: startMs, bedtimeEndMs: endMs)

        case .apiIbiAndAmplitudeEvent, .apiGreenIbiAndAmpEvent, .apiSpo2IbiAndAmplitudeEvent:
            // Note: unpacks up to 6 beats; here return primary beat in single record and expose helper `decodeIbiBurst` for all 6 beats
            let burst = decodeIbiBurst(payload: p, utcMs: utcMs, validity: eventType == .apiGreenIbiAndAmpEvent ? 1 : 1)
            if let first = burst.first {
                return .ibiAndAmplitude(first, isGreen: eventType == .apiGreenIbiAndAmpEvent)
            }
            return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)

        case .apiIbiEvent:
            let ibiMs = p.count >= 2 ? Int(RingCommands.readUInt16LE(p, at: 0)) : 0
            let amp = p.count >= 4 ? Int(RingCommands.readUInt16LE(p, at: 2)) : 0
            return .ibiAndAmplitude(IbiAmplitudeSample(timestampMs: utcMs, ibiMs: ibiMs, amplitude: amp, validity: 1), isGreen: false)

        case .apiGreenIbiQualityEvent:
            return .greenIbiQuality(timestampMs: utcMs, values: Array(p))

        case .apiSleepTempEvent:
            // UInt16LE / 100.0 per 30s backwards from event utcMs (take latest value at offset len-2)
            guard p.count >= 2 else {
                return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)
            }
            let raw = RingCommands.readUInt16LE(p, at: p.count - 2)
            return .sleepTemp(timestampMs: utcMs, tempCelsius: Double(raw) / 100.0)

        case .apiTempEvent, .apiTempPeriod:
            guard p.count >= 2 else {
                return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)
            }
            let t1 = Double(Int16(bitPattern: RingCommands.readUInt16LE(p, at: 0))) / 100.0
            let t2 = p.count >= 4 ? Double(Int16(bitPattern: RingCommands.readUInt16LE(p, at: 2))) / 100.0 : nil
            let t3 = p.count >= 6 ? Double(Int16(bitPattern: RingCommands.readUInt16LE(p, at: 4))) / 100.0 : nil
            return .tempPeriod(TempSample(timestampMs: utcMs, temp1Celsius: t1, temp2Celsius: t2, temp3Celsius: t3))

        case .apiHrvEvent:
            guard p.count >= 2 else {
                return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)
            }
            let hr = Int(p[p.startIndex])
            let rmssd = Int(p[p.startIndex + 1])
            return .hrvEvent(HrvSample(timestampMs: utcMs, averageHrBpm: hr, rmssdMs: rmssd))

        case .apiSpo2Event, .apiSpo2SmoothedEvent:
            guard p.count >= 2 else {
                return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)
            }
            let hdr = p[p.startIndex]
            let beatIdx = Int((UInt16(hdr) << 3) & 0x0780)
            let spo2Val = Int(p[p.startIndex + 1])
            return .spo2Event(Spo2Sample(timestampMs: utcMs, spo2Percent: spo2Val, durationSeconds: p.count - 1, beatIndex: beatIdx))

        case .apiSpo2DcEvent:
            return .spo2DcEvent(timestampMs: utcMs, rawPayload: p)

        case .apiSpo2RPiEvent:
            let samples = decodeSpo2RPiBurst(payload: p, utcMs: utcMs)
            return .spo2RPiEvent(samples)

        case .apiAmbientEvent:
            return .ambientEvent(timestampMs: utcMs, rawPayload: p)

        case .apiAohrEvent:
            let samples = decodeAohrBurst(payload: p, utcMs: utcMs)
            return .aohrEvent(samples)

        case .apiFeatureSession:
            guard p.count >= 2 else {
                return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)
            }
            let capId = p[p.startIndex]
            let status = p[p.startIndex + 1]
            let rest = Data(p.dropFirst(2))
            return .featureSession(FeatureSessionEventRecord(
                timestampMs: utcMs,
                capabilityId: capId,
                capability: FeatureCapabilityId(rawValue: capId),
                statusCode: status,
                payload: rest
            ))

        case .apiRealStepEventFeatureOne:
            return .realStepsFeature1(timestampMs: utcMs, bytes14: p)

        case .apiRealStepEventFeatureTwo:
            return .realStepsFeature2(timestampMs: utcMs, bytes14: p)

        case .apiTagEvent:
            let code = p.count >= 4 ? RingCommands.readUInt32LE(p, at: 0) : 0
            let noteData = p.count > 4 ? p.dropFirst(4) : Data()
            let note = String(data: noteData, encoding: .utf8)?
                .trimmingCharacters(in: .controlCharacters) ?? ""
            return .tagEvent(timestampMs: utcMs, tagCode: code, note: note)

        case .apiAlertEvent:
            return .alertEvent(timestampMs: utcMs, alertType: p.first ?? 0, payload: Data(p.dropFirst()))

        case .apiOnDemandMeas:
            let bpm = p.first.map(Int.init) ?? 0
            let qual = p.count > 1 ? p[p.startIndex + 1] : 0
            return .onDemandMeas(timestampMs: utcMs, bpm: bpm, quality: qual, payload: p)

        default:
            return .rawEvent(tag: env.rawTag, name: eventType.displayName, timestampMs: utcMs, payload: p)
        }
    }

    // MARK: - Burst & Multi-Sample Unpackers

    /// Unpacks all 6 IBI/amplitude pairs from a 14-byte `0x60`/`0x71` payload.
    public static func decodeIbiBurst(payload p: Data, utcMs: Int64, validity: Int = 1) -> [IbiAmplitudeSample] {
        guard p.count >= 14 else { return [] }
        let s = p.startIndex
        let shiftNibble = Int(p[s + 13] & 0x0f)
        let ampShift = (shiftNibble == 7) ? 0 : (shiftNibble + 1)

        var ibis = [Int](repeating: 0, count: 6)
        var amps = [Int](repeating: 0, count: 6)
        for i in 0..<6 {
            let bLo = Int(p[s + i])
            let bHi = Int(p[s + 6 + i])
            ibis[i] = (bLo << 3) | (bHi & 0x01)
            amps[i] = (bHi >> 1) << ampShift
        }
        let b12 = Int(p[s + 12])
        let b13 = Int(p[s + 13])
        ibis[0] |= (b12 >> 5) & 0x06
        ibis[1] |= (b12 >> 3) & 0x06
        ibis[2] |= (b12 >> 1) & 0x06
        ibis[3] |= (b12 << 1) & 0x06
        ibis[4] |= (b13 >> 5) & 0x06
        ibis[5] |= (b13 >> 3) & 0x06

        // Timestamps step backwards from `utcMs` by each beat's IBI
        var out = [IbiAmplitudeSample]()
        out.reserveCapacity(6)
        var cursorTs = utcMs
        var revTimestamps = [Int64](repeating: utcMs, count: 6)
        for i in stride(from: 5, through: 0, by: -1) {
            cursorTs -= Int64(ibis[i])
            revTimestamps[i] = cursorTs
        }
        for i in 0..<6 {
            let ibi = ibis[i]
            if ibi > 200 && ibi < 2500 {
                out.append(IbiAmplitudeSample(timestampMs: revTimestamps[i], ibiMs: ibi, amplitude: amps[i], validity: validity))
            }
        }
        return out
    }

    /// Unpacks all 30s skin temperature samples from `0x75` (`API_SLEEP_TEMP_EVENT`).
    public static func decodeSleepTempBurst(payload p: Data, utcMs: Int64) -> [(timestampMs: Int64, celsius: Double)] {
        guard p.count >= 2, p.count % 2 == 0 else { return [] }
        let n = p.count / 2
        var out: [(Int64, Double)] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let sampleTs = utcMs - Int64(n - 1 - i) * 30_000
            let raw = RingCommands.readUInt16LE(p, at: i * 2)
            out.append((sampleTs, Double(raw) / 100.0))
        }
        return out
    }

    /// Unpacks all 5-minute HRV samples (`hr`, `rmssd`) from `0x5d`.
    public static func decodeHrvBurst(payload p: Data, utcMs: Int64) -> [HrvSample] {
        guard p.count >= 2, p.count % 2 == 0 else { return [] }
        let n = p.count / 2
        var out: [HrvSample] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let sampleTs = utcMs - Int64(n - 1 - i) * 300_000
            let hr = Int(p[p.startIndex + i * 2])
            let rmssd = Int(p[p.startIndex + i * 2 + 1])
            out.append(HrvSample(timestampMs: sampleTs, averageHrBpm: hr, rmssdMs: rmssd))
        }
        return out
    }

    /// Unpacks `0x8b` (`API_SPO2_R_PI_EVENT`) R ratio + Perfusion Index burst at 1 Hz.
    public static func decodeSpo2RPiBurst(payload p: Data, utcMs: Int64) -> [Spo2RPiSample] {
        guard p.count >= 4, (p.count - 1) % 3 == 0 else { return [] }
        let n = (p.count - 1) / 3
        let s = p.startIndex
        var out: [Spo2RPiSample] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let off = s + 1 + i * 3
            let hi = UInt16(p[off])
            let lo = UInt16(p[off + 1])
            let rRaw = lo | (hi << 8)
            let piRaw = p[off + 2]
            let r = Float(rRaw) / 16384.0
            let pi = (Float(piRaw) / 255.0) * 0.05
            let ts = utcMs - Int64(n - 1 - i) * 1000
            out.append(Spo2RPiSample(timestampMs: ts, ratioR: r, perfusionIndex: pi))
        }
        return out
    }

    /// Unpacks `0x86` (`API_AOHR_EVENT`) Always-On HR burst (`1920 ms` step).
    public static func decodeAohrBurst(payload p: Data, utcMs: Int64) -> [AohrSample] {
        guard p.count >= 5 else { return [] }
        let s = p.startIndex
        let flags = p[s]
        guard (flags & 0x10) == 0 else { return [] }
        let modeFlag = flags & 0x01
        let channel = (flags >> 1) & 0x03
        guard channel != 3 else { return [] }
        let count = Int(p[s + 2])
        guard (1...5).contains(count), p.count == 3 + 2 * count else { return [] }
        var out: [AohrSample] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let off = s + 3 + i * 2
            let ts = utcMs - Int64(count - 1 - i) * 1920
            out.append(AohrSample(timestampMs: ts, modeFlag: modeFlag, channel: channel, byte0: p[off], byte1: p[off + 1]))
        }
        return out
    }

    /// Combines consecutive `0x7a` (`RealStepFeature1`, 14B) + `0x7b` (`RealStepFeature2`, 14B) packets
    /// into a 27-column quantized kinematic feature vector.
    public static func combineRealSteps(f1: Data, f2: Data, timestampMs: Int64) -> RealStepsRawFeatures? {
        guard f1.count == 14, f2.count == 14 else { return nil }
        let s1 = f1.startIndex
        let s2 = f2.startIndex

        // Set 1 (cols 3..10 in model)
        let s1TotalAmp     = (Int(f1[s1 + 0]) << 1) | Int(f1[s1 + 3] >> 7)
        let s1StrideFreq   = (Int(f1[s1 + 1]) << 1) | Int(f2[s2 + 13] >> 7)
        let s1StrideAmp    = (Int(f1[s1 + 2]) << 1) | Int((f2[s2 + 13] >> 6) & 0x01)
        let s1NonLocFreq   = Int(f1[s1 + 3] & 0x7f)
        let s1NonLocAmp    = Int(f1[s1 + 4])
        let s1GaitAmp      = Int(f1[s1 + 5])
        let s1FreqHigh     = Int(f1[s1 + 6])
        let s1FreqMid      = Int(f1[s1 + 7])

        // Set 2 (cols 11..18 in model)
        let s2TotalAmp     = (Int(f1[s1 + 8]) << 1) | Int(f1[s1 + 11] >> 7)
        let s2StrideFreq   = (Int(f1[s1 + 9]) << 1) | Int((f2[s2 + 13] >> 5) & 0x01)
        let s2StrideAmp    = (Int(f1[s1 + 10]) << 1) | Int((f2[s2 + 13] >> 4) & 0x01)
        let s2NonLocFreq   = Int(f1[s1 + 11] & 0x7f)
        let s2NonLocAmp    = Int(f1[s1 + 12])
        let s2GaitAmp      = Int(f1[s1 + 13])
        let s2FreqHigh     = Int(f2[s2 + 0])
        let s2FreqMid      = Int(f2[s2 + 1])

        // Set 3 (cols 19..26 in model)
        let s3TotalAmp     = (Int(f2[s2 + 2]) << 1) | Int(f2[s2 + 5] >> 7)
        let s3StrideFreq   = (Int(f2[s2 + 3]) << 1) | Int((f2[s2 + 13] >> 3) & 0x01)
        let s3StrideAmp    = (Int(f2[s2 + 4]) << 1) | Int((f2[s2 + 13] >> 2) & 0x01)
        let s3NonLocFreq   = Int(f2[s2 + 5] & 0x7f)
        let s3NonLocAmp    = Int(f2[s2 + 6])
        let s3GaitAmp      = Int(f2[s2 + 7])
        let s3FreqHigh     = Int(f2[s2 + 8])
        let s3FreqMid      = Int(f2[s2 + 9])

        // Accel summary stats (cols 0..2 in model)
        let sumAccelMgStd  = (Int(f2[s2 + 10]) << 2) | Int(f2[s2 + 13] & 0x03)
        let yAccelStdRatio = Int(f2[s2 + 11])
        let zAccelStdRatio = Int(f2[s2 + 12])

        let cols: [Float] = [
            Float(sumAccelMgStd), Float(yAccelStdRatio), Float(zAccelStdRatio),
            Float(s1TotalAmp), Float(s1StrideFreq), Float(s1StrideAmp), Float(s1NonLocFreq),
            Float(s1NonLocAmp), Float(s1GaitAmp), Float(s1FreqHigh), Float(s1FreqMid),
            Float(s2TotalAmp), Float(s2StrideFreq), Float(s2StrideAmp), Float(s2NonLocFreq),
            Float(s2NonLocAmp), Float(s2GaitAmp), Float(s2FreqHigh), Float(s2FreqMid),
            Float(s3TotalAmp), Float(s3StrideFreq), Float(s3StrideAmp), Float(s3NonLocFreq),
            Float(s3NonLocAmp), Float(s3GaitAmp), Float(s3FreqHigh), Float(s3FreqMid),
        ]
        return RealStepsRawFeatures(timestampMs: timestampMs, quantizedFeatures27: cols)
    }

    // MARK: - Sleep Summary & Debug Data

    private static func decodeSleepSummary(tag: UInt8, payload p: Data, utcMs: Int64) -> DecodedRingRecord {
        let s = p.startIndex
        switch tag {
        case RingEventType.apiSleepSummary1.rawValue where p.count >= 8:
            let deep = Int(p[s]) * 5
            let light = Int(p[s + 1]) * 5
            let rem = Int(p[s + 2]) * 5
            let awake = Int(p[s + 3]) * 5
            let total = deep + light + rem
            let avgHr = p.count > 4 ? Int(p[s + 4]) : 0
            let lowHr = p.count > 5 ? Int(p[s + 5]) : 0
            let hrv = p.count > 6 ? Int(p[s + 6]) : 0
            return .sleepSummary(
                timestampMs: utcMs, tag: tag,
                totalSleepMinutes: total, remMinutes: rem, deepMinutes: deep, lightMinutes: light, awakeMinutes: awake,
                avgHr: avgHr, lowestHr: lowHr, avgHrv: hrv
            )
        default:
            return .sleepSummary(
                timestampMs: utcMs, tag: tag,
                totalSleepMinutes: p.count > 0 ? Int(p[s]) * 5 : 0,
                remMinutes: 0, deepMinutes: 0, lightMinutes: 0, awakeMinutes: 0,
                avgHr: p.count > 1 ? Int(p[s + 1]) : 0,
                lowestHr: p.count > 2 ? Int(p[s + 2]) : 0,
                avgHrv: p.count > 3 ? Int(p[s + 3]) : 0
            )
        }
    }

    private static func decodeDebugData(payload p: Data, utcMs: Int64) -> DebugDataRecord {
        let subtype = p.first ?? 0xff
        let body = Data(p.dropFirst())
        let s = body.startIndex

        let (kind, summary): (DebugDataKind, String) = {
            switch subtype {
            case 0x00:
                let pct = body.count > 0 ? Int(body[s]) : 0
                let mv = body.count >= 3 ? RingCommands.readUInt16LE(body, at: 1) : 0
                return (.batteryLevelChanged, "Battery \(pct)% (\(mv) mV)")
            case 0x01:
                return (.hrSettingsData, "HR Settings (\(body.count)B)")
            case 0x02:
                return (.sleepStatistics, "Sleep Stats (\(body.count)B)")
            case 0x03:
                return (.flashUsageStatistics, "Flash Stats (\(body.count)B)")
            case 0x04:
                return (.periodInfoStatistics, "Period Info Stats (\(body.count)B)")
            case 0x05:
                return (.bleUsageStatistics, "BLE Usage (\(body.count)B)")
            case 0x06:
                let mode = body.first.map { "mode=\($0)" } ?? ""
                return (.bleModeSwitch, "BLE Mode Switch \(mode)")
            case 0x07:
                return (.securityFailure, "Security Failure (\(FramingHelpers.hexString(body)))")
            case 0x08:
                return (.backgroundDfuState, "DFU State (\(FramingHelpers.hexString(body)))")
            case 0x09:
                let sec = body.count >= 4 ? RingCommands.readUInt32LE(body, at: 0) : 0
                return (.chargingTime, "Charging Time \(sec)s")
            case 0x0b:
                return (.fuelGaugeStatistics, "Fuel Gauge Stats (\(body.count)B)")
            case 0x0c:
                return (.fingerDetection, "Finger Detect (\(FramingHelpers.hexString(body)))")
            case 0x0d:
                return (.bleModuleError, "BLE Error (\(FramingHelpers.hexString(body)))")
            case 0x0e:
                return (.blePairingCompleted, "BLE Pairing Completed")
            case 0x0f:
                return (.bondInformationRemoved, "Bond Removed")
            case 0x10:
                return (.eventSyncStatistics, "Sync Stats (\(body.count)B)")
            case 0x12, 0x13:
                return (.crashDump, "Crash Dump (\(body.count)B)")
            case 0x14:
                return (.ringHwInformation, "HW Info (\(FramingHelpers.hexString(body)))")
            case 0x15:
                return (.chargingEndedStatistics, "Charging Ended (\(body.count)B)")
            case 0x17:
                return (.afeSettingsData, "AFE Settings (\(body.count)B)")
            case 0x18:
                return (.failureNotification, "Failure Notice (\(FramingHelpers.hexString(body)))")
            case 0x1a:
                return (.pinch, "Pinch / Gesture (\(FramingHelpers.hexString(body)))")
            case 0x22:
                return (.ppgSignalQualityStats, "PPG SQ Stats (\(body.count)B)")
            case 0x23:
                return (.chargerInformation, "Charger Info (\(body.count)B)")
            case 0x24:
                let mv = body.count >= 2 ? RingCommands.readUInt16LE(body, at: 0) : 0
                return (.rawRingBatteryVoltage, "Raw Voltage \(mv) mV")
            case 0x25:
                return (.dataReliabilityIndex, "Data Reliability (\(FramingHelpers.hexString(body)))")
            case 0x27:
                return (.lowBatteryNotificationTrigger, "Low Battery Trigger")
            default:
                return (.unknown, String(format: "Subtype 0x%02X (%dB)", subtype, body.count))
            }
        }()

        return DebugDataRecord(timestampMs: utcMs, subtype: subtype, kind: kind, summary: summary, rawPayload: body)
    }

    /// Unpacks daytime green PPG beats from `0x80` (`API_GREEN_IBI_QUALITY_EVENT`):
    /// each 2-byte pair encodes `ibiMs = (b0 << 3) | (b1 & 0x07)`, `validity = (b1 >> 3) & 0x03`, `quality = b1 >> 5`.
    public static func decodeGreenIbiQualityBurst(payload p: Data, utcMs: Int64) -> [IbiAmplitudeSample] {
        guard p.count >= 2 else { return [] }
        let pairCount = p.count / 2
        let s = p.startIndex
        var ibis: [Int] = []
        var vals: [Int] = []
        var quals: [Int] = []
        ibis.reserveCapacity(pairCount)
        vals.reserveCapacity(pairCount)
        quals.reserveCapacity(pairCount)

        for i in 0..<pairCount {
            let b0 = Int(p[s + i * 2])
            let b1 = Int(p[s + i * 2 + 1])
            let ibi = (b0 << 3) | (b1 & 0x07)
            let validity = (b1 >> 3) & 0x03
            let quality = b1 >> 5
            ibis.append(ibi)
            vals.append(validity)
            quals.append(quality)
        }

        var timestamps = [Int64](repeating: utcMs, count: pairCount)
        var cursorTs = utcMs
        for i in stride(from: pairCount - 1, through: 0, by: -1) {
            timestamps[i] = cursorTs
            if ibis[i] > 200 && ibis[i] < 2500 {
                cursorTs -= Int64(ibis[i])
            }
        }

        var out: [IbiAmplitudeSample] = []
        out.reserveCapacity(pairCount)
        for i in 0..<pairCount where ibis[i] >= 300 && ibis[i] <= 2000 {
            out.append(IbiAmplitudeSample(
                timestampMs: timestamps[i],
                ibiMs: ibis[i],
                amplitude: quals[i],
                validity: vals[i]
            ))
        }
        return out
    }

    /// Expands persisted or streamed `(rawBytes, timestampMs, record)` items into full sample streams:
    /// unpacks all 6 beats per `0x60`/`0x71`/`0x6e` IBI packet, daytime beats per `0x80` GreenIbiQuality packet,
    /// all 30s samples per `0x75` SleepTemp packet, and re-decodes tags updated after earlier schema versions.
    public static func expandRecords(
        _ rows: [(rawBytes: Data, timestampMs: Int64, record: DecodedRingRecord)]
    ) -> [DecodedRingRecord] {
        var expanded: [DecodedRingRecord] = []
        expanded.reserveCapacity(rows.count * 2)
        for row in rows {
            guard let env = parseEnvelope(from: row.rawBytes) else {
                expanded.append(row.record)
                continue
            }
            let tsMs = row.timestampMs
            switch env.knownType {
            case .apiIbiAndAmplitudeEvent, .apiGreenIbiAndAmpEvent, .apiSpo2IbiAndAmplitudeEvent:
                let isGreen = env.knownType == .apiGreenIbiAndAmpEvent
                let burst = decodeIbiBurst(payload: env.payload, utcMs: 0, validity: 1)
                if burst.isEmpty {
                    expanded.append(row.record)
                } else {
                    // `decode` stores `burst.first.timestampMs` as `row.timestampMs`; shift all beats relative to `burst[0]`.
                    let shift = tsMs - burst[0].timestampMs
                    for s in burst {
                        let shifted = IbiAmplitudeSample(
                            timestampMs: s.timestampMs + shift,
                            ibiMs: s.ibiMs,
                            amplitude: s.amplitude,
                            validity: s.validity
                        )
                        expanded.append(.ibiAndAmplitude(shifted, isGreen: isGreen))
                    }
                }
            case .apiGreenIbiQualityEvent:
                expanded.append(decode(envelope: env, utcMs: tsMs))
                let beats = decodeGreenIbiQualityBurst(payload: env.payload, utcMs: tsMs)
                for s in beats {
                    expanded.append(.ibiAndAmplitude(s, isGreen: true))
                }
            case .apiSleepTempEvent:
                // `decode` stores the final sample's timestamp as `row.timestampMs`.
                let samples = decodeSleepTempBurst(payload: env.payload, utcMs: tsMs)
                if samples.isEmpty {
                    expanded.append(row.record)
                } else {
                    for s in samples {
                        expanded.append(.sleepTemp(timestampMs: s.timestampMs, tempCelsius: s.celsius))
                    }
                }
            case .apiRealStepEventFeatureOne, .apiRealStepEventFeatureTwo,
                 .apiWearEvent,
                 .apiAmbientEvent, .apiScanStart,
                 .apiScanEnd, .apiTagEvent, .apiSelftestDataEvent,
                 .apiCvaRawPpgData, .apiTimeSyncIndSkipped:
                expanded.append(decode(envelope: env, utcMs: tsMs))
            default:
                expanded.append(row.record)
            }
        }
        return expanded
    }
}
