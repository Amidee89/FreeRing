import SwiftUI
import Charts
import FreeRingProtocol
import FreeRingCore

struct DayExplorerView: View {
    @EnvironmentObject private var store: RingStore
    @ObservedObject private var layoutStore = CardLayoutStore.shared

    let section: DaySection
    @Binding var viewScope: TimeHorizonScope
    @Binding var isEditingCards: Bool
    @Binding var showRingSheet: Bool
    @Binding var showSettingsSheet: Bool
    @Binding var showCompareSheet: Bool
    @Binding var showDataSheet: Bool

    @State private var shareFile: ExportedFileItem?
    @State private var showConnectSheet = false
    @State private var showCalendarSheet = false
    @State private var showAddCardSheet = false
    @State private var overviewScrubbedDate: Date?
    @State private var periodSelectedDayKey: String?

    init(
        section: DaySection = .overview,
        viewScope: Binding<TimeHorizonScope> = .constant(.day),
        isEditingCards: Binding<Bool> = .constant(false),
        showRingSheet: Binding<Bool> = .constant(false),
        showSettingsSheet: Binding<Bool> = .constant(false),
        showCompareSheet: Binding<Bool> = .constant(false),
        showDataSheet: Binding<Bool> = .constant(false)
    ) {
        self.section = section
        self._viewScope = viewScope
        self._isEditingCards = isEditingCards
        self._showRingSheet = showRingSheet
        self._showSettingsSheet = showSettingsSheet
        self._showCompareSheet = showCompareSheet
        self._showDataSheet = showDataSheet
    }

    /// Deduplicated union of overnight window (`18:00` prior .. `14:00` today) and `dayKey` rows (up to `04:00` next day for naps).
    private var combinedSleepAndNapRows: [StoredEventRow] {
        var byKey: [String: StoredEventRow] = [:]
        var ordered: [StoredEventRow] = []
        for row in (store.selectedDaySleepRows + store.selectedDayRows) {
            let k = "\(row.tag)_\(row.timestampMs)_\(row.id)"
            if byKey[k] == nil {
                byKey[k] = row
                ordered.append(row)
            }
        }
        return ordered
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if store.isBusy {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(store.statusMessage)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(12)
                        .background(FRTheme.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if let err = store.lastErrorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.primary)
                            Spacer()
                        }
                        .padding(12)
                        .background(Color.orange.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if isEditingCards {
                        organizeBanner
                    }

                    let hasEmptyDayWithoutRing = viewScope == .day && store.selectedDaySummary == nil && store.availableDays.isEmpty
                    let showStandaloneOnboardingCard = store.hasLoadedInitialState && !store.hasAttachedRing && hasEmptyDayWithoutRing

                    if !showStandaloneOnboardingCard {
                        dateRangeBanner
                    }

                    if store.hasLoadedInitialState && !store.hasAttachedRing && !hasEmptyDayWithoutRing {
                        onboardingCard(isCompact: true)
                    }

                    switch viewScope {
                    case .day:
                        if showStandaloneOnboardingCard {
                            onboardingCard(isCompact: false)
                        } else {
                            let summary = store.selectedDaySummary ?? DailyMetricsSummary(dayKey: store.selectedDayKey)
                            Group {
                                switch section {
                                case .overview:
                                    overviewBody(summary: summary)
                                case .sleep:
                                    SleepDetailView(
                                        summary: summary,
                                        rows: combinedSleepAndNapRows,
                                        isEditingCards: $isEditingCards
                                    )
                                case .activity:
                                    ActivityDetailView(
                                        summary: summary,
                                        rows: store.selectedDayRows,
                                        isEditingCards: $isEditingCards
                                    )
                                case .vitals:
                                    VitalsStressDetailView(
                                        summary: summary,
                                        rows: store.selectedDayRows,
                                        isEditingCards: $isEditingCards
                                    )
                                }
                            }
                            .animation(.easeInOut(duration: 0.25), value: store.selectedDaySummary)
                        }
                    case .week, .month:
                        PeriodAggregateSectionView(
                            section: section,
                            scope: viewScope,
                            aggregate: currentPeriodAggregate,
                            isEditingCards: $isEditingCards,
                            selectedDayKey: $periodSelectedDayKey,
                            onJumpToDay: { dayKey in
                                periodSelectedDayKey = nil
                                viewScope = .day
                                Task { await store.loadDay(dayKey) }
                            }
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(FRTheme.groupedBackground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(section.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if isEditingCards {
                        Button {
                            showAddCardSheet = true
                        } label: {
                            Image(systemName: "plus.circle.fill")
                        }
                        Button("Done") {
                            withAnimation { isEditingCards = false }
                        }
                        .fontWeight(.semibold)
                    } else {
                        if viewScope == .day, let summary = store.selectedDaySummary {
                            Menu {
                                Button("Export \(store.selectedDayKey) JSON") {
                                    exportDay(dayKey: store.selectedDayKey, summary: summary, asCSV: false)
                                }
                                Button("Export \(store.selectedDayKey) CSV") {
                                    exportDay(dayKey: store.selectedDayKey, summary: summary, asCSV: true)
                                }
                                Divider()
                                Button("Share All Days (.zip)") {
                                    Task { await exportAllDays() }
                                }
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                        Button {
                            Task { await store.syncNow() }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        .disabled(store.activeProfile == nil || store.isBusy)

                        Menu {
                            Button {
                                showRingSheet = true
                            } label: {
                                Label("Ring", systemImage: "circle.circle")
                            }

                            Button {
                                showSettingsSheet = true
                            } label: {
                                Label("Settings", systemImage: "gearshape")
                            }

                            Button {
                                withAnimation { isEditingCards.toggle() }
                            } label: {
                                Label(isEditingCards ? "Done Organizing" : "Organize View", systemImage: "rectangle.3.group")
                            }

                            #if DEBUG
                            Divider()

                            Button {
                                showCompareSheet = true
                            } label: {
                                Label("Compare", systemImage: "applewatch")
                            }

                            Button {
                                showDataSheet = true
                            } label: {
                                Label("Data Explorer & Logs", systemImage: "waveform.path.ecg")
                            }
                            #endif
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .sheet(isPresented: $showCalendarSheet) {
                CalendarAndScopePickerSheet(
                    selectedDayKey: store.selectedDayKey,
                    viewScope: $viewScope,
                    availableDays: Set(store.availableDays),
                    summaries: store.allCachedSummaries,
                    onSelectScope: { newScope, anchorDayKey in
                        periodSelectedDayKey = nil
                        viewScope = newScope
                        store.noteUserActivity()
                        Task { await store.loadDay(anchorDayKey) }
                    }
                )
            }
            .sheet(isPresented: $showAddCardSheet) {
                AddHiddenCardsSheet(section: section, layoutStore: layoutStore)
            }
            .sheet(item: $shareFile) { item in
                ShareSheet(items: [item.url])
            }
            .sheet(isPresented: $showConnectSheet) {
                ConnectRingSheet()
                    .environmentObject(store)
            }
        }
    }

    // MARK: - Onboarding & Ring Enrollment Sequence

    @ViewBuilder
    private func onboardingCard(isCompact: Bool) -> some View {
        switch store.onboardingStep {
        case .biometrics:
            BiometricsOnboardingCard(initialProfile: store.biometricsProfile) { updatedProfile in
                Task { await store.completeBiometricsOnboarding(with: updatedProfile) }
            }
        case .ringEnrollmentCheck:
            RingEnrollmentCheckCard(
                onBack: { store.returnToBiometricsOnboarding() },
                onContinue: { store.completeEnrollmentCheck() }
            )
        case .complete:
            NoRingAttachedCard(
                isCompact: isCompact,
                stepLabel: isCompact ? nil : "Step 3 of 3 · Pair Ring",
                onConnectTapped: { showConnectSheet = true },
                onCheckPairedRingsTapped: { store.reopenEnrollmentCheck() }
            )
        }
    }

    // MARK: - Organizing Banner

    private var organizeBanner: some View {
        FRCard {
            HStack(spacing: 10) {
                Image(systemName: "hand.draw.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Organizing \(section.rawValue)")
                        .font(.subheadline.weight(.semibold))
                    Text("Drag cards, tap up/down, or remove & add hidden cards.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                let hidden = layoutStore.hiddenCards(for: section)
                Button("Add (\(hidden.count))") {
                    showAddCardSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(hidden.isEmpty)

                Button("Reset") {
                    withAnimation { layoutStore.reset(section: section) }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
    }

    // MARK: - Top Bar Scope & Date Range Header

    private var dateBannerTitle: String {
        switch viewScope {
        case .day:
            let compact = FRTheme.formatCompactDayTitle(store.selectedDayKey)
            let full = FRTheme.formatDayTitle(store.selectedDayKey)
            return (compact == "Today" || compact == "Yesterday") ? "\(compact) · \(full)" : full
        case .week:
            let sFmt = FRTheme.formatDayTitle(currentPeriodAggregate.startDayKey)
            let eFmt = FRTheme.formatDayTitle(currentPeriodAggregate.endDayKey)
            return "\(sFmt) – \(eFmt)"
        case .month:
            let sFmt = FRTheme.formatCompactDayTitle(currentPeriodAggregate.startDayKey)
            let eFmt = FRTheme.formatCompactDayTitle(currentPeriodAggregate.endDayKey)
            return "\(currentPeriodAggregate.label) (\(sFmt) – \(eFmt))"
        }
    }

    private var dateBannerSubtitle: String {
        switch viewScope {
        case .day:
            if (section == .sleep || section == .overview),
               let bs = store.selectedDaySummary?.bedtimeStartMs,
               let be = store.selectedDaySummary?.bedtimeEndMs, be > bs {
                return "Sleep window: \(FRTheme.formatTwoDaySpan(startMs: bs, endMs: be))"
            }
            return "Tap date to open calendar"
        case .week:
            return "\(currentPeriodAggregate.daysWithData) of \(currentPeriodAggregate.expectedDaysCount) days synced · Averages per night/day"
        case .month:
            return "\(currentPeriodAggregate.daysWithData) of \(currentPeriodAggregate.expectedDaysCount) days synced · Monthly averages"
        }
    }

    private var dateRangeBanner: some View {
        HStack(spacing: 10) {
            Button {
                periodSelectedDayKey = nil
                stepScope(delta: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(canStepBackward ? Color.accentColor : Color.secondary.opacity(0.4))
                    .frame(width: 28, height: 28)
                    .background(FRTheme.elevatedSurface)
                    .clipShape(Circle())
            }
            .disabled(!canStepBackward)
            .buttonStyle(.plain)

            Button {
                store.noteUserActivity()
                showCalendarSheet = true
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(dateBannerTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(dateBannerSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button {
                periodSelectedDayKey = nil
                stepScope(delta: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(canStepForward ? Color.accentColor : Color.secondary.opacity(0.4))
                    .frame(width: 28, height: 28)
                    .background(FRTheme.elevatedSurface)
                    .clipShape(Circle())
            }
            .disabled(!canStepForward)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(FRTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Overview Body (Re-orderable Cards)

    private func overviewBody(summary: DailyMetricsSummary) -> some View {
        let cards = layoutStore.cards(for: .overview)
        let overnightWindows = HealthMetricsEngine.computeOvernightHrvSeries(
            from: RingRecordDecoder.expandStoredRecords(combinedSleepAndNapRows),
            bedtimeStartMs: summary.bedtimeStartMs,
            bedtimeEndMs: summary.bedtimeEndMs
        )
        return VStack(spacing: 14) {
            ForEach(cards) { cardId in
                EditableCardContainer(
                    cardId: cardId,
                    section: .overview,
                    isEditing: isEditingCards,
                    layoutStore: layoutStore
                ) {
                    overviewCard(for: cardId, summary: summary, overnightWindows: overnightWindows)
                }
            }
        }
    }

    @ViewBuilder
    private func overviewCard(
        for cardId: ExplorerCardID,
        summary: DailyMetricsSummary,
        overnightWindows: [OvernightHrvWindow]
    ) -> some View {
        switch cardId {
        case .overviewBiomarkers:
            FRCard(
                title: "Daily Biomarkers & Summary",
                subtitle: ringSubtitle,
                info: CardInfoCatalog.info(for: .overviewBiomarkers, profile: store.biometricsProfile)
            ) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    FRStatTile(
                        title: "Total Sleep",
                        value: FRTheme.formatDuration(minutes: summary.totalSleepMinutes),
                        tint: FRTheme.deepSleep,
                        systemImage: "moon.stars.fill",
                        deltaText: sleepDeltaText(for: summary),
                        deltaColor: (summary.baselines?.sleepDurationDeltaMinutes ?? 0) >= 0 ? .green : .orange
                    )
                    FRStatTile(
                        title: "Lowest HR",
                        value: summary.lowestSleepingHrBpm.map { String(format: "%.0f", $0) } ?? "--",
                        unit: "bpm",
                        tint: FRTheme.heartRate,
                        systemImage: "heart.fill",
                        deltaText: rhrDeltaText(for: summary),
                        deltaColor: abs(summary.baselines?.restingHrDeltaBpm ?? 0) <= 3 ? .secondary : .orange
                    )
                    FRStatTile(
                        title: "Sleep HRV",
                        value: summary.averageHrvMs.map { String(format: "%.0f", $0) } ?? "--",
                        unit: "ms",
                        tint: FRTheme.hrv,
                        systemImage: "waveform.path.ecg",
                        deltaText: hrvDeltaText(for: summary),
                        deltaColor: (summary.baselines?.hrvDeltaPercent ?? 0) >= 0 ? .green : .orange
                    )
                    FRStatTile(
                        title: "Steps",
                        value: "\(summary.estimatedSteps)",
                        tint: FRTheme.steps,
                        systemImage: "figure.walk"
                    )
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
                        title: "Active Burn",
                        value: "\(Int(summary.activeCaloriesKcal.rounded()))",
                        unit: "kcal",
                        tint: .orange,
                        systemImage: "flame.fill"
                    )
                }

                if let b = summary.baselines {
                    HStack(spacing: 8) {
                        Image(systemName: b.isCalibrating ? "chart.line.uptrend.xyaxis" : "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(b.isCalibrating ? Color.accentColor : Color.green)
                        Text(b.isCalibrating
                            ? "Personal Baseline: \(b.nightsSampled)/\(b.targetCalibrationNights) nights calibrated"
                            : "Personal Baseline Active (\(b.nightsSampled)-night rolling median)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.top, 2)
                }
            }

        case .overviewRecoveryHrv:
            OvernightHrvCardView(
                summary: summary,
                windows: overnightWindows,
                cardId: .overviewRecoveryHrv,
                method: .rmssd
            )

        case .overviewHypnogram:
            let intervals = HealthMetricsEngine.buildSleepIntervals(
                from: summary.sleepEpochs,
                bedtimeEndMs: summary.bedtimeEndMs
            )
            let winStart = intervals.map(\.startDate).min()
                ?? summary.bedtimeStartMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
            let winEnd = intervals.map(\.endDate).max()
                ?? summary.bedtimeEndMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
            let baseSub: String? = {
                if let bs = summary.bedtimeStartMs, let be = summary.bedtimeEndMs, be > bs {
                    return FRTheme.formatTwoDaySpan(startMs: bs, endMs: be)
                }
                return nil
            }()

            FRCard(
                title: "Overnight Hypnogram",
                subtitle: { () -> String? in
                    if let dt = overviewScrubbedDate,
                       let match = intervals.first(where: { $0.startDate <= dt && $0.endDate >= dt }) {
                        let ms = Int64(dt.timeIntervalSince1970 * 1000.0)
                        return "\(match.stage == .light ? "Core" : match.stage.displayName) · \(FRTheme.formatShortDayAndClock(ms: ms))"
                    }
                    return baseSub
                }(),
                info: CardInfoCatalog.info(for: .overviewHypnogram, profile: store.biometricsProfile)
            ) {
                if intervals.isEmpty {
                    Text("No sleep epochs decoded for this day yet.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                } else {
                    SleepHypnogramChartView(
                        intervals: intervals,
                        windowStart: winStart,
                        windowEnd: winEnd,
                        height: 150,
                        showYAxisLabels: true,
                        showTimeAxis: true,
                        scrubbedDate: $overviewScrubbedDate
                    )
                }
            }

        case .overviewMovementSummary:
            FRCard(
                title: "Movement & Energy Snapshot",
                info: CardInfoCatalog.info(for: .overviewMovementSummary, profile: store.biometricsProfile)
            ) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    FRStatTile(title: "Steps", value: "\(summary.estimatedSteps)", tint: FRTheme.steps, systemImage: "figure.walk")
                    FRStatTile(title: "Total Burn", value: "\(Int(summary.totalCaloriesKcal.rounded()))", unit: "kcal", tint: .orange, systemImage: "flame.fill")
                    FRStatTile(title: "Active Min", value: "\(summary.lowActivityMinutes + summary.mediumActivityMinutes + summary.highActivityMinutes)m", tint: .teal, systemImage: "figure.run")
                    FRStatTile(title: "Non-Wear", value: FRTheme.formatDuration(minutes: summary.nonWearMinutes), tint: .secondary, systemImage: "moon.zzz")
                }
            }

        default:
            EmptyView()
        }
    }

    private func sleepDeltaText(for summary: DailyMetricsSummary) -> String? {
        guard let b = summary.baselines, b.isReadyForComparison, let delta = b.sleepDurationDeltaMinutes else { return nil }
        let mins = Int(delta.rounded())
        return mins == 0 ? "avg" : (mins > 0 ? "+\(mins)m" : "\(mins)m")
    }

    private func rhrDeltaText(for summary: DailyMetricsSummary) -> String? {
        guard let b = summary.baselines, b.isReadyForComparison, let d = b.restingHrDeltaBpm else { return nil }
        let rounded = Int(d.rounded())
        return rounded == 0 ? "avg" : String(format: "%+d", rounded)
    }

    private func hrvDeltaText(for summary: DailyMetricsSummary) -> String? {
        guard let b = summary.baselines, b.isReadyForComparison, let p = b.hrvDeltaPercent else { return nil }
        return String(format: "%+d%%", Int(p.rounded()))
    }

    private var ringSubtitle: String? {
        guard let prof = store.activeProfile else { return nil }
        var parts = [prof.displayName]
        if let batt = store.battery {
            parts.append("Battery \(batt.percentage)%\(batt.isCharging ? " (Charging)" : "")")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Day / Week / Month Stepping & Aggregates

    private var currentPeriodAggregate: PeriodAggregateSummary {
        let cal = Calendar.current
        let anchorDate = RingTimeResolver.date(fromDayKey: store.selectedDayKey, calendar: cal) ?? Date()
        switch viewScope {
        case .week:
            let interval = cal.dateInterval(of: .weekOfYear, for: anchorDate)
                ?? DateInterval(start: anchorDate, duration: 7 * 86_400)
            let start = interval.start
            let end = cal.date(byAdding: .day, value: 6, to: start) ?? interval.end.addingTimeInterval(-1)
            let sKey = Self.dayKey(from: start, calendar: cal)
            let eKey = Self.dayKey(from: end, calendar: cal)
            let fmt = DateFormatter()
            fmt.dateFormat = "MMM d"
            let label = "\(fmt.string(from: start))–\(fmt.string(from: end))"
            return HealthMetricsEngine.aggregatePeriod(
                summaries: store.allCachedSummaries,
                label: label,
                startDayKey: sKey,
                endDayKey: eKey,
                expectedDaysCount: 7
            )
        case .month:
            let interval = cal.dateInterval(of: .month, for: anchorDate)
                ?? DateInterval(start: anchorDate, duration: 30 * 86_400)
            let start = interval.start
            let dayCount = cal.range(of: .day, in: .month, for: start)?.count ?? 30
            let end = cal.date(byAdding: .day, value: dayCount - 1, to: start) ?? start
            let sKey = Self.dayKey(from: start, calendar: cal)
            let eKey = Self.dayKey(from: end, calendar: cal)
            let fmt = DateFormatter()
            fmt.dateFormat = "MMM yyyy"
            return HealthMetricsEngine.aggregatePeriod(
                summaries: store.allCachedSummaries,
                label: fmt.string(from: start),
                startDayKey: sKey,
                endDayKey: eKey,
                expectedDaysCount: dayCount
            )
        case .day:
            let sKey = store.selectedDayKey
            return HealthMetricsEngine.aggregatePeriod(
                summaries: store.allCachedSummaries,
                label: FRTheme.formatCompactDayTitle(sKey),
                startDayKey: sKey,
                endDayKey: sKey,
                expectedDaysCount: 1
            )
        }
    }

    private var olderDayKey: String? {
        store.availableDays.first(where: { $0 < store.selectedDayKey })
    }

    private var newerDayKey: String? {
        if let nextAvailable = store.availableDays.last(where: { $0 > store.selectedDayKey }) {
            return nextAvailable
        }
        let todayKey = RingTimeResolver.ouraDayKey(for: Date())
        return store.selectedDayKey < todayKey ? todayKey : nil
    }

    private var canStepBackward: Bool {
        switch viewScope {
        case .day: return olderDayKey != nil
        case .week, .month: return true
        }
    }

    private var canStepForward: Bool {
        switch viewScope {
        case .day: return newerDayKey != nil
        case .week:
            let cal = Calendar.current
            let cur = RingTimeResolver.date(fromDayKey: store.selectedDayKey, calendar: cal) ?? Date()
            return (cal.dateInterval(of: .weekOfYear, for: cur)?.end ?? cur) < Date()
        case .month:
            let cal = Calendar.current
            let cur = RingTimeResolver.date(fromDayKey: store.selectedDayKey, calendar: cal) ?? Date()
            return (cal.dateInterval(of: .month, for: cur)?.end ?? cur) < Date()
        }
    }

    private func stepScope(delta: Int) {
        store.noteUserActivity()
        let cal = Calendar.current
        switch viewScope {
        case .day:
            let targetKey = delta < 0 ? olderDayKey : newerDayKey
            guard let targetKey else { return }
            Task { await store.loadDay(targetKey) }
        case .week:
            guard let cur = RingTimeResolver.date(fromDayKey: store.selectedDayKey, calendar: cal),
                  let moved = cal.date(byAdding: .day, value: delta * 7, to: cur) else { return }
            Task { await store.loadDay(Self.dayKey(from: moved, calendar: cal)) }
        case .month:
            guard let cur = RingTimeResolver.date(fromDayKey: store.selectedDayKey, calendar: cal),
                  let moved = cal.date(byAdding: .month, value: delta, to: cur) else { return }
            Task { await store.loadDay(Self.dayKey(from: moved, calendar: cal)) }
        }
    }

    fileprivate static func dayKey(from date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    private func exportDay(dayKey: String, summary: DailyMetricsSummary, asCSV: Bool) {
        do {
            let url = try store.exportDayFile(dayKey: dayKey, summary: summary, rows: store.selectedDayRows, asCSV: asCSV)
            shareFile = ExportedFileItem(url: url)
        } catch {
            store.lastErrorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func exportAllDays() async {
        do {
            let url = try await store.exportFullArchiveZIP()
            shareFile = ExportedFileItem(url: url)
        } catch {
            store.lastErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - Calendar Grid, Weekly & Monthly Picker Sheet

private struct CalendarAndScopePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selectedDayKey: String
    @Binding var viewScope: TimeHorizonScope
    let availableDays: Set<String>
    let summaries: [DailyMetricsSummary]
    let onSelectScope: (TimeHorizonScope, String) -> Void

    @State private var pickerScope: TimeHorizonScope
    @State private var displayedMonth: Date

    init(
        selectedDayKey: String,
        viewScope: Binding<TimeHorizonScope>,
        availableDays: Set<String>,
        summaries: [DailyMetricsSummary],
        onSelectScope: @escaping (TimeHorizonScope, String) -> Void
    ) {
        self.selectedDayKey = selectedDayKey
        self._viewScope = viewScope
        self.availableDays = availableDays
        self.summaries = summaries
        self.onSelectScope = onSelectScope
        self._pickerScope = State(initialValue: viewScope.wrappedValue)
        let anchor = RingTimeResolver.date(fromDayKey: selectedDayKey) ?? Date()
        let startOfMonth = Calendar.current.dateInterval(of: .month, for: anchor)?.start ?? anchor
        self._displayedMonth = State(initialValue: startOfMonth)
    }

    private var summaryByDay: [String: DailyMetricsSummary] {
        Dictionary(uniqueKeysWithValues: summaries.map { ($0.dayKey, $0) })
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                calendarGridView

                Spacer()
            }
            .padding(.top, 10)
            .background(FRTheme.groupedBackground)
            .navigationTitle("Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var monthYearTitle: String {
        let f = DateFormatter()
        f.dateFormat = "LLLL yyyy"
        return f.string(from: displayedMonth)
    }

    private var weekdaySymbols: [String] {
        let cal = Calendar.current
        let syms = cal.veryShortWeekdaySymbols
        let first = cal.firstWeekday - 1
        return Array(syms[first...] + syms[..<first])
    }

    private var monthCells: [Date?] {
        let cal = Calendar.current
        guard let monthInterval = cal.dateInterval(of: .month, for: displayedMonth),
              let daysRange = cal.range(of: .day, in: .month, for: displayedMonth) else {
            return []
        }
        let firstWeekdayOfMonth = cal.component(.weekday, from: monthInterval.start)
        let leadingBlanks = (firstWeekdayOfMonth - cal.firstWeekday + 7) % 7
        var cells: [Date?] = Array(repeating: nil, count: leadingBlanks)
        for dayOffset in 0..<daysRange.count {
            if let date = cal.date(byAdding: .day, value: dayOffset, to: monthInterval.start) {
                cells.append(date)
            }
        }
        return cells
    }

    private var calendarGridView: some View {
        let cal = Calendar.current
        let todayKey = RingTimeResolver.ouraDayKey(for: Date(), calendar: cal)

        return FRCard {
            VStack(spacing: 12) {
                HStack {
                    Button {
                        if let prev = cal.date(byAdding: .month, value: -1, to: displayedMonth) {
                            displayedMonth = prev
                        }
                    } label: {
                        Image(systemName: "chevron.left.circle.fill")
                            .font(.title3)
                    }
                    Spacer()
                    Text(monthYearTitle)
                        .font(.headline)
                    Spacer()
                    Button {
                        if let next = cal.date(byAdding: .month, value: 1, to: displayedMonth) {
                            displayedMonth = next
                        }
                    } label: {
                        Image(systemName: "chevron.right.circle.fill")
                            .font(.title3)
                    }
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 8) {
                    ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, sym in
                        Text(sym)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    ForEach(Array(monthCells.enumerated()), id: \.offset) { _, cellDate in
                        if let date = cellDate {
                            let key = DayExplorerView.dayKey(from: date, calendar: cal)
                            let dayNum = cal.component(.day, from: date)
                            let isSelected = key == selectedDayKey && viewScope == .day
                            let isToday = key == todayKey
                            let hasData = availableDays.contains(key) || summaryByDay[key] != nil

                            Button {
                                onSelectScope(.day, key)
                                dismiss()
                            } label: {
                                VStack(spacing: 3) {
                                    Text("\(dayNum)")
                                        .font(.subheadline.weight(isSelected || isToday ? .bold : .regular).monospacedDigit())
                                        .foregroundStyle(isSelected ? .white : (hasData ? .primary : .secondary))
                                        .frame(width: 32, height: 32)
                                        .background(
                                            Circle()
                                                .fill(isSelected ? Color.accentColor : Color.clear)
                                        )
                                        .overlay(
                                            Circle()
                                                .strokeBorder(isToday && !isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                                        )
                                    Circle()
                                        .fill(hasData ? (isSelected ? Color.white : FRTheme.hrv) : Color.clear)
                                        .frame(width: 5, height: 5)
                                }
                            }
                            .buttonStyle(.plain)
                        } else {
                            Color.clear.frame(height: 40)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var weeklyPickerList: some View {
        let cal = Calendar.current
        let todayStart = cal.dateInterval(of: .weekOfYear, for: Date())?.start
        let selectedWeekStart = RingTimeResolver.date(fromDayKey: selectedDayKey, calendar: cal)
            .flatMap { cal.dateInterval(of: .weekOfYear, for: $0)?.start }
        var weekStarts = Set<Date>()
        for offset in 0..<12 {
            if let ref = cal.date(byAdding: .day, value: -offset * 7, to: Date()),
               let ws = cal.dateInterval(of: .weekOfYear, for: ref)?.start {
                weekStarts.insert(ws)
            }
        }
        for s in summaries {
            if let d = RingTimeResolver.date(fromDayKey: s.dayKey, calendar: cal),
               let ws = cal.dateInterval(of: .weekOfYear, for: d)?.start {
                weekStarts.insert(ws)
            }
        }

        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d"
        let weeks: [(label: String, key: String, isActive: Bool, agg: PeriodAggregateSummary)] = weekStarts
            .sorted(by: >)
            .map { start in
                let end = cal.date(byAdding: .day, value: 6, to: start) ?? start
                let sKey = DayExplorerView.dayKey(from: start, calendar: cal)
                let eKey = DayExplorerView.dayKey(from: end, calendar: cal)
                let isThisWeek = (todayStart != nil && cal.isDate(start, inSameDayAs: todayStart!))
                let rangeLabel = "\(fmt.string(from: start))–\(fmt.string(from: end))"
                let label = isThisWeek ? "This Week (\(rangeLabel))" : rangeLabel
                let agg = HealthMetricsEngine.aggregatePeriod(
                    summaries: summaries,
                    label: label,
                    startDayKey: sKey,
                    endDayKey: eKey,
                    expectedDaysCount: 7
                )
                let isActive = viewScope == .week && selectedWeekStart.map { cal.isDate(start, inSameDayAs: $0) } == true
                return (label, sKey, isActive, agg)
            }

        return List(weeks, id: \.key) { item in
            Button {
                onSelectScope(.week, item.key)
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(item.agg.daysWithData)/7 days · Avg Sleep \(FRTheme.formatDuration(minutes: item.agg.averageSleepMinutes)) · Avg \(item.agg.averageSteps) steps")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if item.isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var monthlyPickerList: some View {
        let cal = Calendar.current
        let selectedMonthStart = RingTimeResolver.date(fromDayKey: selectedDayKey, calendar: cal)
            .flatMap { cal.dateInterval(of: .month, for: $0)?.start }
        var monthStarts = Set<Date>()
        for offset in 0..<6 {
            if let ref = cal.date(byAdding: .month, value: -offset, to: Date()),
               let ms = cal.dateInterval(of: .month, for: ref)?.start {
                monthStarts.insert(ms)
            }
        }
        for s in summaries {
            if let d = RingTimeResolver.date(fromDayKey: s.dayKey, calendar: cal),
               let ms = cal.dateInterval(of: .month, for: d)?.start {
                monthStarts.insert(ms)
            }
        }

        let fmt = DateFormatter()
        fmt.dateFormat = "LLLL yyyy"
        let months: [(label: String, key: String, isActive: Bool, agg: PeriodAggregateSummary)] = monthStarts
            .sorted(by: >)
            .map { start in
                let days = cal.range(of: .day, in: .month, for: start)?.count ?? 30
                let end = cal.date(byAdding: .day, value: days - 1, to: start) ?? start
                let sKey = DayExplorerView.dayKey(from: start, calendar: cal)
                let eKey = DayExplorerView.dayKey(from: end, calendar: cal)
                let label = fmt.string(from: start)
                let agg = HealthMetricsEngine.aggregatePeriod(
                    summaries: summaries,
                    label: label,
                    startDayKey: sKey,
                    endDayKey: eKey,
                    expectedDaysCount: days
                )
                let isActive = viewScope == .month && selectedMonthStart.map { cal.isDate(start, inSameDayAs: $0) } == true
                return (label, sKey, isActive, agg)
            }

        return List(months, id: \.key) { item in
            Button {
                onSelectScope(.month, item.key)
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(item.agg.daysWithData)/\(item.agg.expectedDaysCount) days · Avg Sleep \(FRTheme.formatDuration(minutes: item.agg.averageSleepMinutes)) · Total \(item.agg.totalSteps) steps")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if item.isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

// MARK: - Weekly & Monthly Aggregate View (Card-by-Card Period Mirroring + Vertical Hypnogram Stripes)

private struct PeriodAggregateSectionView: View {
    @EnvironmentObject private var store: RingStore
    @ObservedObject private var layoutStore = CardLayoutStore.shared

    let section: DaySection
    let scope: TimeHorizonScope
    let aggregate: PeriodAggregateSummary
    @Binding var isEditingCards: Bool
    @Binding var selectedDayKey: String?
    let onJumpToDay: (String) -> Void

    @State private var selectedHourAvgBar: Int?

    private var selectedSummary: DailyMetricsSummary? {
        guard let k = selectedDayKey else { return nil }
        return aggregate.daySummaries.first(where: { $0.dayKey == k })
    }

    private func dayAxisLabel(_ dayKey: String) -> String {
        String(dayKey.suffix(2))
    }

    private var daySuffixSelectionBinding: Binding<String?> {
        Binding(
            get: { selectedDayKey.map { String($0.suffix(2)) } },
            set: { suffix in
                if let suffix {
                    selectedDayKey = aggregate.daySummaries.first(where: { $0.dayKey.hasSuffix(suffix) })?.dayKey
                }
            }
        )
    }

    private func chartDaySubtitle(defaultText: String? = nil, metric: (DailyMetricsSummary) -> String) -> String {
        if let sel = selectedSummary {
            return "\(FRTheme.formatDayTitle(sel.dayKey)) · \(metric(sel))"
        }
        return defaultText ?? "Nightly/daily averages across \(aggregate.daysWithData) synced days · Tap any day to inspect"
    }

    @ViewBuilder
    private var openSelectedDayRow: some View {
        if let sel = selectedSummary {
            HStack {
                Text(FRTheme.formatDayTitle(sel.dayKey))
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("Open Day") {
                    onJumpToDay(sel.dayKey)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(.top, 2)
        }
    }

    var body: some View {
        let cards = layoutStore.cards(for: section)
        VStack(spacing: 14) {
            if aggregate.daySummaries.isEmpty {
                FRCard {
                    Text("No synced ring data found inside \(aggregate.label).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                }
            } else {
                ForEach(cards) { cardId in
                    EditableCardContainer(
                        cardId: cardId,
                        section: section,
                        isEditing: isEditingCards,
                        layoutStore: layoutStore
                    ) {
                        periodCardView(for: cardId)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func periodCardView(for cardId: ExplorerCardID) -> some View {
        switch cardId {
        case .overviewBiomarkers:
            FRCard(
                title: "Averages & Period Summary · \(aggregate.label)",
                subtitle: "\(aggregate.daysWithData) of \(aggregate.expectedDaysCount) days synced",
                info: CardInfoCatalog.info(for: .overviewBiomarkers, profile: store.biometricsProfile)
            ) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    FRStatTile(title: "Avg Sleep", value: FRTheme.formatDuration(minutes: aggregate.averageSleepMinutes), tint: FRTheme.deepSleep, systemImage: "moon.stars.fill")
                    FRStatTile(title: "Avg Lowest HR", value: aggregate.averageRestingHrBpm.map { String(format: "%.0f", $0) } ?? "--", unit: "bpm", tint: FRTheme.heartRate, systemImage: "heart.fill")
                    FRStatTile(title: "Avg Sleep HRV", value: aggregate.averageHrvMs.map { String(format: "%.0f", $0) } ?? "--", unit: "ms", tint: FRTheme.hrv, systemImage: "waveform.path.ecg")
                    FRStatTile(title: "Avg Steps", value: "\(aggregate.averageSteps)", unit: "(\(aggregate.totalSteps) tot)", tint: FRTheme.steps, systemImage: "figure.walk")
                    FRStatTile(title: "Avg Skin Temp", value: aggregate.averageSkinTempCelsius.map { String(format: "%.2f", $0) } ?? "--", unit: "°C", tint: FRTheme.temperature, systemImage: "thermometer.medium")
                    FRStatTile(title: "Avg Active Burn", value: "\(Int(aggregate.averageActiveCaloriesKcal.rounded()))", unit: "kcal/d", tint: .orange, systemImage: "flame.fill")
                }
                openSelectedDayRow
            }

        case .overviewRecoveryHrv, .sleepOvernightHrvSwitchable, .sleepOvernightHrvSdnn:
            let hrvDays = aggregate.daySummaries.compactMap { s -> (summary: DailyMetricsSummary, value: Double)? in
                guard let v = s.averageHrvMs, v > 0 else { return nil }
                return (s, v)
            }
            let peakHrv = hrvDays.map(\.value).max()
            let minHrv = hrvDays.map(\.value).min()
            FRCard(
                title: cardId == .sleepOvernightHrvSdnn ? "Overnight HRV — SDNN" : "Sleep HRV (\(scope.rawValue) Trend)",
                subtitle: chartDaySubtitle(defaultText: "Night-by-night average across \(aggregate.sleepNightsCount) nights") { s in
                    s.averageHrvMs.map { String(format: "Sleep HRV %.0f ms", $0) } ?? "No HRV"
                },
                info: CardInfoCatalog.info(for: cardId, profile: store.biometricsProfile),
                trailing: {
                    Text("RMSSD Avg")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(FRTheme.hrv.opacity(0.16))
                        .foregroundStyle(FRTheme.hrv)
                        .clipShape(Capsule())
                }
            ) {
                HStack(spacing: 10) {
                    FRStatTile(title: "Avg / Night", value: aggregate.averageHrvMs.map { String(format: "%.0f", $0) } ?? "--", unit: "ms", tint: FRTheme.hrv, systemImage: "waveform.path.ecg")
                    FRStatTile(title: "Best Night", value: peakHrv.map { String(format: "%.0f", $0) } ?? "--", unit: "ms", tint: .green, systemImage: "arrow.up.right")
                    FRStatTile(title: "Lowest Night", value: minHrv.map { String(format: "%.0f", $0) } ?? "--", unit: "ms", tint: .orange, systemImage: "arrow.down.right")
                }
                if !hrvDays.isEmpty {
                    Chart(hrvDays, id: \.summary.dayKey) { item in
                        BarMark(
                            x: .value("Day", dayAxisLabel(item.summary.dayKey)),
                            y: .value("HRV (ms)", item.value)
                        )
                        .foregroundStyle(item.summary.dayKey == selectedDayKey ? Color.accentColor : FRTheme.hrv)
                        .cornerRadius(4)
                    }
                    .chartXSelection(value: daySuffixSelectionBinding)
                    .frame(height: 145)
                }
                openSelectedDayRow
            }

        case .overviewHypnogram, .sleepHypnogram:
            periodHypnogramStripesCard

        case .overviewMovementSummary, .activitySummary:
            FRCard(
                title: cardId == .activitySummary ? "Movement & Energy (\(scope.rawValue) Averages)" : "Movement & Energy Snapshot",
                subtitle: "\(aggregate.activeDaysCount) active days · \(aggregate.totalSteps) total steps",
                info: CardInfoCatalog.info(for: cardId, profile: store.biometricsProfile)
            ) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    FRStatTile(title: "Avg Steps/Day", value: "\(aggregate.averageSteps)", unit: "(\(aggregate.totalSteps) tot)", tint: FRTheme.steps, systemImage: "figure.walk")
                    FRStatTile(title: "Avg Active Burn", value: "\(Int(aggregate.averageActiveCaloriesKcal.rounded()))", unit: "kcal", tint: .orange, systemImage: "flame.fill")
                    FRStatTile(title: "Avg Total Burn", value: "\(Int(aggregate.averageTotalCaloriesKcal.rounded()))", unit: "kcal", tint: .yellow, systemImage: "bolt.fill")
                    FRStatTile(title: cardId == .activitySummary ? "Avg MET" : "Avg Non-Wear", value: cardId == .activitySummary ? (aggregate.averageMet.map { String(format: "%.2f", $0) } ?? "--") : FRTheme.formatDuration(minutes: aggregate.averageNonWearMinutes), tint: cardId == .activitySummary ? .mint : .secondary, systemImage: cardId == .activitySummary ? "speedometer" : "moon.zzz")
                }

                HStack(spacing: 8) {
                    zonePill("Sed", mins: aggregate.averageSedentaryMinutes, color: .gray)
                    zonePill("Low", mins: aggregate.averageLowActivityMinutes, color: .teal)
                    zonePill("Med", mins: aggregate.averageMediumActivityMinutes, color: FRTheme.steps)
                    zonePill("High", mins: aggregate.averageHighActivityMinutes, color: .orange)
                    zonePill("Off", mins: aggregate.averageNonWearMinutes, color: .secondary)
                }
                openSelectedDayRow
            }

        case .sleepArchitecture:
            let totalStageAvg = aggregate.averageDeepMinutes + aggregate.averageLightMinutes + aggregate.averageRemMinutes + aggregate.averageAwakeMinutes
            FRCard(
                title: "Sleep Architecture (Avg / Night)",
                subtitle: "Averaged over \(aggregate.sleepNightsCount) recorded nights in \(aggregate.label)",
                info: CardInfoCatalog.info(for: .sleepArchitecture, profile: store.biometricsProfile)
            ) {
                HStack(spacing: 10) {
                    FRStatTile(title: "Avg Sleep", value: FRTheme.formatDuration(minutes: aggregate.averageSleepMinutes), tint: FRTheme.deepSleep, systemImage: "bed.double.fill")
                    FRStatTile(title: "Avg Efficiency", value: aggregate.averageEfficiencyPercent.map { String(format: "%.0f%%", $0) } ?? "--", tint: .teal, systemImage: "checkmark.circle")
                    FRStatTile(title: "Avg Est. BDI", value: aggregate.averageBdi.map { String(format: "%.1f", $0) } ?? "--", unit: "/hr", tint: FRTheme.spo2, systemImage: "lungs.fill")
                }
                if totalStageAvg > 0 {
                    GeometryReader { geo in
                        HStack(spacing: 2) {
                            periodStageBar(minutes: aggregate.averageDeepMinutes, total: totalStageAvg, width: geo.size.width, color: FRTheme.deepSleep)
                            periodStageBar(minutes: aggregate.averageLightMinutes, total: totalStageAvg, width: geo.size.width, color: FRTheme.lightSleep)
                            periodStageBar(minutes: aggregate.averageRemMinutes, total: totalStageAvg, width: geo.size.width, color: FRTheme.remSleep)
                            periodStageBar(minutes: aggregate.averageAwakeMinutes, total: totalStageAvg, width: geo.size.width, color: FRTheme.awake)
                        }
                    }
                    .frame(height: 12)
                    .clipShape(Capsule())
                }
                HStack(spacing: 12) {
                    periodStageLegend("Deep", minutes: aggregate.averageDeepMinutes, color: FRTheme.deepSleep)
                    periodStageLegend("Core", minutes: aggregate.averageLightMinutes, color: FRTheme.lightSleep)
                    periodStageLegend("REM", minutes: aggregate.averageRemMinutes, color: FRTheme.remSleep)
                    periodStageLegend("Awake", minutes: aggregate.averageAwakeMinutes, color: FRTheme.awake)
                }
            }

        case .sleepOvernightHrCurve:
            let hrDays = aggregate.daySummaries.filter { $0.lowestSleepingHrBpm != nil || $0.averageSleepingHrBpm != nil }
            FRCard(
                title: "Overnight Heart Rate (\(scope.rawValue) Trend)",
                subtitle: chartDaySubtitle(defaultText: "Nightly lowest & average sleeping HR") { s in
                    let low = s.lowestSleepingHrBpm.map { String(format: "%.0f", $0) } ?? "--"
                    let avg = s.averageSleepingHrBpm.map { String(format: "%.0f", $0) } ?? "--"
                    return "Lowest \(low) bpm · Avg \(avg) bpm"
                },
                info: CardInfoCatalog.info(for: .sleepOvernightHrCurve, profile: store.biometricsProfile)
            ) {
                HStack(spacing: 10) {
                    FRStatTile(title: "Avg Night HR", value: aggregate.averageSleepingHrBpm.map { String(format: "%.0f", $0) } ?? "--", unit: "bpm", tint: FRTheme.heartRate, systemImage: "heart.fill")
                    FRStatTile(title: "Avg Lowest HR", value: aggregate.averageRestingHrBpm.map { String(format: "%.0f", $0) } ?? "--", unit: "bpm", tint: FRTheme.heartRate, systemImage: "arrow.down.heart.fill")
                }
                if !hrDays.isEmpty {
                    Chart(hrDays, id: \.dayKey) { item in
                        if let avg = item.averageSleepingHrBpm {
                            LineMark(
                                x: .value("Day", dayAxisLabel(item.dayKey)),
                                y: .value("BPM", avg),
                                series: .value("Series", "Avg Sleeping HR")
                            )
                            .foregroundStyle(.orange)
                        }
                        if let low = item.lowestSleepingHrBpm {
                            LineMark(
                                x: .value("Day", dayAxisLabel(item.dayKey)),
                                y: .value("BPM", low),
                                series: .value("Series", "Lowest HR")
                            )
                            .foregroundStyle(FRTheme.heartRate)
                        }
                    }
                    .chartXSelection(value: daySuffixSelectionBinding)
                    .frame(height: 145)
                }
                openSelectedDayRow
            }

        case .sleepTempBreathSpo2:
            let tempDays = aggregate.daySummaries.compactMap { s -> (summary: DailyMetricsSummary, temp: Double)? in
                guard let t = s.skinTempMedianCelsius else { return nil }
                return (s, t)
            }
            FRCard(
                title: "Sleep Temp, Breath Rate & SpO2",
                subtitle: chartDaySubtitle(defaultText: "Nightly averages across \(aggregate.sleepNightsCount) nights") { s in
                    s.skinTempMedianCelsius.map { String(format: "%.2f °C", $0) } ?? "No temp"
                },
                info: CardInfoCatalog.info(for: .sleepTempBreathSpo2, profile: store.biometricsProfile)
            ) {
                HStack(spacing: 10) {
                    FRStatTile(title: "Avg Temp", value: aggregate.averageSkinTempCelsius.map { String(format: "%.2f", $0) } ?? "--", unit: "°C", tint: FRTheme.temperature, systemImage: "thermometer.medium")
                    FRStatTile(title: "Avg Breath", value: aggregate.averageBreathRateRpm.map { String(format: "%.1f", $0) } ?? "--", unit: "rpm", tint: .teal, systemImage: "wind")
                    FRStatTile(title: "Avg SpO2", value: aggregate.averageSpo2Percent.map { String(format: "%.0f%%", $0) } ?? "--", tint: FRTheme.spo2, systemImage: "drop.fill")
                }
                if !tempDays.isEmpty {
                    Chart(tempDays, id: \.summary.dayKey) { item in
                        LineMark(
                            x: .value("Day", dayAxisLabel(item.summary.dayKey)),
                            y: .value("Temp °C", item.temp)
                        )
                        .foregroundStyle(FRTheme.temperature)
                        PointMark(
                            x: .value("Day", dayAxisLabel(item.summary.dayKey)),
                            y: .value("Temp °C", item.temp)
                        )
                        .foregroundStyle(item.summary.dayKey == selectedDayKey ? Color.accentColor : FRTheme.temperature)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartXSelection(value: daySuffixSelectionBinding)
                    .frame(height: 130)
                }
                openSelectedDayRow
            }

        case .sleepNaps:
            let allNaps = aggregate.daySummaries.flatMap(\.naps)
            FRCard(
                title: "Naps in \(aggregate.label)",
                subtitle: "\(aggregate.totalNapsCount) naps recorded · Avg \(FRTheme.formatDuration(minutes: aggregate.averageNapMinutes))",
                info: CardInfoCatalog.info(for: .sleepNaps, profile: store.biometricsProfile)
            ) {
                if allNaps.isEmpty {
                    Text("No daytime naps detected in this period.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 10)
                } else {
                    ForEach(allNaps.prefix(8)) { nap in
                        HStack {
                            Label(FRTheme.formatTwoDaySpan(startMs: nap.startMs, endMs: nap.endMs), systemImage: "powersleep")
                                .font(.caption)
                            Spacer()
                            Text(FRTheme.formatDuration(minutes: nap.durationMinutes))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(FRTheme.remSleep)
                        }
                        .padding(8)
                        .background(FRTheme.elevatedSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

        case .activityHourlyCadence:
            let hrs = aggregate.averageHourlySteps
            let sub: String = {
                if let h = selectedHourAvgBar, h >= 0, h < 24 {
                    return String(format: "%02d:00–%02d:59 · Avg %d steps", h, h, hrs[h])
                }
                return "Average steps per hour across \(aggregate.label)"
            }()
            FRCard(
                title: "Avg Hour-by-Hour Steps",
                subtitle: sub,
                info: CardInfoCatalog.info(for: .activityHourlyCadence, profile: store.biometricsProfile)
            ) {
                if hrs.allSatisfy({ $0 == 0 }) {
                    Text("No hourly step activity recorded in this period.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                } else {
                    Chart {
                        ForEach(0..<24, id: \.self) { h in
                            BarMark(x: .value("Hour", h), y: .value("Avg Steps", hrs[h]))
                                .foregroundStyle(selectedHourAvgBar == h ? Color.accentColor : FRTheme.steps)
                        }
                    }
                    .chartXSelection(value: $selectedHourAvgBar)
                    .frame(height: 150)
                }
            }

        case .activityStepsTimeline:
            FRCard(
                title: "Steps by Day",
                subtitle: chartDaySubtitle(defaultText: "Avg \(aggregate.averageSteps) steps/day · Total \(aggregate.totalSteps)") { "\($0.estimatedSteps) steps" },
                info: CardInfoCatalog.info(for: .activityStepsTimeline, profile: store.biometricsProfile)
            ) {
                Chart(aggregate.daySummaries, id: \.dayKey) { item in
                    BarMark(
                        x: .value("Day", dayAxisLabel(item.dayKey)),
                        y: .value("Steps", item.estimatedSteps)
                    )
                    .foregroundStyle(item.dayKey == selectedDayKey ? Color.accentColor : FRTheme.steps)
                    .cornerRadius(4)
                }
                .chartXSelection(value: daySuffixSelectionBinding)
                .frame(height: 155)
                openSelectedDayRow
            }

        case .activityMetIntensity:
            FRCard(
                title: "Daily Active Minutes (Med + High)",
                subtitle: chartDaySubtitle(defaultText: "Avg \(aggregate.averageMediumActivityMinutes + aggregate.averageHighActivityMinutes) active min/day") { s in
                    "\(s.mediumActivityMinutes + s.highActivityMinutes)m mod/high · Avg MET \(s.averageMet.map { String(format: "%.2f", $0) } ?? "--")"
                },
                info: CardInfoCatalog.info(for: .activityMetIntensity, profile: store.biometricsProfile)
            ) {
                Chart(aggregate.daySummaries, id: \.dayKey) { item in
                    BarMark(
                        x: .value("Day", dayAxisLabel(item.dayKey)),
                        y: .value("Minutes", item.mediumActivityMinutes + item.highActivityMinutes)
                    )
                    .foregroundStyle(item.dayKey == selectedDayKey ? Color.accentColor : .orange)
                    .cornerRadius(4)
                }
                .chartXSelection(value: daySuffixSelectionBinding)
                .frame(height: 145)
                openSelectedDayRow
            }

        case .vitalsDaytimeGrid:
            FRCard(
                title: "Daytime Vitals, Stress & Strain (Avg / Day)",
                subtitle: "\(aggregate.daysWithData) of \(aggregate.expectedDaysCount) days synced",
                info: CardInfoCatalog.info(for: .vitalsDaytimeGrid, profile: store.biometricsProfile)
            ) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    FRStatTile(title: "Avg Daytime HR", value: aggregate.averageDaytimeHrBpm.map { String(format: "%.0f", $0) } ?? "--", unit: "bpm", tint: FRTheme.heartRate, systemImage: "heart.circle.fill")
                    FRStatTile(title: "Avg Daytime HRV", value: aggregate.averageDaytimeHrvMs.map { String(format: "%.0f", $0) } ?? "--", unit: "ms", tint: FRTheme.hrv, systemImage: "waveform.path.ecg.rectangle")
                    FRStatTile(title: "Avg Stressed", value: aggregate.averageStressedMinutes.map { "\(Int($0.rounded()))" } ?? "--", unit: "min/d", tint: FRTheme.stress, systemImage: "flame")
                    FRStatTile(title: "Avg Restored", value: aggregate.averageRestoredMinutes.map { "\(Int($0.rounded()))" } ?? "--", unit: "min/d", tint: FRTheme.restored, systemImage: "leaf.fill")
                    FRStatTile(title: "Avg Temp Delta", value: aggregate.averageTempDeltaCelsius.map { String(format: "%+.2f", $0) } ?? "--", unit: "°C", tint: FRTheme.temperature, systemImage: "thermometer.variable")
                    FRStatTile(title: "Avg Strain", value: aggregate.averageStrainScore.map { String(format: "%.2f", $0) } ?? "--", tint: .purple, systemImage: "shield.lefthalf.filled")
                }
                if let pwv = aggregate.averageCvaPwv {
                    HStack {
                        Label("Avg Pulse Wave Velocity", systemImage: "waveform.path")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(String(format: "%.2f m/s", pwv))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                    .padding(10)
                    .background(FRTheme.elevatedSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

        case .vitalsDaytimeHrHrvChart:
            FRCard(
                title: "Resting HR & HRV Trend",
                subtitle: chartDaySubtitle { s in
                    let hr = s.lowestSleepingHrBpm.map { String(format: "%.0f bpm", $0) } ?? "--"
                    let hrv = s.averageHrvMs.map { String(format: "%.0f ms", $0) } ?? "--"
                    return "RHR \(hr) · HRV \(hrv)"
                },
                info: CardInfoCatalog.info(for: .vitalsDaytimeHrHrvChart, profile: store.biometricsProfile)
            ) {
                Chart(aggregate.daySummaries, id: \.dayKey) { item in
                    if let hr = item.lowestSleepingHrBpm {
                        LineMark(
                            x: .value("Day", dayAxisLabel(item.dayKey)),
                            y: .value("Val", hr),
                            series: .value("Metric", "Lowest HR")
                        )
                        .foregroundStyle(FRTheme.heartRate)
                    }
                    if let hrv = item.averageHrvMs {
                        LineMark(
                            x: .value("Day", dayAxisLabel(item.dayKey)),
                            y: .value("Val", hrv),
                            series: .value("Metric", "HRV (ms)")
                        )
                        .foregroundStyle(FRTheme.hrv)
                    }
                }
                .chartXSelection(value: daySuffixSelectionBinding)
                .frame(height: 155)
                openSelectedDayRow
            }

        case .vitalsPersonalBaselines:
            if let latestBaselines = aggregate.daySummaries.last(where: { $0.baselines != nil })?.baselines {
                FRCard(
                    title: "Personal Rolling Baselines",
                    subtitle: latestBaselines.isCalibrating
                        ? "Calibrating: \(latestBaselines.nightsSampled)/\(latestBaselines.targetCalibrationNights) nights sampled"
                        : "14-night rolling median (\(latestBaselines.nightsSampled) nights)",
                    info: CardInfoCatalog.info(for: .vitalsPersonalBaselines, profile: store.biometricsProfile)
                ) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        periodPill("RHR Baseline", value: latestBaselines.restingHrBaselineBpm.map { String(format: "%.0f bpm", $0) } ?? "--")
                        periodPill("Sleep HRV Avg", value: latestBaselines.hrvBaselineMs.map { String(format: "%.0f ms", $0) } ?? "--")
                        periodPill("Temp Baseline", value: latestBaselines.skinTempBaselineCelsius.map { String(format: "%.2f °C", $0) } ?? "--")
                        periodPill("Breath Avg", value: latestBaselines.breathRateBaselineRpm.map { String(format: "%.1f rpm", $0) } ?? "--")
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
                }
            }
        }
    }

    private var periodHypnogramStripesCard: some View {
        FRCard(
            title: "Day-by-Day Hypnograms",
            subtitle: chartDaySubtitle(defaultText: "Avg Sleep \(FRTheme.formatDuration(minutes: aggregate.averageSleepMinutes)) · Tap any vertical stripe") { s in
                "Sleep \(FRTheme.formatDuration(minutes: s.totalSleepMinutes)) (D \(s.deepMinutes)m / R \(s.remMinutes)m / W \(s.awakeMinutes)m)"
            },
            info: CardInfoCatalog.info(for: .sleepHypnogram, profile: store.biometricsProfile)
        ) {
            VerticalHypnogramStripesView(
                startDayKey: aggregate.startDayKey,
                endDayKey: aggregate.endDayKey,
                daySummaries: aggregate.daySummaries,
                selectedDayKey: $selectedDayKey,
                height: 195
            )
            openSelectedDayRow
        }
    }

    private func zonePill(_ title: String, mins: Int, color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(mins)m")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(color)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(FRTheme.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func periodPill(_ title: String, value: String) -> some View {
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

    @ViewBuilder
    private func periodStageBar(minutes: Int, total: Int, width: CGFloat, color: Color) -> some View {
        let frac = CGFloat(minutes) / CGFloat(max(1, total))
        if minutes > 0 {
            Rectangle()
                .fill(color)
                .frame(width: max(3, width * frac))
        }
    }

    private func periodStageLegend(_ title: String, minutes: Int, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text("\(title) \(FRTheme.formatDuration(minutes: minutes))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Add Hidden Cards Sheet

private struct AddHiddenCardsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let section: DaySection
    @ObservedObject var layoutStore: CardLayoutStore

    var body: some View {
        let hidden = layoutStore.hiddenCards(for: section)
        NavigationStack {
            List {
                if hidden.isEmpty {
                    Text("All cards for \(section.rawValue) are currently visible.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(hidden) { card in
                        Button {
                            withAnimation { layoutStore.add(card, to: section) }
                            if layoutStore.hiddenCards(for: section).isEmpty {
                                dismiss()
                            }
                        } label: {
                            Label(card.displayName, systemImage: "plus.circle.fill")
                        }
                    }
                }
            }
            .navigationTitle("Add Card to \(section.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
