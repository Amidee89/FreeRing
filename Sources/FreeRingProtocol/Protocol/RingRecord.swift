import Foundation

public struct RingEventEnvelope: Equatable, Codable, Sendable {
    public let rawTag: UInt8
    public let knownType: RingEventType?
    public let ringTimeDeciseconds: UInt32
    public let ringTimeMs: Int64
    public let isExtendedHeader: Bool
    public let rawBytes: Data
    public let payload: Data

    public init(
        rawTag: UInt8,
        ringTimeDeciseconds: UInt32,
        ringTimeMs: Int64,
        isExtendedHeader: Bool,
        rawBytes: Data,
        payload: Data
    ) {
        self.rawTag = rawTag
        self.knownType = RingEventType(rawValue: rawTag)
        self.ringTimeDeciseconds = ringTimeDeciseconds
        self.ringTimeMs = ringTimeMs
        self.isExtendedHeader = isExtendedHeader
        self.rawBytes = rawBytes
        self.payload = payload
    }
}

public enum SleepStageCategory: Int, Codable, CaseIterable, Sendable {
    case awake = 0
    case light = 1
    case deep = 2
    case rem = 3

    public var displayName: String {
        switch self {
        case .awake: return "Awake"
        case .light: return "Light"
        case .deep: return "Deep"
        case .rem: return "REM"
        }
    }

    public init(ringCode: UInt8) {
        switch ringCode {
        case 0: self = .deep
        case 1: self = .light
        case 2: self = .rem
        default: self = .awake
        }
    }
}

public struct SleepPeriodSample: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let averageHrBpm: Float
    public let lowestHrBpm: Float
    public let rmssdMs: Float
    public let breathRateRpm: Float
    public let motionCount: Int
    public let sleepStateCode: UInt8
    public let cv: Float

    public init(
        timestampMs: Int64,
        averageHrBpm: Float,
        lowestHrBpm: Float,
        rmssdMs: Float,
        breathRateRpm: Float,
        motionCount: Int,
        sleepStateCode: UInt8,
        cv: Float
    ) {
        self.timestampMs = timestampMs
        self.averageHrBpm = averageHrBpm
        self.lowestHrBpm = lowestHrBpm
        self.rmssdMs = rmssdMs
        self.breathRateRpm = breathRateRpm
        self.motionCount = motionCount
        self.sleepStateCode = sleepStateCode
        self.cv = cv
    }
}

public struct SleepAcmPeriodSample: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let fingerAngleMean: Float
    public let fingerAngleMax: Float
    public let fingerAngleIqr: Float
    public let madTrimmedMean: Float
    public let madMax: Float
    public let madIqr: Float

    public init(
        timestampMs: Int64,
        fingerAngleMean: Float,
        fingerAngleMax: Float,
        fingerAngleIqr: Float,
        madTrimmedMean: Float,
        madMax: Float,
        madIqr: Float
    ) {
        self.timestampMs = timestampMs
        self.fingerAngleMean = fingerAngleMean
        self.fingerAngleMax = fingerAngleMax
        self.fingerAngleIqr = fingerAngleIqr
        self.madTrimmedMean = madTrimmedMean
        self.madMax = madMax
        self.madIqr = madIqr
    }
}

public struct MotionPeriodSample: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let sequenceType: UInt8
    public let lowNibble: UInt8
    public let levels: [UInt8]

    public init(timestampMs: Int64, sequenceType: UInt8, lowNibble: UInt8, levels: [UInt8]) {
        self.timestampMs = timestampMs
        self.sequenceType = sequenceType
        self.lowNibble = lowNibble
        self.levels = levels
    }
}

public struct RealStepsRawFeatures: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    /// 27 raw quantized motion/gait columns unpacked from `0x7a`/`0x7b` step feature packets:
    /// `[sum_accel_mg_std, y_accel_std_ratio, z_accel_std_ratio, set1(8), set2(8), set3(8)]`
    public let quantizedFeatures27: [Float]

    public init(timestampMs: Int64, quantizedFeatures27: [Float]) {
        self.timestampMs = timestampMs
        self.quantizedFeatures27 = quantizedFeatures27
    }
}

public struct IbiAmplitudeSample: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let ibiMs: Int
    public let amplitude: Int
    public let validity: Int

    public init(timestampMs: Int64, ibiMs: Int, amplitude: Int, validity: Int) {
        self.timestampMs = timestampMs
        self.ibiMs = ibiMs
        self.amplitude = amplitude
        self.validity = validity
    }
}

public struct TempSample: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let temp1Celsius: Double
    public let temp2Celsius: Double?
    public let temp3Celsius: Double?

    public init(timestampMs: Int64, temp1Celsius: Double, temp2Celsius: Double? = nil, temp3Celsius: Double? = nil) {
        self.timestampMs = timestampMs
        self.temp1Celsius = temp1Celsius
        self.temp2Celsius = temp2Celsius
        self.temp3Celsius = temp3Celsius
    }
}

public struct HrvSample: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let averageHrBpm: Int
    public let rmssdMs: Int

    public init(timestampMs: Int64, averageHrBpm: Int, rmssdMs: Int) {
        self.timestampMs = timestampMs
        self.averageHrBpm = averageHrBpm
        self.rmssdMs = rmssdMs
    }
}

public struct Spo2Sample: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let spo2Percent: Int
    public let durationSeconds: Int?
    public let beatIndex: Int?

    public init(timestampMs: Int64, spo2Percent: Int, durationSeconds: Int? = nil, beatIndex: Int? = nil) {
        self.timestampMs = timestampMs
        self.spo2Percent = spo2Percent
        self.durationSeconds = durationSeconds
        self.beatIndex = beatIndex
    }
}

public struct Spo2RPiSample: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let ratioR: Float
    public let perfusionIndex: Float

    public init(timestampMs: Int64, ratioR: Float, perfusionIndex: Float) {
        self.timestampMs = timestampMs
        self.ratioR = ratioR
        self.perfusionIndex = perfusionIndex
    }
}

public struct AohrSample: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let modeFlag: UInt8
    public let channel: UInt8
    public let byte0: UInt8
    public let byte1: UInt8

    public init(timestampMs: Int64, modeFlag: UInt8, channel: UInt8, byte0: UInt8, byte1: UInt8) {
        self.timestampMs = timestampMs
        self.modeFlag = modeFlag
        self.channel = channel
        self.byte0 = byte0
        self.byte1 = byte1
    }
}

public struct FeatureSessionEventRecord: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let capabilityId: UInt8
    public let capability: FeatureCapabilityId?
    public let statusCode: UInt8
    public let payload: Data

    public init(timestampMs: Int64, capabilityId: UInt8, capability: FeatureCapabilityId?, statusCode: UInt8, payload: Data) {
        self.timestampMs = timestampMs
        self.capabilityId = capabilityId
        self.capability = capability
        self.statusCode = statusCode
        self.payload = payload
    }
}

public enum DebugDataKind: String, Codable, Sendable {
    case batteryLevelChanged
    case hrSettingsData
    case sleepStatistics
    case flashUsageStatistics
    case periodInfoStatistics
    case bleUsageStatistics
    case bleModeSwitch
    case securityFailure
    case backgroundDfuState
    case chargingTime
    case rawDataDump
    case fuelGaugeStatistics
    case fingerDetection
    case bleModuleError
    case blePairingCompleted
    case bondInformationRemoved
    case eventSyncStatistics
    case crashDump
    case ringHwInformation
    case chargingEndedStatistics
    case afeSettingsData
    case failureNotification
    case pinch
    case ppgSignalQualityStats
    case rawRingBatteryVoltage
    case dataReliabilityIndex
    case lowBatteryNotificationTrigger
    case chargerInformation
    case unknown
}

public struct DebugDataRecord: Equatable, Codable, Sendable {
    public let timestampMs: Int64
    public let subtype: UInt8
    public let kind: DebugDataKind
    public let summary: String
    public let rawPayload: Data

    public init(timestampMs: Int64, subtype: UInt8, kind: DebugDataKind, summary: String, rawPayload: Data) {
        self.timestampMs = timestampMs
        self.subtype = subtype
        self.kind = kind
        self.summary = summary
        self.rawPayload = rawPayload
    }
}

public enum DecodedRingRecord: Equatable, Codable, Sendable {
    case ringStart(timestampMs: Int64, resetType: UInt8, reason: UInt8)
    case timeSync(timestampMs: Int64, utcSeconds: UInt64, tzHalfHours: Int8, isSkipped: Bool)
    case debugEventInd(timestampMs: Int64, text: String)
    case debugData(DebugDataRecord)
    case stateChange(timestampMs: Int64, state: UInt8, substate: UInt8)
    case wearEvent(timestampMs: Int64, state: WearState, rawState: UInt8)
    case bleConnection(timestampMs: Int64, connected: Bool, peerInfo: Data)
    case activityInfo(timestampMs: Int64, flags: UInt8, metValues: [Float])
    case motionEvent(timestampMs: Int64, orientation: UInt8, motionCounts: [UInt8])
    case motionPeriod(MotionPeriodSample)
    case sleepPeriodInfo(SleepPeriodSample)
    case sleepAcmPeriod(SleepAcmPeriodSample)
    case sleepPhase(timestampMs: Int64, isDetails: Bool, stages: [UInt8])
    case sleepSummary(timestampMs: Int64, tag: UInt8, totalSleepMinutes: Int, remMinutes: Int, deepMinutes: Int, lightMinutes: Int, awakeMinutes: Int, avgHr: Int, lowestHr: Int, avgHrv: Int)
    case bedtimePeriod(timestampMs: Int64, bedtimeStartMs: Int64, bedtimeEndMs: Int64)
    case ibiAndAmplitude(IbiAmplitudeSample, isGreen: Bool)
    case greenIbiQuality(timestampMs: Int64, values: [UInt8])
    case sleepTemp(timestampMs: Int64, tempCelsius: Double)
    case tempPeriod(TempSample)
    case hrvEvent(HrvSample)
    case spo2Event(Spo2Sample)
    case spo2DcEvent(timestampMs: Int64, rawPayload: Data)
    case spo2RPiEvent([Spo2RPiSample])
    case ambientEvent(timestampMs: Int64, rawPayload: Data)
    case aohrEvent([AohrSample])
    case featureSession(FeatureSessionEventRecord)
    case realStepsFeature1(timestampMs: Int64, bytes14: Data)
    case realStepsFeature2(timestampMs: Int64, bytes14: Data)
    case realStepsCombined(RealStepsRawFeatures)
    case tagEvent(timestampMs: Int64, tagCode: UInt32, note: String)
    case alertEvent(timestampMs: Int64, alertType: UInt8, payload: Data)
    case onDemandMeas(timestampMs: Int64, bpm: Int, quality: UInt8, payload: Data)
    case rawEvent(tag: UInt8, name: String, timestampMs: Int64, payload: Data)

    public var timestampMs: Int64 {
        switch self {
        case .ringStart(let ts, _, _): return ts
        case .timeSync(let ts, _, _, _): return ts
        case .debugEventInd(let ts, _): return ts
        case .debugData(let r): return r.timestampMs
        case .stateChange(let ts, _, _): return ts
        case .wearEvent(let ts, _, _): return ts
        case .bleConnection(let ts, _, _): return ts
        case .activityInfo(let ts, _, _): return ts
        case .motionEvent(let ts, _, _): return ts
        case .motionPeriod(let s): return s.timestampMs
        case .sleepPeriodInfo(let s): return s.timestampMs
        case .sleepAcmPeriod(let s): return s.timestampMs
        case .sleepPhase(let ts, _, _): return ts
        case .sleepSummary(let ts, _, _, _, _, _, _, _, _, _): return ts
        case .bedtimePeriod(let ts, _, _): return ts
        case .ibiAndAmplitude(let s, _): return s.timestampMs
        case .greenIbiQuality(let ts, _): return ts
        case .sleepTemp(let ts, _): return ts
        case .tempPeriod(let s): return s.timestampMs
        case .hrvEvent(let s): return s.timestampMs
        case .spo2Event(let s): return s.timestampMs
        case .spo2DcEvent(let ts, _): return ts
        case .spo2RPiEvent(let list): return list.first?.timestampMs ?? 0
        case .ambientEvent(let ts, _): return ts
        case .aohrEvent(let list): return list.first?.timestampMs ?? 0
        case .featureSession(let r): return r.timestampMs
        case .realStepsFeature1(let ts, _): return ts
        case .realStepsFeature2(let ts, _): return ts
        case .realStepsCombined(let s): return s.timestampMs
        case .tagEvent(let ts, _, _): return ts
        case .alertEvent(let ts, _, _): return ts
        case .onDemandMeas(let ts, _, _, _): return ts
        case .rawEvent(_, _, let ts, _): return ts
        }
    }

    public var categoryName: String {
        switch self {
        case .ringStart: return "Ring Start"
        case .timeSync: return "Time Sync"
        case .debugEventInd, .debugData: return "Debug"
        case .stateChange: return "State"
        case .wearEvent: return "Wear"
        case .bleConnection: return "BLE Connection"
        case .activityInfo: return "Activity (MET)"
        case .motionEvent, .motionPeriod: return "Motion"
        case .sleepPeriodInfo: return "Sleep Period"
        case .sleepAcmPeriod: return "Sleep ACM"
        case .sleepPhase: return "Sleep Phase"
        case .sleepSummary: return "Sleep Summary"
        case .bedtimePeriod: return "Bedtime"
        case .ibiAndAmplitude: return "IBI"
        case .greenIbiQuality: return "Daytime IBI Quality"
        case .sleepTemp, .tempPeriod: return "Temperature"
        case .hrvEvent: return "HRV"
        case .spo2Event, .spo2DcEvent, .spo2RPiEvent: return "SpO2"
        case .ambientEvent: return "Ambient Light"
        case .aohrEvent: return "AOHR"
        case .featureSession: return "Feature Session"
        case .realStepsFeature1, .realStepsFeature2, .realStepsCombined: return "RealSteps"
        case .tagEvent: return "Tag"
        case .alertEvent: return "Alert"
        case .onDemandMeas: return "On-Demand HR"
        case .rawEvent(_, let name, _, _): return name
        }
    }
}
