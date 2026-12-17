import Foundation

public struct ProtocolLogEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let timestampMs: Int64
    public let direction: String // "TX" | "RX" | "INFO"
    public let hex: String
    public let note: String

    public init(direction: String, data: Data = Data(), note: String) {
        self.id = UUID()
        self.timestampMs = Int64(Date().timeIntervalSince1970 * 1000)
        self.direction = direction
        self.hex = FramingHelpers.spacedHexString(data)
        self.note = note
    }
}

public struct LiveTelemetrySnapshot: Equatable, Sendable {
    public var timestamp: Date = Date()
    public var heartRateBpm: Int?
    public var quality: UInt8?
    public var ibiMs: Int?
    public var rawPacketHex: String = ""
}

public struct SyncBatchOutput: Sendable {
    public let rawPackets: [Data]
    public let records: [DecodedRingRecord]
    public let updatedResolver: RingTimeResolver
    public let sleepProgress: UInt8
    public let usedExtGetEvent: Bool
}

public enum RingSessionError: Error, LocalizedError, Equatable {
    case commandRejected(tag: UInt8, reason: String)
    case authenticationFailed(AuthResponse)
    case setAuthKeyFailed(UInt8)
    case ringAlreadyClaimed
    case postResetPairingConflict(peripheralId: UUID, detail: String)
    case responseTimeout(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .commandRejected(let tag, let reason):
            return String(format: "Ring rejected 0x%02X: %@", tag, reason)
        case .authenticationFailed(let resp):
            return resp.description
        case .setAuthKeyFailed(let status):
            return "SetAuthKey failed with status \(status)"
        case .ringAlreadyClaimed:
            return "Ring already has an auth key set by another device and needs a factory reset before claiming."
        case .postResetPairingConflict(_, let detail):
            return "Factory reset succeeded (ring is glowing blue and ready to claim), but iOS still holds an old Bluetooth pairing (\(detail)). Open iOS Settings -> Bluetooth, tap (i) next to your ring, choose Forget This Device, then tap Claim Reset Ring."
        case .responseTimeout(let op):
            return "Timed out waiting for ring response: \(op)"
        case .invalidResponse(let msg):
            return "Invalid response from ring: \(msg)"
        }
    }
}

/// High-level async/await Oura Ring protocol engine covering 1:1 onboarding, authentication,
/// time sync, product/firmware/capability discovery, paginated ExtGetEvent/GetEvent history sync,
/// feature control, real-time streaming, and factory reset / unenroll.
public actor RingSession {
    public let transport: BLETransport
    private var logHandler: (@Sendable (ProtocolLogEntry) -> Void)?
    private var liveHandler: (@Sendable (LiveTelemetrySnapshot) -> Void)?
    private var batteryHandler: (@Sendable (BatteryLevelResponse) -> Void)?
    private var featureStatusHandler: (@Sendable (FeatureStatusResponse) -> Void)?

    private var activeMatcher: ((Data) -> Bool)?
    private var pendingContinuation: CheckedContinuation<Void, Error>?
    private var extAccumulator = ExtEventFrameAccumulator()
    private var isSyncingEvents = false
    private var extBatchChunkCount = 0
    private var collectedSyncPackets: [Data] = []
    private var lastSyncProgress: UInt8 = 0
    private var extConfirmed: ExtGetEventConfirmation?
    private var classicConfirmed: GetEventConfirmation?
    private let packetContinuation: AsyncStream<Data>.Continuation

    public init(transport: BLETransport = BLETransport()) {
        self.transport = transport
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        self.packetContinuation = continuation
        transport.onPacketReceived = { data in
            continuation.yield(data)
        }
        transport.onLog = { [weak self] msg in
            Task { await self?.handleTransportLog(msg) }
        }
        transport.onDisconnected = { [weak self] err in
            Task { await self?.handleTransportDisconnect(err) }
        }
        Task { [weak self] in
            for await data in stream {
                guard let self else { break }
                await self.handleIncomingPacket(data)
            }
        }
    }

    deinit {
        packetContinuation.finish()
    }

    public func setCallbacks(
        onLog: (@Sendable (ProtocolLogEntry) -> Void)?,
        onLive: (@Sendable (LiveTelemetrySnapshot) -> Void)?,
        onBattery: (@Sendable (BatteryLevelResponse) -> Void)?,
        onFeatureStatus: (@Sendable (FeatureStatusResponse) -> Void)?
    ) {
        self.logHandler = onLog
        self.liveHandler = onLive
        self.batteryHandler = onBattery
        self.featureStatusHandler = onFeatureStatus
    }

    private func handleTransportLog(_ message: String) {
        let dir = message.hasPrefix("[ERR]") ? "ERR" : "BLE"
        let clean = message.replacingOccurrences(of: "[ERR] ", with: "")
        log(.init(direction: dir, note: clean))
    }

    private func handleTransportDisconnect(_ error: Error?) {
        let detail = error?.localizedDescription ?? "link closed"
        failPendingRequest(BLETransportError.connectionFailed(detail))
    }

    // MARK: - Connection & Handshake

    @discardableResult
    public func connect(
        to peripheralId: UUID,
        timeoutSeconds: TimeInterval = 45,
        allowOuraFallbackScan: Bool = false
    ) async throws -> UUID {
        log(.init(direction: "INFO", note: "Connecting to \(peripheralId.uuidString)"))
        return try await transport.connect(
            to: peripheralId,
            timeoutSeconds: timeoutSeconds,
            allowOuraFallbackScan: allowOuraFallbackScan
        )
    }

    @discardableResult
    public func connectNextOuraImmediately(timeoutSeconds: TimeInterval = 45) async throws -> UUID {
        log(.init(direction: "INFO", note: "Arming instant 0ms Oura auto-connect"))
        return try await transport.connectNextOuraImmediately(timeoutSeconds: timeoutSeconds)
    }

    /// Clears stale CoreBluetooth peripheral handles (such as after Settings -> Bluetooth -> Forget This Device),
    /// connects immediately to the next live Oura peripheral, and claims it with `key16`.
    @discardableResult
    public func claimResetRingImmediately(authKey key16: Data, timeoutSeconds: TimeInterval = 45) async throws -> UUID {
        transport.clearCachedPeripherals()
        log(.init(direction: "INFO", note: "Scanning freshly to claim reset Oura ring..."))
        let actualId = try await connectNextOuraImmediately(timeoutSeconds: timeoutSeconds)
        try await claimAndSetAuthKey(key16)
        return actualId
    }

    public func disconnect() {
        transport.disconnect()
    }

    /// Runs best-effort initialization probes (`0x08 03 00 00 00` firmware/MAC, `0x2f 02 01 00` / `0x2f 02 01 01` caps)
    /// and optionally `0x18 03 08 00 10` (serial probe / enrollment primer) before auth commands.
    private func runPreAuthProbe(includeSerialEnrollmentPrimer: Bool) async {
        // Query FW version / MAC (`08 03 00 00 00`), logging any response cleanly without aborting claim/auth.
        _ = try? await sendAndAwaitSingle(
            RingCommands.getFirmwareVersion(),
            label: "ProbeFirmware(08 03 00 00 00)",
            timeoutSeconds: 1.5,
            matcher: { $0.first == 0x09 }
        )
        if includeSerialEnrollmentPrimer {
            _ = try? await sendAndAwaitSingle(
                RingCommands.getProductInfoChunk(.serialNumber),
                label: "ProbeSerialPrimer(18 03 08 00 10)",
                timeoutSeconds: 1.5,
                matcher: { $0.first == 0x19 }
            )
        }
    }

    private func runSecurityConfigPreamble() async {
        _ = try? await sendAndAwaitSingle(
            RingCommands.getCapabilities(page: 0),
            label: "SecCfgPre(2f 02 01 00)",
            timeoutSeconds: 1.2,
            matcher: { $0.count >= 3 && $0[0] == 0x2f && $0[2] == 0x02 }
        )
        _ = try? await sendAndAwaitSingle(
            RingCommands.getCapabilities(page: 1),
            label: "SecCfgNeg(2f 02 01 01)",
            timeoutSeconds: 1.2,
            matcher: { $0.count >= 3 && $0[0] == 0x2f && $0[2] == 0x02 }
        )
    }

    /// Runs optional preamble (`0x08`, `0x2f 02 01`) -> `GetAuthNonce` (`0x2f 0x01 0x2b`) -> AES-128-ECB -> `Authenticate` (`0x2f 0x11 0x2d`).
    public func authenticate(withAuthKey key16: Data, sendPreamble: Bool = true) async throws -> AuthResponse {
        if sendPreamble {
            await runPreAuthProbe(includeSerialEnrollmentPrimer: false)
            await runSecurityConfigPreamble()
        }
        let nonceResp = try await sendAndAwaitSingle(
            RingCommands.getAuthNonce(),
            label: "GetAuthNonce",
            matcher: { $0.count >= 3 && $0[0] == 0x2f && $0[2] == 0x2c }
        )
        guard let nonce = RingCommands.parseGetAuthNonceResponse(nonceResp) else {
            throw RingSessionError.invalidResponse("GetAuthNonce too short (\(nonceResp.count)B)")
        }
        let encrypted = try RingCrypto.encryptAuthNonce(nonce, key: key16)
        let authRespPacket = try await sendAndAwaitSingle(
            RingCommands.authenticate(encryptedNonce16: encrypted),
            label: "Authenticate",
            matcher: { $0.count >= 4 && $0[0] == 0x2f && $0[2] == 0x2e }
        )
        let status = RingCommands.parseAuthenticateResponse(authRespPacket) ?? .failureAuthenticationError
        if status != .success {
            log(.init(direction: "ERR", data: authRespPacket, note: "Authenticate failed: \(status.description) (raw=\(status.rawValue))"))
            throw RingSessionError.authenticationFailed(status)
        }
        log(.init(direction: "INFO", note: "Authenticated cleanly"))
        return status
    }

    /// Evaluates the status byte returned by `SetAuthKey` (`0x25 <len> <status>`).
    /// Status `0` and `5` succeed; `1` indicates the ring already has a key set (`AUTH_KEY_ALREADY_SET`).
    public static func evaluateSetAuthKeyStatus(_ status: UInt8) throws {
        switch status {
        case 0, 5:
            return
        case 1:
            throw RingSessionError.ringAlreadyClaimed
        default:
            throw RingSessionError.setAuthKeyFailed(status)
        }
    }

    /// Programs a 16-byte authentication key on a factory-reset / claimable ring (`SetAuthKey 0x24 0x10`)
    /// following standard BLE onboarding priming order and verifies authentication immediately afterward.
    public func claimAndSetAuthKey(_ key16: Data) async throws {
        await runPreAuthProbe(includeSerialEnrollmentPrimer: true)
        let resp = try await sendAndAwaitSingle(
            RingCommands.setAuthKey(key16),
            label: "SetAuthKey",
            matcher: { $0.count >= 3 && $0[0] == 0x25 }
        )
        let status = RingCommands.parseSetAuthKeyResponse(resp) ?? 255
        log(.init(direction: "INFO", data: resp, note: "SetAuthKey response status=\(status)"))
        try Self.evaluateSetAuthKeyStatus(status)
        await runSecurityConfigPreamble()
        _ = try await authenticate(withAuthKey: key16, sendPreamble: false)
    }

    // MARK: - Time, Battery, Identity & Capabilities

    public func syncTime(
        resolver: inout RingTimeResolver,
        forceSync: Bool = true
    ) async throws -> SyncTimeResponse {
        let now = Date()
        let cmd = RingCommands.syncTime(date: now, timeZone: .current, forceSync: forceSync)
        let resp = try await sendAndAwaitSingle(
            cmd,
            label: "SyncTime",
            matcher: { $0.first == 0x13 }
        )
        guard let parsed = RingCommands.parseSyncTimeResponse(resp) else {
            throw RingSessionError.invalidResponse("SyncTime response missing 0x13")
        }
        let ringMs = RingCommands.syncTimeMs(from: parsed)
        let utcMs = Int64(now.timeIntervalSince1970 * 1000)
        resolver.recordAnchor(RingTimeAnchor(
            ringTimeMs: ringMs,
            utcMs: utcMs,
            bootEpoch: resolver.currentBootEpoch,
            lowBatteryReboot: false,
            source: "command_0x12"
        ))
        return parsed
    }

    public func getBatteryLevel() async throws -> BatteryLevelResponse {
        let resp = try await sendAndAwaitSingle(
            RingCommands.getBatteryLevel(),
            label: "GetBatteryLevel",
            matcher: { $0.first == 0x0d }
        )
        guard let battery = RingCommands.parseBatteryLevelResponse(resp) else {
            throw RingSessionError.invalidResponse("Battery response malformed")
        }
        batteryHandler?(battery)
        return battery
    }

    public func getFirmwareVersion() async throws -> FirmwareVersionResponse {
        let resp = try await sendAndAwaitSingle(
            RingCommands.getFirmwareVersion(),
            label: "GetFirmwareVersion",
            matcher: { $0.first == 0x09 }
        )
        guard let fw = RingCommands.parseFirmwareVersionResponse(resp) else {
            throw RingSessionError.invalidResponse("Firmware version response malformed")
        }
        return fw
    }

    public func getProductInfo() async throws -> RingProductInfo {
        var info = RingProductInfo()
        for chunk in ProductInfoChunk.allCases {
            let resp = try await sendAndAwaitSingle(
                RingCommands.getProductInfoChunk(chunk),
                label: "GetProductInfo.\(chunk)",
                matcher: { $0.first == 0x19 }
            )
            if let parsed = RingCommands.parseProductInfoResponse(resp), parsed.ok {
                let text = RingCommands.decodeAsciiTrimmed(parsed.payload)
                switch chunk {
                case .hardwareId:
                    info.hardwareId = text.isEmpty ? FramingHelpers.hexString(parsed.payload) : text
                case .hardwareType:
                    info.hardwareTypeRaw = text.isEmpty ? FramingHelpers.hexString(parsed.payload) : text
                case .design:
                    info.design = text
                case .size:
                    if !text.isEmpty, text.allSatisfy(\.isNumber) {
                        info.ringSize = text
                    } else if let first = parsed.payload.first, first >= 4 && first <= 15 {
                        info.ringSize = "\(first)"
                    } else {
                        info.ringSize = text
                    }
                case .color:
                    info.color = text
                case .serialNumber:
                    info.serialNumber = text
                }
            }
        }
        return info
    }

    public func getAllCapabilities() async throws -> [CapabilityEntry] {
        var all: [CapabilityEntry] = []
        var page: UInt8 = 0
        var totalPages: UInt8 = 1
        repeat {
            let resp = try await sendAndAwaitSingle(
                RingCommands.getCapabilities(page: page),
                label: "GetCapabilities(page=\(page))",
                matcher: { $0.count >= 4 && $0[0] == 0x2f && $0[2] == 0x02 }
            )
            guard let parsed = RingCommands.parseCapabilitiesResponse(resp) else { break }
            totalPages = max(1, parsed.totalPages)
            all.append(contentsOf: parsed.entries)
            page += 1
        } while page < totalPages && page < 16
        return all
    }

    public func enableBundling(_ enabled: Bool = true) async throws -> Bool {
        let resp = try await sendAndAwaitSingle(
            RingCommands.enableBundling(enabled),
            label: "EnableBundling(\(enabled))",
            matcher: { $0.count >= 4 && $0[0] == 0x2f && $0[2] == 0x04 }
        )
        return RingCommands.parseEnableBundlingResponse(resp) ?? false
    }

    public func setNotifications(_ mask: RingNotificationMask = .allStandard) async throws {
        _ = try await sendAndAwaitSingle(
            RingCommands.setNotification(mask: mask),
            label: "SetNotification(\(mask.rawValue))",
            matcher: { $0.first == 0x1d }
        )
    }

    public func setBleMode(_ mode: BleMode) async throws {
        _ = try await sendAndAwaitSingle(
            RingCommands.setBleMode(mode),
            label: "SetBleMode(\(mode))",
            matcher: { $0.first == 0x17 }
        )
    }

    public func setRingMode(_ mode: RingMode) async throws -> UInt32? {
        let resp = try await sendAndAwaitSingle(
            RingCommands.setRingMode(mode),
            label: "SetRingMode(\(mode))",
            matcher: { $0.first == 0x32 }
        )
        return RingCommands.parseSetRingModeResponse(resp)
    }

    public func enableFlightMode(durationSeconds: UInt16 = 0) async throws {
        _ = try await sendAndAwaitSingle(
            RingCommands.enableFlightMode(durationSeconds: durationSeconds),
            label: "EnableFlightMode",
            matcher: { $0.first == 0x27 }
        )
    }

    public func checkSleepAnalysis(force: Bool = false) async throws {
        _ = try await sendAndAwaitSingle(
            RingCommands.checkSleepAnalysis(force: force),
            label: "CheckSleepAnalysis",
            matcher: { $0.first == 0x29 }
        )
    }

    // MARK: - Feature Control (0x2f)

    public func getFeatureStatus(_ cap: FeatureCapabilityId) async throws -> FeatureStatusResponse {
        let resp = try await sendAndAwaitSingle(
            RingCommands.getFeatureStatus(cap),
            label: "GetFeatureStatus(\(cap.displayName))",
            matcher: { $0.count >= 4 && $0[0] == 0x2f && $0[2] == 0x21 }
        )
        guard let st = RingCommands.parseFeatureStatusResponse(resp) else {
            throw RingSessionError.invalidResponse("FeatureStatus malformed")
        }
        featureStatusHandler?(st)
        return st
    }

    public func setFeatureMode(_ cap: FeatureCapabilityId, mode: FeatureMode) async throws -> UInt8 {
        let resp = try await sendAndAwaitSingle(
            RingCommands.setFeatureMode(cap, mode: mode),
            label: "SetFeatureMode(\(cap.displayName)=\(mode.displayName))",
            matcher: { $0.count >= 5 && $0[0] == 0x2f && $0[2] == 0x23 }
        )
        return RingCommands.parseSetFeatureModeResponse(resp)?.resultCode ?? 255
    }

    public func setFeatureSubscription(_ cap: FeatureCapabilityId, mode: SubscriptionMode) async throws -> UInt8 {
        let resp = try await sendAndAwaitSingle(
            RingCommands.setFeatureSubscription(cap, mode: mode),
            label: "SetFeatureSubscription(\(cap.displayName)=\(mode))",
            matcher: { $0.count >= 5 && $0[0] == 0x2f && $0[2] == 0x27 }
        )
        return RingCommands.parseSetFeatureSubscriptionResponse(resp)?.resultCode ?? 255
    }

    public func setFeatureParameters(_ cap: FeatureCapabilityId, parameters: Data) async throws -> UInt8 {
        let resp = try await sendAndAwaitSingle(
            RingCommands.setFeatureParameters(cap, parameters: parameters),
            label: "SetFeatureParameters(\(cap.displayName))",
            matcher: { $0.count >= 5 && $0[0] == 0x2f && $0[2] == 0x2a }
        )
        return RingCommands.parseSetFeatureParametersResponse(resp)?.resultCode ?? 255
    }

    public func getFeatureLatestValues(_ cap: FeatureCapabilityId) async throws -> FeatureLatestValuesResponse? {
        let resp = try await sendAndAwaitSingle(
            RingCommands.getFeatureLatestValues(cap),
            label: "GetFeatureLatestValues(\(cap.displayName))",
            matcher: { $0.count >= 4 && $0[0] == 0x2f && $0[2] == 0x25 }
        )
        return RingCommands.parseFeatureLatestValuesResponse(resp)
    }

    public func getFeatureParam(_ cap: FeatureCapabilityId, paramId: UInt8) async throws -> FeatureParamResponse? {
        let resp = try await sendAndAwaitSingle(
            RingCommands.getFeatureParam(cap, paramId: paramId),
            label: "GetFeatureParam(\(cap.displayName),\(paramId))",
            matcher: { $0.count >= 6 && $0[0] == 0x2f && $0[2] == 0x47 }
        )
        return RingCommands.parseGetFeatureParamResponse(resp)
    }

    // MARK: - Live Telemetry

    public func startRealtimeMeasurements(onDemandPPG: Bool = true, acm: Bool = false) async throws {
        var mask: UInt32 = 0
        if onDemandPPG { mask |= RealTimeMeasurementType.onDemand.rawValue }
        if acm { mask |= RealTimeMeasurementType.acm.rawValue }
        _ = try await sendAndAwaitSingle(
            RingCommands.setRealtimeMeasurements(bitmask: mask, interval: 0, flags: 0),
            label: "StartRealtime(\(mask))",
            matcher: { $0.first == 0x07 }
        )
    }

    public func stopRealtimeMeasurements() async throws {
        _ = try await sendAndAwaitSingle(
            RingCommands.setRealtimeMeasurements(bitmask: 0),
            label: "StopRealtime",
            matcher: { $0.first == 0x07 }
        )
    }

    // MARK: - Factory Reset & Unenroll

    /// Sends `ResetMemory` (`0x1a 0x00` or `0x1a 0x01 0x01`), which Oura firmware permits both when authenticated
    /// and in unauthenticated Restricted Mode (`AUTHENTICATION_FAILED`).
    public func factoryReset(bleFactoryReset: Bool = true, timeoutSeconds: TimeInterval = 45) async throws {
        let resp = try await sendAndAwaitSingle(
            RingCommands.resetMemory(bleFactoryReset: bleFactoryReset),
            label: bleFactoryReset ? "BLEFactoryReset(1a 01 01)" : "FactoryReset(1a 00)",
            timeoutSeconds: timeoutSeconds,
            matcher: { $0.first == 0x1b }
        )
        let status = RingCommands.parseResetMemoryResponse(resp) ?? 255
        if status != 0 {
            throw RingSessionError.commandRejected(tag: 0x1a, reason: "ResetMemory returned status \(status)")
        }
    }

    /// Clears stale CoreBluetooth peripheral handles & restarts an unfiltered scan.
    public func clearCacheAndRescan() {
        transport.clearCachedPeripherals()
        transport.startScanning(includeConnectedSystemRings: true)
    }

    /// Resets an already-claimed ring from unauthenticated Restricted Mode back into pairing mode,
    /// clears stale CoreBluetooth peripheral handles, actively rescans for the re-advertised peripheral
    /// (since reset/BLE-privacy changes the peripheral UUID), programs `authKey16`, and returns the claimed UUID.
    public func resetClaimedRingAndClaim(peripheralId: UUID, authKey authKey16: Data) async throws -> UUID {
        if transport.connectedReadyPeripheralId() != peripheralId {
            try await connect(to: peripheralId, timeoutSeconds: 45)
        }

        // Send 0x1a 0x00 first; fall back to 0x1a 0x01 0x01 if rejected.
        // Note: if firmware drops the BLE link immediately after writing 0x1a (rebooting into reset), treat disconnect as reboot.
        do {
            try await factoryReset(bleFactoryReset: false, timeoutSeconds: 45)
        } catch RingSessionError.commandRejected(let tag, _) where tag == 0x1a {
            log(.init(direction: "INFO", note: "0x1a 0x00 rejected; trying BLE factory reset 0x1a 0x01 0x01"))
            do {
                try await factoryReset(bleFactoryReset: true, timeoutSeconds: 45)
            } catch BLETransportError.connectionFailed(let msg) {
                log(.init(direction: "BLE", note: "Link dropped during 0x1a 0x01 0x01 reboot (\(msg)) — proceeding to fresh scan"))
            }
        } catch BLETransportError.connectionFailed(let msg) {
            log(.init(direction: "BLE", note: "Link dropped during 0x1a 0x00 reboot (\(msg)) — proceeding to fresh scan"))
        }

        transport.clearCachedPeripherals()
        log(.init(direction: "INFO", note: "Waiting 2.5s for ring reset reboot before fresh BLE scan..."))
        try await Task.sleep(nanoseconds: 2_500_000_000)

        guard let targetId = await transport.scanAndAwaitOuraPeripheral(preferredId: peripheralId, timeoutSeconds: 15) else {
            throw RingSessionError.responseTimeout("No Oura ring re-appeared in BLE scan after reset. Place ring on charger and verify Settings -> Bluetooth.")
        }

        try await Task.sleep(nanoseconds: 300_000_000)
        do {
            let actualId = try await connect(to: targetId, timeoutSeconds: 45)
            try await claimAndSetAuthKey(authKey16)
            return actualId
        } catch BLETransportError.stalePairingInformation(let badId, let detail) {
            throw RingSessionError.postResetPairingConflict(peripheralId: badId, detail: detail)
        }
    }

    // MARK: - History Sync (`ExtGetEvent` 0x2f 0x41 with `GetEvent` 0x10 fallback)

    public func syncAllEvents(
        sinceRingTimeMs startMs: UInt64 = 0,
        resolver: RingTimeResolver,
        preferExtGetEvent: Bool = true
    ) async throws -> SyncBatchOutput {
        var mutableResolver = resolver
        var allRawPackets: [Data] = []
        var allDecoded: [DecodedRingRecord] = []
        var cursorMs = startMs
        var sleepProgress: UInt8 = 0
        var usedExt = preferExtGetEvent
        var safetyIterations = 0

        if preferExtGetEvent {
            while safetyIterations < 2000 {
                safetyIterations += 1
                do {
                    let (frames, conf) = try await fetchExtEventBatch(bufferId: 0, sinceTimestampMs: cursorMs)
                    sleepProgress = conf.sleepProgress
                    var batchMaxRingMs: Int64 = Int64(cursorMs)
                    var decodedInBatch = 0
                    for frame in frames {
                        if let rec = RingRecordDecoder.decode(rawBytes: frame, resolver: &mutableResolver),
                           let env = RingRecordDecoder.parseEnvelope(from: frame) {
                            allRawPackets.append(frame)
                            allDecoded.append(rec)
                            decodedInBatch += 1
                            if env.ringTimeMs > batchMaxRingMs { batchMaxRingMs = env.ringTimeMs }
                        }
                    }
                    log(.init(
                        direction: "INFO",
                        note: "ExtGetEvent batch #\(safetyIterations): confEvents=\(conf.eventCount), unpacked=\(frames.count), decoded=\(decodedInBatch), maxRingMs=\(batchMaxRingMs), bytesLeft=\(conf.bytesLeft)"
                    ))
                    if conf.bytesLeft == 0 || conf.eventCount == 0 {
                        break
                    }
                    // Advance cursor strictly past highest seen ring time in batch
                    if !frames.isEmpty && batchMaxRingMs >= Int64(cursorMs) {
                        cursorMs = UInt64(batchMaxRingMs) + 1
                    } else {
                        log(.init(direction: "WARN", note: "ExtGetEvent stopping early: cursorMs=\(cursorMs) did not advance (unpacked=\(frames.count), maxRingMs=\(batchMaxRingMs), bytesLeft=\(conf.bytesLeft))"))
                        break
                    }
                } catch RingSessionError.commandRejected(let tag, _) where tag == 0x2f {
                    usedExt = false
                    break
                }
            }
        }

        if !usedExt {
            var cursorDs = UInt32(clamping: startMs / 100)
            var classicIter = 0
            while classicIter < 2000 {
                classicIter += 1
                let (frames, conf) = try await fetchClassicEventBatch(sinceDeciseconds: cursorDs)
                sleepProgress = conf.sleepProgress
                var maxDs = cursorDs
                for frame in frames {
                    if let rec = RingRecordDecoder.decode(rawBytes: frame, resolver: &mutableResolver),
                       let env = RingRecordDecoder.parseEnvelope(from: frame) {
                        allRawPackets.append(frame)
                        allDecoded.append(rec)
                        if env.ringTimeDeciseconds > maxDs { maxDs = env.ringTimeDeciseconds }
                    }
                }
                if conf.bytesLeft == 0 || conf.eventCount == 0 || maxDs <= cursorDs {
                    break
                }
                cursorDs = maxDs &+ 1
            }
        }

        return SyncBatchOutput(
            rawPackets: allRawPackets,
            records: allDecoded,
            updatedResolver: mutableResolver,
            sleepProgress: sleepProgress,
            usedExtGetEvent: usedExt
        )
    }

    private func fetchExtEventBatch(bufferId: UInt8, sinceTimestampMs: UInt64) async throws -> ([Data], ExtGetEventConfirmation) {
        extAccumulator.reset()
        extBatchChunkCount = 0
        collectedSyncPackets.removeAll(keepingCapacity: true)
        extConfirmed = nil
        isSyncingEvents = true
        defer { isSyncingEvents = false }

        let cmd = RingCommands.extGetEvent(bufferId: bufferId, sinceTimestampMs: sinceTimestampMs)
        _ = try await sendAndAwaitCondition(cmd, label: "ExtGetEvent(sinceMs=\(sinceTimestampMs))", timeoutSeconds: 120) { pkt in
            if pkt.count >= 3 && pkt[0] == 0x2f && pkt[2] == 0x42 {
                self.extConfirmed = RingCommands.parseExtGetEventConfirmation(pkt)
                return self.extConfirmed != nil
            }
            return false
        }
        guard let conf = extConfirmed else {
            throw RingSessionError.invalidResponse("Missing ExtGetEvent 0x42 confirmation")
        }
        if extAccumulator.bufferedByteCount > 0 || extAccumulator.lastBatchCrcFailureCount > 0 || extAccumulator.lastBatchMalformedCount > 0 {
            log(.init(
                direction: "WARN",
                note: "ExtGetEvent batch stats: chunks=\(extBatchChunkCount) envs=\(extAccumulator.lastBatchEnvelopeCount) crcErr=\(extAccumulator.lastBatchCrcFailureCount) malformed=\(extAccumulator.lastBatchMalformedCount) leftoverBytes=\(extAccumulator.bufferedByteCount)"
            ))
        }
        return (collectedSyncPackets, conf)
    }

    private func fetchClassicEventBatch(sinceDeciseconds: UInt32) async throws -> ([Data], GetEventConfirmation) {
        collectedSyncPackets.removeAll(keepingCapacity: true)
        classicConfirmed = nil
        isSyncingEvents = true
        defer { isSyncingEvents = false }

        let cmd = RingCommands.getEvent(sinceDeciseconds: sinceDeciseconds)
        _ = try await sendAndAwaitCondition(cmd, label: "GetEvent(sinceDs=\(sinceDeciseconds))", timeoutSeconds: 90) { pkt in
            if pkt.first == 0x11 {
                self.classicConfirmed = RingCommands.parseGetEventConfirmation(pkt)
                return self.classicConfirmed != nil
            }
            return false
        }
        guard let conf = classicConfirmed else {
            throw RingSessionError.invalidResponse("Missing GetEvent 0x11 confirmation")
        }
        return (collectedSyncPackets, conf)
    }

    // MARK: - Command / Notification Routing

    private var lastMatchedPacket: Data?

    private func sendAndAwaitSingle(
        _ payload: Data,
        label: String,
        timeoutSeconds: TimeInterval = 12,
        matcher: @escaping (Data) -> Bool
    ) async throws -> Data {
        try await sendAndAwaitCondition(payload, label: label, timeoutSeconds: timeoutSeconds, matcher: matcher)
        guard let pkt = lastMatchedPacket else {
            throw RingSessionError.responseTimeout(label)
        }
        return pkt
    }

    private func sendAndAwaitCondition(
        _ payload: Data,
        label: String,
        timeoutSeconds: TimeInterval,
        matcher: @escaping (Data) -> Bool
    ) async throws {
        lastMatchedPacket = nil
        log(.init(direction: "TX", data: payload, note: label))
        let reqTag = payload.first ?? 0

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await self.performSingleExchange(payload: payload, reqTag: reqTag, matcher: matcher)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await self.log(.init(direction: "ERR", data: payload, note: "Timeout (\(Int(timeoutSeconds))s) waiting for \(label)"))
                await self.failPendingRequest(RingSessionError.responseTimeout(label))
                throw RingSessionError.responseTimeout(label)
            }
            do {
                try await group.next()
                group.cancelAll()
            } catch {
                await self.failPendingRequest(error)
                group.cancelAll()
                throw error
            }
        }
    }

    private func performSingleExchange(
        payload: Data,
        reqTag: UInt8,
        matcher: @escaping (Data) -> Bool
    ) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.activeMatcher = { pkt in
                if let unsupported = RingCommands.unsupportedCommandTag(in: pkt), unsupported == reqTag {
                    return true
                }
                if RingCommands.authFailureIndicationReason(in: pkt) != nil {
                    return true
                }
                return matcher(pkt)
            }
            self.pendingContinuation = cont
            do {
                try self.transport.write(payload)
            } catch {
                self.activeMatcher = nil
                let c = self.pendingContinuation
                self.pendingContinuation = nil
                c?.resume(throwing: error)
            }
        }
        if let pkt = self.lastMatchedPacket {
            if let unsupported = RingCommands.unsupportedCommandTag(in: pkt), unsupported == reqTag {
                log(.init(direction: "ERR", data: pkt, note: String(format: "Unsupported cmd 0x%02X", reqTag)))
                throw RingSessionError.commandRejected(tag: reqTag, reason: "Unsupported (0x30)")
            }
            if let authReason = RingCommands.authFailureIndicationReason(in: pkt) {
                log(.init(direction: "ERR", data: pkt, note: "Auth failure indication reason=\(authReason)"))
                throw RingSessionError.commandRejected(tag: 0x2f, reason: "Auth failure reason \(authReason)")
            }
        }
    }

    private func failPendingRequest(_ error: Error) {
        activeMatcher = nil
        if let cont = pendingContinuation {
            pendingContinuation = nil
            cont.resume(throwing: error)
        }
    }

    private func handleIncomingPacket(_ data: Data) {
        let tag = data.first ?? 0

        // Accumulate ExtGetEvent wire-format envelope chunks (`0x2f len 0x43 ...`, plus legacy `0x41`)
        if isSyncingEvents && data.count >= 3 && tag == 0x2f && (data[2] == 0x43 || data[2] == 0x41) {
            extBatchChunkCount += 1
            if extBatchChunkCount == 1 || extBatchChunkCount % 25 == 0 {
                log(.init(direction: "RX", data: data, note: "\(describeIncomingPacket(data)) [chunk #\(extBatchChunkCount)]"))
            }
            let declaredEnd = min(data.count, Int(data[1]) + 2)
            if declaredEnd > 3 {
                let chunk = data.subdata(in: 3..<declaredEnd)
                let frames = extAccumulator.appendEnvelopeChunk(chunk)
                collectedSyncPackets.append(contentsOf: frames)
            }
            return
        }

        log(.init(direction: "RX", data: data, note: describeIncomingPacket(data)))

        // Accumulate classic GetEvent event frames (`0x41..0x8c` or `0xfd`) while syncing
        if isSyncingEvents && (tag >= 0x41) {
            collectedSyncPackets.append(data)
            return
        }

        // Passive listeners (Battery, FeatureStatus notifications, Live On-Demand)
        if tag == 0x0d, let b = RingCommands.parseBatteryLevelResponse(data) {
            batteryHandler?(b)
        } else if tag == 0x2f, data.count >= 4, data[2] == 0x21 || data[2] == 0x25,
                  let fs = RingCommands.parseFeatureStatusResponse(data) {
            featureStatusHandler?(fs)
        } else if tag == RingEventType.apiOnDemandMeas.rawValue && !isSyncingEvents {
            let bpm = data.count > 6 ? Int(data[6]) : (data.count > 2 ? Int(data[2]) : 0)
            let qual = data.count > 7 ? data[7] : 0
            liveHandler?(LiveTelemetrySnapshot(
                timestamp: Date(),
                heartRateBpm: bpm > 20 ? bpm : nil,
                quality: qual,
                ibiMs: nil,
                rawPacketHex: FramingHelpers.spacedHexString(data)
            ))
        } else if tag == 0x2f, data.count >= 5, data[2] == 0x28 {
            // Feature subscription live values push (`0x2f len 0x28 capId ...`)
            liveHandler?(LiveTelemetrySnapshot(
                timestamp: Date(),
                heartRateBpm: nil,
                quality: data[3],
                ibiMs: nil,
                rawPacketHex: FramingHelpers.spacedHexString(data)
            ))
        }

        if let matcher = activeMatcher, matcher(data) {
            lastMatchedPacket = data
            activeMatcher = nil
            let cont = pendingContinuation
            pendingContinuation = nil
            cont?.resume(returning: ())
        }
    }

    private func describeIncomingPacket(_ data: Data) -> String {
        guard let tag = data.first else { return "Empty RX" }
        switch tag {
        case 0x09: return "FirmwareVersion (0x09, \(data.count)B)"
        case 0x0d: return "BatteryLevel (0x0d, \(data.count)B)"
        case 0x11: return "GetEventConfirm (0x11, \(data.count)B)"
        case 0x13: return "SyncTimeResp (0x13, \(data.count)B)"
        case 0x19: return "ProductInfo (0x19, \(data.count)B)"
        case 0x1b: return "ResetMemoryResp (0x1b status=\(data.count >= 3 ? String(data[2]) : "?"))"
        case 0x25: return "SetAuthKeyResp (0x25 status=\(data.count >= 3 ? String(data[2]) : "?"))"
        case 0x2f:
            let sub = data.count >= 3 ? data[2] : 0
            switch sub {
            case 0x02: return "CapabilitiesResp (2f:02, \(data.count)B)"
            case 0x04: return "BundlingResp (2f:04, \(data.count)B)"
            case 0x21: return "FeatureStatus (2f:21, \(data.count)B)"
            case 0x23: return "SetFeatureModeResp (2f:23)"
            case 0x25: return "FeatureLatest (2f:25, \(data.count)B)"
            case 0x28: return "FeatureLivePush (2f:28, \(data.count)B)"
            case 0x2c: return "AuthNonce (2f:2c, \(data.count)B)"
            case 0x2e: return "AuthenticateResp (2f:2e status=\(data.count >= 4 ? String(data[3]) : "?"))"
            case 0x2f: return "AuthFailureInd (2f:2f reason=\(data.count >= 4 ? String(data[3]) : "?"))"
            case 0x41: return "ExtGetEventChunk (2f:41, \(data.count)B)"
            case 0x42: return "ExtGetEventConfirm (2f:42, \(data.count)B)"
            case 0x43: return "ExtGetEventData (2f:43, \(data.count)B)"
            default: return String(format: "Extended 0x2F:0x%02X (%dB)", sub, data.count)
            }
        case 0x30:
            return String(format: "Unsupported (0x30 cmd=0x%02X)", data.count >= 3 ? data[2] : 0)
        default:
            if let ev = RingEventType(rawValue: tag) {
                return "\(ev.displayName) (0x\(String(format: "%02X", tag)), \(data.count)B)"
            }
            return String(format: "Tag 0x%02X (%dB)", tag, data.count)
        }
    }

    private func log(_ entry: ProtocolLogEntry) {
        logHandler?(entry)
    }
}
