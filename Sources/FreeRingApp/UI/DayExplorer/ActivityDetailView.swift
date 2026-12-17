import SwiftUI
import Charts
import FreeRingProtocol
import FreeRingCore

struct ActivityDetailView: View {
    @EnvironmentObject private var store: RingStore
    @ObservedObject private var layoutStore = CardLayoutStore.shared

    let summary: DailyMetricsSummary
    let rows: [StoredEventRow]
    @Binding var isEditingCards: Bool

    @State private var selectedStepDate: Date?
    @State private var selectedHourBar: Int?
    @State private var selectedMetDate: Date?

    init(
        summary: DailyMetricsSummary,
        rows: [StoredEventRow],
        isEditingCards: Binding<Bool> = .constant(false)
    ) {
        self.summary = summary
        self.rows = rows
        self._isEditingCards = isEditingCards
    }

    private struct MetSample: Identifiable {
        let id: Int64
        let date: Date
        let met: Float
    }

    private struct DatedStepBucket: Identifiable {
        let id: Int64
        let date: Date
        let steps: Float
    }

    private var metSeries: [MetSample] {
        HealthMetricsEngine.expandedMetSamples(from: rows.map(\.record)).map {
            MetSample(id: $0.timestampMs, date: Date(timeIntervalSince1970: Double($0.timestampMs) / 1000.0), met: $0.met)
        }
    }

    private var stepChartSource: [DatedStepBucket] {
        let raw = !summary.stepBuckets.isEmpty
            ? summary.stepBuckets
            : HealthMetricsEngine.metStepBuckets(from: metSeries.map { ($0.id, $0.met) })
        return raw.map {
            DatedStepBucket(id: $0.startMs, date: Date(timeIntervalSince1970: Double($0.startMs) / 1000.0), steps: $0.steps)
        }
    }

    private var hourlySteps: [Int] {
        let buckets = !summary.stepBuckets.isEmpty
            ? summary.stepBuckets
            : HealthMetricsEngine.metStepBuckets(from: metSeries.map { ($0.id, $0.met) })
        return HealthMetricsEngine.hourlyStepTotals(from: buckets, dayKey: summary.dayKey)
    }

    var body: some View {
        let cards = layoutStore.cards(for: .activity)
        VStack(spacing: 14) {
            ForEach(cards) { cardId in
                EditableCardContainer(
                    cardId: cardId,
                    section: .activity,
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
        case .activitySummary:
            activitySummaryCard
        case .activityHourlyCadence:
            hourlyCadenceCard
        case .activityStepsTimeline:
            stepsTimelineCard
        case .activityMetIntensity:
            metIntensityCard
        default:
            EmptyView()
        }
    }

    private var activitySummaryCard: some View {
        FRCard(
            title: "Daily Movement & Energy",
            subtitle: "Daily Activity Summary",
            info: CardInfoCatalog.info(for: .activitySummary, profile: store.biometricsProfile)
        ) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                FRStatTile(title: "Steps", value: "\(summary.estimatedSteps)", tint: FRTheme.steps, systemImage: "figure.walk")
                FRStatTile(title: "Active Burn", value: "\(Int(summary.activeCaloriesKcal.rounded()))", unit: "kcal", tint: .orange, systemImage: "flame.fill")
                FRStatTile(title: "Total Burn", value: "\(Int(summary.totalCaloriesKcal.rounded()))", unit: "kcal", tint: .yellow, systemImage: "bolt.fill")
                FRStatTile(title: "Avg MET", value: summary.averageMet.map { String(format: "%.2f", $0) } ?? "--", tint: .mint, systemImage: "speedometer")
            }

            HStack(spacing: 8) {
                zonePill("Sedentary", mins: summary.sedentaryMinutes, color: .gray)
                zonePill("Low", mins: summary.lowActivityMinutes, color: .teal)
                zonePill("Med", mins: summary.mediumActivityMinutes, color: FRTheme.steps)
                zonePill("High", mins: summary.highActivityMinutes, color: .orange)
                zonePill("Non-wear", mins: summary.nonWearMinutes, color: .secondary)
            }
        }
    }

    private var hourlyCadenceCard: some View {
        let hrs = hourlySteps
        let sub: String = {
            if let h = selectedHourBar, h >= 0, h < 24 {
                return String(format: "%02d:00–%02d:59 · %d steps", h, h, hrs[h])
            }
            return "Tap or drag any hour (00:00–23:59)"
        }()

        return FRCard(
            title: "Hour-by-Hour Steps",
            subtitle: sub,
            info: CardInfoCatalog.info(for: .activityHourlyCadence, profile: store.biometricsProfile)
        ) {
            if hrs.allSatisfy({ $0 == 0 }) {
                Text("No hourly step activity recorded yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 18)
            } else {
                Chart {
                    ForEach(0..<24, id: \.self) { h in
                        BarMark(x: .value("Hour", h), y: .value("Steps", hrs[h]))
                            .foregroundStyle(selectedHourBar == h ? Color.accentColor : FRTheme.steps)
                            .cornerRadius(3)
                    }
                    if let h = selectedHourBar {
                        RuleMark(x: .value("Selected", h))
                            .foregroundStyle(Color.accentColor.opacity(0.6))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .chartXSelection(value: $selectedHourBar)
                .chartXScale(domain: -0.5...23.5)
                .chartXAxis {
                    AxisMarks(values: [0, 4, 8, 12, 16, 20, 23]) { val in
                        AxisGridLine()
                        AxisValueLabel {
                            if let h = val.as(Int.self) {
                                Text(String(format: "%02d", h)).font(.caption2.monospacedDigit())
                            }
                        }
                    }
                }
                .frame(height: 155)
            }
        }
    }

    private var stepsTimelineCard: some View {
        let pts = stepChartSource
        let sub: String? = {
            if let sel = selectedStepDate,
               let pt = nearestPoint(to: sel, in: pts, date: \.date) {
                return "\(FRTheme.formatShortDayAndClock(ms: pt.id)) · \(Int(pt.steps.rounded())) steps"
            }
            return nil
        }()

        return FRCard(
            title: "Steps Timeline",
            subtitle: sub,
            info: CardInfoCatalog.info(for: .activityStepsTimeline, profile: store.biometricsProfile)
        ) {
            if pts.isEmpty {
                Text("No step or activity intervals recorded for this day.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                Chart {
                    ForEach(pts) { bucket in
                        BarMark(x: .value("Time", bucket.date), y: .value("Steps", bucket.steps))
                            .foregroundStyle(FRTheme.steps)
                    }
                    if let sel = selectedStepDate,
                       let pt = nearestPoint(to: sel, in: pts, date: \.date) {
                        RuleMark(x: .value("Selected", pt.date))
                            .foregroundStyle(Color.accentColor.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    }
                }
                .chartXSelection(value: $selectedStepDate)
                .frame(height: 165)
            }
        }
    }

    private var metIntensityCard: some View {
        let pts = metSeries
        let sub: String = {
            if let sel = selectedMetDate,
               let pt = nearestPoint(to: sel, in: pts, date: \.date) {
                return "\(FRTheme.formatShortDayAndClock(ms: pt.id)) · \(String(format: "%.1f MET", pt.met))"
            }
            return "\(pts.count) samples"
        }()

        return FRCard(
            title: "Minute-by-Minute MET Intensity",
            subtitle: sub,
            info: CardInfoCatalog.info(for: .activityMetIntensity, profile: store.biometricsProfile)
        ) {
            if pts.isEmpty {
                Text("No MET activity intensity stream recorded yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                Chart {
                    ForEach(pts) { pt in
                        AreaMark(x: .value("Time", pt.date), y: .value("MET", pt.met))
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [Color.orange.opacity(0.65), FRTheme.steps.opacity(0.15)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        LineMark(x: .value("Time", pt.date), y: .value("MET", pt.met))
                            .foregroundStyle(Color.orange)
                    }
                    if let sel = selectedMetDate,
                       let pt = nearestPoint(to: sel, in: pts, date: \.date) {
                        RuleMark(x: .value("Selected", pt.date))
                            .foregroundStyle(Color.accentColor.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                        PointMark(x: .value("Selected", pt.date), y: .value("MET", pt.met))
                            .foregroundStyle(Color.orange)
                    }
                }
                .chartXSelection(value: $selectedMetDate)
                .frame(height: 160)
            }
        }
    }

    private func zonePill(_ label: String, mins: Int, color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(mins)m")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(FRTheme.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
