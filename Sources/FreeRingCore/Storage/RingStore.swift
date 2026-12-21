import Foundation
import Combine
import FreeRingProtocol

/// Guides the interactive onboarding/reset sheet between confirming Factory Reset vs forgetting stale iOS Bluetooth pairing.
public enum ClaimedRingPromptStage: Equatable, Sendable {
    case confirmFactoryReset
    case forgotDeviceRequired(isAlreadyReset: Bool)
}

/// Main observable coordinator uniting BLE session, persistence, time anchoring, and pure-Swift biomarker scoring.
@MainActor
public final class RingStore: ObservableObject {
    @Published public private(set) var connectionPhase: BLEConnectionPhase = .disconnected
    @Published public private(set) var discoveredRings: [DiscoveredRingPeripheral] = []
    @Published public private(set) var savedProfiles: [StoredRingProfile] = []
    @Published public var activeProfile: StoredRingProfile?
    @Published public private(set) var battery: BatteryLevelResponse?
    @Published public private(set) var firmware: FirmwareVersionResponse?
    @Published public private(set) var productInfo: RingProductInfo?
    @Published public private(set) var capabilities: [CapabilityEntry] = []
    @Published public private(set) var featureStatuses: [UInt8: FeatureStatusResponse] = [:]
    @Published public private(set) var liveTelemetry: LiveTelemetrySnapshot?
    @Published public private(set) var protocolLogs: [ProtocolLogEntry] = []

    @Published public private(set) var availableDays: [String] = []
    @Published public private(set) var allCachedSummaries: [DailyMetricsSummary] = []
    @Published public var selectedDayKey: String = RingTimeResolver.ouraDayKey(for: Date())
    @Published public private(set) var selectedDaySummary: DailyMetricsSummary?
    #if DEBUG
    @Published public private(set) var selectedDayComparison: StoredDayComparisonBundle?
    #endif
    @Published public private(set) var selectedDayRows: [StoredEventRow] = []
    @Published public private(set) var selectedDaySleepRows: [StoredEventRow] = []
    @Published public private(set) var isRefreshingDay: Bool = false

    @Published public var biometricsProfile: UserBiometricsProfile = UserBiometricsProfile() {
        didSet {
            Task { try? await db.saveBiometricsProfile(biometricsProfile) }
        }
    }
    @Published public private(set) var onboardingStep: OnboardingStep = .biometrics

    @Published public private(set) var hasLoadedInitialState: Bool = false
    @Published public var isBusy: Bool = false
    @Published public var statusMessage: String = "Idle"
    @Published public var lastErrorMessage: String?
    @Published public var claimedRingPrompt: DiscoveredRingPeripheral?
    @Published public var claimedRingPromptStage: ClaimedRingPromptStage = .confirmFactoryReset
    @Published public var claimedRingResetGuidance: String?

    /// True when at least one ring profile is attached or a BLE ring is currently connected.
    public var hasAttachedRing: Bool {
        !savedProfiles.isEmpty || connectionPhase == .ready
    }

    public let transport: BLETransport
    public let session: RingSession
    public let db: SQLiteStore

    /// Optional hook fired after a summary is computed and persisted (e.g., opt-in HealthKit write sync).
    public var onDaySummaryPersisted: ((DailyMetricsSummary, [StoredEventRow], [StoredEventRow]) async -> Void)?
    private var autoRecomputedKeysThisLaunch: Set<String> = []
    private var initialLoadTask: Task<Void, Never>?
    private var loadGeneration: Int = 0
    private var hasUserUpdatedOnboardingStep = false

    /// Minimum interval (15 min) between automatic foreground / background ring downloads.
    nonisolated public static let autoSyncIntervalSeconds: TimeInterval = 15 * 60
    private var isAutoSyncInFlight = false
    private var lastAutoSyncAttemptMs: Int64 = 0

    /// Returns `true` when enough time has elapsed since `lastSyncUtcMs` to perform an automatic sync.
    nonisolated public static func shouldAutoSync(
        lastSyncUtcMs: Int64,
        nowMs: Int64,
        minIntervalSeconds: TimeInterval = autoSyncIntervalSeconds
    ) -> Bool {
        guard minIntervalSeconds > 0 else { return true }
        if lastSyncUtcMs <= 0 { return true }
        return (nowMs - lastSyncUtcMs) >= Int64(minIntervalSeconds * 1000.0)
    }

    public init(databaseURL: URL? = nil) throws {
        self.transport = BLETransport()
        self.session = RingSession(transport: transport)
        self.db = try SQLiteStore(databaseURL: databaseURL)

        let initialDayKey = self.selectedDayKey
        if let snap = SQLiteStore.loadStartupSnapshotSync(databaseURL: databaseURL, dayKey: initialDayKey) {
            self.biometricsProfile = snap.biometricsProfile
            self.onboardingStep = snap.onboardingStep
            self.savedProfiles = snap.profiles
            if let first = snap.profiles.first {
                self.activeProfile = first
                self.productInfo = first.productInfo
                self.capabilities = first.capabilities
            }
            self.availableDays = snap.availableDays
            self.allCachedSummaries = snap.allSummaries
            self.selectedDaySummary = snap.selectedDaySummary
            #if DEBUG
            self.selectedDayComparison = snap.selectedDayComparison
            #endif
        }

        transport.onPhaseChanged = { [weak self] phase in
            Task { @MainActor [weak self] in self?.connectionPhase = phase }
        }
        transport.onDiscoveredPeripheralsChanged = { [weak self] list in
            Task { @MainActor [weak self] in self?.discoveredRings = list }
        }
        transport.onDisconnected = { [weak self] err in
            Task { @MainActor [weak self] in
                self?.statusMessage = err.map { "Disconnected: \($0.localizedDescription)" } ?? "Disconnected"
            }
        }

        self.initialLoadTask = Task { [weak self] in
            guard let weakOwner = self else { return }
            await weakOwner.session.setCallbacks(
                onLog: { [weak weakOwner] entry in
                    Task { @MainActor [weak weakOwner] in
                        guard let strongOwner = weakOwner else { return }
                        strongOwner.protocolLogs.append(entry)
                        if strongOwner.protocolLogs.count > 4000 {
                            strongOwner.protocolLogs.removeFirst(strongOwner.protocolLogs.count - 4000)
                        }
                    }
                },
                onLive: { [weak weakOwner] snap in
                    Task { @MainActor [weak weakOwner] in weakOwner?.liveTelemetry = snap }
                },
                onBattery: { [weak weakOwner] batt in
                    Task { @MainActor [weak weakOwner] in weakOwner?.battery = batt }
                },
                onFeatureStatus: { [weak weakOwner] st in
                    Task { @MainActor [weak weakOwner] in weakOwner?.featureStatuses[st.capabilityId] = st }
                }
            )
            await weakOwner.loadInitialDatabaseState()
        }
    }

    public func loadInitialDatabaseState() async {
        defer { hasLoadedInitialState = true }
        let startGen = loadGeneration
        let loadedBiometrics = await db.loadBiometricsProfile()
        if loadedBiometrics != biometricsProfile {
            biometricsProfile = loadedBiometrics
        }
        if let profiles = try? await db.listProfiles() {
            savedProfiles = profiles
            if activeProfile == nil {
                activeProfile = profiles.first
                if let p = activeProfile {
                    productInfo = p.productInfo
                    capabilities = p.capabilities
                }
            }
        }
        if !hasUserUpdatedOnboardingStep {
            let loadedStep = await db.loadOnboardingStep(hasSavedProfiles: !savedProfiles.isEmpty)
            if onboardingStep != loadedStep {
                onboardingStep = loadedStep
            }
        }
        await refreshAvailableDays(onlyLoadSelectedIfGenerationMatches: startGen)
    }

    public func refreshAvailableDays(onlyLoadSelectedIfGenerationMatches expectedGen: Int? = nil) async {
        let ringId = activeProfile?.peripheralId
        if let days = try? await db.availableDayKeys(ringId: ringId) {
            availableDays = days
        } else if let allDays = try? await db.availableDayKeys(ringId: nil) {
            availableDays = allDays
        }
        var loadedSummaries = (try? await db.loadAllSummaries(ringId: ringId)) ?? []
        if loadedSummaries.isEmpty, ringId != nil {
            loadedSummaries = (try? await db.loadAllSummaries(ringId: nil)) ?? []
        }
        allCachedSummaries = loadedSummaries
        if let expectedGen, loadGeneration != expectedGen {
            return
        }
        await loadDay(selectedDayKey)
    }

    public func loadDay(_ dayKey: String, forceRecompute: Bool = false) async {
        loadGeneration += 1
        let gen = loadGeneration
        let ringId = activeProfile?.peripheralId

        var stored = try? await db.loadDailySummary(dayKey: dayKey, ringId: ringId)
        if stored == nil, ringId != nil {
            stored = try? await db.loadDailySummary(dayKey: dayKey, ringId: nil)
        }
        let schemaOutdated = stored.map { ($0.schemaVersion ?? 0) < DailyMetricsSummary.currentSchemaVersion } ?? false

        let loaded = await loadDayAndSleepRows(dayKey: dayKey, ringId: ringId)
        let hasRows = !loaded.dayRows.isEmpty || !loaded.sleepRows.isEmpty
        let resolvedRingId = loaded.dayRows.first?.ringId ?? loaded.sleepRows.first?.ringId ?? (ringId ?? "local")

        let hasUnscoredSleepSignals = (stored?.sleepEpochs.isEmpty ?? false)
            && loaded.sleepRows.contains(where: { Self.isSleepSignalTag($0.tag) })
        let summaryNeedsRecompute = hasRows && (
            forceRecompute
            || stored == nil
            || (!autoRecomputedKeysThisLaunch.contains(dayKey) && (schemaOutdated || hasUnscoredSleepSignals))
        )

        let finalSummary: DailyMetricsSummary?
        if summaryNeedsRecompute {
            autoRecomputedKeysThisLaunch.insert(dayKey)
            finalSummary = await computeAndSaveSummary(
                dayKey: dayKey,
                dayRows: loaded.dayRows,
                sleepRows: loaded.sleepRows,
                ringId: resolvedRingId
            )
        } else if schemaOutdated {
            finalSummary = nil
        } else {
            finalSummary = stored
        }

        #if DEBUG
        var storedComp = forceRecompute ? nil : (try? await db.loadDayComparison(dayKey: dayKey, ringId: ringId))
        if !forceRecompute, storedComp == nil, ringId != nil {
            storedComp = try? await db.loadDayComparison(dayKey: dayKey, ringId: nil)
        }
        let compNeedsRecompute = hasRows && (
            forceRecompute
            || storedComp == nil
            || (storedComp?.version ?? 0) < StoredDayComparisonBundle.currentVersion
        )

        let finalComparison: StoredDayComparisonBundle?
        if compNeedsRecompute {
            finalComparison = await computeAndSaveDayComparison(
                dayKey: dayKey,
                dayRows: loaded.dayRows,
                sleepRows: loaded.sleepRows,
                baselineSummary: finalSummary,
                ringId: resolvedRingId
            )
        } else {
            finalComparison = storedComp
        }
        #endif

        guard gen == loadGeneration else { return }
        selectedDayRows = loaded.dayRows
        selectedDaySleepRows = loaded.sleepRows
        selectedDaySummary = finalSummary
        #if DEBUG
        selectedDayComparison = finalComparison
        #endif
        selectedDayKey = dayKey
    }

    /// Forces full recalculation and persistence of daily metrics (and debug comparison bundles in DEBUG) for `dayKey`.
    public func refreshDay(_ dayKey: String) async {
        isRefreshingDay = true
        defer { isRefreshingDay = false }
        autoRecomputedKeysThisLaunch.remove(dayKey)
        await loadDay(dayKey, forceRecompute: true)
    }

    /// Records an explicit user interaction timestamp for inactivity timeout tracking.
    public func noteUserActivity(
        at date: Date = Date(),
        userDefaults: UserDefaults = .standard
    ) {
        userDefaults.set(date.timeIntervalSince1970, forKey: InactivityResetPolicy.lastActivityDefaultsKey)
    }

    /// Resets `selectedDayKey` to today's Oura day key and reloads it when inactivity strictly exceeds `thresholdSeconds` (> 10 minutes).
    @discardableResult
    public func evaluateInactivityAndResetToTodayIfNeeded(
        now: Date = Date(),
        thresholdSeconds: TimeInterval = InactivityResetPolicy.defaultThresholdSeconds,
        calendar: Calendar = .current,
        userDefaults: UserDefaults = .standard
    ) async -> Bool {
        let storedEpoch = userDefaults.object(forKey: InactivityResetPolicy.lastActivityDefaultsKey) as? Double
        let lastDate = storedEpoch.map { Date(timeIntervalSince1970: $0) }
        guard InactivityResetPolicy.shouldResetToToday(lastActivity: lastDate, now: now, thresholdSeconds: thresholdSeconds) else {
            return false
        }
        noteUserActivity(at: now, userDefaults: userDefaults)
        guard !isBusy else { return false }
        let todayKey = RingTimeResolver.ouraDayKey(for: now, calendar: calendar)
        if selectedDayKey != todayKey {
            await loadDay(todayKey)
        }
        return true
    }

    // MARK: - Onboarding & Enrollment Pre-Check

    public func completeBiometricsOnboarding(with profile: UserBiometricsProfile) async {
        hasUserUpdatedOnboardingStep = true
        biometricsProfile = profile
        onboardingStep = .ringEnrollmentCheck
        try? await db.saveBiometricsProfile(profile)
        try? await db.saveOnboardingStep(.ringEnrollmentCheck)
    }

    public func returnToBiometricsOnboarding() {
        hasUserUpdatedOnboardingStep = true
        if connectionPhase == .scanning && !isBusy {
            stopScan()
        }
        onboardingStep = .biometrics
        Task { try? await db.saveOnboardingStep(.biometrics) }
    }

    public func reopenEnrollmentCheck() {
        hasUserUpdatedOnboardingStep = true
        onboardingStep = .ringEnrollmentCheck
        Task { try? await db.saveOnboardingStep(.ringEnrollmentCheck) }
    }

    public func completeEnrollmentCheck() {
        hasUserUpdatedOnboardingStep = true
        if connectionPhase == .scanning && !isBusy {
            stopScan()
        }
        onboardingStep = .complete
        Task { try? await db.saveOnboardingStep(.complete) }
    }

    /// Re-runs the BLE scan while on the enrollment check card so returning from Settings refreshes system-connected rings.
    public func refreshEnrollmentCheckScanIfNeeded() {
        guard onboardingStep == .ringEnrollmentCheck,
              !hasAttachedRing,
              !isBusy,
              connectionPhase != .connecting,
              connectionPhase != .discoveringServices,
              connectionPhase != .ready else { return }
        startScan()
    }

    private func markOnboardingCompleteIfNeeded() async {
        guard onboardingStep != .complete else { return }
        hasUserUpdatedOnboardingStep = true
        onboardingStep = .complete
        try? await db.saveOnboardingStep(.complete)
    }

    // MARK: - BLE Workflows (Onboarding, Sync, Controls, Reset/Unenroll)

    public func startScan() {
        lastErrorMessage = nil
        statusMessage = "Scanning for Oura rings..."
        transport.startScanning(includeConnectedSystemRings: true)
    }

    public func stopScan() {
        transport.stopScanning()
    }

    /// Connects to a discovered ring, automatically authenticating with its stored key or generating & storing
    /// a fresh 16-byte key when unclaimed. If the ring rotated RPA mid-connect, tracks the newly connected UUID.
    public func connectOrClaim(peripheral: DiscoveredRingPeripheral, fullResync: Bool = false) async {
        claimedRingPrompt = nil
        claimedRingPromptStage = .confirmFactoryReset
        claimedRingResetGuidance = nil
        await runBusy("Connecting to \(peripheral.name)...") {
            do {
                let connectedUUID = try await self.session.connect(to: peripheral.id)
                let resolvedPeripheral = self.discoveredRings.first(where: { $0.id == connectedUUID })
                    ?? DiscoveredRingPeripheral(
                        id: connectedUUID,
                        name: peripheral.name,
                        rssi: peripheral.rssi,
                        isAlreadyConnectedBySystem: peripheral.isAlreadyConnectedBySystem,
                        advertisedServiceUUIDs: peripheral.advertisedServiceUUIDs,
                        manufacturerDataHex: peripheral.manufacturerDataHex,
                        isProbableOura: peripheral.isProbableOura,
                        isConnectable: peripheral.isConnectable
                    )
                try await self.completeAuthOrClaimAfterConnect(for: resolvedPeripheral, fullResync: fullResync)
            } catch {
                if !self.handleRecoverableClaimError(error, peripheral: peripheral) {
                    throw error
                }
            }
        }
    }

    /// Scans continuously and connects at `0ms` on the first connectable Oura advertisement,
    /// avoiding human tap delay or rapid RPA rotation between scan and connect.
    public func autoConnectOuraRing(fullResync: Bool = false) async {
        claimedRingPrompt = nil
        claimedRingPromptStage = .confirmFactoryReset
        claimedRingResetGuidance = nil
        await runBusy("Waiting for connectable Oura Ring...") {
            do {
                let connectedUUID = try await self.session.connectNextOuraImmediately(timeoutSeconds: 45)
                let resolvedPeripheral = self.discoveredRings.first(where: { $0.id == connectedUUID })
                    ?? DiscoveredRingPeripheral(id: connectedUUID, name: "Oura Ring", rssi: -60)
                try await self.completeAuthOrClaimAfterConnect(for: resolvedPeripheral, fullResync: fullResync)
            } catch {
                let fallback = self.discoveredOuraRings.first ?? DiscoveredRingPeripheral(id: UUID(), name: "Oura Ring", rssi: -60)
                if !self.handleRecoverableClaimError(error, peripheral: fallback) {
                    throw error
                }
            }
        }
    }

    private func completeAuthOrClaimAfterConnect(for peripheral: DiscoveredRingPeripheral, fullResync: Bool) async throws {
        let saved = self.savedProfiles.first(where: { $0.peripheralId == peripheral.id.uuidString })
        let existingKey = await self.db.loadAuthKey(peripheralId: peripheral.id.uuidString, serial: saved?.serialNumber)

        let authKey: Data
        if let existingKey {
            do {
                _ = try await self.session.authenticate(withAuthKey: existingKey)
                authKey = existingKey
            } catch RingSessionError.authenticationFailed(.failureInFactoryReset) {
                self.statusMessage = "Ring is in pairing mode; programming FreeRing key..."
                try await self.session.claimAndSetAuthKey(existingKey)
                authKey = existingKey
            } catch {
                if Self.isClaimedRingError(error) {
                    self.claimedRingPromptStage = .confirmFactoryReset
                    self.claimedRingPrompt = peripheral
                    self.statusMessage = "\(peripheral.name) is already claimed by another device."
                    return
                }
                throw error
            }
        } else {
            let freshKey = try RingCrypto.generateRandomAuthKey()
            do {
                self.statusMessage = "Claiming \(peripheral.name)..."
                try await self.session.claimAndSetAuthKey(freshKey)
                authKey = freshKey
            } catch {
                if Self.isClaimedRingError(error) {
                    self.claimedRingPromptStage = .confirmFactoryReset
                    self.claimedRingPrompt = peripheral
                    self.statusMessage = "\(peripheral.name) is already claimed by another device."
                    return
                }
                throw error
            }
        }

        var profile = saved ?? StoredRingProfile(peripheralId: peripheral.id.uuidString, displayName: peripheral.name)
        try await self.db.upsertProfile(profile, authKey: authKey)
        self.savedProfiles = (try? await self.db.listProfiles()) ?? self.savedProfiles
        await self.markOnboardingCompleteIfNeeded()
        self.activeProfile = profile
        try await self.performPostAuthSync(profile: &profile, authKey: authKey, fullSyncFromStart: existingKey == nil || fullResync)
    }

    /// Probable Oura / DFU peripherals separated from other nearby BLE beacons.
    public var discoveredOuraRings: [DiscoveredRingPeripheral] {
        discoveredRings.filter(\.isProbableOura)
    }

    /// Oura / DFU peripherals currently connected by iOS (typically paired with another app such as Oura).
    public var systemConnectedOuraRings: [DiscoveredRingPeripheral] {
        discoveredOuraRings.filter(\.isAlreadyConnectedBySystem)
    }

    public func clearCacheAndRescan() {
        lastErrorMessage = nil
        statusMessage = "Clearing BLE cache & rescanning..."
        Task { await session.clearCacheAndRescan() }
    }

    public func clearProtocolLogs() {
        protocolLogs.removeAll()
    }

    public func removeLocalProfile(_ profile: StoredRingProfile) async {
        let wasActive = activeProfile?.peripheralId == profile.peripheralId
        if wasActive && connectionPhase == .ready {
            await session.disconnect()
        }
        if onboardingStep == .complete {
            try? await db.saveOnboardingStep(.complete)
        }
        try? await db.deleteAuthKey(peripheralId: profile.peripheralId, serial: profile.serialNumber)
        try? await db.deleteProfile(peripheralId: profile.peripheralId)
        let updated = (try? await db.listProfiles()) ?? []
        savedProfiles = updated
        if wasActive {
            activeProfile = updated.first
            productInfo = activeProfile?.productInfo
            capabilities = activeProfile?.capabilities ?? []
        }
        await refreshAvailableDays()
        protocolLogs.append(ProtocolLogEntry(direction: "INFO", note: "Removed local ring profile \(profile.displayName) (\(profile.peripheralId))"))
    }

    public func formattedDiagnosticsDump() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        var lines: [String] = []
        lines.append("=== FreeRing Diagnostics ===")
        lines.append("Timestamp: \(df.string(from: Date()))")
        lines.append("ConnectionPhase: \(connectionPhase.rawValue)")
        lines.append("Busy: \(isBusy) · Status: \(statusMessage)")
        if let err = lastErrorMessage { lines.append("LastError: \(err)") }
        lines.append("ActiveProfile: \(activeProfile.map { "\($0.displayName) [\($0.peripheralId)] FW=\($0.firmwareVersion) SN=\($0.serialNumber)" } ?? "none")")
        lines.append("SavedProfiles (\(savedProfiles.count)): \(savedProfiles.map { "\($0.displayName)[\($0.peripheralId.prefix(8))]" }.joined(separator: ", "))")
        lines.append("")
        lines.append("--- Discovered BLE Peripherals (\(discoveredRings.count)) ---")
        for r in discoveredRings {
            let svcs = r.advertisedServiceUUIDs.isEmpty ? "none" : r.advertisedServiceUUIDs.joined(separator: ",")
            let mfg = r.manufacturerDataHex.isEmpty ? "none" : r.manufacturerDataHex
            let ouraInfo = r.ouraAdvertisement.map { " (\($0.summaryDescription))" } ?? ""
            lines.append("[\(r.isProbableOura ? "OURA" : "BLE ")] \(r.name) | id=\(r.id.uuidString) | rssi=\(r.rssi) | conn=\(r.isConnectable) | sysConn=\(r.isAlreadyConnectedBySystem) | svcs=[\(svcs)] | mfg=\(mfg)\(ouraInfo)")
        }
        lines.append("")
        lines.append("--- Protocol & BLE Timeline (\(protocolLogs.count)) ---")
        for entry in protocolLogs {
            let d = Date(timeIntervalSince1970: Double(entry.timestampMs) / 1000.0)
            let hexPart = entry.hex.isEmpty ? "" : " | \(entry.hex)"
            lines.append("\(df.string(from: d)) [\(entry.direction)] \(entry.note)\(hexPart)")
        }
        return lines.joined(separator: "\n")
    }

    /// Executes Oura's Restricted-Mode factory reset (`0x1a 0x00` with `0x1a 0x01 0x01` fallback),
    /// clears stale CoreBluetooth cache, scans for the re-advertised peripheral (preserving/updating UUID),
    /// programs a fresh random 16-byte key via `SetAuthKey`, and runs an initial sync.
    public func resetAndClaimRing(_ peripheral: DiscoveredRingPeripheral) async {
        let currentPeripheral = discoveredRings.first(where: { $0.id == peripheral.id })
            ?? discoveredOuraRings.first
            ?? peripheral
        if currentPeripheral.ouraAdvertisement?.inFactoryReset == true {
            await claimAlreadyResetRing(currentPeripheral)
            return
        }

        claimedRingPrompt = nil
        claimedRingPromptStage = .confirmFactoryReset
        claimedRingResetGuidance = nil
        await runBusy("Resetting & claiming \(peripheral.name)...") {
            let saved = self.savedProfiles.first(where: { $0.peripheralId == peripheral.id.uuidString })
            try? await self.db.deleteAuthKey(peripheralId: peripheral.id.uuidString, serial: saved?.serialNumber)

            let newKey = try RingCrypto.generateRandomAuthKey()
            let claimedUUID: UUID
            do {
                claimedUUID = try await self.session.resetClaimedRingAndClaim(peripheralId: peripheral.id, authKey: newKey)
            } catch {
                if self.handleRecoverableClaimError(error, peripheral: peripheral, fromResetFlow: true) {
                    return
                }
                let isResetNow = self.discoveredOuraRings.contains(where: { $0.ouraAdvertisement?.inFactoryReset == true })
                self.claimedRingPromptStage = isResetNow ? .forgotDeviceRequired(isAlreadyReset: true) : .confirmFactoryReset
                self.claimedRingPrompt = self.discoveredOuraRings.first ?? peripheral
                self.claimedRingResetGuidance = isResetNow
                    ? "Factory reset succeeded (ring is glowing blue), but claiming failed (\(error.localizedDescription)). Open Settings -> Bluetooth -> Forget This Device if listed, then tap Claim Reset Ring."
                    : "Reset/re-discovery incomplete (\(error.localizedDescription)). Place the ring on its charger (lift off & back on until white light pulses slowly), open iOS Settings -> Bluetooth and Forget This Device if listed, then check 'Show All BLE Devices' or Live Logs below."
                throw error
            }

            try await self.finalizeClaimedProfile(
                oldPeripheralId: peripheral.id,
                claimedUUID: claimedUUID,
                fallbackName: peripheral.name,
                authKey: newKey
            )
        }
    }

    /// Claims an already factory-reset ring (`reset=ON` / blue LED) after clearing stale CoreBluetooth handles,
    /// without re-sending `FactoryReset` (`0x1a 0x00`).
    public func claimAlreadyResetRing(_ peripheral: DiscoveredRingPeripheral) async {
        claimedRingPrompt = nil
        claimedRingResetGuidance = nil
        await runBusy("Claiming reset \(peripheral.name)...") {
            let saved = self.savedProfiles.first(where: { $0.peripheralId == peripheral.id.uuidString })
            try? await self.db.deleteAuthKey(peripheralId: peripheral.id.uuidString, serial: saved?.serialNumber)

            let newKey = try RingCrypto.generateRandomAuthKey()
            let claimedUUID: UUID
            do {
                claimedUUID = try await self.session.claimResetRingImmediately(authKey: newKey, timeoutSeconds: 45)
            } catch {
                if Self.isClaimedRingError(error) {
                    self.claimedRingPromptStage = .confirmFactoryReset
                    self.claimedRingPrompt = self.discoveredOuraRings.first ?? peripheral
                    self.claimedRingResetGuidance = "This ring still has a previous key and needs Factory Reset first."
                    return
                }
                if self.handleRecoverableClaimError(error, peripheral: peripheral, fromResetFlow: true) {
                    return
                }
                self.claimedRingPromptStage = .forgotDeviceRequired(isAlreadyReset: true)
                self.claimedRingPrompt = self.discoveredOuraRings.first ?? peripheral
                self.claimedRingResetGuidance = "Could not finish claiming (\(error.localizedDescription)). Make sure you chose Forget This Device in iOS Settings -> Bluetooth, keep the ring on the charger, and tap Pair if iOS asks."
                throw error
            }

            try await self.finalizeClaimedProfile(
                oldPeripheralId: peripheral.id,
                claimedUUID: claimedUUID,
                fallbackName: peripheral.name,
                authKey: newKey
            )
        }
    }

    private func finalizeClaimedProfile(
        oldPeripheralId: UUID,
        claimedUUID: UUID,
        fallbackName: String,
        authKey: Data
    ) async throws {
        if claimedUUID != oldPeripheralId {
            try? await self.db.deleteProfile(peripheralId: oldPeripheralId.uuidString)
        }
        let livePeripheral = self.discoveredRings.first(where: { $0.id == claimedUUID })
        var profile = self.savedProfiles.first(where: { $0.peripheralId == claimedUUID.uuidString })
            ?? StoredRingProfile(peripheralId: claimedUUID.uuidString, displayName: livePeripheral?.name ?? fallbackName)
        try await self.db.upsertProfile(profile, authKey: authKey)
        self.savedProfiles = (try? await self.db.listProfiles()) ?? self.savedProfiles
        await self.markOnboardingCompleteIfNeeded()
        self.activeProfile = profile
        try await self.performPostAuthSync(profile: &profile, authKey: authKey, fullSyncFromStart: true)
    }

    private func handleRecoverableClaimError(
        _ error: Error,
        peripheral: DiscoveredRingPeripheral,
        fromResetFlow: Bool = false
    ) -> Bool {
        if case let RingSessionError.postResetPairingConflict(badId, detail) = error {
            let latest = discoveredOuraRings.first(where: { $0.id == badId }) ?? discoveredOuraRings.first ?? peripheral
            claimedRingPromptStage = .forgotDeviceRequired(isAlreadyReset: true)
            claimedRingPrompt = latest
            claimedRingResetGuidance = "Factory reset succeeded (your ring is now glowing blue), but iOS still holds an old Bluetooth pairing (\(detail)). Open Settings -> Bluetooth, tap (i) next to your Oura ring, choose Forget This Device, then tap Claim Reset Ring."
            lastErrorMessage = error.localizedDescription
            statusMessage = "Reset complete — forget old pairing in Settings -> Bluetooth"
            protocolLogs.append(ProtocolLogEntry(direction: "ERR", note: error.localizedDescription))
            return true
        }
        if case let BLETransportError.stalePairingInformation(badId, detail) = error {
            let latest = discoveredOuraRings.first(where: { $0.id == badId }) ?? discoveredOuraRings.first ?? peripheral
            let isReset = fromResetFlow
                || (latest.ouraAdvertisement?.inFactoryReset == true)
                || discoveredOuraRings.contains(where: { $0.ouraAdvertisement?.inFactoryReset == true })
            claimedRingPromptStage = .forgotDeviceRequired(isAlreadyReset: isReset)
            claimedRingPrompt = latest
            claimedRingResetGuidance = isReset
                ? "Your ring is factory-reset (glowing blue), but iOS still holds an old Bluetooth pairing (\(detail)). Open Settings -> Bluetooth, tap (i) next to your Oura ring, choose Forget This Device, then tap Claim Reset Ring."
                : "iOS is holding a stale Bluetooth pairing for this ring (\(detail)). Open Settings -> Bluetooth, tap (i) next to your Oura ring, choose Forget This Device, then tap Claim Ring Now."
            lastErrorMessage = error.localizedDescription
            statusMessage = "Forget old pairing in iOS Settings -> Bluetooth"
            protocolLogs.append(ProtocolLogEntry(direction: "ERR", note: error.localizedDescription))
            return true
        }
        return false
    }

    public func dismissClaimedRingPrompt() {
        claimedRingPrompt = nil
        claimedRingPromptStage = .confirmFactoryReset
        claimedRingResetGuidance = nil
    }

    public func syncNow(fullResync: Bool = false) async {
        guard var profile = activeProfile else {
            lastErrorMessage = "No active ring profile selected"
            return
        }
        guard let uuid = UUID(uuidString: profile.peripheralId) else {
            lastErrorMessage = "Invalid peripheral identifier on saved profile."
            return
        }
        claimedRingPrompt = nil
        claimedRingResetGuidance = nil
        await runBusy(fullResync ? "Full resync..." : "Syncing events...") {
            guard let authKey = await self.db.loadAuthKey(peripheralId: profile.peripheralId, serial: profile.serialNumber) else {
                let peripheral = DiscoveredRingPeripheral(
                    id: uuid,
                    name: profile.displayName,
                    rssi: -50,
                    isAlreadyConnectedBySystem: false
                )
                self.claimedRingPromptStage = .confirmFactoryReset
                self.claimedRingPrompt = peripheral
                self.statusMessage = "\(profile.displayName) has no local key; reset & claim to attach."
                return
            }
            _ = try await self.executeSyncSession(
                profile: &profile,
                uuid: uuid,
                authKey: authKey,
                fullResync: fullResync,
                connectTimeoutSeconds: 45,
                surfaceClaimPrompts: true
            )
        }
    }

    /// Automatically connects and downloads new events when `minIntervalSeconds` has elapsed since `lastSyncUtcMs`.
    /// Silently no-ops if another sync/action is busy, Bluetooth is unavailable, or the ring is out of range.
    @discardableResult
    public func autoSyncIfNeeded(
        minIntervalSeconds: TimeInterval = autoSyncIntervalSeconds,
        isBackground: Bool = false
    ) async -> Bool {
        if !hasLoadedInitialState {
            await initialLoadTask?.value
        }
        guard !isBusy, !isAutoSyncInFlight else { return false }
        guard var profile = activeProfile,
              let uuid = UUID(uuidString: profile.peripheralId) else { return false }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        guard Self.shouldAutoSync(
            lastSyncUtcMs: profile.lastSyncUtcMs,
            nowMs: nowMs,
            minIntervalSeconds: minIntervalSeconds
        ) else {
            return false
        }

        // Throttle retries to at most once every 3 minutes if the ring isn't currently connected/in range
        if connectionPhase != .ready, lastAutoSyncAttemptMs > 0,
           (nowMs - lastAutoSyncAttemptMs) < min(180_000, Int64(minIntervalSeconds * 1000.0)) {
            return false
        }

        guard let authKey = await db.loadAuthKey(peripheralId: profile.peripheralId, serial: profile.serialNumber) else {
            return false
        }
        let btState = await transport.currentBluetoothState()
        guard btState == .poweredOn else { return false }

        isAutoSyncInFlight = true
        isBusy = true
        lastAutoSyncAttemptMs = nowMs
        let previousStatus = statusMessage
        statusMessage = isBackground ? "Background syncing..." : "Auto-syncing..."
        defer {
            isAutoSyncInFlight = false
            isBusy = false
        }

        do {
            let didSync = try await executeSyncSession(
                profile: &profile,
                uuid: uuid,
                authKey: authKey,
                fullResync: false,
                connectTimeoutSeconds: isBackground ? 10 : 12,
                surfaceClaimPrompts: false
            )
            if !didSync {
                statusMessage = previousStatus
            }
            return didSync
        } catch {
            statusMessage = previousStatus
            protocolLogs.append(ProtocolLogEntry(
                direction: "INFO",
                note: "\(isBackground ? "Background" : "Auto") sync skipped: \(error.localizedDescription)"
            ))
            if protocolLogs.count > 4000 {
                protocolLogs.removeFirst(protocolLogs.count - 4000)
            }
            return false
        }
    }

    private func executeSyncSession(
        profile: inout StoredRingProfile,
        uuid: UUID,
        authKey: Data,
        fullResync: Bool,
        connectTimeoutSeconds: TimeInterval,
        surfaceClaimPrompts: Bool
    ) async throws -> Bool {
        let peripheral = DiscoveredRingPeripheral(
            id: uuid,
            name: profile.displayName,
            rssi: -50,
            isAlreadyConnectedBySystem: false
        )
        if self.connectionPhase != .ready {
            do {
                try await self.session.connect(
                    to: uuid,
                    timeoutSeconds: connectTimeoutSeconds,
                    allowOuraFallbackScan: true
                )
                _ = try await self.session.authenticate(withAuthKey: authKey)
            } catch RingSessionError.authenticationFailed(.failureInFactoryReset) {
                self.statusMessage = "Ring is in pairing mode; re-claiming..."
                try await self.session.claimAndSetAuthKey(authKey)
            } catch {
                if surfaceClaimPrompts {
                    if Self.isClaimedRingError(error) {
                        self.claimedRingPromptStage = .confirmFactoryReset
                        self.claimedRingPrompt = peripheral
                        self.statusMessage = "\(profile.displayName) is claimed with a different key."
                        return false
                    }
                    if self.handleRecoverableClaimError(error, peripheral: peripheral) {
                        return false
                    }
                }
                throw error
            }
        }
        try await self.performPostAuthSync(profile: &profile, authKey: authKey, fullSyncFromStart: fullResync)
        return true
    }

    public func disconnect() async {
        await session.disconnect()
        statusMessage = "Disconnected"
    }

    public func setFeature(_ cap: FeatureCapabilityId, mode: FeatureMode) async {
        await runBusy("Updating \(cap.displayName)...") {
            _ = try await self.session.setFeatureMode(cap, mode: mode)
            _ = try await self.session.getFeatureStatus(cap)
        }
    }

    public func toggleLiveMeasurements(active: Bool) async {
        await runBusy(active ? "Starting live PPG/HR..." : "Stopping live PPG/HR...") {
            if active {
                try await self.session.startRealtimeMeasurements(onDemandPPG: true, acm: false)
            } else {
                try await self.session.stopRealtimeMeasurements()
            }
        }
    }

    public func triggerSleepCheck(force: Bool = false) async {
        await runBusy("Triggering ring sleep analysis...") {
            try await self.session.checkSleepAnalysis(force: force)
        }
    }

    public func enableFlightMode() async {
        await runBusy("Enabling flight mode...") {
            try await self.session.enableFlightMode(durationSeconds: 0)
        }
    }

    public func unenrollAndResetRing(bleFactoryReset: Bool) async {
        guard let profile = activeProfile else { return }
        await runBusy("Resetting & unenrolling ring...") {
            try await self.session.factoryReset(bleFactoryReset: bleFactoryReset)
            try await self.db.deleteAuthKey(peripheralId: profile.peripheralId, serial: profile.serialNumber)
            try? await self.db.deleteProfile(peripheralId: profile.peripheralId)
            await self.session.disconnect()
            let updatedProfiles = (try? await self.db.listProfiles()) ?? []
            self.savedProfiles = updatedProfiles
            if self.activeProfile?.peripheralId == profile.peripheralId {
                self.activeProfile = updatedProfiles.first
            }
            await self.refreshAvailableDays()
            self.statusMessage = bleFactoryReset
                ? "Ring BLE factory reset complete. Forget ring in iOS Bluetooth Settings to finish unenroll."
                : "Ring memory reset complete."
        }
    }

    private static func isClaimedRingError(_ error: Error) -> Bool {
        switch error {
        case RingSessionError.ringAlreadyClaimed:
            return true
        case RingSessionError.authenticationFailed(let status):
            return status == .failureAuthenticationError || status == .failureNotOriginalOnboardedDevice
        case RingSessionError.commandRejected(let tag, _):
            return tag == 0x2f
        default:
            return false
        }
    }

    // MARK: - Internal Sync & Pipeline Execution

    private func performPostAuthSync(profile: inout StoredRingProfile, authKey: Data, fullSyncFromStart: Bool) async throws {
        var resolver = RingTimeResolver(anchors: profile.timeAnchors)

        statusMessage = "Syncing time..."
        let syncTimeResp = try await session.syncTime(resolver: &resolver, forceSync: true)
        let currentRingMs = RingCommands.syncTimeMs(from: syncTimeResp)
        _ = try? await session.enableBundling(true)
        try? await session.setNotifications(.allStandard)

        statusMessage = "Reading ring identity & battery..."
        if let batt = try? await session.getBatteryLevel() { battery = batt }
        if let fw = try? await session.getFirmwareVersion() {
            firmware = fw
            profile.firmwareVersion = fw.firmware
        }
        if let pInfo = try? await session.getProductInfo() {
            productInfo = pInfo
            profile.productInfo = pInfo
            profile.serialNumber = pInfo.serialNumber
            profile.hardwareType = pInfo.hardwareTypeRaw
            biometricsProfile.ringGeneration = pInfo.generation.generationNumber
            if let sz = Int(pInfo.ringSize) { biometricsProfile.ringSize = sz }
        }
        if let caps = try? await session.getAllCapabilities() {
            capabilities = caps
            profile.capabilities = caps
        }

        // Query standard feature states and ensure continuous RealSteps / SpO2 capture when supported
        for cap in [FeatureCapabilityId.daytimeHr, .exerciseHr, .spo2, .realSteps, .aohr] {
            if let st = try? await session.getFeatureStatus(cap),
               (cap == .realSteps || cap == .spo2),
               st.resultCode == 0,
               st.mode == .off {
                _ = try? await session.setFeatureMode(cap, mode: .automatic)
                _ = try? await session.getFeatureStatus(cap)
            }
        }

        var startRingMs: UInt64 = fullSyncFromStart ? 0 : UInt64(max(0, profile.lastSyncRingMs))
        if !fullSyncFromStart && profile.lastSyncRingMs > currentRingMs + 5_000 {
            protocolLogs.append(ProtocolLogEntry(
                direction: "INFO",
                note: "Ring clock (\(currentRingMs) ms) is behind stored sync cursor (\(profile.lastSyncRingMs) ms); resetting sync cursor to 0"
            ))
            startRingMs = 0
            profile.lastSyncRingMs = 0
        }
        statusMessage = "Downloading ring events..."
        let batch = try await session.syncAllEvents(sinceRingTimeMs: startRingMs, resolver: resolver)
        resolver = batch.updatedResolver

        // Persist packets & pair RealSteps f1+f2 before storage/scoring
        let itemsToStore: [(rawBytes: Data, ringTimeMs: Int64, record: DecodedRingRecord)] = zip(batch.rawPackets, batch.records).compactMap { raw, rec in
            guard let env = RingRecordDecoder.parseEnvelope(from: raw) else { return nil }
            return (raw, env.ringTimeMs, rec)
        }
        let touchedDays = try await db.insertEvents(ringId: profile.peripheralId, items: itemsToStore)

        let maxRingMs = itemsToStore.map(\.ringTimeMs).max() ?? profile.lastSyncRingMs
        profile.timeAnchors = resolver.anchors
        profile.lastSyncRingMs = max(profile.lastSyncRingMs, maxRingMs)
        profile.lastSyncUtcMs = Int64(Date().timeIntervalSince1970 * 1000)
        try await db.upsertProfile(profile, authKey: authKey)
        activeProfile = profile
        savedProfiles = (try? await db.listProfiles()) ?? savedProfiles

        // Recompute daily summaries with PlainAlgorithmEngine for every touched day and sleep day
        var summaryDays = touchedDays
        for item in itemsToStore {
            let sleepDay = RingTimeResolver.sleepDayKey(for: Date(timeIntervalSince1970: Double(item.record.timestampMs) / 1000.0))
            summaryDays.insert(sleepDay)
        }
        for dayKey in summaryDays.sorted() {
            statusMessage = "Computing daily metrics for \(dayKey)..."
            let loaded = await loadDayAndSleepRows(dayKey: dayKey, ringId: profile.peripheralId)
            guard !loaded.dayRows.isEmpty || !loaded.sleepRows.isEmpty else { continue }
            autoRecomputedKeysThisLaunch.insert(dayKey)
            let savedSummary = await computeAndSaveSummary(
                dayKey: dayKey,
                dayRows: loaded.dayRows,
                sleepRows: loaded.sleepRows,
                ringId: profile.peripheralId
            )
            #if DEBUG
            _ = await computeAndSaveDayComparison(
                dayKey: dayKey,
                dayRows: loaded.dayRows,
                sleepRows: loaded.sleepRows,
                baselineSummary: savedSummary,
                ringId: profile.peripheralId
            )
            #else
            _ = savedSummary
            #endif
        }

        let todayKey = RingTimeResolver.ouraDayKey(for: Date())
        if summaryDays.contains(todayKey) {
            selectedDayKey = todayKey
        }
        await refreshAvailableDays()
        statusMessage = "Synced \(batch.records.count) events across \(touchedDays.count) day(s)"
    }

    public func selectProfile(_ profile: StoredRingProfile) async {
        if activeProfile?.peripheralId != profile.peripheralId && connectionPhase == .ready {
            await session.disconnect()
        }
        activeProfile = profile
        productInfo = profile.productInfo
        capabilities = profile.capabilities
        autoRecomputedKeysThisLaunch.removeAll()
        await refreshAvailableDays()
    }

    public func recomputeAllDays() async {
        await runBusy("Recalculating daily metrics across all days...") {
            let ringId = self.activeProfile?.peripheralId
            for dayKey in self.availableDays.sorted() {
                let loaded = await self.loadDayAndSleepRows(dayKey: dayKey, ringId: ringId)
                guard !loaded.dayRows.isEmpty || !loaded.sleepRows.isEmpty else { continue }
                self.autoRecomputedKeysThisLaunch.insert(dayKey)
                let resolvedRingId = loaded.dayRows.first?.ringId ?? loaded.sleepRows.first?.ringId ?? (ringId ?? "local")
                let savedSummary = await self.computeAndSaveSummary(
                    dayKey: dayKey,
                    dayRows: loaded.dayRows,
                    sleepRows: loaded.sleepRows,
                    ringId: resolvedRingId
                )
                #if DEBUG
                _ = await self.computeAndSaveDayComparison(
                    dayKey: dayKey,
                    dayRows: loaded.dayRows,
                    sleepRows: loaded.sleepRows,
                    baselineSummary: savedSummary,
                    ringId: resolvedRingId
                )
                #else
                _ = savedSummary
                #endif
            }
            await self.loadDay(self.selectedDayKey)
        }
    }

    private func loadDayAndSleepRows(dayKey: String, ringId: String?) async -> (dayRows: [StoredEventRow], sleepRows: [StoredEventRow]) {
        var dayRows = (try? await db.loadEvents(dayKey: dayKey, ringId: ringId)) ?? []
        if dayRows.isEmpty, ringId != nil {
            dayRows = (try? await db.loadEvents(dayKey: dayKey, ringId: nil)) ?? []
        }

        var sleepRows: [StoredEventRow] = []
        if let bounds = RingTimeResolver.sleepWindowBoundsMs(for: dayKey) {
            sleepRows = (try? await db.loadEvents(startMs: bounds.startMs, endMs: bounds.endMs, ringId: ringId)) ?? []
            if sleepRows.isEmpty, ringId != nil {
                sleepRows = (try? await db.loadEvents(startMs: bounds.startMs, endMs: bounds.endMs, ringId: nil)) ?? []
            }
        }
        if sleepRows.isEmpty {
            sleepRows = dayRows
        }
        return (dayRows, sleepRows)
    }

    private static func isSleepSignalTag(_ tag: UInt8) -> Bool {
        tag == RingEventType.apiSleepAcmPeriod.rawValue
            || tag == RingEventType.apiSleepTempEvent.rawValue
            || tag == RingEventType.apiSleepPeriodInfo.rawValue
            || tag == RingEventType.apiSleepPeriodInfo2.rawValue
            || tag == RingEventType.apiBedtimePeriod.rawValue
    }

    private func computeAndSaveSummary(
        dayKey: String,
        dayRows: [StoredEventRow],
        sleepRows: [StoredEventRow],
        ringId: String
    ) async -> DailyMetricsSummary {
        let priorSummaries = (try? await db.loadAllSummaries(ringId: ringId)) ?? []
        let profile = biometricsProfile
        let baselines = HealthMetricsEngine.computePersonalBaselines(
            priorSummaries: priorSummaries,
            forDayKey: dayKey
        )
        var summary = await Task.detached(priority: .userInitiated) {
            let dayRecords = RingRecordDecoder.expandStoredRecords(dayRows)
            let sleepRecords = RingRecordDecoder.expandStoredRecords(sleepRows)
            let sleepInput = sleepRecords.isEmpty ? dayRecords : sleepRecords
            var base = HealthMetricsEngine.summarize(
                dayKey: dayKey,
                records: dayRecords,
                sleepRecords: sleepInput,
                profile: profile,
                baselineTempCelsius: baselines.skinTempBaselineCelsius
            )
            let algoEval = PlainAlgorithmEngine.evaluateDay(
                dayKey: dayKey,
                records: dayRecords,
                sleepRecords: sleepInput,
                baselineSummary: base,
                priorSummaries: priorSummaries,
                profile: profile
            )
            PlainAlgorithmEngine.apply(algoEval, to: &base)
            return base
        }.value

        HealthMetricsEngine.applyBaselines(baselines, to: &summary)
        try? await db.saveDailySummary(summary, ringId: ringId)
        allCachedSummaries = ((try? await db.loadAllSummaries(ringId: ringId)) ?? allCachedSummaries)
        if let onDaySummaryPersisted {
            await onDaySummaryPersisted(summary, dayRows, sleepRows)
        }
        return summary
    }

    #if DEBUG
    private func computeAndSaveDayComparison(
        dayKey: String,
        dayRows: [StoredEventRow],
        sleepRows: [StoredEventRow],
        baselineSummary: DailyMetricsSummary?,
        ringId: String
    ) async -> StoredDayComparisonBundle {
        let priors = (try? await db.loadAllSummaries(ringId: ringId)) ?? allCachedSummaries
        let profile = biometricsProfile
        let bundle = await Task.detached(priority: .userInitiated) {
            let dayRecords = RingRecordDecoder.expandStoredRecords(dayRows)
            let sleepRecords = RingRecordDecoder.expandStoredRecords(sleepRows)
            let sleepInput = sleepRecords.isEmpty ? dayRecords : sleepRecords
            let rawBaseline = baselineSummary ?? HealthMetricsEngine.summarize(
                dayKey: dayKey,
                records: dayRecords,
                sleepRecords: sleepInput,
                profile: profile
            )

            let openEval = OpenScienceEngine.evaluateDay(
                dayKey: dayKey,
                records: dayRecords,
                sleepRecords: sleepInput,
                baselineSummary: rawBaseline,
                priorSummaries: priors,
                profile: profile
            )
            let algoEval = PlainAlgorithmEngine.evaluateDay(
                dayKey: dayKey,
                records: dayRecords,
                sleepRecords: sleepInput,
                baselineSummary: rawBaseline,
                priorSummaries: priors,
                profile: profile
            )
            let openInts = HealthMetricsEngine.buildSleepIntervals(
                from: openEval.sleepEpochs,
                bedtimeEndMs: openEval.bedtimeEndMs
            )
            let algoInts = HealthMetricsEngine.buildSleepIntervals(
                from: algoEval.sleepEpochs,
                bedtimeEndMs: algoEval.bedtimeEndMs
            )
            let algoVsOpen = HealthMetricsEngine.computeHypnogramAgreement(
                ringIntervals: algoInts,
                externalIntervals: openInts
            )
            let checks = PlainAlgorithmEngine.buildCrossChecks(
                algorithm: algoEval,
                openScience: openEval,
                sleepAgreement: algoVsOpen
            )
            return StoredDayComparisonBundle(
                dayKey: dayKey,
                openScience: openEval,
                algorithm: algoEval,
                crossChecks: checks
            )
        }.value

        try? await db.saveDayComparison(bundle, ringId: ringId)
        return bundle
    }
    #endif

    /// Generates a temporary JSON or CSV export file URL for `dayKey`.
    public func exportDayFile(dayKey: String, summary: DailyMetricsSummary, rows: [StoredEventRow], asCSV: Bool) throws -> URL {
        let data = asCSV
            ? DataExporter.exportDayCSV(dayKey: dayKey, summary: summary, rows: rows)
            : try DataExporter.exportDayJSON(dayKey: dayKey, summary: summary, rows: rows)
        let ext = asCSV ? "csv" : "json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("freering_\(dayKey).\(ext)")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Exports all stored days, ring profile, and protocol logs into a single `.zip` archive URL for sharing.
    public func exportFullArchiveZIP() async throws -> URL {
        let ringId = activeProfile?.peripheralId
        let daysList = availableDays.isEmpty ? ((try? await db.availableDayKeys(ringId: nil)) ?? []) : availableDays
        var packedDays: [(dayKey: String, summary: DailyMetricsSummary, rows: [StoredEventRow])] = []
        for dayKey in daysList {
            var rows = try await db.loadEvents(dayKey: dayKey, ringId: ringId)
            if rows.isEmpty, ringId != nil {
                rows = try await db.loadEvents(dayKey: dayKey, ringId: nil)
            }
            var summary = try await db.loadDailySummary(dayKey: dayKey, ringId: ringId)
            if summary == nil, ringId != nil {
                summary = try await db.loadDailySummary(dayKey: dayKey, ringId: nil)
            }
            let resolvedSummary = summary ?? HealthMetricsEngine.summarize(
                dayKey: dayKey,
                records: rows.map(\.record),
                profile: biometricsProfile
            )
            packedDays.append((dayKey, resolvedSummary, rows))
        }
        let zip = try DataExporter.exportArchiveZIP(
            profile: activeProfile,
            days: packedDays,
            protocolLogs: protocolLogs
        )
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("freering_all_days_\(selectedDayKey).zip")
        try zip.write(to: url, options: .atomic)
        return url
    }

    // MARK: - Error Wrapper

    private func runBusy(_ label: String, work: () async throws -> Void) async {
        isBusy = true
        lastErrorMessage = nil
        statusMessage = label
        defer { isBusy = false }
        do {
            try await work()
        } catch {
            lastErrorMessage = error.localizedDescription
            statusMessage = "Error: \(error.localizedDescription)"
            protocolLogs.append(ProtocolLogEntry(direction: "ERR", note: "\(label) -> \(error.localizedDescription)"))
            if protocolLogs.count > 4000 {
                protocolLogs.removeFirst(protocolLogs.count - 4000)
            }
        }
    }
}
