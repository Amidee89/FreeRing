import SwiftUI
import Charts
import FreeRingProtocol
import FreeRingCore

enum HrvCalculationMethod: String, CaseIterable, Identifiable {
    case rmssd = "RMSSD"
    case sdnn = "SDNN"
    var id: String { rawValue }
}

/// Dedicated Overnight HRV card displaying either primary RMSSD (recommended for ring)
/// or secondary SDNN (Apple Watch cross-check).
struct OvernightHrvCardView: View {
    @EnvironmentObject private var store: RingStore
    let summary: DailyMetricsSummary
    let windows: [OvernightHrvWindow]
    let cardId: ExplorerCardID
    let method: HrvCalculationMethod
    @State private var selectedDate: Date?

    private var plottedPoints: [(id: Int64, date: Date, value: Double)] {
        windows.compactMap { w in
            let v = method == .rmssd ? w.rmssdMs : w.sdnnMs
            guard let v, v > 0 else { return nil }
            return (w.id, w.date, v)
        }
    }

    private var spanSubtitle: String? {
        if let sel = selectedDate,
           let pt = nearestPoint(to: sel, in: plottedPoints, date: \.date) {
            return "\(FRTheme.formatShortDayAndClock(ms: pt.id)) · \(method.rawValue): \(Int(pt.value.rounded())) ms"
        }
        guard let bs = summary.bedtimeStartMs, let be = summary.bedtimeEndMs, be > bs else { return nil }
        return FRTheme.formatTwoDaySpan(startMs: bs, endMs: be)
    }

    private var cardTitle: String {
        method == .rmssd ? "Sleep HRV" : "Overnight HRV — SDNN"
    }

    private var methodTint: Color {
        method == .rmssd ? FRTheme.hrv : .orange
    }

    var body: some View {
        let pts = plottedPoints
        let avgVal = pts.isEmpty ? nil : (pts.map(\.value).reduce(0, +) / Double(pts.count))
        let peakVal = pts.map(\.value).max()
        let reboundDelta: Double? = {
            guard pts.count >= 6 else { return nil }
            let half = pts.count / 2
            let first = pts.prefix(half).map(\.value).reduce(0, +) / Double(half)
            let second = pts.suffix(pts.count - half).map(\.value).reduce(0, +) / Double(pts.count - half)
            return second - first
        }()

        return FRCard(
            title: cardTitle,
            subtitle: spanSubtitle,
            info: CardInfoCatalog.info(for: cardId, profile: store.biometricsProfile),
            trailing: {
                Text(method.rawValue)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(methodTint.opacity(0.16))
                    .foregroundStyle(methodTint)
                    .clipShape(Capsule())
            }
        ) {
            HStack(spacing: 10) {
                FRStatTile(
                    title: method == .rmssd ? "Avg RMSSD" : "Avg SDNN",
                    value: avgVal.map { String(format: "%.0f", $0) } ?? "--",
                    unit: "ms",
                    tint: methodTint,
                    systemImage: "waveform.path.ecg"
                )
                FRStatTile(
                    title: "Peak Window",
                    value: peakVal.map { String(format: "%.0f", $0) } ?? "--",
                    unit: "ms",
                    tint: .teal,
                    systemImage: "arrow.up.right"
                )
                FRStatTile(
                    title: "2nd Half Shift",
                    value: reboundDelta.map { String(format: "%+.0f", $0) } ?? "--",
                    unit: "ms",
                    tint: (reboundDelta ?? 0) >= 0 ? .green : .orange,
                    systemImage: "chart.line.uptrend.xyaxis"
                )
            }

            if pts.isEmpty {
                Text("Not enough beat-to-beat intervals to plot 5-minute \(method.rawValue) windows.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                Chart {
                    ForEach(pts, id: \.id) { pt in
                        AreaMark(x: .value("Time", pt.date), y: .value("ms", pt.value))
                            .foregroundStyle(methodTint.opacity(0.18))
                        LineMark(x: .value("Time", pt.date), y: .value("ms", pt.value))
                            .foregroundStyle(methodTint)
                            .interpolationMethod(.catmullRom)
                    }
                    if let sel = selectedDate,
                       let pt = nearestPoint(to: sel, in: pts, date: \.date) {
                        RuleMark(x: .value("Selected", pt.date))
                            .foregroundStyle(Color.accentColor.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                        PointMark(x: .value("Selected", pt.date), y: .value("ms", pt.value))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .chartXSelection(value: $selectedDate)
                .frame(height: 155)
            }
        }
    }
}

func nearestPoint<T>(to target: Date, in items: [T], date keyPath: KeyPath<T, Date>) -> T? {
    items.min { abs($0[keyPath: keyPath].timeIntervalSince(target)) < abs($1[keyPath: keyPath].timeIntervalSince(target)) }
}

struct SleepDetailView: View {
    @EnvironmentObject private var store: RingStore
    @ObservedObject private var layoutStore = CardLayoutStore.shared

    let summary: DailyMetricsSummary
    let rows: [StoredEventRow]
    @Binding var isEditingCards: Bool

    @State private var scrubbedDate: Date?
    @State private var selectedHrCurveDate: Date?
    @State private var selectedTempDate: Date?

    init(
        summary: DailyMetricsSummary,
        rows: [StoredEventRow],
        isEditingCards: Binding<Bool> = .constant(false)
    ) {
        self.summary = summary
        self.rows = rows
        self._isEditingCards = isEditingCards
    }

    private struct TempPoint: Identifiable {
        let id: Int64
        let date: Date
        let celsius: Double
    }

    private struct Spo2Point: Identifiable {
        let id: Int64
        let date: Date
        let percent: Int
    }

    private func isInsideSleepOrNapWindow(_ tsMs: Int64) -> Bool {
        if let bs = summary.bedtimeStartMs, let be = summary.bedtimeEndMs, be > bs {
            if tsMs >= bs - 10 * 60_000 && tsMs <= be + 10 * 60_000 { return true }
        }
        for nap in summary.naps where nap.endMs > nap.startMs {
            if tsMs >= nap.startMs - 5 * 60_000 && tsMs <= nap.endMs + 5 * 60_000 { return true }
        }
        return summary.bedtimeStartMs == nil && summary.naps.isEmpty
    }

    private var sleepTemps: [TempPoint] {
        rows.compactMap { row -> TempPoint? in
            switch row.record {
            case .sleepTemp(let ts, let c):
                guard c > 25 && c < 42 && isInsideSleepOrNapWindow(ts) else { return nil }
                return TempPoint(id: ts, date: Date(timeIntervalSince1970: Double(ts) / 1000.0), celsius: c)
            case .tempPeriod(let t):
                guard t.temp1Celsius > 25 && t.temp1Celsius < 42 && isInsideSleepOrNapWindow(t.timestampMs) else { return nil }
                return TempPoint(id: t.timestampMs, date: Date(timeIntervalSince1970: Double(t.timestampMs) / 1000.0), celsius: t.temp1Celsius)
            default:
                return nil
            }
        }
        .sorted { $0.id < $1.id }
    }

    private var spo2Points: [Spo2Point] {
        rows.compactMap { row -> Spo2Point? in
            guard case .spo2Event(let s) = row.record, s.spo2Percent > 60 && isInsideSleepOrNapWindow(s.timestampMs) else { return nil }
            return Spo2Point(id: s.timestampMs, date: Date(timeIntervalSince1970: Double(s.timestampMs) / 1000.0), percent: s.spo2Percent)
        }
        .sorted { $0.id < $1.id }
    }

    private var overnightHrvWindows: [OvernightHrvWindow] {
        let expanded = RingRecordDecoder.expandStoredRecords(rows)
        return HealthMetricsEngine.computeOvernightHrvSeries(
            from: expanded,
            bedtimeStartMs: summary.bedtimeStartMs,
            bedtimeEndMs: summary.bedtimeEndMs
        )
    }

    private var twoDaySpanSubtitle: String? {
        guard let s = summary.bedtimeStartMs, let e = summary.bedtimeEndMs, e > s else { return nil }
        var base = FRTheme.formatTwoDaySpan(startMs: s, endMs: e)
        if !summary.naps.isEmpty {
            let napMins = summary.naps.reduce(0) { $0 + $1.durationMinutes }
            base += " · +\(summary.naps.count) nap (\(FRTheme.formatDuration(minutes: napMins)))"
        }
        return base
    }

    var body: some View {
        let cards = layoutStore.cards(for: .sleep)
        VStack(spacing: 14) {
            ForEach(cards) { cardId in
                EditableCardContainer(
                    cardId: cardId,
                    section: .sleep,
                    isEditing: isEditingCards,
                    layoutStore: layoutStore
                ) {
                    cardView(for: cardId)
                }
            }
        }
    }

    @ViewBuilder
    private func cardView(for cardId: ExplorerCardID) -> some View {
        switch cardId {
        case .sleepArchitecture:
            sleepArchitectureCard
        case .sleepHypnogram:
            sleepHypnogramCard
        case .sleepOvernightHrvSwitchable:
            OvernightHrvCardView(
                summary: summary,
                windows: overnightHrvWindows,
                cardId: .sleepOvernightHrvSwitchable,
                method: .rmssd
            )
        case .sleepOvernightHrvSdnn:
            OvernightHrvCardView(
                summary: summary,
                windows: overnightHrvWindows,
                cardId: .sleepOvernightHrvSdnn,
                method: .sdnn
            )
        case .sleepOvernightHrCurve:
            overnightHrCurveCard
        case .sleepTempBreathSpo2:
            tempBreathSpo2Card
        case .sleepNaps:
            napsCard
        default:
            EmptyView()
        }
    }

    private var sleepArchitectureCard: some View {
        FRCard(
            title: "Sleep Architecture",
            subtitle: twoDaySpanSubtitle ?? "No overnight bedtime detected yet",
            info: CardInfoCatalog.info(for: .sleepArchitecture, profile: store.biometricsProfile)
        ) {
            HStack(spacing: 10) {
                FRStatTile(
                    title: "Total Sleep",
                    value: FRTheme.formatDuration(minutes: summary.totalSleepMinutes),
                    tint: FRTheme.deepSleep,
                    systemImage: "bed.double.fill",
                    deltaText: sleepDeltaText,
                    deltaColor: (summary.baselines?.sleepDurationDeltaMinutes ?? 0) >= 0 ? .green : .orange
                )
                FRStatTile(
                    title: "Efficiency",
                    value: summary.sleepEfficiencyPercent.map { String(format: "%.0f%%", $0) } ?? "--",
                    tint: .teal,
                    systemImage: "checkmark.circle"
                )
                FRStatTile(
                    title: "Est. BDI",
                    value: summary.estimatedBdi.map { String(format: "%.1f", $0) } ?? "--",
                    unit: "/hr",
                    tint: FRTheme.spo2,
                    systemImage: "lungs.fill"
                )
            }

            if totalStageMinutes > 0 {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        stageBar(minutes: summary.deepMinutes, total: totalStageMinutes, width: geo.size.width, color: FRTheme.deepSleep)
                        stageBar(minutes: summary.lightMinutes, total: totalStageMinutes, width: geo.size.width, color: FRTheme.lightSleep)
                        stageBar(minutes: summary.remMinutes, total: totalStageMinutes, width: geo.size.width, color: FRTheme.remSleep)
                        stageBar(minutes: summary.awakeMinutes, total: totalStageMinutes, width: geo.size.width, color: FRTheme.awake)
                    }
                }
                .frame(height: 12)
                .clipShape(Capsule())
            }

            HStack(spacing: 12) {
                stageLegend("Deep", minutes: summary.deepMinutes, color: FRTheme.deepSleep)
                stageLegend("Core", minutes: summary.lightMinutes, color: FRTheme.lightSleep)
                stageLegend("REM", minutes: summary.remMinutes, color: FRTheme.remSleep)
                stageLegend("Awake", minutes: summary.awakeMinutes, color: FRTheme.awake)
            }
        }
    }

    private var sleepHypnogramCard: some View {
        let intervals = HealthMetricsEngine.buildSleepIntervals(
            from: summary.sleepEpochs,
            bedtimeEndMs: summary.bedtimeEndMs
        )
        let winStart = intervals.map(\.startDate).min()
            ?? summary.bedtimeStartMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
        let winEnd = intervals.map(\.endDate).max()
            ?? summary.bedtimeEndMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }

        return FRCard(
            title: "Hypnogram",
            subtitle: { () -> String? in
                if let dt = scrubbedDate,
                   let match = intervals.first(where: { $0.startDate <= dt && $0.endDate >= dt }) {
                    let ms = Int64(dt.timeIntervalSince1970 * 1000.0)
                    return "\(match.stage == .light ? "Core" : match.stage.displayName) · \(FRTheme.formatShortDayAndClock(ms: ms))"
                }
                return twoDaySpanSubtitle ?? "Automatic Sleep Staging"
            }(),
            info: CardInfoCatalog.info(for: .sleepHypnogram, profile: store.biometricsProfile)
        ) {
            if intervals.isEmpty {
                Text("No sleep epochs decoded for this day yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                SleepHypnogramChartView(
                    intervals: intervals,
                    windowStart: winStart,
                    windowEnd: winEnd,
                    height: 165,
                    showYAxisLabels: true,
                    showTimeAxis: true,
                    scrubbedDate: $scrubbedDate
                )
            }
        }
    }

    private var overnightHrCurveCard: some View {
        let hrPoints: [(id: Int64, date: Date, bpm: Double)] = {
            if !overnightHrvWindows.isEmpty {
                return overnightHrvWindows.compactMap { w in
                    guard let hr = w.hrBpm else { return nil }
                    return (w.id, w.date, hr)
                }
            }
            return summary.sleepEpochs.compactMap { ep in
                guard let hr = ep.hrBpm else { return nil }
                return (ep.id, Date(timeIntervalSince1970: Double(ep.timestampMs) / 1000.0), Double(hr))
            }
        }()

        let hrSub: String? = {
            if let sel = selectedHrCurveDate,
               let pt = nearestPoint(to: sel, in: hrPoints, date: \.date) {
                return "\(FRTheme.formatShortDayAndClock(ms: pt.id)) · HR \(Int(pt.bpm.rounded())) bpm"
            }
            if let nadirMs = summary.hrNadirTimestampMs {
                return "Lowest HR nadir at \(FRTheme.formatShortDayAndClock(ms: nadirMs)) · \(twoDaySpanSubtitle ?? "")"
            }
            return twoDaySpanSubtitle
        }()

        return FRCard(
            title: "Overnight Heart Rate & Nadir",
            subtitle: hrSub,
            info: CardInfoCatalog.info(for: .sleepOvernightHrCurve, profile: store.biometricsProfile)
        ) {
            HStack(spacing: 10) {
                FRStatTile(
                    title: "Avg HR",
                    value: summary.averageSleepingHrBpm.map { String(format: "%.0f", $0) } ?? "--",
                    unit: "bpm",
                    tint: FRTheme.heartRate,
                    systemImage: "heart.fill"
                )
                FRStatTile(
                    title: "Lowest HR",
                    value: summary.lowestSleepingHrBpm.map { String(format: "%.0f", $0) } ?? "--",
                    unit: "bpm",
                    tint: FRTheme.heartRate,
                    systemImage: "arrow.down.heart.fill",
                    deltaText: rhrDeltaText,
                    deltaColor: abs(summary.baselines?.restingHrDeltaBpm ?? 0) <= 3 ? .secondary : .orange
                )
                FRStatTile(
                    title: "Nadir Time",
                    value: summary.hrNadirTimestampMs.map { FRTheme.formatClock(ms: $0) } ?? "--",
                    tint: .purple,
                    systemImage: "clock.badge.checkmark"
                )
            }

            if hrPoints.isEmpty {
                Text("No overnight heart rate windows recorded yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                Chart {
                    ForEach(hrPoints, id: \.id) { pt in
                        AreaMark(x: .value("Time", pt.date), y: .value("BPM", pt.bpm))
                            .foregroundStyle(FRTheme.heartRate.opacity(0.16))
                        LineMark(x: .value("Time", pt.date), y: .value("BPM", pt.bpm))
                            .foregroundStyle(FRTheme.heartRate)
                            .interpolationMethod(.catmullRom)
                    }
                    if let nadirMs = summary.hrNadirTimestampMs, let lowHr = summary.lowestSleepingHrBpm {
                        PointMark(
                            x: .value("Nadir", Date(timeIntervalSince1970: Double(nadirMs) / 1000.0)),
                            y: .value("BPM", lowHr)
                        )
                        .foregroundStyle(.purple)
                    }
                    if let sel = selectedHrCurveDate,
                       let pt = nearestPoint(to: sel, in: hrPoints, date: \.date) {
                        RuleMark(x: .value("Selected", pt.date))
                            .foregroundStyle(Color.accentColor.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    }
                }
                .chartXSelection(value: $selectedHrCurveDate)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 155)
            }
        }
    }

    private var tempBreathSpo2Card: some View {
        let tempSub: String? = {
            if let sel = selectedTempDate,
               let pt = nearestPoint(to: sel, in: sleepTemps, date: \.date) {
                return "\(FRTheme.formatShortDayAndClock(ms: pt.id)) · \(String(format: "%.2f °C", pt.celsius))"
            }
            return twoDaySpanSubtitle
        }()

        return FRCard(
            title: "Temperature, Breath Rate & SpO2",
            subtitle: tempSub,
            info: CardInfoCatalog.info(for: .sleepTempBreathSpo2, profile: store.biometricsProfile)
        ) {
            HStack(spacing: 10) {
                FRStatTile(
                    title: "Skin Temp",
                    value: summary.skinTempMedianCelsius.map { String(format: "%.2f", $0) } ?? "--",
                    unit: "°C",
                    tint: FRTheme.temperature,
                    systemImage: "thermometer.medium",
                    deltaText: summary.skinTempDeltaCelsius.map { String(format: "%+.2f°", $0) },
                    deltaColor: abs(summary.skinTempDeltaCelsius ?? 0) >= 0.5 ? .orange : .secondary
                )
                FRStatTile(
                    title: "Breath Rate",
                    value: summary.averageBreathRateRpm.map { String(format: "%.1f", $0) } ?? "--",
                    unit: "rpm",
                    tint: .teal,
                    systemImage: "wind",
                    deltaText: breathDeltaText
                )
                FRStatTile(
                    title: "SpO2",
                    value: summary.averageSpo2Percent.map { String(format: "%.0f", $0) } ?? "--",
                    unit: "%",
                    tint: FRTheme.spo2,
                    systemImage: "drop.fill"
                )
            }

            if sleepTemps.isEmpty && spo2Points.isEmpty {
                Text("No sleep temperature or SpO2 samples inside the bedtime window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
            } else if !sleepTemps.isEmpty {
                Chart {
                    ForEach(sleepTemps) { pt in
                        LineMark(x: .value("Time", pt.date), y: .value("Temp °C", pt.celsius))
                            .foregroundStyle(FRTheme.temperature)
                            .interpolationMethod(.catmullRom)
                    }
                    if let sel = selectedTempDate,
                       let pt = nearestPoint(to: sel, in: sleepTemps, date: \.date) {
                        RuleMark(x: .value("Selected", pt.date))
                            .foregroundStyle(Color.accentColor.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                        PointMark(x: .value("Selected", pt.date), y: .value("Temp °C", pt.celsius))
                            .foregroundStyle(FRTheme.temperature)
                    }
                }
                .chartXSelection(value: $selectedTempDate)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 135)
            }
        }
    }

    private var napsCard: some View {
        FRCard(
            title: "Daytime Naps & Rest Periods",
            subtitle: "After morning wake until 04:00 AM",
            info: CardInfoCatalog.info(for: .sleepNaps, profile: store.biometricsProfile)
        ) {
            if summary.naps.isEmpty {
                Text("No daytime naps detected for this day.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 10)
            } else {
                ForEach(summary.naps) { nap in
                    HStack {
                        Label(
                            FRTheme.formatTwoDaySpan(startMs: nap.startMs, endMs: nap.endMs),
                            systemImage: "powersleep"
                        )
                        .font(.subheadline)
                        Spacer()
                        Text(FRTheme.formatDuration(minutes: nap.durationMinutes))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(FRTheme.remSleep)
                    }
                    .padding(10)
                    .background(FRTheme.elevatedSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }

    private var totalStageMinutes: Int {
        summary.deepMinutes + summary.lightMinutes + summary.remMinutes + summary.awakeMinutes
    }

    private var sleepDeltaText: String? {
        guard let b = summary.baselines, b.isReadyForComparison, let delta = b.sleepDurationDeltaMinutes else { return nil }
        let mins = Int(delta.rounded())
        return mins == 0 ? "avg" : (mins > 0 ? "+\(mins)m" : "\(mins)m")
    }

    private var rhrDeltaText: String? {
        guard let b = summary.baselines, b.isReadyForComparison, let d = b.restingHrDeltaBpm else { return nil }
        let rounded = Int(d.rounded())
        return rounded == 0 ? "avg" : String(format: "%+d", rounded)
    }

    private var breathDeltaText: String? {
        guard let b = summary.baselines, b.isReadyForComparison, let d = b.breathRateDeltaRpm else { return nil }
        return String(format: "%+.1f", d)
    }

    @ViewBuilder
    private func stageBar(minutes: Int, total: Int, width: CGFloat, color: Color) -> some View {
        let frac = CGFloat(minutes) / CGFloat(max(1, total))
        if minutes > 0 {
            Rectangle()
                .fill(color)
                .frame(width: max(3, width * frac))
        }
    }

    private func stageLegend(_ title: String, minutes: Int, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text("\(title) \(FRTheme.formatDuration(minutes: minutes))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Unified Apple-Health-Style Multi-Tier Hypnogram Chart

struct SleepHypnogramChartView: View {
    let intervals: [SleepStageInterval]
    var windowStart: Date?
    var windowEnd: Date?
    var height: CGFloat = 145
    var showYAxisLabels: Bool = true
    var showTimeAxis: Bool = true
    @Binding var scrubbedDate: Date?

    // 4 tiers matching Apple Health from top to bottom
    private let stagesOrder: [SleepStageCategory] = [.awake, .rem, .light, .deep]

    private var effectiveStart: Date {
        windowStart ?? intervals.map(\.startDate).min() ?? Date()
    }

    private var effectiveEnd: Date {
        if let e = windowEnd, e > effectiveStart { return e }
        let maxEnd = intervals.map(\.endDate).max() ?? effectiveStart.addingTimeInterval(8 * 3600)
        return maxEnd > effectiveStart ? maxEnd : effectiveStart.addingTimeInterval(8 * 3600)
    }

    private var totalDurationSeconds: TimeInterval {
        max(60, effectiveEnd.timeIntervalSince(effectiveStart))
    }

    private var sortedIntervals: [SleepStageInterval] {
        intervals
            .filter { $0.endDate > effectiveStart && $0.startDate < effectiveEnd }
            .sorted { $0.startDate < $1.startDate }
    }

    private var timeTicks: [Date] {
        let spanHours = totalDurationSeconds / 3600.0
        let stepHours: Int = spanHours <= 5 ? 1 : (spanHours <= 9 ? 2 : 3)
        let cal = Calendar.current
        var cur = cal.date(bySetting: .minute, value: 0, of: effectiveStart) ?? effectiveStart
        if cur < effectiveStart {
            cur = cur.addingTimeInterval(3600)
        }
        let initialHour = cal.component(.hour, from: cur)
        let remainder = initialHour % stepHours
        if remainder != 0 {
            cur = cur.addingTimeInterval(Double((stepHours - remainder) * 3600))
        }

        var ticks: [Date] = []
        var seen = Set<String>()
        while cur <= effectiveEnd {
            let label = Self.formatHourTick(cur)
            if seen.insert(label).inserted {
                ticks.append(cur)
            }
            cur = cur.addingTimeInterval(Double(stepHours * 3600))
        }
        return ticks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let labelWidth: CGFloat = showYAxisLabels ? 44 : 0
                let chartWidth = max(10, geo.size.width - labelWidth)
                let rowCount = CGFloat(stagesOrder.count)
                let rowHeight = geo.size.height / rowCount
                let selectedInterval = scrubbedDate.flatMap { dt in
                    sortedIntervals.first { $0.startDate <= dt && $0.endDate >= dt }
                }

                HStack(spacing: 0) {
                    if showYAxisLabels {
                        VStack(spacing: 0) {
                            ForEach(stagesOrder, id: \.self) { stage in
                                Text(stage == .light ? "Core" : stage.displayName)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .frame(height: rowHeight)
                            }
                        }
                        .frame(width: labelWidth)
                    }

                    ZStack(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            ForEach(0..<stagesOrder.count, id: \.self) { _ in
                                Spacer()
                                Divider().opacity(0.45)
                            }
                        }

                        ForEach(timeTicks, id: \.self) { tick in
                            let x = xPosition(for: tick, width: chartWidth)
                            Path { path in
                                path.move(to: CGPoint(x: x, y: 0))
                                path.addLine(to: CGPoint(x: x, y: geo.size.height))
                            }
                            .stroke(
                                Color.secondary.opacity(0.25),
                                style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                            )
                        }

                        connectingLines(chartWidth: chartWidth, rowHeight: rowHeight)

                        ForEach(sortedIntervals) { item in
                            let (x, blockW) = blockGeometry(for: item, chartWidth: chartWidth)
                            let row = rowIndex(for: item.stage)
                            let blockHeight = item.stage == .awake ? (rowHeight * 0.78) : (rowHeight * 0.70)
                            let y = (CGFloat(row) * rowHeight) + ((rowHeight - blockHeight) / 2.0)
                            let isSelected = selectedInterval?.id == item.id
                            let stageColor = FRTheme.color(for: item.stage)

                            RoundedRectangle(cornerRadius: item.stage == .awake ? 2 : 4, style: .continuous)
                                .fill(stageColor)
                                .frame(width: max(2.5, blockW), height: blockHeight)
                                .overlay(
                                    RoundedRectangle(cornerRadius: item.stage == .awake ? 2 : 4, style: .continuous)
                                        .strokeBorder(isSelected ? Color.white : Color.clear, lineWidth: 1.5)
                                )
                                .shadow(color: isSelected ? stageColor.opacity(0.45) : .clear, radius: 4)
                                .position(x: x + (max(2.5, blockW) / 2.0), y: y + (blockHeight / 2.0))
                        }

                        if let scrubbed = scrubbedDate,
                           scrubbed >= effectiveStart && scrubbed <= effectiveEnd {
                            let touchX = xPosition(for: scrubbed, width: chartWidth)
                            Rectangle()
                                .fill(Color.accentColor.opacity(0.7))
                                .frame(width: 1.5, height: geo.size.height)
                                .position(x: touchX, y: geo.size.height / 2.0)
                        }
                    }
                    .frame(width: chartWidth, height: geo.size.height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { val in
                                let clampedX = max(0, min(chartWidth, val.location.x))
                                let ratio = Double(clampedX / max(1, chartWidth))
                                scrubbedDate = effectiveStart.addingTimeInterval(ratio * totalDurationSeconds)
                            }
                            .onEnded { _ in
                                withAnimation(.easeOut(duration: 0.2)) {
                                    scrubbedDate = nil
                                }
                            }
                    )
                }
            }
            .frame(height: height)

            if showTimeAxis {
                GeometryReader { geo in
                    let labelWidth: CGFloat = showYAxisLabels ? 44 : 0
                    let chartWidth = max(10, geo.size.width - labelWidth)

                    ZStack(alignment: .leading) {
                        ForEach(timeTicks, id: \.self) { tick in
                            let x = xPosition(for: tick, width: chartWidth) + labelWidth
                            Text(Self.formatHourTick(tick))
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .position(x: x, y: 7)
                        }
                    }
                }
                .frame(height: 16)
            }
        }
    }

    private func rowIndex(for stage: SleepStageCategory) -> Int {
        stagesOrder.firstIndex(of: stage) ?? 2
    }

    private func xPosition(for date: Date, width: CGFloat) -> CGFloat {
        let offset = date.timeIntervalSince(effectiveStart)
        let ratio = max(0, min(1.0, offset / totalDurationSeconds))
        return CGFloat(ratio) * width
    }

    private func blockGeometry(for item: SleepStageInterval, chartWidth: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let startClamped = max(effectiveStart, item.startDate)
        let endClamped = min(effectiveEnd, item.endDate)
        let startX = xPosition(for: startClamped, width: chartWidth)
        let endX = xPosition(for: endClamped, width: chartWidth)
        return (startX, max(2.5, endX - startX))
    }

    @ViewBuilder
    private func connectingLines(chartWidth: CGFloat, rowHeight: CGFloat) -> some View {
        let items = sortedIntervals
        if items.count > 1 {
            ForEach(0..<(items.count - 1), id: \.self) { i in
                let curr = items[i]
                let next = items[i + 1]

                if curr.stage != next.stage && next.startDate.timeIntervalSince(curr.endDate) <= 240 {
                    let transX = xPosition(for: next.startDate, width: chartWidth)
                    let r1 = CGFloat(rowIndex(for: curr.stage))
                    let r2 = CGFloat(rowIndex(for: next.stage))
                    let y1 = (r1 * rowHeight) + (rowHeight / 2.0)
                    let y2 = (r2 * rowHeight) + (rowHeight / 2.0)
                    let minY = min(y1, y2)
                    let h = abs(y2 - y1)

                    Rectangle()
                        .fill(FRTheme.color(for: curr.stage).opacity(0.35))
                        .frame(width: 1.5, height: max(2, h))
                        .position(x: transX, y: minY + (h / 2.0))
                }
            }
        }
    }

    private static func formatHourTick(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "H.mm"
        return f.string(from: date)
    }
}

// MARK: - Multi-Day Vertical Stripe Hypnogram (Week & Month)

struct VerticalHypnogramStripesView: View {
    let startDayKey: String
    let endDayKey: String
    let daySummaries: [DailyMetricsSummary]
    @Binding var selectedDayKey: String?
    var height: CGFloat = 195

    private struct DayColumn: Identifiable {
        let id: String
        let shortLabel: String
        let summary: DailyMetricsSummary?
        let segments: [(startMin: Double, endMin: Double, stage: SleepStageCategory)]
    }

    private var summaryByKey: [String: DailyMetricsSummary] {
        Dictionary(uniqueKeysWithValues: daySummaries.map { ($0.dayKey, $0) })
    }

    private var allDayKeys: [String] {
        let cal = Calendar.current
        guard let startD = RingTimeResolver.date(fromDayKey: startDayKey, calendar: cal),
              let endD = RingTimeResolver.date(fromDayKey: endDayKey, calendar: cal) else {
            return daySummaries.map(\.dayKey).sorted()
        }
        var keys: [String] = []
        var cur = startD
        var safety = 0
        while cur <= endD && safety < 35 {
            let comps = cal.dateComponents([.year, .month, .day], from: cur)
            keys.append(String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1))
            guard let next = cal.date(byAdding: .day, value: 1, to: cur) else { break }
            cur = next
            safety += 1
        }
        return keys
    }

    private var columnsAndRange: (columns: [DayColumn], minOffsetMin: Double, maxOffsetMin: Double) {
        let cal = Calendar.current
        let keys = allDayKeys
        let isWeekScale = keys.count <= 9
        let weekdayFmt: DateFormatter = {
            let f = DateFormatter()
            f.dateFormat = "EEE"
            return f
        }()

        var rawMin = Double.infinity
        var rawMax = -Double.infinity
        var cols: [DayColumn] = []
        cols.reserveCapacity(keys.count)

        for key in keys {
            let summary = summaryByKey[key]
            let midnight = RingTimeResolver.date(fromDayKey: key, calendar: cal) ?? Date()
            // Anchor relative to 18:00 the prior evening so overnight clock spans remain aligned across dates.
            let anchorSec = midnight.addingTimeInterval(-6 * 3600).timeIntervalSince1970
            let shortLabel: String = {
                if isWeekScale {
                    return weekdayFmt.string(from: midnight)
                }
                return "\(cal.component(.day, from: midnight))"
            }()

            var segs: [(Double, Double, SleepStageCategory)] = []
            if let summary, !summary.sleepEpochs.isEmpty {
                let intervals = HealthMetricsEngine.buildSleepIntervals(
                    from: summary.sleepEpochs,
                    bedtimeEndMs: summary.bedtimeEndMs
                )
                for iv in intervals {
                    let sMin = (iv.startDate.timeIntervalSince1970 - anchorSec) / 60.0
                    let eMin = (iv.endDate.timeIntervalSince1970 - anchorSec) / 60.0
                    let clampedS = max(0, min(1440, sMin))
                    let clampedE = max(clampedS + 0.5, min(1440, eMin))
                    if clampedE > clampedS {
                        segs.append((clampedS, clampedE, iv.stage))
                        rawMin = min(rawMin, clampedS)
                        rawMax = max(rawMax, clampedE)
                    }
                }
            }
            cols.append(DayColumn(id: key, shortLabel: shortLabel, summary: summary, segments: segs))
        }

        let minOff: Double
        let maxOff: Double
        if rawMin.isFinite && rawMax > rawMin {
            minOff = max(0, floor(rawMin / 60.0) * 60.0)
            maxOff = min(1440, max(minOff + 360.0, ceil(rawMax / 60.0) * 60.0))
        } else {
            minOff = 240 // 22:00
            maxOff = 840 // 08:00
        }
        return (cols, minOff, maxOff)
    }

    private func formatClockOffset(_ offsetMinutes: Double) -> String {
        let totalMins = Int(offsetMinutes.rounded())
        let hour = ((18 + totalMins / 60) % 24 + 24) % 24
        return String(format: "%02d:00", hour)
    }

    var body: some View {
        let built = columnsAndRange
        let cols = built.columns
        let minOff = built.minOffsetMin
        let maxOff = built.maxOffsetMin
        let span = max(60, maxOff - minOff)
        let hourTicks: [Double] = {
            let stepHours = span > 540 ? 3.0 : 2.0
            var ticks: [Double] = []
            var t = ceil(minOff / 60.0) * 60.0
            while t <= maxOff {
                ticks.append(t)
                t += stepHours * 60.0
            }
            return ticks
        }()
        let isWeekScale = cols.count <= 9

        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let labelWidth: CGFloat = 38
                let chartWidth = max(20, geo.size.width - labelWidth)
                let colCount = max(1, cols.count)
                let spacing: CGFloat = isWeekScale ? 6 : 2
                let totalSpacing = spacing * CGFloat(max(0, colCount - 1))
                let colWidth = max(3, (chartWidth - totalSpacing) / CGFloat(colCount))

                HStack(spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        ForEach(hourTicks, id: \.self) { tick in
                            let y = CGFloat((tick - minOff) / span) * geo.size.height
                            Text(formatClockOffset(tick))
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .position(x: labelWidth / 2 - 2, y: max(8, min(geo.size.height - 8, y)))
                        }
                    }
                    .frame(width: labelWidth, height: geo.size.height)

                    ZStack(alignment: .topLeading) {
                        ForEach(hourTicks, id: \.self) { tick in
                            let y = CGFloat((tick - minOff) / span) * geo.size.height
                            Path { p in
                                p.move(to: CGPoint(x: 0, y: y))
                                p.addLine(to: CGPoint(x: chartWidth, y: y))
                            }
                            .stroke(Color.secondary.opacity(0.22), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                        }

                        HStack(spacing: spacing) {
                            ForEach(cols) { col in
                                let isSelected = selectedDayKey == col.id
                                let corner: CGFloat = isWeekScale ? 5 : 2

                                ZStack(alignment: .top) {
                                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                                        .fill(Color.primary.opacity(col.segments.isEmpty ? 0.04 : 0.08))

                                    Canvas { context, size in
                                        for seg in col.segments {
                                            let y0 = CGFloat((seg.startMin - minOff) / span) * size.height
                                            let y1 = CGFloat((seg.endMin - minOff) / span) * size.height
                                            let h = max(1.0, y1 - y0)
                                            let rect = CGRect(x: 0, y: y0, width: size.width, height: h)
                                            context.fill(Path(rect), with: .color(FRTheme.color(for: seg.stage)))
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))

                                    if isSelected {
                                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                                            .strokeBorder(Color.white, lineWidth: isWeekScale ? 1.8 : 1.2)
                                    }
                                }
                                .frame(width: colWidth, height: geo.size.height)
                            }
                        }
                    }
                    .frame(width: chartWidth, height: geo.size.height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { val in
                                let x = max(0, min(chartWidth - 0.1, val.location.x))
                                let stepW = colWidth + spacing
                                let idx = max(0, min(cols.count - 1, Int(x / max(1, stepW))))
                                selectedDayKey = cols[idx].id
                            }
                    )
                }
            }
            .frame(height: height)

            // Day X-axis labels
            GeometryReader { geo in
                let labelWidth: CGFloat = 38
                let chartWidth = max(20, geo.size.width - labelWidth)
                let colCount = max(1, cols.count)
                let spacing: CGFloat = isWeekScale ? 6 : 2
                let totalSpacing = spacing * CGFloat(max(0, colCount - 1))
                let colWidth = max(3, (chartWidth - totalSpacing) / CGFloat(colCount))

                HStack(spacing: spacing) {
                    ForEach(Array(cols.enumerated()), id: \.element.id) { idx, col in
                        let dayNum = Int(col.id.suffix(2)) ?? (idx + 1)
                        let showLabel = isWeekScale || dayNum == 1 || dayNum % 5 == 0 || idx == cols.count - 1
                        Text(showLabel ? col.shortLabel : "")
                            .font(.system(size: 9, weight: selectedDayKey == col.id ? .bold : .medium, design: .monospaced))
                            .foregroundStyle(selectedDayKey == col.id ? Color.accentColor : .secondary)
                            .frame(width: colWidth)
                            .lineLimit(1)
                    }
                }
                .padding(.leading, labelWidth)
            }
            .frame(height: 14)

            HStack(spacing: 12) {
                legendItem("Deep", color: FRTheme.deepSleep)
                legendItem("Core", color: FRTheme.lightSleep)
                legendItem("REM", color: FRTheme.remSleep)
                legendItem("Awake", color: FRTheme.awake)
            }
        }
    }

    private func legendItem(_ label: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
