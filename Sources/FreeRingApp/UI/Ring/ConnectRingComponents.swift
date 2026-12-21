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

private func openIOSSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
    }
}

enum OnboardingBiometricsParser {
    static func parseDecimal(_ raw: String) -> Double? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard !normalized.isEmpty, let value = Double(normalized), value.isFinite else {
            return nil
        }
        return value
    }

    static func formatDecimal(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }

    static func validatedProfile(
        base: UserBiometricsProfile,
        ageYears: Int,
        biologicalSex: UserBiometricsProfile.BiologicalSex,
        heightText: String,
        weightText: String
    ) -> UserBiometricsProfile? {
        guard let height = parseDecimal(heightText), (100.0...250.0).contains(height),
              let weight = parseDecimal(weightText), (25.0...300.0).contains(weight) else {
            return nil
        }
        var updated = base
        updated.ageYears = min(110, max(10, ageYears))
        updated.biologicalSex = biologicalSex
        updated.heightCm = height
        updated.weightKg = weight
        return updated
    }
}

private struct OnboardingStepBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.14))
            .foregroundStyle(Color.accentColor)
            .clipShape(Capsule())
    }
}

/// First-open onboarding card capturing the biometric covariates needed by FreeRing's algorithms.
struct BiometricsOnboardingCard: View {
    let initialProfile: UserBiometricsProfile
    let onContinue: (UserBiometricsProfile) -> Void

    @State private var ageYears: Int
    @State private var biologicalSex: UserBiometricsProfile.BiologicalSex
    @State private var heightText: String
    @State private var weightText: String

    init(
        initialProfile: UserBiometricsProfile,
        onContinue: @escaping (UserBiometricsProfile) -> Void
    ) {
        self.initialProfile = initialProfile
        self.onContinue = onContinue
        self._ageYears = State(initialValue: initialProfile.ageYears)
        self._biologicalSex = State(initialValue: initialProfile.biologicalSex)
        self._heightText = State(initialValue: OnboardingBiometricsParser.formatDecimal(initialProfile.heightCm))
        self._weightText = State(initialValue: OnboardingBiometricsParser.formatDecimal(initialProfile.weightKg))
    }

    private var validatedProfile: UserBiometricsProfile? {
        OnboardingBiometricsParser.validatedProfile(
            base: initialProfile,
            ageYears: ageYears,
            biologicalSex: biologicalSex,
            heightText: heightText,
            weightText: weightText
        )
    }

    private var heightError: Bool {
        guard let v = OnboardingBiometricsParser.parseDecimal(heightText) else { return true }
        return !(100.0...250.0).contains(v)
    }

    private var weightError: Bool {
        guard let v = OnboardingBiometricsParser.parseDecimal(weightText) else { return true }
        return !(25.0...300.0).contains(v)
    }

    var body: some View {
        FRCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    OnboardingStepBadge(text: "Step 1 of 3 · Profile")
                    Spacer()
                    Image(systemName: "person.crop.circle.badge.checkmark")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to FreeRing")
                        .font(.title3.weight(.bold))
                    Text("Used for calories, BMI, and ranges. Stored on device.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 12) {
                    HStack {
                        Text("Age")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Stepper("\(ageYears) yrs", value: $ageYears, in: 10...110)
                            .labelsHidden()
                        Text("\(ageYears) yrs")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .frame(minWidth: 56, alignment: .trailing)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Biological Sex")
                            .font(.subheadline.weight(.medium))
                        Picker("Biological Sex", selection: $biologicalSex) {
                            ForEach(UserBiometricsProfile.BiologicalSex.allCases, id: \.self) { sex in
                                Text(sex.label).tag(sex)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    Divider()

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Height (cm)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextField("175", text: $heightText)
                                .keyboardType(.decimalPad)
                                .textFieldStyle(.roundedBorder)
                            if heightError {
                                Text("100–250 cm")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Weight (kg)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextField("72", text: $weightText)
                                .keyboardType(.decimalPad)
                                .textFieldStyle(.roundedBorder)
                            if weightError {
                                Text("25–300 kg")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }
                .padding(12)
                .background(FRTheme.elevatedSurface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Label("Ring size & model sync automatically.", systemImage: "circle.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    if let profile = validatedProfile {
                        onContinue(profile)
                    }
                } label: {
                    Text("Save & Continue")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(validatedProfile == nil)
            }
        }
    }
}

/// Pre-pairing card checking for rings currently connected to iOS and warning users to unenroll from other apps
/// and forget any stale iOS Bluetooth pairing before/after factory reset.
struct RingEnrollmentCheckCard: View {
    @EnvironmentObject private var store: RingStore
    let onBack: () -> Void
    let onContinue: () -> Void

    @State private var confirmsDetectedRing: Bool?

    private var systemRings: [DiscoveredRingPeripheral] {
        store.systemConnectedOuraRings
    }

    private var nearbyNonSystemRings: [DiscoveredRingPeripheral] {
        store.discoveredOuraRings.filter { !$0.isAlreadyConnectedBySystem }
    }

    var body: some View {
        FRCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    OnboardingStepBadge(text: "Step 2 of 3 · Before You Pair")
                    Spacer()
                    Image(systemName: headerIcon)
                        .font(.title3)
                        .foregroundStyle(headerColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Before You Pair")
                        .font(.title3.weight(.bold))
                    Text("Checking for an already-paired ring.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                bluetoothStatusView

                if !systemRings.isEmpty {
                    detectedPairedRingsSection
                } else {
                    noSystemRingDetectedSection
                }

                VStack(spacing: 10) {
                    Button {
                        onContinue()
                    } label: {
                        Label("Continue to Pair Ring", systemImage: "arrow.right.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    HStack {
                        Button {
                            store.startScan()
                        } label: {
                            Label("Check Again", systemImage: "arrow.clockwise")
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isBusy)

                        Spacer()

                        Button("Edit Profile") {
                            onBack()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear {
            if store.connectionPhase != .scanning && !store.isBusy && store.connectionPhase != .ready {
                store.startScan()
            }
        }
        .onChange(of: systemRings.map(\.id)) { oldIds, newIds in
            if oldIds != newIds {
                confirmsDetectedRing = nil
            }
        }
    }

    private var headerIcon: String {
        if !systemRings.isEmpty { return "exclamationmark.triangle.fill" }
        if store.connectionPhase == .poweredOff || store.connectionPhase == .unauthorized { return "antenna.radiowaves.left.and.right.slash" }
        return "checkmark.shield.fill"
    }

    private var headerColor: Color {
        if !systemRings.isEmpty || store.connectionPhase == .poweredOff || store.connectionPhase == .unauthorized {
            return .orange
        }
        return Color.accentColor
    }

    @ViewBuilder
    private var bluetoothStatusView: some View {
        switch store.connectionPhase {
        case .poweredOff:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                Text("Bluetooth is off. Turn it on to scan, or continue.")
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .unauthorized:
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hand.raised.fill")
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text("Bluetooth access is off. Allow it in Settings.")
                        .font(.caption)
                        .foregroundStyle(.primary)
                }
                Button {
                    openIOSSettings()
                } label: {
                    Label("Open Settings", systemImage: "gear")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .scanning:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking nearby rings…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        default:
            EmptyView()
        }
    }

    private var detectedPairedRingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Paired Ring Detected", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)

                ForEach(systemRings) { ring in
                    HStack(spacing: 8) {
                        Image(systemName: "circle.circle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ring.name)
                                .font(.subheadline.weight(.semibold))
                            Text("\(String(ring.id.uuidString.prefix(8)))…")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Connected in iOS")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                    }
                    .padding(10)
                    .background(FRTheme.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Text("Is this your ring?")
                    .font(.subheadline.weight(.medium))
                    .padding(.top, 2)

                HStack(spacing: 8) {
                    Button {
                        withAnimation { confirmsDetectedRing = true }
                    } label: {
                        Text("Yes")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(confirmsDetectedRing == true ? .orange : .accentColor)
                    .controlSize(.small)

                    Button {
                        withAnimation { confirmsDetectedRing = false }
                    } label: {
                        Text("No")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(confirmsDetectedRing == false ? .primary : .secondary)
                    .controlSize(.small)
                }
            }
            .padding(12)
            .background(Color.orange.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            if confirmsDetectedRing != false {
                unenrollFromOtherAppsWarningBox(isEmphasized: true)
                forgetBluetoothPairingBox
            } else {
                unenrollFromOtherAppsWarningBox(isEmphasized: false)
            }
        }
    }

    private var noSystemRingDetectedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.connectionPhase != .poweredOff && store.connectionPhase != .unauthorized {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.secondary)
                        .padding(.top, 1)
                    Text("No ring connected right now. Check below if used before.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(FRTheme.elevatedSurface)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let nearby = nearbyNonSystemRings.first {
                let stateLabel: String = {
                    if nearby.ouraAdvertisement?.inFactoryReset == true {
                        return "Blue light · Factory reset"
                    }
                    if nearby.ouraAdvertisement?.inPairingMode == true {
                        return "Pairing mode"
                    }
                    if nearby.ouraAdvertisement?.requiresPairingActivation == true {
                        return "Reseat on charger"
                    }
                    return "Nearby"
                }()
                HStack(spacing: 8) {
                    Image(systemName: nearby.ouraAdvertisement?.inFactoryReset == true ? "checkmark.seal.fill" : "dot.radiowaves.left.and.right")
                        .foregroundStyle(nearby.ouraAdvertisement?.inFactoryReset == true ? .blue : .green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Nearby ring spotted: \(nearby.name)")
                            .font(.caption.weight(.semibold))
                        Text(stateLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(10)
                .background(FRTheme.elevatedSurface)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            unenrollFromOtherAppsWarningBox(isEmphasized: false)
            forgetBluetoothPairingBox
        }
    }

    private func unenrollFromOtherAppsWarningBox(isEmphasized: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Unenroll From Other Apps", systemImage: "app.badge.checkmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isEmphasized ? .orange : .primary)
            Text("Remove or delete other ring apps nearby so they don't keep reconnecting.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isEmphasized ? Color.orange.opacity(0.10) : FRTheme.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var forgetBluetoothPairingBox: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Forget Old Bluetooth Pairing", systemImage: "gearshape.2.fill")
                .font(.subheadline.weight(.semibold))
            Text("If previously paired: Settings → Bluetooth → (i) → Forget This Device.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FRTheme.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Onboarding / status card shown whenever no physical Oura Ring is attached to FreeRing.
struct NoRingAttachedCard: View {
    var isCompact: Bool = false
    var stepLabel: String? = nil
    let onConnectTapped: () -> Void
    var onCheckPairedRingsTapped: (() -> Void)? = nil

    var body: some View {
        FRCard {
            if isCompact {
                VStack(alignment: .leading, spacing: 8) {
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

                    if let onCheckPairedRingsTapped {
                        Button("Check existing pairing") {
                            onCheckPairedRingsTapped()
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(spacing: 14) {
                    if let stepLabel {
                        HStack {
                            OnboardingStepBadge(text: stepLabel)
                            Spacer()
                        }
                    }

                    Image(systemName: "circle.circle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(Color.accentColor)

                    Text("No Oura Ring Attached")
                        .font(.headline)

                    Text("Reseat your ring on its charger until a white or blue light pulses, then scan.")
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

                    if let onCheckPairedRingsTapped {
                        Button("Check existing pairing") {
                            onCheckPairedRingsTapped()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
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
                        Label("Unenroll the ring from any other app (or delete those apps) on this iPhone and nearby devices so they stop trying to reconnect after the reset.", systemImage: "app.badge.checkmark")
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
