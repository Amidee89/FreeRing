import SwiftUI
import Charts
import FreeRingProtocol
import FreeRingCore

struct VitalsStressDetailView: View {
    @EnvironmentObject private var store: RingStore
    @ObservedObject private var layoutStore = CardLayoutStore.shared
    @State private var showProfileEditor = false
    @State private var selectedDaytimeDate: Date?

    let summary: DailyMetricsSummary
    let rows: [StoredEventRow]
    @Binding var isEditingCards: Bool

    init(
        summary: DailyMetricsSummary,
        rows: [StoredEventRow],
        isEditingCards: Binding<Bool> = .constant(false)
    ) {
        self.summary = summary
        self.rows = rows
        self._isEditingCards = isEditingCards
    }

    private struct DaytimeHrvPoint: Identifiable {
        let id: Int64
        let date: Date
        let hrBpm: Int
        let rmssdMs: Int
    }

    private var hrvSeries: [DaytimeHrvPoint] {
        let bedEnd = summary.bedtimeEndMs ?? Int64.min
        let explicit = rows.compactMap { row -> DaytimeHrvPoint? in
            guard case .hrvEvent(let h) = row.record, h.averageHrBpm > 0, h.timestampMs > bedEnd else { return nil }
            return DaytimeHrvPoint(
                id: h.timestampMs,
                date: Date(timeIntervalSince1970: Double(h.timestampMs) / 1000.0),
                hrBpm: h.averageHrBpm,
                rmssdMs: h.rmssdMs
            )
        }
        if !explicit.isEmpty {
            return explicit.sorted { $0.id < $1.id }
        }

        // Gen4 DaytimeHR fallback: derive 5-min daytime HR & RMSSD windows from `0x80` green IBIs
        let expanded = RingRecordDecoder.expandStoredRecords(rows)
        var bins: [Int64: [IbiAmplitudeSample]] = [:]
        for rec in expanded {
            if case .ibiAndAmplitude(let s, _) = rec,
               s.timestampMs > bedEnd, s.validity == 1, s.ibiMs >= 300, s.ibiMs <= 2000 {
                bins[(s.timestampMs / 300_000) * 300_000, default: []].append(s)
            }
        }
        return bins.keys.sorted().compactMap { binTs in
            guard let samples = bins[binTs], samples.count >= 5,
                  let medIbi = HealthMetricsEngine.median(samples.map { Double($0.ibiMs) }), medIbi > 0,
                  let rmssd = HealthMetricsEngine.computeRMSSD(ibis: samples) else {
                return nil
            }
            return DaytimeHrvPoint(
                id: binTs,
                date: Date(timeIntervalSince1970: Double(binTs) / 1000.0),
                hrBpm: Int((60_000.0 / medIbi).rounded()),
                rmssdMs: Int(rmssd.rounded())
            )
        }
    }

    var body: some View {
        let cards = layoutStore.cards(for: .vitals)
        VStack(spacing: 14) {
            ForEach(cards) { cardId in
                EditableCardContainer(
                    cardId: cardId,
                    section: .vitals,
                    isEditing: isEditingCards,
                    layoutStore: layoutStore
                ) {
                    cardView(for: cardId)
                }
            }
        }
        .sheet(isPresented: $showProfileEditor) {
            BiometricsEditorSheet(profile: $store.biometricsProfile) {
                Task { await store.recomputeAllDays() }
            }
        }
    }

    @ViewBuilder
    private func cardView(for cardId: ExplorerCardID) -> some View {
        switch cardId {
        case .vitalsDaytimeGrid:
            FRCard(
                title: "Daytime Vitals, Stress & Strain",
                info: CardInfoCatalog.info(for: .vitalsDaytimeGrid, profile: store.biometricsProfile)
            ) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    FRStatTile(
                        title: "Daytime HR",
                        value: summary.daytimeHrMedianBpm.map { String(format: "%.0f", $0) } ?? "--",
                        unit: "bpm",
                        tint: FRTheme.heartRate,
                        systemImage: "heart.circle.fill"
                    )
                    FRStatTile(
                        title: "Daytime HRV",
                        value: summary.daytimeHrvMedianMs.map { String(format: "%.0f", $0) } ?? "--",
                        unit: "ms",
                        tint: FRTheme.hrv,
                        systemImage: "waveform.path.ecg.rectangle"
                    )
                    FRStatTile(
                        title: "Stressed",
                        value: summary.stressedMinutes.map { "\(Int($0.rounded()))" } ?? "--",
                        unit: "min",
                        tint: FRTheme.stress,
                        systemImage: "flame"
                    )
                    FRStatTile(
                        title: "Restored",
                        value: summary.restoredMinutes.map { "\(Int($0.rounded()))" } ?? "--",
                        unit: "min",
                        tint: FRTheme.restored,
                        systemImage: "leaf.fill"
                    )
                    FRStatTile(
                        title: "Temp Delta",
                        value: summary.skinTempDeltaCelsius.map { String(format: "%+.2f", $0) } ?? "--",
                        unit: "°C",
                        tint: FRTheme.temperature,
                        systemImage: "thermometer.variable"
                    )
                    FRStatTile(
                        title: "Strain Signal",
                        value: summary.symptomRadarScore.map { String(format: "%.2f", $0) } ?? "--",
                        tint: .purple,
                        systemImage: "shield.lefthalf.filled"
                    )
                }

                if let cvaPwv = summary.dailyCvaPwv {
                    HStack {
                        Label("Estimated Pulse Wave Velocity", systemImage: "waveform.path")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(String(format: "%.2f m/s", cvaPwv))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                    .padding(10)
                    .background(FRTheme.elevatedSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

        case .vitalsDaytimeHrHrvChart:
            let pts = hrvSeries
            let sub: String? = {
                if let sel = selectedDaytimeDate,
                   let pt = nearestPoint(to: sel, in: pts, date: \.date) {
                    return "\(FRTheme.formatShortDayAndClock(ms: pt.id)) · HR \(pt.hrBpm) bpm · HRV \(pt.rmssdMs) ms"
                }
                return nil
            }()

            FRCard(
                title: "Daytime 5-Min HR & HRV",
                subtitle: sub,
                info: CardInfoCatalog.info(for: .vitalsDaytimeHrHrvChart, profile: store.biometricsProfile)
            ) {
                if pts.isEmpty {
                    Text("No 5-minute HRV events recorded for this day.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                } else {
                    Chart {
                        ForEach(pts) { pt in
                            LineMark(
                                x: .value("Time", pt.date),
                                y: .value("Value", pt.hrBpm),
                                series: .value("Series", "HR (bpm)")
                            )
                            .foregroundStyle(FRTheme.heartRate)

                            LineMark(
                                x: .value("Time", pt.date),
                                y: .value("Value", pt.rmssdMs),
                                series: .value("Series", "HRV (ms)")
                            )
                            .foregroundStyle(FRTheme.hrv)
                        }
                        if let sel = selectedDaytimeDate,
                           let pt = nearestPoint(to: sel, in: pts, date: \.date) {
                            RuleMark(x: .value("Selected", pt.date))
                                .foregroundStyle(Color.accentColor.opacity(0.75))
                                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                        }
                    }
                    .chartXSelection(value: $selectedDaytimeDate)
                    .frame(height: 170)
                }
            }

        case .vitalsPersonalBaselines:
            if let baselines = summary.baselines {
                FRCard(
                    title: "Personal Rolling Baselines",
                    subtitle: baselines.isCalibrating
                        ? "Calibrating: \(baselines.nightsSampled)/\(baselines.targetCalibrationNights) prior nights sampled"
                        : "14-night rolling median (\(baselines.nightsSampled) nights)",
                    info: CardInfoCatalog.info(for: .vitalsPersonalBaselines, profile: store.biometricsProfile)
                ) {
                    if baselines.isCalibrating {
                        ProgressView(
                            value: Double(min(baselines.nightsSampled, baselines.targetCalibrationNights)),
                            total: Double(max(1, baselines.targetCalibrationNights))
                        )
                        .tint(.accentColor)
                    }
                    if baselines.nightsSampled > 0 {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            baselineMetricPill("RHR Baseline", value: baselines.restingHrBaselineBpm.map { String(format: "%.0f bpm", $0) } ?? "--")
                            baselineMetricPill("Sleep HRV Avg", value: baselines.hrvBaselineMs.map { String(format: "%.0f ms", $0) } ?? "--")
                            baselineMetricPill("Temp Baseline", value: baselines.skinTempBaselineCelsius.map { String(format: "%.2f °C", $0) } ?? "--")
                            baselineMetricPill("Breath Avg", value: baselines.breathRateBaselineRpm.map { String(format: "%.1f rpm", $0) } ?? "--")
                        }
                    } else {
                        Text("Sync across multiple nights to establish your personal resting HR, HRV, respiratory, and skin temperature baselines.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

        case .vitalsUserBiometrics:
            FRCard(
                title: "Personal Profile",
                info: CardInfoCatalog.info(for: .vitalsUserBiometrics, profile: store.biometricsProfile)
            ) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(store.biometricsProfile.ageYears) yrs · \(store.biometricsProfile.biologicalSex.label) · Size \(store.biometricsProfile.ringSize)")
                            .font(.subheadline.weight(.medium))
                        Text(String(format: "%.0f cm · %.1f kg · BMI %.1f · Gen %d",
                                    store.biometricsProfile.heightCm,
                                    store.biometricsProfile.weightKg,
                                    store.biometricsProfile.bmi,
                                    store.biometricsProfile.ringGeneration))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Edit") { showProfileEditor = true }
                        .buttonStyle(.bordered)
                }
            }

        default:
            EmptyView()
        }
    }
    private func baselineMetricPill(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(FRTheme.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct BiometricsEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var profile: UserBiometricsProfile
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Body Metrics") {
                    Stepper("Age: \(profile.ageYears) years", value: $profile.ageYears, in: 10...110)
                    Picker("Biological Sex", selection: $profile.biologicalSex) {
                        ForEach(UserBiometricsProfile.BiologicalSex.allCases, id: \.self) { sex in
                            Text(sex.label).tag(sex)
                        }
                    }
                    HStack {
                        Text("Height (cm)")
                        Spacer()
                        TextField("cm", value: $profile.heightCm, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("Weight (kg)")
                        Spacer()
                        TextField("kg", value: $profile.weightKg, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                }
                Section("Ring Hardware Covariates") {
                    Stepper("Generation: Gen \(profile.ringGeneration)", value: $profile.ringGeneration, in: 2...4)
                    Stepper("Ring Size: \(profile.ringSize)", value: $profile.ringSize, in: 4...15)
                }
            }
            .navigationTitle("Biometrics Profile")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save & Re-score") {
                        dismiss()
                        onDone()
                    }
                }
            }
        }
    }
}
