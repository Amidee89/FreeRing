import SwiftUI
import FreeRingProtocol
import FreeRingCore

struct RingControlView: View {
    @EnvironmentObject private var store: RingStore
    @Environment(\.dismiss) private var dismiss

    var showsDismissButton: Bool = false

    @State private var isLiveActive = false
    @State private var showAdvancedInfo = false
    @State private var confirmFactoryReset = false
    @State private var confirmMemoryReset = false
    @State private var profilePendingUnpair: StoredRingProfile?
    @State private var showAllBLEDevices = false
    @State private var showLogsConsole = false
    @State private var copiedDiagnostics = false

    private let controllableCapabilities: [FeatureCapabilityId] = [
        .daytimeHr, .spo2, .realSteps, .aohr, .exerciseHr, .cvaPpgSampler, .ambientLight, .hrBroadcasting
    ]

    private var visibleDiscoveredRings: [DiscoveredRingPeripheral] {
        let base = showAllBLEDevices ? store.discoveredRings : store.discoveredOuraRings
        return base.filter { ring in
            showAllBLEDevices || !store.savedProfiles.contains(where: { $0.peripheralId == ring.id.uuidString })
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ringsOverviewSection

                if let active = store.activeProfile {
                    basicDeviceInfoSection(active: active)
                    basicActionsAndResetSection(active: active)
                }

                Section {
                    Toggle(isOn: $showAdvancedInfo.animation()) {
                        Label("Show Advanced Info", systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.medium))
                    }
                }

                if showAdvancedInfo {
                    if store.activeProfile != nil {
                        advancedActionsSection
                        liveTelemetrySection
                        featureControlSection
                    }
                    advancedDiscoverySection
                    diagnosticsSection
                }
            }
            .navigationTitle("Ring")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if store.connectionPhase == .scanning {
                        Button("Stop") { store.stopScan() }
                    } else {
                        Button("Scan") { store.startScan() }
                    }
                }
            }
            .sheet(isPresented: $showLogsConsole) {
                DiagnosticsConsoleSheet()
                    .environmentObject(store)
            }
            .sheet(item: $store.claimedRingPrompt) { claimed in
                ClaimedRingResetSheet(peripheral: claimed)
                    .environmentObject(store)
            }
            .alert("Reset Ring Memory?", isPresented: $confirmMemoryReset) {
                Button("Reset Memory", role: .destructive) {
                    Task { await store.unenrollAndResetRing(bleFactoryReset: false) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Erases stored physiological events on the ring while keeping Bluetooth pairing intact.")
            }
            .alert("Factory Reset Ring?", isPresented: $confirmFactoryReset) {
                Button("Factory Reset Ring", role: .destructive) {
                    Task { await store.unenrollAndResetRing(bleFactoryReset: true) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Performs BLE Factory Reset, wipes local pairing credentials, and puts the ring back into pairing mode so another device can claim it. Remember to tap 'Forget This Device' in iOS Settings -> Bluetooth afterwards.")
            }
            .alert(
                "Unpair \(profilePendingUnpair?.displayName ?? "Ring")?",
                isPresented: Binding(
                    get: { profilePendingUnpair != nil },
                    set: { if !$0 { profilePendingUnpair = nil } }
                )
            ) {
                Button("Unpair Ring", role: .destructive) {
                    if let target = profilePendingUnpair {
                        profilePendingUnpair = nil
                        Task { await store.removeLocalProfile(target) }
                    }
                }
                Button("Cancel", role: .cancel) { profilePendingUnpair = nil }
            } message: {
                Text("Removes local pairing keys for this ring while keeping previously synced health data. If needed, also tap 'Forget This Device' in iOS Settings -> Bluetooth.")
            }
        }
    }

    // MARK: - Basic & Multi-Ring Sections

    private var ringsOverviewSection: some View {
        Section(store.savedProfiles.count > 1 ? "Your Rings (\(store.savedProfiles.count))" : "Ring Connection") {
            HStack {
                Circle()
                    .fill(phaseColor)
                    .frame(width: 10, height: 10)
                Text(store.connectionPhase.rawValue.capitalized)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let batt = store.battery {
                    Label("\(batt.percentage)%", systemImage: batt.isCharging ? "battery.100.bolt" : "battery.100")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(batt.percentage < 20 ? .red : .secondary)
                }
            }
            if !store.statusMessage.isEmpty && store.statusMessage != "Idle" {
                Text(store.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let err = store.lastErrorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if store.savedProfiles.isEmpty && visibleDiscoveredRings.isEmpty {
                NoRingAttachedCard(isCompact: false) {
                    store.startScan()
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .padding(.vertical, 4)
            } else {
                ForEach(store.savedProfiles) { prof in
                    savedRingRow(prof)
                }
            }

            ForEach(visibleDiscoveredRings) { ring in
                discoveredRingRow(ring)
            }
        }
    }

    private func savedRingRow(_ prof: StoredRingProfile) -> some View {
        let isActive = store.activeProfile?.peripheralId == prof.peripheralId
        let isConnected = isActive && store.connectionPhase == .ready
        return HStack(spacing: 10) {
            Button {
                Task { await store.selectProfile(prof) }
            } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(isConnected ? Color.green : (isActive ? Color.accentColor : Color.secondary.opacity(0.35)))
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(prof.displayName)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            if isActive {
                                Text(isConnected ? "Connected" : "Active")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((isConnected ? Color.green : Color.accentColor).opacity(0.15))
                                    .foregroundStyle(isConnected ? .green : .accentColor)
                                    .clipShape(Capsule())
                            }
                        }
                        let meta = [
                            prof.serialNumber.isEmpty ? nil : "SN \(prof.serialNumber)",
                            prof.firmwareVersion.isEmpty ? nil : "FW \(prof.firmwareVersion)"
                        ].compactMap { $0 }.joined(separator: " · ")
                        if !meta.isEmpty {
                            Text(meta)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            if !isConnected, let uuid = UUID(uuidString: prof.peripheralId) {
                Button("Connect") {
                    Task {
                        await store.selectProfile(prof)
                        await store.connectOrClaim(peripheral: DiscoveredRingPeripheral(id: uuid, name: prof.displayName, rssi: -60))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(store.isBusy)
            }
        }
        .swipeActions(edge: .trailing) {
            Button("Unpair", role: .destructive) {
                profilePendingUnpair = prof
            }
        }
    }

    private func discoveredRingRow(_ ring: DiscoveredRingPeripheral) -> some View {
        let isKnownRing = store.savedProfiles.contains(where: { $0.peripheralId == ring.id.uuidString })
        return VStack(alignment: .leading, spacing: 6) {
            DiscoveredRingMetadataView(ring: ring, isKnownRing: isKnownRing, showRSSIInline: false)
            if !isKnownRing && !ring.isAlreadyConnectedBySystem, let adv = ring.ouraAdvertisement {
                if adv.inFactoryReset {
                    ReadyToClaimBlueLightBanner()
                } else if adv.requiresPairingActivation {
                    PairingModeGuidanceBanner(adv: adv)
                }
            }
            Button(isKnownRing ? "Connect & Sync" : (ring.ouraAdvertisement?.inFactoryReset == true ? "Claim Ring" : "Connect Ring")) {
                Task { await store.connectOrClaim(peripheral: ring) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(store.isBusy)
        }
        .padding(.vertical, 4)
    }

    private func basicDeviceInfoSection(active: StoredRingProfile) -> some View {
        let p = store.productInfo ?? active.productInfo
        let serial = [p.serialNumber, active.serialNumber]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let fw = [store.firmware?.firmware, active.firmwareVersion]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let sizeText = p.ringSize.trimmingCharacters(in: .whitespacesAndNewlines)
        let colorText = p.color.trimmingCharacters(in: .whitespacesAndNewlines)
        let hardwareText = [p.hardwareTypeRaw, p.design]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        return Section("Device Info") {
            LabeledContent("Name", value: active.displayName)
            if let serial {
                LabeledContent("Serial", value: serial)
            }
            if !hardwareText.isEmpty {
                LabeledContent("Model", value: hardwareText)
            }
            if !sizeText.isEmpty {
                LabeledContent("Size", value: sizeText)
            }
            if !colorText.isEmpty {
                LabeledContent("Color", value: colorText)
            }
            if let fw {
                LabeledContent("Firmware", value: fw)
            }
            if active.lastSyncUtcMs > 0 {
                let date = Date(timeIntervalSince1970: Double(active.lastSyncUtcMs) / 1000.0)
                LabeledContent("Last Sync", value: date.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }

    private func basicActionsAndResetSection(active: StoredRingProfile) -> some View {
        Section("Actions") {
            Button {
                Task { await store.syncNow(fullResync: false) }
            } label: {
                Label("Sync New Events", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(store.isBusy)

            if store.connectionPhase == .ready {
                Button {
                    Task { await store.disconnect() }
                } label: {
                    Label("Disconnect Ring", systemImage: "bolt.slash")
                }
            } else if let uuid = UUID(uuidString: active.peripheralId) {
                Button {
                    Task {
                        await store.connectOrClaim(peripheral: DiscoveredRingPeripheral(id: uuid, name: active.displayName, rssi: -60))
                    }
                } label: {
                    Label("Connect Ring", systemImage: "dot.radiowaves.left.and.right")
                }
                .disabled(store.isBusy)
            }

            Button("Reset Ring Memory (Keep Pair)", role: .destructive) {
                confirmMemoryReset = true
            }
            .disabled(store.connectionPhase != .ready || store.isBusy)

            Button("Factory Reset Ring", role: .destructive) {
                confirmFactoryReset = true
            }
            .disabled(store.connectionPhase != .ready || store.isBusy)

            Button("Unpair Ring from App", role: .destructive) {
                profilePendingUnpair = active
            }
            .disabled(store.isBusy)
        }
    }

    // MARK: - Advanced Info Sections

    private var advancedActionsSection: some View {
        Section("Advanced Ring Actions") {
            if let fw = store.firmware {
                LabeledContent("API / BT", value: "\(fw.api) / \(fw.bluetooth)")
                if !fw.bootloader.isEmpty {
                    LabeledContent("Bootloader", value: fw.bootloader)
                }
                if !fw.macAddress.isEmpty {
                    LabeledContent("MAC", value: fw.macAddress)
                }
            }

            Button {
                Task { await store.syncNow(fullResync: true) }
            } label: {
                Label("Full History Resync (From Index 0)", systemImage: "arrow.counterclockwise")
            }
            .disabled(store.isBusy)

            Button {
                Task { await store.triggerSleepCheck(force: true) }
            } label: {
                Label("Force Ring Sleep Analysis", systemImage: "bed.double")
            }
            .disabled(store.connectionPhase != .ready || store.isBusy)

            Button {
                Task { await store.recomputeAllDays() }
            } label: {
                Label("Recalculate Daily Metrics", systemImage: "arrow.clockwise.circle")
            }
            .disabled(store.isBusy)

            if store.connectionPhase == .ready {
                Button {
                    Task { await store.enableFlightMode() }
                } label: {
                    Label("Enable Flight Mode", systemImage: "airplane")
                }
            }
        }
    }

    private var advancedDiscoverySection: some View {
        Section("Advanced BLE Scanner") {
            PairingPreparationHintBanner(rings: store.discoveredOuraRings)

            Toggle("Show All Nearby BLE Devices (\(store.discoveredRings.count))", isOn: $showAllBLEDevices)
                .font(.subheadline)

            Button {
                Task { await store.autoConnectOuraRing() }
            } label: {
                Label("Instant Auto-Connect Oura Ring", systemImage: "bolt.horizontal.circle.fill")
            }
            .disabled(store.isBusy)

            Button {
                store.clearCacheAndRescan()
            } label: {
                Label("Clear BLE Cache & Fresh Scan", systemImage: "arrow.clockwise.circle")
            }
        }
    }

    private var diagnosticsSection: some View {
        let txCount = store.protocolLogs.filter { $0.direction == "TX" }.count
        let rxCount = store.protocolLogs.filter { $0.direction == "RX" }.count
        let errCount = store.protocolLogs.filter { $0.direction == "ERR" }.count
        return Section("BLE & Packet Diagnostics (\(store.protocolLogs.count))") {
            HStack {
                Text("TX \(txCount) · RX \(rxCount) · ERR \(errCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(errCount > 0 ? .red : .secondary)
                Spacer()
                Button("Open Console") {
                    showLogsConsole = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = store.formattedDiagnosticsDump()
                    copiedDiagnostics = true
                } label: {
                    Label(copiedDiagnostics ? "Copied!" : "Copy Full Dump", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("Clear Logs", role: .destructive) {
                    store.clearProtocolLogs()
                    copiedDiagnostics = false
                }
                .controlSize(.small)
                .disabled(store.protocolLogs.isEmpty)
            }

            ForEach(Array(store.protocolLogs.suffix(6).reversed())) { entry in
                ProtocolLogRowView(entry: entry)
            }
        }
    }

    private var liveTelemetrySection: some View {
        Section("Live PPG & Real-Time HR") {
            Toggle("Stream Live Measurements", isOn: Binding(
                get: { isLiveActive },
                set: { newVal in
                    isLiveActive = newVal
                    Task { await store.toggleLiveMeasurements(active: newVal) }
                }
            ))
            .disabled(store.connectionPhase != .ready)

            if let live = store.liveTelemetry {
                HStack {
                    VStack(alignment: .leading) {
                        Text(live.heartRateBpm.map { "\($0) bpm" } ?? "-- bpm")
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(FRTheme.heartRate)
                        Text("IBI: \(live.ibiMs.map { "\($0) ms" } ?? "--") · Quality: \(live.quality.map(String.init) ?? "--")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                if !live.rawPacketHex.isEmpty {
                    Text(live.rawPacketHex)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var featureControlSection: some View {
        Section("Ring Feature Modes & Capabilities") {
            ForEach(controllableCapabilities, id: \.self) { cap in
                let st = store.featureStatuses[cap.rawValue]
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cap.displayName)
                            .font(.subheadline)
                        if let st {
                            Text("Mode: \(st.mode?.displayName ?? "?") · State: \(st.state?.displayName ?? "?")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Menu {
                        ForEach([FeatureMode.automatic, .off, .requested, .connectedLive], id: \.self) { mode in
                            Button(mode.displayName) {
                                Task { await store.setFeature(cap, mode: mode) }
                            }
                        }
                    } label: {
                        Text(st?.mode?.displayName ?? "Set")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(FRTheme.elevatedSurface)
                            .clipShape(Capsule())
                    }
                    .disabled(store.connectionPhase != .ready)
                }
            }

            if !store.capabilities.isEmpty {
                DisclosureGroup("Reported Capabilities (\(store.capabilities.count))") {
                    ForEach(store.capabilities, id: \.id) { c in
                        HStack {
                            Text(c.knownCapability?.displayName ?? "Capability 0x\(String(format: "%02X", c.id))")
                                .font(.caption)
                            Spacer()
                            Text("v\(c.version)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var phaseColor: Color {
        switch store.connectionPhase {
        case .ready: return .green
        case .scanning, .connecting, .discoveringServices: return .orange
        case .poweredOff, .unauthorized: return .red
        case .disconnected: return .gray
        }
    }
}
