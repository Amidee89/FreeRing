import SwiftUI
import UIKit
import FreeRingProtocol
import FreeRingCore

enum DiagnosticsLogFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case packets = "TX / RX"
    case ble = "BLE"
    case errors = "Errors"
    var id: String { rawValue }
}

private enum DiagnosticsFormatter {
    static let clockMs: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func timestamp(_ ms: Int64) -> String {
        clockMs.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }

    static func color(for direction: String) -> Color {
        switch direction {
        case "TX": return .blue
        case "RX": return .green
        case "BLE": return .teal
        case "ERR": return .red
        default: return .secondary
        }
    }

    static func byteCountLabel(hex: String) -> String? {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let count = trimmed.split(separator: " ").count
        return "\(count)B"
    }
}

/// Compact row used across inline consoles and the full DiagnosticsConsoleSheet.
struct ProtocolLogRowView: View {
    let entry: ProtocolLogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(entry.direction)
                    .font(.caption2.weight(.bold).monospaced())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(DiagnosticsFormatter.color(for: entry.direction).opacity(0.16))
                    .foregroundStyle(DiagnosticsFormatter.color(for: entry.direction))
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                Text(entry.note)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(entry.direction == "ERR" ? .red : .primary)
                    .lineLimit(2)

                Spacer()

                if let bytes = DiagnosticsFormatter.byteCountLabel(hex: entry.hex) {
                    Text(bytes)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(DiagnosticsFormatter.timestamp(entry.timestampMs))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            if !entry.hex.isEmpty {
                Text(entry.hex)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Full-screen modal packet & BLE diagnostics console with filtering, search, copy, share, and clear.
struct DiagnosticsConsoleSheet: View {
    @EnvironmentObject private var store: RingStore
    @Environment(\.dismiss) private var dismiss

    @State private var filter: DiagnosticsLogFilter = .all
    @State private var searchText: String = ""
    @State private var copiedBanner = false
    @State private var exportItem: ExportedFileItem?

    private var filteredEntries: [ProtocolLogEntry] {
        let reversed = store.protocolLogs.reversed()
        return reversed.filter { entry in
            switch filter {
            case .all: break
            case .packets: if entry.direction != "TX" && entry.direction != "RX" { return false }
            case .ble: if entry.direction != "BLE" && entry.direction != "INFO" { return false }
            case .errors: if entry.direction != "ERR" { return false }
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return entry.note.lowercased().contains(q)
                || entry.hex.lowercased().contains(q)
                || entry.direction.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                summaryStrip
                Picker("Filter", selection: $filter) {
                    ForEach(DiagnosticsLogFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if copiedBanner {
                    Text("Copied full diagnostics & packet dump to clipboard")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.bottom, 6)
                }

                List(filteredEntries) { entry in
                    ProtocolLogRowView(entry: entry)
                }
                .listStyle(.plain)
            }
            .navigationTitle("BLE & Packet Console")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Filter hex, opcode, BLE event...")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = store.formattedDiagnosticsDump()
                        copiedBanner = true
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    Button {
                        exportDump()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        store.clearProtocolLogs()
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
            .sheet(item: $exportItem) { item in
                ShareSheet(items: [item.url])
            }
        }
    }

    private var summaryStrip: some View {
        let txCount = store.protocolLogs.filter { $0.direction == "TX" }.count
        let rxCount = store.protocolLogs.filter { $0.direction == "RX" }.count
        let errCount = store.protocolLogs.filter { $0.direction == "ERR" }.count
        return HStack(spacing: 12) {
            statBadge(label: "Phase", value: store.connectionPhase.rawValue, color: .primary)
            statBadge(label: "TX", value: "\(txCount)", color: .blue)
            statBadge(label: "RX", value: "\(rxCount)", color: .green)
            statBadge(label: "ERR", value: "\(errCount)", color: errCount > 0 ? .red : .secondary)
            statBadge(label: "BLE Found", value: "\(store.discoveredRings.count)", color: .teal)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(FRTheme.cardBackground)
    }

    private func statBadge(label: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func exportDump() {
        let text = store.formattedDiagnosticsDump()
        let stamp = Int(Date().timeIntervalSince1970)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("freering_ble_diagnostics_\(stamp).txt")
        if (try? text.data(using: .utf8)?.write(to: url, options: .atomic)) != nil {
            exportItem = ExportedFileItem(url: url)
        }
    }
}

/// Onboarding / status card shown whenever no physical Oura Ring is attached to FreeRing.
struct NoRingAttachedCard: View {
    var isCompact: Bool = false
    let onConnectTapped: () -> Void

    var body: some View {
        FRCard {
            if isCompact {
                HStack(spacing: 12) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 40, height: 40)
                        .background(Color.accentColor.opacity(0.12))
                        .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text("No Oura Ring Attached")
                            .font(.subheadline.weight(.semibold))
                        Text("Connect your physical ring to sync new telemetry.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Connect") {
                        onConnectTapped()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "circle.circle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(Color.accentColor)

                    Text("No Oura Ring Attached")
                        .font(.headline)

                    Text("Scan for a nearby Oura Ring to claim and pair it automatically. Take your ring off its powered charger and place it back on until a white light pulses slowly (or blue if factory-reset).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Button {
                        onConnectTapped()
                    } label: {
                        Label("Connect an Oura Ring", systemImage: "dot.radiowaves.left.and.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
    }
}

/// Interactive Bluetooth scan, broad raw BLE fallback, and smart connect sheet.
struct ConnectRingSheet: View {
    @EnvironmentObject private var store: RingStore
    @Environment(\.dismiss) private var dismiss

    @State private var showAllBLEDevices = false
    @State private var showLogsConsole = false

    private var visibleDevices: [DiscoveredRingPeripheral] {
        showAllBLEDevices ? store.discoveredRings : store.discoveredOuraRings
    }

    var body: some View {
        NavigationStack {
            Group {
                if let claimed = store.claimedRingPrompt {
                    ScrollView {
                        ClaimedRingResetView(peripheral: claimed) {
                            store.dismissClaimedRingPrompt()
                        }
                        .padding(16)
                    }
                    .background(FRTheme.groupedBackground)
                } else {
                    discoveryList
                }
            }
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        store.dismissClaimedRingPrompt()
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showLogsConsole = true
                    } label: {
                        Label("Logs (\(store.protocolLogs.count))", systemImage: "terminal")
                    }
                    if store.claimedRingPrompt == nil {
                        if store.connectionPhase == .scanning {
                            Button("Stop") { store.stopScan() }
                        } else {
                            Button("Rescan") { store.startScan() }
                        }
                    }
                }
            }
            .sheet(isPresented: $showLogsConsole) {
                DiagnosticsConsoleSheet()
                    .environmentObject(store)
            }
        }
        .onAppear {
            store.startScan()
        }
        .onDisappear {
            store.stopScan()
        }
        .onChange(of: store.isBusy) { _, busy in
            if !busy && store.connectionPhase == .ready && store.claimedRingPrompt == nil && store.hasAttachedRing {
                dismiss()
            }
        }
    }

    private var sheetTitle: String {
        guard store.claimedRingPrompt != nil else { return "Connect Oura Ring" }
        switch store.claimedRingPromptStage {
        case .confirmFactoryReset: return "Reset & Claim Ring"
        case .forgotDeviceRequired: return "Finish Claiming Ring"
        }
    }

    private var discoveryList: some View {
        List {
            Section("How to Pair Your Ring") {
                PairingPreparationHintBanner(rings: store.discoveredOuraRings)
            }

            Section("Scanner State") {
                HStack {
                    Circle()
                        .fill(store.connectionPhase == .scanning ? Color.orange : (store.connectionPhase == .ready ? Color.green : Color.secondary))
                        .frame(width: 9, height: 9)
                    Text(store.connectionPhase.rawValue)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("Oura: \(store.discoveredOuraRings.count) · All BLE: \(store.discoveredRings.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(store.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let err = store.lastErrorMessage {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Toggle("Show All Nearby BLE Devices (\(store.discoveredRings.count))", isOn: $showAllBLEDevices)
                    .font(.subheadline)

                Button {
                    Task { await store.autoConnectOuraRing() }
                } label: {
                    Label("Instant Auto-Connect Oura Ring", systemImage: "bolt.horizontal.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isBusy)

                Button {
                    store.clearCacheAndRescan()
                } label: {
                    Label("Clear BLE Cache & Fresh Scan", systemImage: "arrow.clockwise.circle")
                }
                .font(.subheadline)
            }

            Section(showAllBLEDevices ? "All Visible BLE Peripherals" : "Oura & DFU Peripherals") {
                if visibleDevices.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            if store.connectionPhase == .scanning {
                                ProgressView()
                                Text("Scanning unfiltered BLE (`withServices: nil`)...")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("No matching rings discovered yet.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text("Place the ring on its powered charger, lift it off briefly, and set it back on until the white light pulses slowly (or blue if reset). Toggle 'Show All Nearby BLE Devices' above to inspect unnamed peripherals.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(visibleDevices) { ring in
                        let isKnown = store.savedProfiles.contains(where: { $0.peripheralId == ring.id.uuidString })
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 12) {
                                DiscoveredRingMetadataView(ring: ring, isKnownRing: isKnown, showRSSIInline: true)
                                Spacer()
                                Button(isKnown ? "Connect" : (ring.ouraAdvertisement?.inFactoryReset == true ? "Claim" : "Pair")) {
                                    Task { await store.connectOrClaim(peripheral: ring) }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(store.isBusy)
                            }
                            if !isKnown && !ring.isAlreadyConnectedBySystem,
                               let adv = ring.ouraAdvertisement {
                                if adv.inFactoryReset {
                                    ReadyToClaimBlueLightBanner()
                                } else if adv.requiresPairingActivation {
                                    PairingModeGuidanceBanner(adv: adv)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            if !store.protocolLogs.isEmpty {
                Section("Recent BLE & Packet Events") {
                    ForEach(Array(store.protocolLogs.suffix(12).reversed())) { entry in
                        ProtocolLogRowView(entry: entry)
                    }
                    Button("Open Full Packet & BLE Console (\(store.protocolLogs.count))") {
                        showLogsConsole = true
                    }
                }
            }
        }
    }
}

/// Shared discovered-peripheral metadata block used by both `RingControlView` and `ConnectRingSheet`.
struct DiscoveredRingMetadataView: View {
    let ring: DiscoveredRingPeripheral
    let isKnownRing: Bool
    var showRSSIInline: Bool = true

    private var adv: OuraManufacturerAdvertisement? { ring.ouraAdvertisement }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(ring.name)
                    .font(.subheadline.weight(.semibold))
                if ring.isProbableOura {
                    badge(adv?.hardwareDisplayName.uppercased() ?? "OURA", color: .green)
                }
                if ring.isAlreadyConnectedBySystem {
                    badge("System", color: .blue)
                }
                if let adv {
                    if adv.inCharger {
                        badge("In Charger", color: .teal)
                    }
                    if adv.inFactoryReset {
                        badge("Factory Reset", color: .purple)
                    } else if adv.inPairingMode {
                        badge("Pairing Ready", color: .green)
                    } else if adv.requiresPairingActivation && !isKnownRing && !ring.isAlreadyConnectedBySystem {
                        badge("Pairing Off", color: .orange)
                    }
                }
                if !ring.isConnectable {
                    badge("Beacon Only", color: .orange)
                }
                if !showRSSIInline {
                    Spacer()
                    Text("\(ring.rssi) dBm")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Text(showRSSIInline ? "\(ring.id.uuidString) · \(ring.rssi) dBm" : ring.id.uuidString)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)

            if !ring.advertisedServiceUUIDs.isEmpty {
                Text("UUIDs: \(ring.advertisedServiceUUIDs.joined(separator: ", "))")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }

            if !ring.manufacturerDataHex.isEmpty {
                let decodedSuffix = adv.map { " (\($0.summaryDescription))" } ?? ""
                Text("Mfg: \(ring.manufacturerDataHex)\(decodedSuffix)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func badge(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

/// Always-visible instructions telling the user how to wake/reseat the ring on the charger to enable Pairing Mode.
struct PairingPreparationHintBanner: View {
    let rings: [DiscoveredRingPeripheral]

    var body: some View {
        let hasBlueReset = rings.contains(where: { $0.ouraAdvertisement?.inFactoryReset == true })
        let hasPairingReady = rings.contains(where: { $0.ouraAdvertisement?.inPairingMode == true })
        let needsReseat = rings.contains(where: { $0.ouraAdvertisement?.requiresPairingActivation == true })

        HStack(alignment: .top, spacing: 10) {
            Image(systemName: hasBlueReset ? "checkmark.seal.fill" : (hasPairingReady ? "wave.3.right.circle.fill" : "arrow.up.and.down.circle.fill"))
                .foregroundStyle(hasBlueReset ? .blue : (hasPairingReady ? .green : .orange))
                .font(.title3)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text(headerTitle(hasBlueReset: hasBlueReset, hasPairingReady: hasPairingReady, needsReseat: needsReseat))
                    .font(.subheadline.weight(.semibold))
                Text(headerDetail(hasBlueReset: hasBlueReset, hasPairingReady: hasPairingReady, needsReseat: needsReseat))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func headerTitle(hasBlueReset: Bool, hasPairingReady: Bool, needsReseat: Bool) -> String {
        if hasBlueReset { return "Blue Light (Factory Reset) — Ready to Claim" }
        if hasPairingReady { return "Pairing Mode Active (White Light)" }
        if needsReseat { return "Take Ring Off Base & Place Back On" }
        return "Before Connecting: Activate Pairing Mode"
    }

    private func headerDetail(hasBlueReset: Bool, hasPairingReady: Bool, needsReseat: Bool) -> String {
        if hasBlueReset {
            return "Tap Pair / Connect below. When iOS asks 'Bluetooth Pairing Request', tap Pair. If iOS reports stale pairing info, choose Forget This Device in Settings -> Bluetooth first."
        }
        if hasPairingReady {
            return "Your ring is advertising Pairing Ready. Tap Pair / Connect now to claim or reset it."
        }
        if needsReseat {
            return "Ring is on the charger with Pairing Mode OFF. Lift the ring off the base and place it back on until a white light pulses slowly."
        }
        return "Put the ring on its powered charger, then lift it off and place it back on until a white light pulses slowly (or blue if factory-reset)."
    }
}

/// Banner shown when a discovered ring is advertising `inFactoryReset` (blue pulsing LED).
struct ReadyToClaimBlueLightBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundStyle(.blue)
                .font(.caption)
                .padding(.top, 2)
            Text("Factory Reset (blue LED) — ready to claim. Tap Pair/Connect and accept iOS 'Bluetooth Pairing Request'. If claiming previously failed after reset, choose Forget This Device in Settings -> Bluetooth first.")
                .font(.caption)
                .foregroundStyle(.blue)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Explains why unbonded Gen 4 rings reject connections when `inPairingMode == false`.
struct PairingModeGuidanceBanner: View {
    let adv: OuraManufacturerAdvertisement

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lightbulb.max.fill")
                .foregroundStyle(.orange)
                .font(.caption)
                .padding(.top, 2)
            Text(
                adv.inCharger
                    ? "On charger with Pairing Mode OFF: lift ring off charger and place it back on until a white light pulses slowly (so pairing=ON), then connect."
                    : "Pairing Mode OFF: place the ring on its powered charger, lift & re-seat until a white light pulses slowly, then connect."
            )
            .font(.caption)
            .foregroundStyle(.orange)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Guided Reset & Claim workflow shown when an already-claimed ring (`AUTH_KEY_ALREADY_SET`) is encountered
/// OR when post-reset claiming requires clearing a stale iOS Bluetooth pairing (`CBError code=14`).
struct ClaimedRingResetView: View {
    @EnvironmentObject private var store: RingStore
    let peripheral: DiscoveredRingPeripheral
    let onCancel: () -> Void

    @State private var showLogsConsole = false

    private var isForgotDeviceStage: Bool {
        if case .forgotDeviceRequired = store.claimedRingPromptStage { return true }
        return false
    }

    private var isAlreadyReset: Bool {
        if case .forgotDeviceRequired(let reset) = store.claimedRingPromptStage {
            return reset || peripheral.ouraAdvertisement?.inFactoryReset == true
        }
        return peripheral.ouraAdvertisement?.inFactoryReset == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .center, spacing: 10) {
                Image(systemName: isForgotDeviceStage ? (isAlreadyReset ? "checkmark.circle.fill" : "exclamationmark.triangle.fill") : "arrow.counterclockwise.circle.fill")
                    .font(.system(size: 50))
                    .foregroundStyle(isForgotDeviceStage ? (isAlreadyReset ? .blue : .orange) : .orange)

                Text(titleText)
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)

                Text(subtitleText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)

            if isForgotDeviceStage {
                FRCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Finish Claiming in 3 Steps")
                            .font(.headline)
                        Label("1. Open iOS Settings -> Bluetooth.", systemImage: "gearshape.fill")
                            .font(.subheadline)
                        Label("2. Tap (i) next to your Oura ring (\(peripheral.name)) and choose Forget This Device.", systemImage: "trash.circle")
                            .font(.subheadline)
                        Label("3. Return to FreeRing, tap Claim Reset Ring below, and tap Pair if iOS asks.", systemImage: "link.badge.plus")
                            .font(.subheadline)
                    }
                }
            } else {
                FRCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Before You Reset")
                            .font(.headline)
                        Label("Place the ring on its charger (or ensure at least 50% battery).", systemImage: "battery.75")
                            .font(.subheadline)
                        Label("Factory reset erases stored pairing info and unsynced data on the ring.", systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                        Label("After reset turns the ring blue, if this iPhone was paired before, you'll be asked to tap Forget This Device in Settings -> Bluetooth before claiming.", systemImage: "lock.shield")
                            .font(.subheadline)
                    }
                }
            }

            if let guidance = store.claimedRingResetGuidance {
                FRCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(isForgotDeviceStage ? "Bluetooth Pairing Out of Date" : "Reset Needs Attention", systemImage: "info.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isForgotDeviceStage && isAlreadyReset ? .blue : .orange)
                        Text(guidance)
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                }
            }

            if store.isBusy {
                FRCard {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(store.statusMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }

            VStack(spacing: 10) {
                if isForgotDeviceStage {
                    Button {
                        Task { await store.claimAlreadyResetRing(peripheral) }
                    } label: {
                        Label("Claim Reset Ring", systemImage: "checkmark.seal.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .controlSize(.large)
                    .disabled(store.isBusy)

                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Open iOS Settings", systemImage: "gear")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusy)
                } else {
                    Button(role: .destructive) {
                        Task { await store.resetAndClaimRing(peripheral) }
                    } label: {
                        Label(
                            store.claimedRingResetGuidance == nil ? "Reset Ring & Claim Here" : "Retry Reset & Claim",
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.large)
                    .disabled(store.isBusy)
                }

                Button {
                    showLogsConsole = true
                } label: {
                    Label("View Live BLE & Packet Logs (\(store.protocolLogs.count))", systemImage: "terminal")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button("Cancel", role: .cancel) {
                    onCancel()
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
                .disabled(store.isBusy)
            }

            if !store.protocolLogs.isEmpty {
                FRCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Recent Events")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                        ForEach(Array(store.protocolLogs.suffix(8).reversed())) { entry in
                            ProtocolLogRowView(entry: entry)
                            Divider()
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showLogsConsole) {
            DiagnosticsConsoleSheet()
                .environmentObject(store)
        }
    }

    private var titleText: String {
        if isForgotDeviceStage {
            return isAlreadyReset ? "Ring Reset Complete (Blue Light)" : "Forget Old Bluetooth Pairing"
        }
        return "\(peripheral.name) Is Already Claimed"
    }

    private var subtitleText: String {
        if isForgotDeviceStage {
            return isAlreadyReset
                ? "Your ring erased its old keys and is ready to claim, but iOS still holds the pre-reset Bluetooth pairing."
                : "iOS holds a stale Bluetooth pairing for this ring. Forget it in Settings -> Bluetooth, then claim again."
        }
        return "This ring is paired to another phone or Oura account. Reset it to pairing mode so FreeRing can claim it automatically."
    }
}

/// Modal wrapper around `ClaimedRingResetView` for views presenting it directly.
struct ClaimedRingResetSheet: View {
    @EnvironmentObject private var store: RingStore
    let peripheral: DiscoveredRingPeripheral

    private var sheetTitle: String {
        switch store.claimedRingPromptStage {
        case .confirmFactoryReset: return "Reset & Claim Ring"
        case .forgotDeviceRequired: return "Finish Claiming Ring"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                ClaimedRingResetView(peripheral: peripheral) {
                    store.dismissClaimedRingPrompt()
                }
                .padding(16)
            }
            .background(FRTheme.groupedBackground)
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { store.dismissClaimedRingPrompt() }
                        .disabled(store.isBusy)
                }
            }
        }
        .interactiveDismissDisabled(store.isBusy)
    }
}
