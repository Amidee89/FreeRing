import Foundation
import CoreBluetooth

public struct DiscoveredRingPeripheral: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let isAlreadyConnectedBySystem: Bool
    public let advertisedServiceUUIDs: [String]
    public let manufacturerDataHex: String
    public let isProbableOura: Bool
    public let isConnectable: Bool
    public let lastSeenAt: Date

    public var ouraAdvertisement: OuraManufacturerAdvertisement? {
        OuraManufacturerAdvertisement.parse(manufacturerDataHex: manufacturerDataHex)
    }

    public init(
        id: UUID,
        name: String,
        rssi: Int,
        isAlreadyConnectedBySystem: Bool = false,
        advertisedServiceUUIDs: [String] = [],
        manufacturerDataHex: String = "",
        isProbableOura: Bool = true,
        isConnectable: Bool = true,
        lastSeenAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.isAlreadyConnectedBySystem = isAlreadyConnectedBySystem
        self.advertisedServiceUUIDs = advertisedServiceUUIDs
        self.manufacturerDataHex = manufacturerDataHex
        self.isProbableOura = isProbableOura
        self.isConnectable = isConnectable
        self.lastSeenAt = lastSeenAt
    }
}

public enum BLEConnectionPhase: String, Equatable, Sendable {
    case poweredOff
    case unauthorized
    case disconnected
    case scanning
    case connecting
    case discoveringServices
    case ready
}

public enum BLETransportError: Error, LocalizedError, Equatable {
    case bluetoothUnavailable(CBManagerState)
    case peripheralNotFound(UUID)
    case notConnected
    case characteristicsMissing
    case stalePairingInformation(UUID, String)
    case timeout(String)
    case connectionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .bluetoothUnavailable(let st): return "Bluetooth unavailable (\(BLETransport.stateName(st)))"
        case .peripheralNotFound(let id): return "Ring peripheral \(id.uuidString) not found"
        case .notConnected: return "Not connected to ring"
        case .characteristicsMissing: return "Oura GATT characteristics (98ed0002/0003) missing"
        case .stalePairingInformation(_, let detail):
            return "Stale iOS Bluetooth pairing (\(detail)). Open iOS Settings -> Bluetooth, tap (i) next to your Oura ring, choose Forget This Device, then claim again."
        case .timeout(let msg): return "BLE timeout: \(msg)"
        case .connectionFailed(let msg): return "BLE connection failed: \(msg)"
        }
    }
}

/// CoreBluetooth transport managing unfiltered/service discovery, rotating-RPA failover,
/// safe peripheral retention during cancellation, property-aware GATT selection, and detailed logging.
public final class BLETransport: NSObject, @unchecked Sendable {
    public var onPhaseChanged: (@Sendable (BLEConnectionPhase) -> Void)?
    public var onDiscoveredPeripheralsChanged: (@Sendable ([DiscoveredRingPeripheral]) -> Void)?
    public var onPacketReceived: (@Sendable (Data) -> Void)?
    public var onDisconnected: (@Sendable (Error?) -> Void)?
    public var onLog: (@Sendable (String) -> Void)?

    private let queue = DispatchQueue(label: "com.freering.ble", qos: .userInitiated)
    private var central: CBCentralManager!
    private var peripheralsById: [UUID: CBPeripheral] = [:]
    private var cancellingPeripherals: [UUID: CBPeripheral] = [:]
    private var discoveredById: [UUID: DiscoveredRingPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?

    private var connectContinuations: [CheckedContinuation<UUID, Error>] = []
    private var connectAttemptToken: UUID?
    private var connectRetryGeneration: Int = 0
    private var connectTimeoutSeconds: TimeInterval = 45
    private var autoConnectOuraArmed: Bool = false
    private var stalledWaitingForPairingMode: Bool = false
    private var lastAttemptedOuraAdv: OuraManufacturerAdvertisement?

    private var powerWaiters: [CheckedContinuation<CBManagerState, Never>] = []
    private var discoveryWaiters: [(waiterId: UUID, preferredId: UUID?, cont: CheckedContinuation<UUID?, Never>)] = []
    private var cachedState: CBManagerState = .unknown
    private var wantsScan: Bool = false
    private var wantsSystemConnectedCheck: Bool = false
    private var loggedDiscoveredInScan: Set<UUID> = []
    private var lastOuraAdvLogAt: [UUID: Date] = [:]
    private var lastEmitDate: Date = .distantPast

    // Intentionally empty (nil options): app already declares bluetooth-central background mode,
    // and passing nil avoids any OS-specific connect-option parameter rejections on unbonded RPAs.
    private var cleanConnectOptions: [String: Any]? { nil }

    public override init() {
        super.init()
        var options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: true]
        #if os(iOS)
        if let bgModes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
           bgModes.contains("bluetooth-central") {
            options[CBCentralManagerOptionRestoreIdentifierKey] = RingConstants.restoreIdentifier
        }
        #endif
        central = CBCentralManager(delegate: self, queue: queue, options: options)
    }

    public static func stateName(_ state: CBManagerState) -> String {
        switch state {
        case .unknown: return "unknown"
        case .resetting: return "resetting"
        case .unsupported: return "unsupported"
        case .unauthorized: return "unauthorized"
        case .poweredOff: return "poweredOff"
        case .poweredOn: return "poweredOn"
        @unknown default: return "state(\(state.rawValue))"
        }
    }

    public func currentBluetoothState() async -> CBManagerState {
        await withCheckedContinuation { cont in
            queue.async {
                if self.central.state == .poweredOn || self.central.state == .poweredOff || self.central.state == .unauthorized || self.central.state == .unsupported {
                    cont.resume(returning: self.central.state)
                } else {
                    self.powerWaiters.append(cont)
                }
            }
        }
    }

    public func startScanning(includeConnectedSystemRings: Bool = true) {
        queue.async {
            self.wantsScan = true
            self.wantsSystemConnectedCheck = includeConnectedSystemRings
            self.loggedDiscoveredInScan.removeAll()
            self.lastOuraAdvLogAt.removeAll()
            self.discoveredById.removeAll()

            if includeConnectedSystemRings && self.central.state == .poweredOn {
                self.discoverSystemConnectedPeripherals()
            }
            self.emitDiscovered(force: true)

            self.onLog?("startScanning: state=\(Self.stateName(self.central.state)) sysConnected=\(self.discoveredById.count) retainedHandles=\(self.peripheralsById.count)")
            guard self.central.state == .poweredOn else {
                self.onLog?("[ERR] startScanning deferred — CentralManager not poweredOn yet (\(Self.stateName(self.central.state)))")
                return
            }
            self.beginUnfilteredAirScan()
        }
    }

    private func discoverSystemConnectedPeripherals() {
        let ringConnected = central.retrieveConnectedPeripherals(withServices: [RingConstants.serviceUUID])
        for p in ringConnected {
            recordSystemConnected(p, services: [RingConstants.serviceUUID.uuidString], forceOura: true)
        }
        let otherConnected = central.retrieveConnectedPeripherals(withServices: [
            RingConstants.dfuServiceUUID,
            RingConstants.legacyDfuServiceUUID,
            RingConstants.deviceInformationServiceUUID,
            RingConstants.batteryServiceUUID
        ])
        for p in otherConnected where discoveredById[p.identifier] == nil {
            let isOuraName = (p.name ?? "").localizedCaseInsensitiveContains("oura")
                || (p.name ?? "").localizedCaseInsensitiveContains("dfutarg")
            recordSystemConnected(p, services: [], forceOura: isOuraName)
        }
    }

    private func recordSystemConnected(_ p: CBPeripheral, services: [String], forceOura: Bool) {
        peripheralsById[p.identifier] = p
        let displayName = (p.name?.isEmpty == false ? p.name! : "System Device")
        let item = DiscoveredRingPeripheral(
            id: p.identifier,
            name: displayName,
            rssi: -45,
            isAlreadyConnectedBySystem: true,
            advertisedServiceUUIDs: services,
            manufacturerDataHex: "",
            isProbableOura: forceOura,
            isConnectable: true,
            lastSeenAt: Date()
        )
        discoveredById[p.identifier] = item
        onLog?("System-connected peripheral: \(displayName) (\(p.identifier.uuidString)) probableOura=\(forceOura)")
    }

    private func beginUnfilteredAirScan() {
        onPhaseChanged?(.scanning)
        onLog?("Starting unfiltered BLE scan (withServices: nil, allowDuplicates: true)")
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    private func beginFocusedOuraScan() {
        onPhaseChanged?(.scanning)
        onLog?("Starting focused Oura service scan (withServices: [98ed0001], allowDuplicates: true)")
        central.scanForPeripherals(
            withServices: [RingConstants.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    public func stopScanning() {
        queue.async {
            self.wantsScan = false
            self.autoConnectOuraArmed = false
            self.onLog?("Stopping BLE scan")
            if self.central.state == .poweredOn {
                self.central.stopScan()
            }
            if self.activePeripheral?.state != .connected && self.connectContinuations.isEmpty {
                self.onPhaseChanged?(self.central.state == .poweredOn ? .disconnected : self.mappedPhase(for: self.central.state))
            }
        }
    }

    /// Cancels any active connection safely (retaining CBPeripheral until CoreBluetooth confirms teardown)
    /// and clears discovery tables so subsequent scans pick up fresh RPAs cleanly.
    public func clearCachedPeripherals() {
        queue.async {
            self.wantsScan = false
            self.wantsSystemConnectedCheck = false
            self.autoConnectOuraArmed = false
            self.connectAttemptToken = nil
            self.connectRetryGeneration += 1
            if self.central.state == .poweredOn {
                self.central.stopScan()
            }
            if let p = self.activePeripheral {
                self.cancelPeripheralSafely(p)
            }
            self.activePeripheral = nil
            self.writeChar = nil
            self.notifyChar = nil
            self.peripheralsById.removeAll()
            self.discoveredById.removeAll()
            self.loggedDiscoveredInScan.removeAll()
            self.lastOuraAdvLogAt.removeAll()
            self.emitDiscovered(force: true)
            self.resolveConnectWaiters(with: .failure(BLETransportError.connectionFailed("BLE cache cleared")))
            self.onLog?("Cleared BLE cache & retained cancelling handles (\(self.cancellingPeripherals.count) pending)")
            self.onPhaseChanged?(self.mappedPhase(for: self.central.state))
        }
    }

    private func cancelPeripheralSafely(_ p: CBPeripheral) {
        cancellingPeripherals[p.identifier] = p
        p.delegate = nil
        onLog?("Cancelling CoreBluetooth connection for \(p.identifier.uuidString) (state=\(p.state.rawValue))")
        central.cancelPeripheralConnection(p)
    }

    /// Starts a fresh unfiltered BLE scan and returns the first matching peripheral seen before `timeoutSeconds`.
    public func scanAndAwaitOuraPeripheral(
        preferredId: UUID?,
        timeoutSeconds: TimeInterval = 15
    ) async -> UUID? {
        let waiterId = UUID()
        return await withCheckedContinuation { (cont: CheckedContinuation<UUID?, Never>) in
            self.queue.async {
                self.discoveryWaiters.append((waiterId: waiterId, preferredId: preferredId, cont: cont))
                self.wantsScan = true
                self.loggedDiscoveredInScan.removeAll()
                self.lastOuraAdvLogAt.removeAll()
                self.discoveredById.removeAll()
                self.emitDiscovered(force: true)
                self.onLog?("Awaiting re-advertised Oura ring (preferred=\(preferredId?.uuidString ?? "any"), timeout=\(Int(timeoutSeconds))s)")
                if self.central.state == .poweredOn {
                    self.beginUnfilteredAirScan()
                }
            }
            self.queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                if let idx = self.discoveryWaiters.firstIndex(where: { $0.waiterId == waiterId }) {
                    let removed = self.discoveryWaiters.remove(at: idx)
                    self.onLog?("[ERR] Timed out waiting for post-reset ring advertisement after \(Int(timeoutSeconds))s")
                    removed.cont.resume(returning: nil)
                }
            }
        }
    }

    /// Connects directly to `identifier` with a clean `stopScan()` -> quiet `4.0s` `connect()` window.
    /// If the target is an Oura ring whose RPA rotated before connection landed (or `allowOuraFallbackScan` is true),
    /// cycles cleanly through focused `98ed0001` scans + 0ms `stopScan -> connect` windows until `timeoutSeconds`.
    @discardableResult
    public func connect(
        to identifier: UUID,
        timeoutSeconds: TimeInterval = 45,
        allowOuraFallbackScan: Bool = false
    ) async throws -> UUID {
        let state = await currentBluetoothState()
        guard state == .poweredOn else {
            onLog?("[ERR] connect aborted — Bluetooth state=\(Self.stateName(state))")
            throw BLETransportError.bluetoothUnavailable(state)
        }

        if let readyId = connectedReadyPeripheralId(), readyId == identifier {
            onLog?("Reusing existing ready GATT connection to \(identifier.uuidString)")
            return readyId
        }

        let attemptToken = UUID()
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: UUID.self) { group in
                group.addTask {
                    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UUID, Error>) in
                        self.queue.async {
                            self.wantsScan = false
                            self.autoConnectOuraArmed = false
                            self.stalledWaitingForPairingMode = false
                            self.lastAttemptedOuraAdv = nil
                            self.connectAttemptToken = attemptToken
                            self.connectRetryGeneration += 1
                            self.connectTimeoutSeconds = timeoutSeconds
                            let gen = self.connectRetryGeneration

                            let peripheral: CBPeripheral
                            if let cached = self.peripheralsById[identifier] {
                                peripheral = cached
                            } else {
                                let retrieved = self.central.retrievePeripherals(withIdentifiers: [identifier])
                                if let first = retrieved.first {
                                    peripheral = first
                                    self.peripheralsById[identifier] = first
                                } else if allowOuraFallbackScan {
                                    self.connectContinuations.append(cont)
                                    self.autoConnectOuraArmed = true
                                    self.loggedDiscoveredInScan.removeAll()
                                    self.lastOuraAdvLogAt.removeAll()
                                    self.onLog?("Peripheral \(identifier.uuidString) not cached — falling back to focused 98ed0001 scan")
                                    self.beginFocusedOuraScan()
                                    return
                                } else {
                                    self.onLog?("[ERR] connect failed — peripheral \(identifier.uuidString) not in cache or CoreBluetooth retrievePeripherals")
                                    cont.resume(throwing: BLETransportError.peripheralNotFound(identifier))
                                    return
                                }
                            }

                            self.connectContinuations.append(cont)
                            let meta = self.discoveredById[identifier]
                            self.beginConnectOnDiscoveredPeripheral(
                                peripheral,
                                reason: "manual target conn=\(meta?.isConnectable.description ?? "?")",
                                attemptToken: attemptToken,
                                retryGeneration: gen,
                                allowOuraRescanOnStall: meta?.isProbableOura ?? allowOuraFallbackScan
                            )
                        }
                    }
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    var timeoutReason = "Timed out after \(Int(timeoutSeconds))s waiting for didConnect. Toggle Bluetooth Off/On in iOS Settings, reseat ring on charger for 5s, and ensure the official Oura app is closed."
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        self.queue.async {
                            if let adv = self.lastAttemptedOuraAdv, adv.requiresPairingActivation {
                                timeoutReason = self.pairingModeRequiredMessage(for: adv)
                            }
                            if self.connectAttemptToken == attemptToken {
                                self.abortPendingConnect(reason: timeoutReason)
                            }
                            c.resume()
                        }
                    }
                    throw BLETransportError.timeout(timeoutReason)
                }
                let connectedId = try await group.next()!
                group.cancelAll()
                return connectedId
            }
        } onCancel: {
            self.queue.async {
                if self.connectAttemptToken == attemptToken {
                    self.abortPendingConnect(reason: "Connection attempt cancelled")
                }
            }
        }
    }

    /// Uses the 0ms pattern: focused service scan `[98ed0001]` -> `stopScan()` -> quiet `4.0s` `connect()`,
    /// cycling cleanly if a ring rotated its RPA before `CONNECT_IND` succeeded.
    @discardableResult
    public func connectNextOuraImmediately(timeoutSeconds: TimeInterval = 45) async throws -> UUID {
        let state = await currentBluetoothState()
        guard state == .poweredOn else {
            onLog?("[ERR] autoConnect aborted — Bluetooth state=\(Self.stateName(state))")
            throw BLETransportError.bluetoothUnavailable(state)
        }
        if let readyId = connectedReadyPeripheralId() {
            return readyId
        }

        let attemptToken = UUID()
        return try await withThrowingTaskGroup(of: UUID.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UUID, Error>) in
                    self.queue.async {
                        self.connectAttemptToken = attemptToken
                        self.connectRetryGeneration += 1
                        self.connectTimeoutSeconds = timeoutSeconds
                        self.stalledWaitingForPairingMode = false
                        self.lastAttemptedOuraAdv = nil
                        self.connectContinuations.append(cont)

                        if let sys = self.central.retrieveConnectedPeripherals(withServices: [RingConstants.serviceUUID]).first {
                            self.peripheralsById[sys.identifier] = sys
                            self.recordSystemConnected(sys, services: [RingConstants.serviceUUID.uuidString], forceOura: true)
                            self.emitDiscovered(force: true)
                            self.autoConnectOuraArmed = false
                            self.beginConnectOnDiscoveredPeripheral(
                                sys,
                                reason: "system-connected fast path",
                                attemptToken: attemptToken,
                                retryGeneration: self.connectRetryGeneration,
                                allowOuraRescanOnStall: true
                            )
                            return
                        }

                        self.autoConnectOuraArmed = true
                        self.wantsScan = false
                        self.loggedDiscoveredInScan.removeAll()
                        self.lastOuraAdvLogAt.removeAll()
                        self.onLog?("Instant Auto-Connect armed (focused 98ed0001 scan -> stopScan -> quiet 4.0s connect cycles)")
                        self.beginFocusedOuraScan()
                    }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                var timeoutReason = "Timed out after \(Int(timeoutSeconds))s waiting for didConnect. Toggle Bluetooth Off/On in iOS Settings, reseat ring on charger for 5s, and force-close the official Oura app."
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    self.queue.async {
                        if let adv = self.lastAttemptedOuraAdv, adv.requiresPairingActivation {
                            timeoutReason = self.pairingModeRequiredMessage(for: adv)
                        }
                        if self.connectAttemptToken == attemptToken {
                            self.abortPendingConnect(reason: timeoutReason)
                        }
                        c.resume()
                    }
                }
                throw BLETransportError.timeout(timeoutReason)
            }
            let connectedId = try await group.next()!
            group.cancelAll()
            return connectedId
        }
    }

    private func beginConnectOnDiscoveredPeripheral(
        _ peripheral: CBPeripheral,
        reason: String,
        attemptToken: UUID,
        retryGeneration: Int,
        allowOuraRescanOnStall: Bool
    ) {
        if central.state == .poweredOn {
            central.stopScan()
        }
        if let prev = activePeripheral, prev.identifier != peripheral.identifier {
            cancelPeripheralSafely(prev)
        }
        activePeripheral = peripheral
        writeChar = nil
        notifyChar = nil
        peripheral.delegate = self
        if let adv = discoveredById[peripheral.identifier]?.ouraAdvertisement {
            lastAttemptedOuraAdv = adv
        }
        onPhaseChanged?(.connecting)
        onLog?("stopScan() -> central.connect(\(peripheral.identifier.uuidString), options=nil) [\(reason)] state=\(peripheral.state.rawValue)")
        central.connect(peripheral, options: cleanConnectOptions)

        if allowOuraRescanOnStall {
            queue.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                guard let self,
                      self.connectAttemptToken == attemptToken,
                      self.connectRetryGeneration == retryGeneration,
                      let cur = self.activePeripheral,
                      cur.state != .connected,
                      !self.connectContinuations.isEmpty else { return }
                let nextGen = self.connectRetryGeneration + 1
                self.connectRetryGeneration = nextGen
                let curAdv = self.discoveredById[cur.identifier]?.ouraAdvertisement ?? self.lastAttemptedOuraAdv
                if let curAdv, curAdv.requiresPairingActivation {
                    self.stalledWaitingForPairingMode = true
                    self.onLog?("[WARN] Quiet 4.0s connect expired on \(cur.identifier.uuidString) with \(curAdv.summaryDescription). Unbonded Gen 4 rings reject links (HCI 0x15) until Pairing Mode activates. Holding scan passively until pairing=ON (or reset=ON) instead of hammering connect...")
                } else {
                    self.onLog?("Quiet 4.0s connect window expired on \(cur.identifier.uuidString); cancelling & starting fresh 98ed0001 scan for next live RPA")
                }
                self.cancelPeripheralSafely(cur)
                self.activePeripheral = nil
                self.autoConnectOuraArmed = true
                self.beginFocusedOuraScan()
            }
        }
    }

    private func pairingModeRequiredMessage(for adv: OuraManufacturerAdvertisement) -> String {
        "Oura \(adv.hardwareDisplayName) is advertising \(adv.summaryDescription) with Pairing Mode OFF. Unbonded Gen 4 rings reject connections (HCI 0x15) until Pairing Mode is activated: lift the ring off its charger and place it back on again until a white light pulses slowly, then connect."
    }

    private func abortPendingConnect(reason: String) {
        connectAttemptToken = nil
        connectRetryGeneration += 1
        autoConnectOuraArmed = false
        stalledWaitingForPairingMode = false
        wantsScan = false
        if central.state == .poweredOn {
            central.stopScan()
        }
        onLog?("[ERR] \(reason)")
        if let p = activePeripheral {
            cancelPeripheralSafely(p)
            activePeripheral = nil
        }
        onPhaseChanged?(.disconnected)
        resolveConnectWaiters(with: .failure(BLETransportError.timeout(reason)))
    }

    public func disconnect() {
        queue.async {
            self.wantsScan = false
            self.autoConnectOuraArmed = false
            self.stalledWaitingForPairingMode = false
            self.lastAttemptedOuraAdv = nil
            self.connectAttemptToken = nil
            self.connectRetryGeneration += 1
            if self.central.state == .poweredOn {
                self.central.stopScan()
            }
            self.onLog?("Disconnecting active peripheral \(self.activePeripheral?.identifier.uuidString ?? "none")")
            if let p = self.activePeripheral {
                self.cancelPeripheralSafely(p)
                self.activePeripheral = nil
            }
            self.writeChar = nil
            self.notifyChar = nil
            self.onPhaseChanged?(.disconnected)
        }
    }

    public func write(_ data: Data) throws {
        var thrownError: Error?
        queue.sync {
            guard let p = self.activePeripheral, let wc = self.writeChar else {
                thrownError = self.activePeripheral == nil ? BLETransportError.notConnected : BLETransportError.characteristicsMissing
                return
            }
            let writeType: CBCharacteristicWriteType = wc.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
            let maxLen = max(20, p.maximumWriteValueLength(for: writeType))
            var offset = 0
            while offset < data.count {
                let chunkLen = min(maxLen, data.count - offset)
                let slice = data.subdata(in: offset..<(offset + chunkLen))
                p.writeValue(slice, for: wc, type: writeType)
                offset += chunkLen
            }
            if data.isEmpty {
                p.writeValue(Data(), for: wc, type: writeType)
            }
        }
        if let thrownError {
            onLog?("[ERR] write failed: \(thrownError.localizedDescription)")
            throw thrownError
        }
    }

    public func connectedReadyPeripheralId() -> UUID? {
        queue.sync {
            guard let p = activePeripheral, p.state == .connected, writeChar != nil, notifyChar != nil else {
                return nil
            }
            return p.identifier
        }
    }

    public func readRSSI() {
        queue.async {
            self.activePeripheral?.readRSSI()
        }
    }

    private func mappedPhase(for state: CBManagerState) -> BLEConnectionPhase {
        switch state {
        case .poweredOff: return .poweredOff
        case .unauthorized: return .unauthorized
        default: return .disconnected
        }
    }

    private func emitDiscovered(force: Bool = false) {
        let now = Date()
        if !force && now.timeIntervalSince(lastEmitDate) < 0.65 {
            return
        }
        lastEmitDate = now
        if wantsScan {
            for (uid, item) in discoveredById {
                if !item.isAlreadyConnectedBySystem && uid != activePeripheral?.identifier && now.timeIntervalSince(item.lastSeenAt) > 10.0 {
                    discoveredById.removeValue(forKey: uid)
                    if cancellingPeripherals[uid] == nil {
                        peripheralsById.removeValue(forKey: uid)
                    }
                }
            }
        }
        let sorted = discoveredById.values.sorted {
            if $0.isProbableOura != $1.isProbableOura {
                return $0.isProbableOura && !$1.isProbableOura
            }
            if $0.isAlreadyConnectedBySystem != $1.isAlreadyConnectedBySystem {
                return $0.isAlreadyConnectedBySystem && !$1.isAlreadyConnectedBySystem
            }
            if $0.rssi != $1.rssi {
                return $0.rssi > $1.rssi
            }
            return $0.name < $1.name
        }
        onDiscoveredPeripheralsChanged?(sorted)
        if !discoveryWaiters.isEmpty {
            var remaining: [(waiterId: UUID, preferredId: UUID?, cont: CheckedContinuation<UUID?, Never>)] = []
            for waiter in discoveryWaiters {
                let match = sorted.first(where: { $0.id == waiter.preferredId && $0.isProbableOura })
                    ?? sorted.first(where: { $0.isProbableOura })
                if let match {
                    onLog?("Matched post-reset peripheral: \(match.name) (\(match.id.uuidString))")
                    waiter.cont.resume(returning: match.id)
                } else {
                    remaining.append(waiter)
                }
            }
            discoveryWaiters = remaining
        }
    }

    private func resolveConnectWaiters(with result: Result<UUID, Error>) {
        let waiters = connectContinuations
        connectContinuations.removeAll()
        for w in waiters {
            w.resume(with: result)
        }
    }

    private static func isStalePairingError(_ nsErr: NSError?) -> Bool {
        guard let nsErr else { return false }
        if nsErr.domain == CBErrorDomain && nsErr.code == CBError.peerRemovedPairingInformation.rawValue {
            return true
        }
        let msg = nsErr.localizedDescription.lowercased()
        return msg.contains("peer removed pairing information")
    }

    private static func formatProperties(_ props: CBCharacteristicProperties) -> String {
        var flags: [String] = []
        if props.contains(.read) { flags.append("read") }
        if props.contains(.writeWithoutResponse) { flags.append("writeNoResp") }
        if props.contains(.write) { flags.append("write") }
        if props.contains(.notify) { flags.append("notify") }
        if props.contains(.indicate) { flags.append("indicate") }
        if props.contains(.notifyEncryptionRequired) { flags.append("notifyEnc") }
        if props.contains(.indicateEncryptionRequired) { flags.append("indicateEnc") }
        return flags.joined(separator: "|")
    }
}

extension BLETransport: CBCentralManagerDelegate {
    #if os(iOS)
    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        onLog?("willRestoreState invoked (keys: \(dict.keys.sorted().joined(separator: ", ")))")
        if let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] {
            for p in peripherals {
                peripheralsById[p.identifier] = p
                discoveredById[p.identifier] = DiscoveredRingPeripheral(
                    id: p.identifier,
                    name: p.name ?? "Restored Oura Ring",
                    rssi: -50,
                    isAlreadyConnectedBySystem: p.state == .connected,
                    isProbableOura: true,
                    isConnectable: true
                )
            }
            emitDiscovered(force: true)
        }
    }
    #endif

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        cachedState = central.state
        onLog?("CentralManager state -> \(Self.stateName(central.state)) (wantsScan=\(wantsScan))")
        let waiters = powerWaiters
        powerWaiters.removeAll()
        for w in waiters { w.resume(returning: central.state) }

        switch central.state {
        case .poweredOn:
            if activePeripheral?.state == .connected && writeChar != nil && notifyChar != nil {
                onPhaseChanged?(.ready)
            } else if wantsScan {
                if wantsSystemConnectedCheck {
                    discoverSystemConnectedPeripherals()
                    emitDiscovered(force: true)
                }
                beginUnfilteredAirScan()
            } else {
                onPhaseChanged?(.disconnected)
            }
        case .poweredOff:
            onPhaseChanged?(.poweredOff)
        case .unauthorized:
            onPhaseChanged?(.unauthorized)
        default:
            onPhaseChanged?(.disconnected)
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        peripheralsById[peripheral.identifier] = peripheral
        let advLocalName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let advName = (advLocalName?.isEmpty == false ? advLocalName : peripheral.name) ?? ""
        let svcUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
        let overflowUUIDs = (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
        let allSvcUUIDs = svcUUIDs + overflowUUIDs
        let mfgData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data ?? Data()
        let mfgHex = FramingHelpers.hexString(mfgData)
        let isConnectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? true

        let hasOuraSvc = allSvcUUIDs.contains {
            $0.caseInsensitiveCompare(RingConstants.serviceUUID.uuidString) == .orderedSame
                || $0.uppercased().hasPrefix("98ED")
                || $0.caseInsensitiveCompare(RingConstants.dfuServiceUUID.uuidString) == .orderedSame
                || $0.caseInsensitiveCompare(RingConstants.legacyDfuServiceUUID.uuidString) == .orderedSame
        }
        let hasOuraName = advName.localizedCaseInsensitiveContains("oura") || advName.localizedCaseInsensitiveContains("dfutarg")
        // Oura Health Oy Bluetooth Company ID = 0x02B2 (little-endian `b202` in manufacturer data)
        let hasOuraMfg = mfgHex.lowercased().hasPrefix("b202")
        let probableOura = hasOuraSvc || hasOuraName || hasOuraMfg

        let now = Date()
        let prev = discoveredById[peripheral.identifier]
        // Prefer retaining an already-resolved human name if an ADV_IND packet omits local name.
        let resolvedName: String = {
            if !advName.isEmpty { return advName }
            if let prev, !prev.name.hasPrefix("Unnamed BLE") { return prev.name }
            return "Unnamed BLE (\(peripheral.identifier.uuidString.prefix(8)))"
        }()
        let rssiVal = RSSI.intValue == 127 ? -99 : RSSI.intValue

        // Collapse older rotated RPAs from the exact same physical Oura ring (rings rotate ~84ms after 0x15 reject)
        let parsedAdv = OuraManufacturerAdvertisement.parse(manufacturerData: mfgData)
        var prunedOldRPA = false
        if probableOura && !mfgHex.isEmpty && peripheral.state != .connected {
            for (oldId, oldItem) in discoveredById where oldId != peripheral.identifier && !oldItem.isAlreadyConnectedBySystem && oldId != activePeripheral?.identifier {
                let sameHardware: Bool = {
                    if let fp = parsedAdv?.hardwareFingerprint,
                       let oldFp = oldItem.ouraAdvertisement?.hardwareFingerprint {
                        return fp == oldFp
                    }
                    return oldItem.manufacturerDataHex == mfgHex
                }()
                if oldItem.isProbableOura && sameHardware && now.timeIntervalSince(oldItem.lastSeenAt) > 0.02 {
                    discoveredById.removeValue(forKey: oldId)
                    if cancellingPeripherals[oldId] == nil {
                        peripheralsById.removeValue(forKey: oldId)
                    }
                    prunedOldRPA = true
                }
            }
        }

        let updated = DiscoveredRingPeripheral(
            id: peripheral.identifier,
            name: resolvedName,
            rssi: rssiVal,
            isAlreadyConnectedBySystem: peripheral.state == .connected,
            advertisedServiceUUIDs: allSvcUUIDs,
            manufacturerDataHex: mfgHex,
            isProbableOura: probableOura,
            isConnectable: isConnectable,
            lastSeenAt: now
        )
        discoveredById[peripheral.identifier] = updated

        let metadataChanged = prev == nil
            || prunedOldRPA
            || prev?.name != updated.name
            || prev?.advertisedServiceUUIDs != updated.advertisedServiceUUIDs
            || prev?.manufacturerDataHex != updated.manufacturerDataHex
            || prev?.isConnectable != updated.isConnectable

        let periodicOuraLog = probableOura && (lastOuraAdvLogAt[peripheral.identifier].map { now.timeIntervalSince($0) >= 2.0 } ?? true)
        if !loggedDiscoveredInScan.contains(peripheral.identifier) || metadataChanged || periodicOuraLog {
            loggedDiscoveredInScan.insert(peripheral.identifier)
            if probableOura { lastOuraAdvLogAt[peripheral.identifier] = now }
            if probableOura || !allSvcUUIDs.isEmpty || !advName.isEmpty {
                let svcStr = allSvcUUIDs.isEmpty ? "none" : allSvcUUIDs.joined(separator: ",")
                let mfgStr = mfgHex.isEmpty ? "none" : mfgHex
                let advStr = parsedAdv.map { " (\($0.summaryDescription))" } ?? ""
                let txPower = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber).map { " tx=\($0.intValue)" } ?? ""
                let svcDataMap = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] ?? [:]
                let svcDataStr = svcDataMap.isEmpty
                    ? ""
                    : " svcData=[\(svcDataMap.map { "\($0.key.uuidString):\(FramingHelpers.hexString($0.value))" }.sorted().joined(separator: ","))]"
                onLog?("didDiscover [\(probableOura ? "OURA" : "BLE")] \(resolvedName) id=\(peripheral.identifier.uuidString) rssi=\(rssiVal)\(txPower) conn=\(isConnectable) svcs=[\(svcStr)] mfg=\(mfgStr)\(advStr)\(svcDataStr)")
            }
        }
        emitDiscovered(force: metadataChanged)

        // 0ms instant auto-connect: immediately stopScan() then connect(p) and hold quietly for 4.0s
        if probableOura && isConnectable && autoConnectOuraArmed && !connectContinuations.isEmpty,
           let token = connectAttemptToken {
            if stalledWaitingForPairingMode && (parsedAdv?.requiresPairingActivation == true) {
                lastAttemptedOuraAdv = parsedAdv
                return
            }
            autoConnectOuraArmed = false
            stalledWaitingForPairingMode = false
            let gen = connectRetryGeneration
            beginConnectOnDiscoveredPeripheral(
                peripheral,
                reason: "0ms focused Oura adv",
                attemptToken: token,
                retryGeneration: gen,
                allowOuraRescanOnStall: true
            )
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        autoConnectOuraArmed = false
        stalledWaitingForPairingMode = false
        lastAttemptedOuraAdv = nil
        connectAttemptToken = nil
        connectRetryGeneration += 1
        if central.state == .poweredOn {
            central.stopScan()
        }
        onLog?("didConnect \(peripheral.name ?? "?") (\(peripheral.identifier.uuidString)) — discovering ALL services")
        onPhaseChanged?(.discoveringServices)
        peripheral.discoverServices(nil)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        cancellingPeripherals.removeValue(forKey: peripheral.identifier)
        let nsErr = error as NSError?
        let detail = nsErr.map { "\($0.localizedDescription) (domain=\($0.domain) code=\($0.code))" } ?? "Unknown connect error"
        guard peripheral.identifier == activePeripheral?.identifier else {
            onLog?("didFailToConnect (stale handle \(peripheral.identifier.uuidString)): \(detail)")
            return
        }
        connectAttemptToken = nil
        connectRetryGeneration += 1
        autoConnectOuraArmed = false
        if central.state == .poweredOn {
            central.stopScan()
        }
        onLog?("[ERR] didFailToConnect \(peripheral.identifier.uuidString): \(detail)")
        onPhaseChanged?(.disconnected)
        if Self.isStalePairingError(nsErr) {
            onLog?("[ERR] STALE PAIRING (CBError code=14): Forget this ring in iOS Settings -> Bluetooth before claiming.")
            resolveConnectWaiters(with: .failure(BLETransportError.stalePairingInformation(peripheral.identifier, detail)))
        } else {
            resolveConnectWaiters(with: .failure(BLETransportError.connectionFailed(detail)))
        }
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        cancellingPeripherals.removeValue(forKey: peripheral.identifier)
        let nsErr = error as NSError?
        let detail = nsErr.map { "\($0.localizedDescription) (domain=\($0.domain) code=\($0.code))" } ?? "clean disconnect"
        guard peripheral.identifier == activePeripheral?.identifier else {
            onLog?("Completed cancel/disconnect for old handle \(peripheral.identifier.uuidString) (\(detail))")
            return
        }
        connectAttemptToken = nil
        connectRetryGeneration += 1
        autoConnectOuraArmed = false
        onLog?("didDisconnectPeripheral \(peripheral.identifier.uuidString): \(detail)")
        writeChar = nil
        notifyChar = nil
        onPhaseChanged?(.disconnected)
        if Self.isStalePairingError(nsErr) {
            onLog?("[ERR] STALE PAIRING (CBError code=14): Forget this ring in iOS Settings -> Bluetooth before claiming.")
            resolveConnectWaiters(with: .failure(BLETransportError.stalePairingInformation(peripheral.identifier, detail)))
        } else {
            resolveConnectWaiters(with: .failure(BLETransportError.connectionFailed(detail)))
        }
        onDisconnected?(error)
    }
}

extension BLETransport: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        let ids = invalidatedServices.map(\.uuid.uuidString).joined(separator: ", ")
        onLog?("didModifyServices invalidated=[\(ids)] — rediscovering services")
        peripheral.discoverServices(nil)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            onLog?("[ERR] didDiscoverServices error: \(error.localizedDescription)")
            resolveConnectWaiters(with: .failure(error))
            return
        }
        let svcs = peripheral.services ?? []
        onLog?("Discovered \(svcs.count) GATT service(s): [\(svcs.map(\.uuid.uuidString).joined(separator: ", "))]")
        guard let svc = svcs.first(where: { $0.uuid == RingConstants.serviceUUID }) else {
            onLog?("[ERR] Oura GATT service 98ed0001 not present on peripheral")
            resolveConnectWaiters(with: .failure(BLETransportError.characteristicsMissing))
            return
        }
        peripheral.discoverCharacteristics(nil, for: svc)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            onLog?("[ERR] didDiscoverCharacteristics error: \(error.localizedDescription)")
            resolveConnectWaiters(with: .failure(error))
            return
        }
        let chars = service.characteristics ?? []
        for c in chars {
            let props = Self.formatProperties(c.properties)
            onLog?("Char \(c.uuid.uuidString) props=[\(props)] maxNoResp=\(peripheral.maximumWriteValueLength(for: .withoutResponse)) maxWithResp=\(peripheral.maximumWriteValueLength(for: .withResponse))")
        }

        writeChar = chars.first(where: { $0.uuid == RingConstants.writeCharacteristicUUID })
            ?? chars.first(where: { $0.properties.contains(.writeWithoutResponse) })
            ?? chars.first(where: { $0.properties.contains(.write) })

        notifyChar = chars.first(where: { $0.uuid == RingConstants.notifyCharacteristicUUID })
            ?? chars.first(where: { $0.properties.contains(.notify) || $0.properties.contains(.indicate) })

        guard let wc = writeChar, let nc = notifyChar else {
            onLog?("[ERR] Required TX/RX characteristics missing (writeChar=\(writeChar?.uuid.uuidString ?? "nil"), notifyChar=\(notifyChar?.uuid.uuidString ?? "nil"))")
            resolveConnectWaiters(with: .failure(BLETransportError.characteristicsMissing))
            return
        }

        onLog?("Selected TX=\(wc.uuid.uuidString) (\(wc.properties.contains(.writeWithoutResponse) ? "withoutResponse" : "withResponse")), RX=\(nc.uuid.uuidString) -> setNotifyValue(true)")
        peripheral.setNotifyValue(true, for: nc)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == notifyChar?.uuid || characteristic.uuid == RingConstants.notifyCharacteristicUUID else { return }
        if let error {
            onLog?("[ERR] didUpdateNotificationStateFor \(characteristic.uuid.uuidString) failed: \(error.localizedDescription)")
            resolveConnectWaiters(with: .failure(error))
            return
        }
        onLog?("Notification state for \(characteristic.uuid.uuidString): isNotifying=\(characteristic.isNotifying)")
        if characteristic.isNotifying {
            connectAttemptToken = nil
            onPhaseChanged?(.ready)
            resolveConnectWaiters(with: .success(peripheral.identifier))
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            onLog?("[ERR] didWriteValueFor \(characteristic.uuid.uuidString) failed: \(error.localizedDescription)")
        } else {
            onLog?("didWriteValueFor \(characteristic.uuid.uuidString) ACK")
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            onLog?("[ERR] didUpdateValueFor \(characteristic.uuid.uuidString) error: \(error.localizedDescription)")
            return
        }
        guard let data = characteristic.value, !data.isEmpty else { return }
        onPacketReceived?(data)
    }

    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        if let error {
            onLog?("[ERR] didReadRSSI error: \(error.localizedDescription)")
        } else {
            onLog?("RSSI: \(RSSI.intValue) dBm")
        }
    }
}
