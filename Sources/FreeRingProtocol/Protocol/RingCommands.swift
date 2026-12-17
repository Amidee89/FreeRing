import Foundation

public struct CapabilityEntry: Equatable, Codable, Hashable, Sendable {
    public let id: UInt8
    public let version: UInt8
    public var knownCapability: FeatureCapabilityId? { FeatureCapabilityId(rawValue: id) }

    public init(id: UInt8, version: UInt8) {
        self.id = id
        self.version = version
    }
}

public struct GetCapabilitiesResponse: Equatable, Sendable {
    public let totalPages: UInt8
    public let entries: [CapabilityEntry]
}

public struct FeatureStatusResponse: Equatable, Sendable {
    public let capabilityId: UInt8
    public let mode: FeatureMode?
    public let statusByte: UInt8
    public let statusFlags: [FeatureStatusFlag]
    public let state: FeatureState?
    public let resultCode: UInt8
}

public struct FeatureResultResponse: Equatable, Sendable {
    public let capabilityId: UInt8
    public let resultCode: UInt8
}

public struct FeatureLatestValuesResponse: Equatable, Sendable {
    public let capabilityId: UInt8
    public let rawPayload: Data
}

public struct FeatureParamResponse: Equatable, Sendable {
    public let capabilityId: UInt8
    public let paramId: UInt8
    public let status: UInt8
    public let valueBytes: Data
}

public struct ExtGetEventConfirmation: Equatable, Sendable {
    public let eventCount: UInt16
    public let sleepProgress: UInt8
    public let bytesLeft: UInt32
    public let bufferId: UInt8
    public let resultCode: UInt8
}

public struct GetEventConfirmation: Equatable, Sendable {
    public let eventCount: UInt8
    public let sleepProgress: UInt8
    public let bytesLeft: UInt32
}

public struct BatteryLevelResponse: Equatable, Sendable {
    public let percentage: Int
    public let isCharging: Bool
    public let chargingStateRaw: UInt8
    public let rawBytes: Data
}

public struct FirmwareVersionResponse: Equatable, Codable, Sendable {
    public let bootloader: String
    public let api: String
    public let firmware: String
    public let bluetooth: String
    public let macAddress: String
}

public struct SyncTimeResponse: Equatable, Sendable {
    public let ringTimeRaw: UInt64
    public let rawPayload: Data
}

public struct RingProductInfo: Equatable, Codable, Sendable {
    public var hardwareId: String = ""
    public var hardwareTypeRaw: String = ""
    public var design: String = ""
    public var ringSize: String = ""
    public var color: String = ""
    public var serialNumber: String = ""

    public init(
        hardwareId: String = "",
        hardwareTypeRaw: String = "",
        design: String = "",
        ringSize: String = "",
        color: String = "",
        serialNumber: String = ""
    ) {
        self.hardwareId = hardwareId
        self.hardwareTypeRaw = hardwareTypeRaw
        self.design = design
        self.ringSize = ringSize
        self.color = color
        self.serialNumber = serialNumber
    }

    public var generation: HardwareType {
        let lower = hardwareTypeRaw.lowercased()
        if lower.contains("4") || serialNumber.uppercased().hasPrefix("4") { return .gen4 }
        if lower.contains("3") || serialNumber.uppercased().hasPrefix("3") { return .gen3 }
        if lower.contains("2") { return .gen2 }
        return .unknown
    }
}

public enum ProductInfoChunk: Int, CaseIterable, Sendable {
    case hardwareId = 0
    case hardwareType = 1
    case design = 2
    case size = 3
    case color = 4
    case serialNumber = 5

    public var address: UInt8 {
        switch self {
        case .hardwareId: return 20
        case .hardwareType: return 24
        case .design: return 40
        case .size: return 52
        case .color: return 4
        case .serialNumber: return 8
        }
    }

    public var readLength: UInt8 {
        switch self {
        case .hardwareId: return 16
        case .hardwareType: return 16
        case .design: return 9
        case .size: return 4
        case .color: return 16
        case .serialNumber: return 16
        }
    }
}

/// Wire command builders & response parsers for the Oura Ring BLE GATT protocol.
public enum RingCommands {

    // MARK: - Authentication & Reset

    public static func setAuthKey(_ key16: Data) -> Data {
        precondition(key16.count == 16, "AES auth key must be 16 bytes")
        var data = Data([0x24, 0x10])
        data.append(key16)
        return data
    }

    public static func parseSetAuthKeyResponse(_ packet: Data) -> UInt8? {
        guard packet.count >= 3, packet[0] == 0x25 else { return nil }
        return packet[2]
    }

    public static func getAuthNonce() -> Data {
        Data([0x2f, 0x01, 0x2b])
    }

    public static func parseGetAuthNonceResponse(_ packet: Data) -> Data? {
        guard packet.count >= 18, packet[0] == 0x2f, packet[2] == 0x2c else { return nil }
        return Data(packet[3..<18])
    }

    public static func authenticate(encryptedNonce16: Data) -> Data {
        precondition(encryptedNonce16.count == 16, "Encrypted nonce must be 16 bytes")
        var data = Data([0x2f, 0x11, 0x2d])
        data.append(encryptedNonce16)
        return data
    }

    public static func parseAuthenticateResponse(_ packet: Data) -> AuthResponse? {
        guard packet.count >= 4, packet[0] == 0x2f, packet[2] == 0x2e else { return nil }
        return AuthResponse(rawValue: packet[3])
    }

    public static func resetMemory(bleFactoryReset: Bool = false) -> Data {
        bleFactoryReset ? Data([0x1a, 0x01, 0x01]) : Data([0x1a, 0x00])
    }

    public static func parseResetMemoryResponse(_ packet: Data) -> UInt8? {
        guard packet.count >= 3, packet[0] == 0x1b else { return nil }
        return packet[2]
    }

    // MARK: - Time, Battery & Device Info

    /// Encodes `SyncTime` (`0x12`) with 8-byte little-endian Unix seconds and half-hour timezone offset.
    public static func syncTime(
        date: Date = Date(),
        timeZone: TimeZone = .current,
        forceSync: Bool = false
    ) -> Data {
        let unixSeconds = UInt64(max(0, Int64(date.timeIntervalSince1970)))
        let halfHours = Int8(clamping: timeZone.secondsFromGMT(for: date) / 1800)
        var data = Data([0x12, forceSync ? 0x0a : 0x09])
        appendLE(unixSeconds, to: &data)
        data.append(UInt8(bitPattern: halfHours))
        if forceSync {
            data.append(0x01)
        }
        return data
    }

    public static func parseSyncTimeResponse(_ packet: Data) -> SyncTimeResponse? {
        guard packet.count >= 2, packet[0] == 0x13 else { return nil }
        let payload = Data(packet.dropFirst(2))
        let ringTime: UInt64
        if payload.count >= 8 {
            ringTime = readUInt64LE(payload, at: 0)
        } else if payload.count >= 4 {
            ringTime = UInt64(readUInt32LE(payload, at: 0))
        } else {
            ringTime = 0
        }
        return SyncTimeResponse(ringTimeRaw: ringTime, rawPayload: payload)
    }

    /// Converts a `SyncTimeResponse` raw clock counter (classic 32-bit deciseconds or extended ms) to ring milliseconds.
    public static func syncTimeMs(from response: SyncTimeResponse) -> Int64 {
        response.ringTimeRaw <= 10_000_000_000
            ? Int64(response.ringTimeRaw) * 100
            : Int64(response.ringTimeRaw)
    }

    public static func getBatteryLevel() -> Data {
        Data([0x0c, 0x00])
    }

    public static func parseBatteryLevelResponse(_ packet: Data) -> BatteryLevelResponse? {
        guard packet.count >= 4, packet[0] == 0x0d else { return nil }
        let level = Int(packet[2])
        let chargingState = packet[3]
        return BatteryLevelResponse(
            percentage: min(100, max(0, level)),
            isCharging: chargingState != 0,
            chargingStateRaw: chargingState,
            rawBytes: Data(packet.dropFirst(2))
        )
    }

    public static func getFirmwareVersion() -> Data {
        Data([0x08, 0x03, 0x00, 0x00, 0x00])
    }

    public static func parseFirmwareVersionResponse(_ packet: Data) -> FirmwareVersionResponse? {
        guard packet.count >= 14, packet[0] == 0x09 else { return nil }
        let bl = "\(packet[2]).\(packet[3]).\(packet[4])"
        let api = "\(packet[5]).\(packet[6]).\(packet[7])"
        let fw = "\(packet[8]).\(packet[9]).\(packet[10])"
        let bt = "\(packet[11]).\(packet[12]).\(packet[13])"
        let mac: String
        if packet.count >= 20 {
            mac = packet[14..<20].map { String(format: "%02X", $0) }.joined(separator: ":")
        } else {
            mac = ""
        }
        return FirmwareVersionResponse(bootloader: bl, api: api, firmware: fw, bluetooth: bt, macAddress: mac)
    }

    public static func getProductInfoChunk(_ chunk: ProductInfoChunk) -> Data {
        Data([0x18, 0x03, chunk.address, 0x00, chunk.readLength])
    }

    public static func parseProductInfoResponse(_ packet: Data) -> (ok: Bool, payload: Data)? {
        guard packet.count >= 3, packet[0] == 0x19 else { return nil }
        let err = packet[2]
        return (err == 0, Data(packet.dropFirst(3)))
    }

    public static func decodeAsciiTrimmed(_ data: Data) -> String {
        let trimmed = data.prefix { $0 != 0x00 && $0 != 0xff }
        return String(data: Data(trimmed), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: - Event Sync

    public static func getEvent(
        sinceDeciseconds ts: UInt32 = 0,
        maxEvents: UInt8 = 250,
        flags: UInt32 = 0
    ) -> Data {
        var data = Data([0x10, 0x09])
        appendLE(ts, to: &data)
        data.append(maxEvents)
        appendLE(flags, to: &data)
        return data
    }

    public static func parseGetEventConfirmation(_ packet: Data) -> GetEventConfirmation? {
        guard packet.count >= 3, packet[0] == 0x11 else { return nil }
        let count = packet[2]
        let progress = packet.count >= 4 ? packet[3] : 0
        let bytesLeft = packet.count >= 8 ? readUInt32LE(packet, at: 4) : 0
        return GetEventConfirmation(eventCount: count, sleepProgress: progress, bytesLeft: bytesLeft)
    }

    public static func extGetEvent(
        bufferId: UInt8 = 0,
        sinceTimestampMs tsMs: UInt64 = 0,
        maxEvents: UInt16 = RingConstants.maxExtEventsPerBatch
    ) -> Data {
        var data = Data([0x2f, 0x0c, 0x41, bufferId])
        appendLE(tsMs, to: &data)
        appendLE(maxEvents, to: &data)
        return data
    }

    public static func parseExtGetEventConfirmation(_ packet: Data) -> ExtGetEventConfirmation? {
        guard packet.count >= 12, packet[0] == 0x2f, packet[2] == 0x42 else { return nil }
        let events = readUInt16LE(packet, at: 3)
        let sleepProgress = packet[5]
        let bytesLeft = readUInt32LE(packet, at: 6)
        let bufferId = packet[10]
        let resultCode = packet[11]
        return ExtGetEventConfirmation(
            eventCount: events,
            sleepProgress: sleepProgress,
            bytesLeft: bytesLeft,
            bufferId: bufferId,
            resultCode: resultCode
        )
    }

    // MARK: - Capabilities & Features (0x2f)

    public static func getCapabilities(page: UInt8 = 0) -> Data {
        Data([0x2f, 0x02, 0x01, page])
    }

    public static func parseCapabilitiesResponse(_ packet: Data) -> GetCapabilitiesResponse? {
        guard packet.count >= 4, packet[0] == 0x2f, packet[2] == 0x02 else { return nil }
        let totalPages = packet[3]
        var entries: [CapabilityEntry] = []
        var idx = 4
        while idx + 1 < packet.count {
            entries.append(CapabilityEntry(id: packet[idx], version: packet[idx + 1]))
            idx += 2
        }
        return GetCapabilitiesResponse(totalPages: totalPages, entries: entries)
    }

    public static func enableBundling(_ enabled: Bool = true) -> Data {
        Data([0x2f, 0x02, 0x03, enabled ? 0x01 : 0x00])
    }

    public static func parseEnableBundlingResponse(_ packet: Data) -> Bool? {
        guard packet.count >= 4, packet[0] == 0x2f, packet[2] == 0x04 else { return nil }
        return packet[3] == 1
    }

    public static func getFeatureStatus(_ capability: FeatureCapabilityId) -> Data {
        Data([0x2f, 0x02, 0x20, capability.rawValue])
    }

    public static func parseFeatureStatusResponse(_ packet: Data) -> FeatureStatusResponse? {
        guard packet.count >= 7, packet[0] == 0x2f, packet[2] == 0x21 else { return nil }
        let capId = packet[3]
        let mode = FeatureMode(rawValue: packet[4])
        let statusByte = packet[5]
        let state = FeatureState(rawValue: packet[6])
        let resultCode: UInt8 = packet.count >= 8 ? packet[7] : 0
        return FeatureStatusResponse(
            capabilityId: capId,
            mode: mode,
            statusByte: statusByte,
            statusFlags: FeatureStatusFlag.decode(byte: statusByte),
            state: state,
            resultCode: resultCode
        )
    }

    public static func setFeatureMode(_ capability: FeatureCapabilityId, mode: FeatureMode) -> Data {
        Data([0x2f, 0x03, 0x22, capability.rawValue, mode.rawValue])
    }

    public static func parseSetFeatureModeResponse(_ packet: Data) -> FeatureResultResponse? {
        guard packet.count >= 5, packet[0] == 0x2f, packet[2] == 0x23 else { return nil }
        return FeatureResultResponse(capabilityId: packet[3], resultCode: packet[4])
    }

    public static func getFeatureLatestValues(_ capability: FeatureCapabilityId) -> Data {
        Data([0x2f, 0x02, 0x24, capability.rawValue])
    }

    public static func parseFeatureLatestValuesResponse(_ packet: Data) -> FeatureLatestValuesResponse? {
        guard packet.count >= 4, packet[0] == 0x2f, packet[2] == 0x25 else { return nil }
        return FeatureLatestValuesResponse(capabilityId: packet[3], rawPayload: Data(packet.dropFirst(4)))
    }

    public static func setFeatureSubscription(_ capability: FeatureCapabilityId, mode: SubscriptionMode) -> Data {
        Data([0x2f, 0x03, 0x26, capability.rawValue, mode.rawValue])
    }

    public static func parseSetFeatureSubscriptionResponse(_ packet: Data) -> FeatureResultResponse? {
        guard packet.count >= 5, packet[0] == 0x2f, packet[2] == 0x27 else { return nil }
        return FeatureResultResponse(capabilityId: packet[3], resultCode: packet[4])
    }

    public static func setFeatureParameters(_ capability: FeatureCapabilityId, parameters: Data) -> Data {
        var data = Data([0x2f, UInt8(parameters.count + 2), 0x29, capability.rawValue])
        data.append(parameters)
        return data
    }

    public static func parseSetFeatureParametersResponse(_ packet: Data) -> FeatureResultResponse? {
        guard packet.count >= 5, packet[0] == 0x2f, packet[2] == 0x2a else { return nil }
        return FeatureResultResponse(capabilityId: packet[3], resultCode: packet[4])
    }

    public static func getFeatureParam(_ capability: FeatureCapabilityId, paramId: UInt8) -> Data {
        Data([0x2f, 0x03, 0x46, capability.rawValue, paramId])
    }

    public static func parseGetFeatureParamResponse(_ packet: Data) -> FeatureParamResponse? {
        guard packet.count >= 6, packet[0] == 0x2f, packet[2] == 0x47 else { return nil }
        return FeatureParamResponse(
            capabilityId: packet[3],
            paramId: packet[4],
            status: packet[5],
            valueBytes: Data(packet.dropFirst(6))
        )
    }

    // MARK: - Ring Mode, Notifications, Live Measurements, RData

    public static func setBleMode(_ mode: BleMode) -> Data {
        Data([0x16, 0x01, mode.rawValue])
    }

    public static func parseSetBleModeResponse(_ packet: Data) -> UInt8? {
        guard packet.count >= 3, packet[0] == 0x17 else { return nil }
        return packet[2]
    }

    public static func setNotification(mask: RingNotificationMask) -> Data {
        if mask.rawValue <= 0xff {
            return Data([0x1c, 0x01, UInt8(mask.rawValue)])
        }
        return Data([0x1c, 0x02, UInt8(mask.rawValue & 0xff), UInt8(mask.rawValue >> 8)])
    }

    public static func parseSetNotificationResponse(_ packet: Data) -> UInt8? {
        guard packet.count >= 3, packet[0] == 0x1d else { return nil }
        return packet[2]
    }

    public static func enableFlightMode(durationSeconds: UInt16 = 0) -> Data {
        Data([0x26, 0x02, UInt8(durationSeconds & 0xff), UInt8(durationSeconds >> 8)])
    }

    public static func parseEnableFlightModeResponse(_ packet: Data) -> UInt8? {
        guard packet.count >= 3, packet[0] == 0x27 else { return nil }
        return packet[2]
    }

    public static func checkSleepAnalysis(force: Bool = false) -> Data {
        Data([0x28, 0x01, force ? 0x01 : 0x00])
    }

    public static func parseCheckSleepAnalysisResponse(_ packet: Data) -> UInt8? {
        guard packet.count >= 3, packet[0] == 0x29 else { return nil }
        return packet[2]
    }

    public static func setRingMode(_ mode: RingMode) -> Data {
        var data = Data([0x31, 0x04])
        appendLE(mode.rawValue, to: &data)
        return data
    }

    public static func parseSetRingModeResponse(_ packet: Data) -> UInt32? {
        guard packet.count >= 6, packet[0] == 0x32 else { return nil }
        return readUInt32LE(packet, at: 2)
    }

    public static func setRealtimeMeasurements(
        bitmask: UInt32,
        interval: Int16 = 0,
        flags: UInt8 = 0
    ) -> Data {
        if bitmask == 0 {
            return Data([0x06, 0x04, 0x00, 0x00, 0x00, 0x00])
        }
        var data = Data([0x06, 0x07])
        appendLE(bitmask, to: &data)
        appendLE(UInt16(bitPattern: interval), to: &data)
        data.append(flags)
        return data
    }

    public static func parseSetRealtimeMeasurementsResponse(_ packet: Data) -> UInt8? {
        guard packet.count >= 3, packet[0] == 0x07 else { return nil }
        return packet[2]
    }

    public static func rDataCommand(_ subtag: RDataRequestSubtag, payload: Data = Data()) -> Data {
        var data = Data([0x03, UInt8(1 + payload.count), subtag.rawValue])
        data.append(payload)
        return data
    }

    /// Checks whether a ring packet is an Unsupported Response (`[0x30, 0x01, reqTag]`).
    public static func unsupportedCommandTag(in packet: Data) -> UInt8? {
        guard packet.count == 3, packet[0] == RingConstants.unsupportedResponseTag else { return nil }
        return packet[2]
    }

    /// Checks whether a ring packet is an Auth Failure indication (`[0x2f, _, 0x2f, reason]`).
    public static func authFailureIndicationReason(in packet: Data) -> UInt8? {
        guard packet.count >= 4, packet[0] == 0x2f, packet[2] == 0x2f else { return nil }
        return packet[3]
    }

    // MARK: - Little-Endian Helpers

    @inline(__always)
    public static func appendLE(_ value: UInt16, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    @inline(__always)
    public static func appendLE(_ value: UInt32, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    @inline(__always)
    public static func appendLE(_ value: UInt64, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    @inline(__always)
    public static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let idx = data.startIndex + offset
        return UInt16(data[idx]) | (UInt16(data[idx + 1]) << 8)
    }

    @inline(__always)
    public static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let idx = data.startIndex + offset
        return UInt32(data[idx])
            | (UInt32(data[idx + 1]) << 8)
            | (UInt32(data[idx + 2]) << 16)
            | (UInt32(data[idx + 3]) << 24)
    }

    @inline(__always)
    public static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return lo | (hi << 32)
    }
}
