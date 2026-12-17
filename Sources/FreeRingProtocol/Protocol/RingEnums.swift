import Foundation

/// All 76 Oura Ring event tags (`0x41..0x8c`).
public enum RingEventType: UInt8, CaseIterable, Codable, Sendable {
    case apiRingStartInd = 0x41                // 65
    case apiTimeSyncInd = 0x42                 // 66
    case apiDebugEventInd = 0x43               // 67
    case apiIbiEvent = 0x44                    // 68
    case apiStateChangeInd = 0x45              // 69
    case apiTempEvent = 0x46                   // 70
    case apiMotionEvent = 0x47                 // 71
    case apiSleepPeriodInfo = 0x48             // 72
    case apiSleepSummary1 = 0x49               // 73
    case apiPpgAmplitudeInd = 0x4a             // 74
    case apiSleepPhaseInfo = 0x4b              // 75
    case apiSleepSummary2 = 0x4c               // 76
    case apiRingSleepFeatureInfo = 0x4d        // 77
    case apiSleepPhaseDetails = 0x4e           // 78
    case apiSleepSummary3 = 0x4f               // 79
    case apiActivityInfo = 0x50                // 80
    case apiActivitySummary1 = 0x51            // 81
    case apiActivitySummary2 = 0x52            // 82
    case apiWearEvent = 0x53                   // 83
    case apiRecoverySummary = 0x54             // 84
    case apiSleepHr = 0x55                     // 85
    case apiAlertEvent = 0x56                  // 86
    case apiRingSleepFeatureInfo2 = 0x57       // 87
    case apiSleepSummary4 = 0x58               // 88
    case apiVestaEvent = 0x59                  // 89
    case apiSleepPhaseData = 0x5a              // 90
    case apiBleConnectionInd = 0x5b            // 91
    case apiUserInfo = 0x5c                    // 92
    case apiHrvEvent = 0x5d                    // 93
    case apiSelftestEvent = 0x5e               // 94
    case apiRawAcmEvent = 0x5f                 // 95
    case apiIbiAndAmplitudeEvent = 0x60        // 96
    case apiDebugData = 0x61                   // 97
    case apiOnDemandMeas = 0x62                // 98
    case apiPpgPeakEvent = 0x63                // 99
    case apiRawPpgEvent = 0x64                 // 100
    case apiOnDemandSession = 0x65             // 101
    case apiOnDemandMotion = 0x66              // 102
    case apiRawPpgSummary = 0x67               // 103
    case apiRawPpgData = 0x68                  // 104
    case apiTempPeriod = 0x69                  // 105
    case apiSleepPeriodInfo2 = 0x6a            // 106
    case apiMotionPeriod = 0x6b                // 107
    case apiFeatureSession = 0x6c              // 108
    case apiMeasQualityEvent = 0x6d            // 109
    case apiSpo2IbiAndAmplitudeEvent = 0x6e    // 110
    case apiSpo2Event = 0x6f                   // 111
    case apiSpo2SmoothedEvent = 0x70           // 112
    case apiGreenIbiAndAmpEvent = 0x71         // 113
    case apiSleepAcmPeriod = 0x72              // 114
    case apiEhrTraceEvent = 0x73               // 115
    case apiEhrAcmIntensityEvent = 0x74        // 116
    case apiSleepTempEvent = 0x75              // 117
    case apiBedtimePeriod = 0x76               // 118
    case apiSpo2DcEvent = 0x77                 // 119
    case apiSelftestDataEvent = 0x79           // 121
    case apiTagEvent = 0x7a                    // 122
    case apiRealStepEventFeatureOne = 0x7e     // 126
    case apiRealStepEventFeatureTwo = 0x7f     // 127
    case apiGreenIbiQualityEvent = 0x80        // 128
    case apiCvaRawPpgData = 0x81               // 129
    case apiScanStart = 0x82                   // 130
    case apiScanEnd = 0x83                     // 131
    case apiAmbientEvent = 0x84                // 132
    case apiTimeSyncIndSkipped = 0x85          // 133
    case apiAohrEvent = 0x86                   // 134
    case apiAtlasMetadata = 0x87               // 135
    case apiAtlasRawBiozData = 0x88            // 136
    case apiSpo2RPiEvent = 0x8b                // 139
    case apiVestaRawData = 0x8c                // 140

    public var displayName: String {
        switch self {
        case .apiRingStartInd: return "RingStartInd"
        case .apiTimeSyncInd: return "TimeSyncInd"
        case .apiDebugEventInd: return "DebugEventInd"
        case .apiIbiEvent: return "IbiEvent"
        case .apiStateChangeInd: return "StateChangeInd"
        case .apiTempEvent: return "TempEvent"
        case .apiMotionEvent: return "MotionEvent"
        case .apiSleepPeriodInfo: return "SleepPeriodInfo"
        case .apiSleepSummary1: return "SleepSummary1"
        case .apiPpgAmplitudeInd: return "PpgAmplitudeInd"
        case .apiSleepPhaseInfo: return "SleepPhaseInfo"
        case .apiSleepSummary2: return "SleepSummary2"
        case .apiRingSleepFeatureInfo: return "RingSleepFeatureInfo"
        case .apiSleepPhaseDetails: return "SleepPhaseDetails"
        case .apiSleepSummary3: return "SleepSummary3"
        case .apiActivityInfo: return "ActivityInfo"
        case .apiActivitySummary1: return "ActivitySummary1"
        case .apiActivitySummary2: return "ActivitySummary2"
        case .apiWearEvent: return "WearEvent"
        case .apiRecoverySummary: return "RecoverySummary"
        case .apiSleepHr: return "SleepHr"
        case .apiAlertEvent: return "AlertEvent"
        case .apiRingSleepFeatureInfo2: return "RingSleepFeatureInfo2"
        case .apiSleepSummary4: return "SleepSummary4"
        case .apiVestaEvent: return "VestaEvent"
        case .apiSleepPhaseData: return "SleepPhaseData"
        case .apiBleConnectionInd: return "BleConnectionInd"
        case .apiUserInfo: return "UserInfo"
        case .apiHrvEvent: return "HrvEvent"
        case .apiSelftestEvent: return "SelftestEvent"
        case .apiRawAcmEvent: return "RawAcmEvent"
        case .apiIbiAndAmplitudeEvent: return "IbiAndAmplitudeEvent"
        case .apiDebugData: return "DebugData"
        case .apiOnDemandMeas: return "OnDemandMeas"
        case .apiPpgPeakEvent: return "PpgPeakEvent"
        case .apiRawPpgEvent: return "RawPpgEvent"
        case .apiOnDemandSession: return "OnDemandSession"
        case .apiOnDemandMotion: return "OnDemandMotion"
        case .apiRawPpgSummary: return "RawPpgSummary"
        case .apiRawPpgData: return "RawPpgData"
        case .apiTempPeriod: return "TempPeriod"
        case .apiSleepPeriodInfo2: return "SleepPeriodInfo2"
        case .apiMotionPeriod: return "MotionPeriod"
        case .apiFeatureSession: return "FeatureSession"
        case .apiMeasQualityEvent: return "MeasQualityEvent"
        case .apiSpo2IbiAndAmplitudeEvent: return "Spo2IbiAndAmplitudeEvent"
        case .apiSpo2Event: return "Spo2Event"
        case .apiSpo2SmoothedEvent: return "Spo2SmoothedEvent"
        case .apiGreenIbiAndAmpEvent: return "GreenIbiAndAmpEvent"
        case .apiSleepAcmPeriod: return "SleepAcmPeriod"
        case .apiEhrTraceEvent: return "EhrTraceEvent"
        case .apiEhrAcmIntensityEvent: return "EhrAcmIntensityEvent"
        case .apiSleepTempEvent: return "SleepTempEvent"
        case .apiBedtimePeriod: return "BedtimePeriod"
        case .apiSpo2DcEvent: return "Spo2DcEvent"
        case .apiSelftestDataEvent: return "SelftestDataEvent"
        case .apiTagEvent: return "TagEvent"
        case .apiRealStepEventFeatureOne: return "RealStepFeature1"
        case .apiRealStepEventFeatureTwo: return "RealStepFeature2"
        case .apiGreenIbiQualityEvent: return "GreenIbiQualityEvent"
        case .apiCvaRawPpgData: return "CvaRawPpgData"
        case .apiScanStart: return "ScanStart"
        case .apiScanEnd: return "ScanEnd"
        case .apiAmbientEvent: return "AmbientEvent"
        case .apiTimeSyncIndSkipped: return "TimeSyncIndSkipped"
        case .apiAohrEvent: return "AohrEvent"
        case .apiAtlasMetadata: return "AtlasMetadata"
        case .apiAtlasRawBiozData: return "AtlasRawBiozData"
        case .apiSpo2RPiEvent: return "Spo2RPiEvent"
        case .apiVestaRawData: return "VestaRawData"
        }
    }
}

/// Capabilities reported by `GetCapabilities` (`0x2f 0x01`) from `FeatureCapabilityId`.
public enum FeatureCapabilityId: UInt8, CaseIterable, Codable, Sendable {
    case backgroundDfu = 0
    case researchData = 1
    case daytimeHr = 2
    case exerciseHr = 3
    case spo2 = 4
    case bundling = 5
    case encryptedApi = 6
    case tapToTag = 7
    case restingHr = 8
    case appAuth = 9
    case bleMode = 10
    case realSteps = 11
    case experimental = 12
    case cvaPpgSampler = 13
    case chargingControl = 14
    case greenleaf = 15
    case ambientLight = 16
    case specialFeature = 17
    case rawDataSampler = 18
    case aohr = 19
    case atlas = 21
    case longEvents = 22
    case mwPpgSampler = 25
    case eda = 26
    case alert = 27
    case rawDataEvents = 29
    case hrBroadcasting = 30
    case capDutyCycledAdv = 36

    public var displayName: String {
        switch self {
        case .backgroundDfu: return "Background DFU"
        case .researchData: return "Research Data"
        case .daytimeHr: return "Daytime HR"
        case .exerciseHr: return "Exercise HR / AWHR"
        case .spo2: return "Blood Oxygen (SpO2)"
        case .bundling: return "BLE Bundling"
        case .encryptedApi: return "Encrypted API"
        case .tapToTag: return "Tap to Tag"
        case .restingHr: return "Resting HR"
        case .appAuth: return "App Auth"
        case .bleMode: return "BLE Mode"
        case .realSteps: return "RealSteps"
        case .experimental: return "Experimental"
        case .cvaPpgSampler: return "CVA PPG Sampler"
        case .chargingControl: return "Charging Control"
        case .greenleaf: return "Greenleaf"
        case .ambientLight: return "Ambient Light"
        case .specialFeature: return "Special Feature"
        case .rawDataSampler: return "Raw Data Sampler"
        case .aohr: return "Always-On HR (AOHR)"
        case .atlas: return "Atlas"
        case .longEvents: return "ExtGetEvent (Long Events)"
        case .mwPpgSampler: return "MW PPG Sampler"
        case .eda: return "EDA"
        case .alert: return "Alert"
        case .rawDataEvents: return "Raw Data Events"
        case .hrBroadcasting: return "HR Broadcasting"
        case .capDutyCycledAdv: return "Duty-Cycled Advertising"
        }
    }
}

public enum FeatureMode: UInt8, CaseIterable, Codable, Sendable {
    case off = 0
    case automatic = 1
    case requested = 2
    case connectedLive = 3

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .automatic: return "Automatic"
        case .requested: return "Requested"
        case .connectedLive: return "Connected Live"
        }
    }
}

public enum FeatureState: UInt8, CaseIterable, Codable, Sendable {
    case idle = 0
    case scanning = 1
    case measuring = 2
    case postprocessing = 3
    case measurePending = 4
    case postMeasurementScan = 5

    public var displayName: String {
        switch self {
        case .idle: return "Idle"
        case .scanning: return "Scanning"
        case .measuring: return "Measuring"
        case .postprocessing: return "Post-processing"
        case .measurePending: return "Pending"
        case .postMeasurementScan: return "Post-Scan"
        }
    }
}

public enum FeatureStatusFlag: String, CaseIterable, Codable, Sendable {
    case off
    case on
    case searching
    case noReliablePpgSignal
    case coldFingers
    case tooMuchMovements
    case identifyingSignal

    public static func decode(byte: UInt8) -> [FeatureStatusFlag] {
        var flags: [FeatureStatusFlag] = [(byte % 2 == 0) ? .off : .on]
        if (byte >> 1) & 1 != 0 { flags.append(.searching) }
        if (byte >> 2) & 1 != 0 { flags.append(.noReliablePpgSignal) }
        if (byte >> 3) & 1 != 0 { flags.append(.coldFingers) }
        if (byte >> 4) & 1 != 0 { flags.append(.tooMuchMovements) }
        if (byte >> 5) & 1 != 0 { flags.append(.identifyingSignal) }
        return flags
    }
}

public enum SubscriptionMode: UInt8, Codable, Sendable {
    case off = 0
    case state = 1
    case latest = 2
    case featureSpecificData = 4
}

public enum AuthResponse: UInt8, Codable, Sendable {
    case success = 0
    case failureAuthenticationError = 1
    case failureInFactoryReset = 2
    case failureNotOriginalOnboardedDevice = 3

    public var description: String {
        switch self {
        case .success: return "Authenticated"
        case .failureAuthenticationError: return "Authentication key mismatch"
        case .failureInFactoryReset: return "Ring is in factory reset state (needs onboarding)"
        case .failureNotOriginalOnboardedDevice: return "Not the originally onboarded device"
        }
    }
}

public enum BleMode: UInt8, Codable, Sendable {
    case background = 0
    case foreground = 1
    case disconnect = 3
    case foregroundLowLatency = 7
}

public enum RingMode: UInt32, Codable, Sendable {
    case normal = 0
    case fastHr = 1
    case deepSleep = 2
}

public struct RingNotificationMask: OptionSet, Codable, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let lowBattery        = RingNotificationMask(rawValue: 1 << 0)
    public static let chargingCompleted = RingNotificationMask(rawValue: 1 << 1)
    public static let userActive        = RingNotificationMask(rawValue: 1 << 2)
    public static let backgroundSync    = RingNotificationMask(rawValue: 1 << 3)
    public static let sittingAlert      = RingNotificationMask(rawValue: 1 << 4)
    public static let powerStateChanged = RingNotificationMask(rawValue: 1 << 5)
    public static let gesture           = RingNotificationMask(rawValue: 1 << 7)
    public static let special           = RingNotificationMask(rawValue: 1 << 8)

    public static let allStandard: RingNotificationMask = [
        .lowBattery, .chargingCompleted, .userActive, .backgroundSync,
        .sittingAlert, .powerStateChanged, .gesture
    ]
}

public enum WearState: UInt8, Codable, Sendable {
    case unknown = 0
    case worn = 1
    case notWorn = 2
    case charging = 3
    case invalid = 4

    /// Maps firmware `rep::StateChange` bytes emitted inside `0x53 apiWearEvent` / `0x46 apiStateChangeInd`:
    /// `1` = `STATE_NOT_IN_FINGER`, `2` = `STATE_FINGER_DETECTION`,
    /// `3..6` = `STATE_FINGER_{USER,HR}_{ACTIVE,IN_REST}`,
    /// `7` = `STATE_OUT_OF_POWER`, `8/11` = `STATE_CHARGING_PHASE`, `12` = `STATE_RING_HIBERNATE_LOW_POWER`.
    public init(firmwareByte: UInt8) {
        switch firmwareByte {
        case 3, 4, 5, 6:
            self = .worn
        case 1, 2:
            self = .notWorn
        case 8, 11:
            self = .charging
        case 7, 12, 20, 21, 22, 30:
            self = .invalid
        default:
            self = .unknown
        }
    }

    /// Returns `true` when `rawByte` indicates the ring is on-finger, `false` when off-finger/charging/hibernating, `nil` if unspecified.
    public static func isWornFirmwareState(_ rawByte: UInt8) -> Bool? {
        switch rawByte {
        case 3, 4, 5, 6: return true
        case 1, 2, 7, 8, 9, 10, 11, 12, 20, 21, 22, 30: return false
        default: return nil
        }
    }
}

public enum HardwareType: UInt8, Codable, Sendable {
    case gen1 = 1
    case gen2 = 2
    case gen3 = 3
    case gen4 = 4
    case unknown = 255

    public var generationNumber: Int {
        switch self {
        case .gen1: return 1
        case .gen2: return 2
        case .gen3: return 3
        case .gen4: return 4
        case .unknown: return 4
        }
    }
}

public enum RealTimeMeasurementType: UInt32, Codable, Sendable {
    case none = 0
    case acm = 32
    case onDemand = 512
}

public enum RDataRequestSubtag: UInt8, Codable, Sendable {
    case getPage = 1
    case configure = 2
    case stop = 3
    case clear = 4
    case state = 5
    case channelConfig = 6
}

/// Decoded Oura manufacturer-specific BLE advertisement (`Company ID = 0x02B2`, little-endian `b2 02`).
public struct OuraManufacturerAdvertisement: Codable, Equatable, Sendable {
    public static let companyIDLittleEndian: UInt16 = 0x02B2

    public let advVersion: Int
    public let hardwareTypeRaw: Int
    public let inFactoryReset: Bool
    public let inCharger: Bool
    public let inPairingMode: Bool
    public let colorCode: Int
    public let sizeCode: Int
    public let designCode: Int

    public init(
        advVersion: Int,
        hardwareTypeRaw: Int,
        inFactoryReset: Bool,
        inCharger: Bool,
        inPairingMode: Bool,
        colorCode: Int,
        sizeCode: Int,
        designCode: Int
    ) {
        self.advVersion = advVersion
        self.hardwareTypeRaw = hardwareTypeRaw
        self.inFactoryReset = inFactoryReset
        self.inCharger = inCharger
        self.inPairingMode = inPairingMode
        self.colorCode = colorCode
        self.sizeCode = sizeCode
        self.designCode = designCode
    }

    /// Stable hardware identity across mode/RPA changes for deduplicating rotated addresses.
    public var hardwareFingerprint: String {
        "\(advVersion):\(hardwareTypeRaw):\(colorCode):\(sizeCode):\(designCode)"
    }

    /// Gen 4 (`advVersion >= 4`) rings only accept unbonded pairing/claim connections while
    /// `inPairingMode` (bit 2) or `inFactoryReset` (bit 0) is active; otherwise unbonded
    /// centrals receive HCI 0x15 (`Remote Device Terminated Connection due to Power Off`) ~70ms after `CONNECT_IND`.
    public var requiresPairingActivation: Bool {
        advVersion >= 4 && !inPairingMode && !inFactoryReset
    }

    public var isReadyForUnbondedPairing: Bool {
        inPairingMode || inFactoryReset
    }

    public var hardwareDisplayName: String {
        switch hardwareTypeRaw {
        case 0: return "Frodo"
        case 1: return "Prototype"
        case 2: return "Gen 2"
        case 3: return "Gen 2M"
        case 4: return "Gen 2X"
        case 5: return "Gen 4K"
        case 6: return "Gen 4"
        case 7: return "Cooper"
        case 8: return "Bentley"
        case 9: return "Nomad"
        case 10: return "Nomad 2"
        case 11: return "Summit"
        case 12: return "Aston"
        case 13: return "Flint"
        default: return "HW(\(hardwareTypeRaw))"
        }
    }

    public var summaryDescription: String {
        var parts = ["v\(advVersion)", hardwareDisplayName]
        parts.append(inCharger ? "charger=ON" : "charger=OFF")
        parts.append(inPairingMode ? "pairing=ON" : "pairing=OFF")
        if inFactoryReset { parts.append("reset=ON") }
        if colorCode >= 0 { parts.append("c=\(colorCode)") }
        if sizeCode >= 0 { parts.append("s=\(sizeCode)") }
        if designCode >= 0 { parts.append("d=\(designCode)") }
        return parts.joined(separator: " ")
    }

    public static func parse(manufacturerData data: Data) -> OuraManufacturerAdvertisement? {
        guard data.count >= 4, data[0] == 0xB2, data[1] == 0x02 else {
            return nil
        }
        let version = Int(data[2])
        if (1...4).contains(version) {
            let b3 = data[3]
            let hwRaw = Int((b3 >> 4) & 0x0F)
            let modeNibble = Int(b3 & 0x0F)
            let (inReset, inCharger, inPairing) = decodeModeBits(modeNibble: modeNibble, advVersion: version)
            let colorCode = data.count > 4 ? Int((data[4] >> 4) & 0x0F) : -1
            let sizeCode = data.count > 4 ? Int(data[4] & 0x0F) : -1
            let designCode = data.count > 5 ? Int(data[5] & 0x0F) : -1
            return OuraManufacturerAdvertisement(
                advVersion: version,
                hardwareTypeRaw: hwRaw,
                inFactoryReset: inReset,
                inCharger: inCharger,
                inPairingMode: inPairing,
                colorCode: colorCode,
                sizeCode: sizeCode,
                designCode: designCode
            )
        } else if version == 5, data.count >= 7 {
            let modeNibble = Int(data[3] & 0x0F)
            let (inReset, inCharger, inPairing) = decodeModeBits(modeNibble: modeNibble, advVersion: version)
            let colorCode = Int((data[4] >> 4) & 0x0F)
            let sizeCode = Int(data[4] & 0x0F)
            let designCode = Int(data[5] & 0x0F)
            let hwRaw = Int(data[6])
            return OuraManufacturerAdvertisement(
                advVersion: version,
                hardwareTypeRaw: hwRaw,
                inFactoryReset: inReset,
                inCharger: inCharger,
                inPairingMode: inPairing,
                colorCode: colorCode,
                sizeCode: sizeCode,
                designCode: designCode
            )
        }
        return nil
    }

    public static func parse(manufacturerDataHex hex: String) -> OuraManufacturerAdvertisement? {
        let cleaned = hex.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
        guard cleaned.count >= 8, cleaned.count.isMultiple(of: 2) else { return nil }
        var bytes = Data()
        bytes.reserveCapacity(cleaned.count / 2)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        return parse(manufacturerData: bytes)
    }

    private static func decodeModeBits(modeNibble: Int, advVersion: Int) -> (inFactoryReset: Bool, inCharger: Bool, inPairingMode: Bool) {
        if advVersion < 4 {
            let isReset = (modeNibble == 1)
            let active = (modeNibble == 1 || modeNibble == 2)
            return (isReset, active, active)
        }
        return (
            (modeNibble & 1) != 0,
            (modeNibble & 2) != 0,
            (modeNibble & 4) != 0
        )
    }
}
