#if DEBUG
import SwiftUI
import Charts
import FreeRingProtocol
import FreeRingCore

struct CompareView: View {
    @EnvironmentObject private var store: RingStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var hk = HealthKitReadService()
    @State private var watchOnly = true
    @State private var scrubbedDate: Date?
    @State private var selectedStepHour: Int = Calendar.current.component(.hour, from: Date())
    @State private var selectedOverlayHrDate: Date?
    @State private var showAlgorithmDetails = false
    @State private var shareFile: ExportedFileItem?
    @State private var isExportingShare = false
    var showsDismissButton: Bool = false

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private var ringSummary: DailyMetricsSummary? {
        store.selectedDaySummary
    }

    private var algorithmEval: PlainAlgorithmDayEvaluation? {
        store.selectedDayComparison?.algorithm
    }

    private var openScienceEval: OpenScienceDayEvaluation? {
        store.selectedDayComparison?.openScience
    }

    private var ringIntervals: [SleepStageInterval] {
        guard let summary = ringSummary else { return [] }
        return HealthMetricsEngine.buildSleepIntervals(
            from: summary.sleepEpochs,
            bedtimeEndMs: summary.bedtimeEndMs
        )
    }

    private var algorithmIntervals: [SleepStageInterval] {
        if let algo = algorithmEval {
            return HealthMetricsEngine.buildSleepIntervals(
                from: algo.sleepEpochs,
                bedtimeEndMs: algo.bedtimeEndMs
            )
        }
        return ringIntervals
    }

    private var openScienceIntervals: [SleepStageInterval] {
        guard let open = openScienceEval else { return [] }
        return HealthMetricsEngine.buildSleepIntervals(
            from: open.sleepEpochs,
            bedtimeEndMs: open.bedtimeEndMs
        )
    }

    private var watchIntervals: [SleepStageInterval] {
        hk.metrics?.sleepIntervals ?? []
    }

    private var algorithmWatchAgreement: HypnogramAgreementResult? {
        HealthMetricsEngine.computeHypnogramAgreement(
            ringIntervals: algorithmIntervals,
            externalIntervals: watchIntervals
        )
    }

    private var openScienceWatchAgreement: HypnogramAgreementResult? {
        HealthMetricsEngine.computeHypnogramAgreement(
            ringIntervals: openScienceIntervals,
            externalIntervals: watchIntervals
        )
    }

    private var algorithmVsOpenScienceAgreement: HypnogramAgreementResult? {
        HealthMetricsEngine.computeHypnogramAgreement(
            ringIntervals: algorithmIntervals,
            externalIntervals: openScienceIntervals
        )
    }

    private var alignedSleepWindow: ClosedRange<Date>? {
        let rStart = ringIntervals.map(\.startDate).min()
            ?? ringSummary?.bedtimeStartMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
        let rEnd = ringIntervals.map(\.endDate).max()
            ?? ringSummary?.bedtimeEndMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
        let aStart = algorithmIntervals.map(\.startDate).min()
            ?? algorithmEval?.bedtimeStartMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
        let aEnd = algorithmIntervals.map(\.endDate).max()
            ?? algorithmEval?.bedtimeEndMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
        let osStart = openScienceIntervals.map(\.startDate).min()
            ?? openScienceEval?.bedtimeStartMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
        let osEnd = openScienceIntervals.map(\.endDate).max()
            ?? openScienceEval?.bedtimeEndMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
        let wStart = watchIntervals.map(\.startDate).min() ?? hk.metrics?.sleepStartDate
        let wEnd = watchIntervals.map(\.endDate).max() ?? hk.metrics?.sleepEndDate

        let candidates: [(Date?, Date?)] = [(wStart, wEnd), (rStart, rEnd), (aStart, aEnd), (osStart, osEnd)]
        guard let firstValid = candidates.first(where: { s, e in
            guard let s, let e else { return false }
            return e > s
        }), var s = firstValid.0, var e = firstValid.1 else {
            return nil
        }

        for (candS, candE) in candidates {
            if let cs = candS, let ce = candE, ce > cs {
                let minS = min(s, cs)
                let maxE = max(e, ce)
                if maxE.timeIntervalSince(minS) <= 16 * 3600 {
                    s = minS
                    e = maxE
                }
            }
        }
        return e > s ? (s...e) : nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    headerControlCard
                    sleepAlignmentCard
                    stepsComparisonCard
                    comparisonTableCard
                    heartRateOverlayCard
                    algorithmBreakdownCard
                }
                .padding(16)
            }
            .background(FRTheme.groupedBackground)
            .navigationTitle("Health Compare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await refreshEverythingForSelectedDay() }
                    } label: {
                        if store.isRefreshingDay || hk.isLoading {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(store.isRefreshingDay || hk.isLoading)
                    .accessibilityLabel("Recalculate & Refresh Day")

                    Menu {
                        Button {
                            Task { await shareAllDaysArchive() }
                        } label: {
                            Label("Share All Days (.zip)", systemImage: "archivebox.fill")
                        }
                        .disabled(store.availableDays.isEmpty && store.selectedDaySummary == nil)

                        if let summary = store.selectedDaySummary {
                            Button {
                                shareCurrentDay(summary: summary, asCSV: false)
                            } label: {
                                Label("Share \(store.selectedDayKey) JSON", systemImage: "doc.text")
                            }
                            Button {
                                shareCurrentDay(summary: summary, asCSV: true)
                            } label: {
                                Label("Share \(store.selectedDayKey) CSV", systemImage: "tablecells")
                            }
                        }
                    } label: {
                        if isExportingShare {
                            ProgressView()
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
            .sheet(item: $shareFile) { item in
                ShareSheet(items: [item.url])
            }
            .refreshable {
                await refreshEverythingForSelectedDay()
            }
            .task(id: store.selectedDayKey) {
                if store.selectedDayComparison == nil && (!store.selectedDayRows.isEmpty || !store.selectedDaySleepRows.isEmpty) {
                    await store.loadDay(store.selectedDayKey)
                }
                if !hk.authorizationRequested {
                    await hk.requestReadOnlyAuthorization()
                }
                await hk.fetchDay(dayKey: store.selectedDayKey, watchOnly: watchOnly)
            }
        }
    }

    // MARK: - Day & Source Controls

    private var headerControlCard: some View {
        FRCard(title: "Apple Health Comparison", subtitle: "Read-Only · Calculated & Stored Per Day") {
            HStack(spacing: 12) {
                Button {
                    stepDay(delta: -1)
                } label: {
                    Image(systemName: "chevron.left.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                }

                Spacer()

                VStack(spacing: 2) {
                    Text(FRTheme.formatDayTitle(store.selectedDayKey))
                        .font(.subheadline.weight(.bold))
                    Text("Oura Day Key \(store.selectedDayKey)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if let comp = store.selectedDayComparison {
                        let storedAt = Date(timeIntervalSince1970: Double(comp.computedAtMs) / 1000.0)
                        Text("Stored · Updated \(Self.clockFormatter.string(from: storedAt))")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button {
                    stepDay(delta: 1)
                } label: {
                    Image(systemName: "chevron.right.circle.fill")
                        .font(.title2)
                        .foregroundStyle(canStepForward ? Color.accentColor : Color.secondary.opacity(0.35))
                }
                .disabled(!canStepForward)
            }

            Divider()

            Toggle("Apple Watch Sources Only", isOn: $watchOnly)
                .onChange(of: watchOnly) { _, newVal in
                    Task { await hk.fetchDay(dayKey: store.selectedDayKey, watchOnly: newVal) }
                }

            HStack(spacing: 10) {
                Button {
                    Task { await refreshEverythingForSelectedDay() }
                } label: {
                    Label(
                        store.isRefreshingDay ? "Recalculating…" : "Refresh Day",
                        systemImage: "arrow.clockwise"
                    )
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isRefreshingDay || hk.isLoading)

                if !hk.authorizationRequested {
                    Button("Authorize HealthKit") {
                        Task {
                            await hk.requestReadOnlyAuthorization()
                            await hk.fetchDay(dayKey: store.selectedDayKey, watchOnly: watchOnly)
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }

            if store.isRefreshingDay {
                ProgressView("Recalculating Algorithm & Open-Science…")
                    .font(.caption)
            } else if hk.isLoading {
                ProgressView("Querying HealthKit…")
                    .font(.caption)
            }
            if let err = hk.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var canStepForward: Bool {
        let todayKey = RingTimeResolver.ouraDayKey(for: Date())
        if store.selectedDayKey < todayKey { return true }
        return store.availableDays.contains(where: { $0 > store.selectedDayKey })
    }

    private func stepDay(delta: Int) {
        scrubbedDate = nil
        let sortedDays = store.availableDays.sorted()
        if delta < 0, let prevStored = sortedDays.last(where: { $0 < store.selectedDayKey }),
           let curDate = Self.dayKeyFormatter.date(from: store.selectedDayKey),
           let calPrev = Calendar.current.date(byAdding: .day, value: -1, to: curDate),
           Self.dayKeyFormatter.string(from: calPrev) <= prevStored {
            Task { await store.loadDay(prevStored) }
            return
        }
        if delta > 0, let nextStored = sortedDays.first(where: { $0 > store.selectedDayKey }),
           let curDate = Self.dayKeyFormatter.date(from: store.selectedDayKey),
           let calNext = Calendar.current.date(byAdding: .day, value: 1, to: curDate),
           Self.dayKeyFormatter.string(from: calNext) >= nextStored {
            Task { await store.loadDay(nextStored) }
            return
        }
        let base = Self.dayKeyFormatter.date(from: store.selectedDayKey) ?? Date()
        if let moved = Calendar.current.date(byAdding: .day, value: delta, to: base) {
            let nextKey = Self.dayKeyFormatter.string(from: moved)
            Task { await store.loadDay(nextKey) }
        }
    }

    private func fetchHealthForSelectedDay() async {
        if !hk.authorizationRequested {
            await hk.requestReadOnlyAuthorization()
        }
        await hk.fetchDay(dayKey: store.selectedDayKey, watchOnly: watchOnly)
    }

    @MainActor
    private func refreshEverythingForSelectedDay() async {
        await store.refreshDay(store.selectedDayKey)
        await fetchHealthForSelectedDay()
    }

    @MainActor
    private func shareAllDaysArchive() async {
        isExportingShare = true
        defer { isExportingShare = false }
        do {
            let url = try await store.exportFullArchiveZIP()
            shareFile = ExportedFileItem(url: url)
        } catch {
            store.lastErrorMessage = error.localizedDescription
        }
    }

    private func shareCurrentDay(summary: DailyMetricsSummary, asCSV: Bool) {
        do {
            let url = try store.exportDayFile(
                dayKey: store.selectedDayKey,
                summary: summary,
                rows: store.selectedDayRows,
                asCSV: asCSV
            )
            shareFile = ExportedFileItem(url: url)
        } catch {
            store.lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Sleep Detection & Hypnogram Alignment Card

    private var sleepAlignmentCard: some View {
        let algoWatch = algorithmWatchAgreement
        let openWatch = openScienceWatchAgreement
        let algoOpen = algorithmVsOpenScienceAgreement
        let window = alignedSleepWindow
        let ring = ringSummary
        let algo = algorithmEval
        let open = openScienceEval
        let aw = hk.metrics

        return FRCard(
            title: "Sleep Detection Alignment",
            subtitle: "Synchronized timeline · \(scoringEngineLabel)"
        ) {
            agreementBadge(algoWatch ?? openWatch)
        } content: {
            stageLegendStrip

            if let date = scrubbedDate {
                synchronizedScrubInspector(at: date)
            }

            if let w = window {
                hypnogramTrack(
                    title: "APPLE WATCH HYPNOGRAM",
                    icon: "applewatch",
                    tint: .blue,
                    totalSleepMinutes: aw.map(\.totalSleepMinutes),
                    agreement: nil,
                    emptyMessage: "No Apple Watch sleep samples found in Apple Health for this night window.",
                    intervals: watchIntervals,
                    window: w
                )

                Divider()

                hypnogramTrack(
                    title: "FREERING ALGORITHM HYPNOGRAM",
                    icon: "function",
                    tint: .orange,
                    totalSleepMinutes: algo.map(\.totalSleepMinutes) ?? ring.map(\.totalSleepMinutes),
                    agreement: algoWatch,
                    emptyMessage: "No physiological telemetry available for Algorithm sleep staging.",
                    intervals: algorithmIntervals,
                    window: w
                )

                Divider()

                hypnogramTrack(
                    title: "OPEN-SCIENCE HYPNOGRAM",
                    icon: "waveform.path.ecg",
                    tint: .green,
                    totalSleepMinutes: open.map(\.totalSleepMinutes),
                    agreement: openWatch,
                    emptyMessage: "No physiological IBI/motion telemetry for Open-Science sleep staging.",
                    intervals: openScienceIntervals,
                    window: w
                )

                Divider()

                sleepMetricsComparisonTable(
                    ring: ring,
                    algo: algo,
                    open: open,
                    aw: aw,
                    algoWatch: algoWatch,
                    openWatch: openWatch,
                    algoOpen: algoOpen
                )
            } else {
                Text("No sleep session detected for this day yet. Sync your ring or authorize HealthKit access.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
        }
    }

    @ViewBuilder
    private func hypnogramTrack(
        title: String,
        icon: String,
        tint: Color,
        totalSleepMinutes: Int?,
        agreement: HypnogramAgreementResult?,
        emptyMessage: String,
        intervals: [SleepStageInterval],
        window: ClosedRange<Date>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                if let agreement {
                    Text("· \(Int(agreement.agreementPercent.rounded()))% vs Watch")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(agreement.agreementPercent >= 70 ? .green : .orange)
                }
                Spacer()
                if let mins = totalSleepMinutes, mins > 0 {
                    Text("Asleep \(FRTheme.formatDuration(minutes: mins))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(tint)
                }
            }

            if !intervals.isEmpty {
                SleepHypnogramChartView(
                    intervals: intervals,
                    windowStart: window.lowerBound,
                    windowEnd: window.upperBound,
                    height: 128,
                    scrubbedDate: $scrubbedDate
                )
            } else {
                Text(emptyMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
        }
    }

    private var scoringEngineLabel: String {
        "Pure-Swift Algorithm & Open-Science"
    }

    @ViewBuilder
    private func agreementBadge(_ agreement: HypnogramAgreementResult?) -> some View {
        if let agreement {
            let pct = Int(agreement.agreementPercent.rounded())
            let color: Color = pct >= 70 ? .green : (pct >= 50 ? .orange : .secondary)
            Label("\(pct)% MATCH", systemImage: "checkmark.seal.fill")
                .font(.caption2.weight(.bold).monospacedDigit())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(color.opacity(0.16))
                .foregroundStyle(color)
                .clipShape(Capsule())
        } else {
            Text("ALIGNMENT")
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.14))
                .foregroundStyle(Color.accentColor)
                .clipShape(Capsule())
        }
    }

    private var stageLegendStrip: some View {
        HStack(spacing: 12) {
            ForEach([SleepStageCategory.awake, .rem, .light, .deep], id: \.self) { stage in
                HStack(spacing: 4) {
                    Circle()
                        .fill(FRTheme.color(for: stage))
                        .frame(width: 7, height: 7)
                    Text(stage == .light ? "Core / Light" : stage.displayName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private func synchronizedScrubInspector(at date: Date) -> some View {
        let watchStage = Self.stage(at: date, in: watchIntervals)
        let algoStage = Self.stage(at: date, in: algorithmIntervals)
        let openStage = Self.stage(at: date, in: openScienceIntervals)
        let stagesMatch = (watchStage != nil && (watchStage == algoStage || watchStage == openStage))

        return HStack(spacing: 6) {
            Text(Self.clockFormatter.string(from: date))
                .font(.caption.weight(.bold).monospaced())
            Spacer()
            scrubStageBadge(stage: watchStage, lightName: "Core", icon: "applewatch")
            if !algorithmIntervals.isEmpty {
                scrubStageBadge(stage: algoStage, lightName: "Light", icon: "function")
            }
            if !openScienceIntervals.isEmpty {
                scrubStageBadge(stage: openStage, lightName: "Light", icon: "waveform.path.ecg")
            }
            if stagesMatch {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(FRTheme.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func scrubStageBadge(stage: SleepStageCategory?, lightName: String, icon: String) -> some View {
        Group {
            if let s = stage {
                Label(s == .light ? lightName : s.displayName, systemImage: icon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(FRTheme.color(for: s))
            } else {
                Label("--", systemImage: icon)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func sleepMetricsComparisonTable(
        ring: DailyMetricsSummary?,
        algo: PlainAlgorithmDayEvaluation?,
        open: OpenScienceDayEvaluation?,
        aw: HealthCompareDayMetrics?,
        algoWatch: HypnogramAgreementResult?,
        openWatch: HypnogramAgreementResult?,
        algoOpen: HypnogramAgreementResult?
    ) -> some View {
        VStack(spacing: 8) {
            let algoTotal = algo.flatMap { $0.totalSleepMinutes > 0 ? $0.totalSleepMinutes : nil }
                ?? ring.flatMap { $0.totalSleepMinutes > 0 ? $0.totalSleepMinutes : nil }
            let openTotal = open.flatMap { $0.totalSleepMinutes > 0 ? $0.totalSleepMinutes : nil }
            let awTotal = aw.flatMap { $0.totalSleepMinutes > 0 ? $0.totalSleepMinutes : nil }

            sleepMetricRow(
                title: "Total Sleep",
                algoVal: algoTotal.map { FRTheme.formatDuration(minutes: $0) } ?? "--",
                openVal: openTotal.map { FRTheme.formatDuration(minutes: $0) } ?? "--",
                watchVal: awTotal.map { FRTheme.formatDuration(minutes: $0) } ?? "--"
            )

            let algoInBed = algo.flatMap { $0.totalSleepMinutes + $0.awakeMinutes > 0 ? $0.totalSleepMinutes + $0.awakeMinutes : nil }
                ?? ring.flatMap { r -> Int? in
                    if let bs = r.bedtimeStartMs, let be = r.bedtimeEndMs, be > bs {
                        return Int((Double(be - bs) / 60_000.0).rounded())
                    }
                    let summed = r.totalSleepMinutes + r.awakeMinutes
                    return summed > 0 ? summed : nil
                }
            let openInBed = open.flatMap { $0.totalSleepMinutes + $0.awakeMinutes > 0 ? $0.totalSleepMinutes + $0.awakeMinutes : nil }
            let awInBed = aw.flatMap { $0.timeInBedMinutes > 0 ? $0.timeInBedMinutes : nil }

            sleepMetricRow(
                title: "Time in Bed",
                algoVal: algoInBed.map { FRTheme.formatDuration(minutes: $0) } ?? "--",
                openVal: openInBed.map { FRTheme.formatDuration(minutes: $0) } ?? "--",
                watchVal: awInBed.map { FRTheme.formatDuration(minutes: $0) } ?? "--"
            )

            sleepMetricRow(
                title: "Deep Sleep",
                algoVal: (algo.map(\.deepMinutes) ?? ring.map(\.deepMinutes)).map { FRTheme.formatDuration(minutes: $0) } ?? "--",
                openVal: open.map { FRTheme.formatDuration(minutes: $0.deepMinutes) } ?? "--",
                watchVal: aw.map { FRTheme.formatDuration(minutes: $0.deepMinutes) } ?? "--"
            )

            sleepMetricRow(
                title: "Core / Light",
                algoVal: (algo.map(\.lightMinutes) ?? ring.map(\.lightMinutes)).map { FRTheme.formatDuration(minutes: $0) } ?? "--",
                openVal: open.map { FRTheme.formatDuration(minutes: $0.lightMinutes) } ?? "--",
                watchVal: aw.map { FRTheme.formatDuration(minutes: $0.coreLightMinutes) } ?? "--"
            )

            sleepMetricRow(
                title: "REM Sleep",
                algoVal: (algo.map(\.remMinutes) ?? ring.map(\.remMinutes)).map { FRTheme.formatDuration(minutes: $0) } ?? "--",
                openVal: open.map { FRTheme.formatDuration(minutes: $0.remMinutes) } ?? "--",
                watchVal: aw.map { FRTheme.formatDuration(minutes: $0.remMinutes) } ?? "--"
            )

            sleepMetricRow(
                title: "Awake Time",
                algoVal: (algo.map(\.awakeMinutes) ?? ring.map(\.awakeMinutes)).map { FRTheme.formatDuration(minutes: $0) } ?? "--",
                openVal: open.map { FRTheme.formatDuration(minutes: $0.awakeMinutes) } ?? "--",
                watchVal: aw.map { FRTheme.formatDuration(minutes: $0.awakeMinutes) } ?? "--"
            )

            let algoEff: Int? = {
                guard let at = algoTotal, let aib = algoInBed, aib > 0 else { return nil }
                return Int(((Double(at) / Double(aib)) * 100.0).rounded())
            }()
            let openEff: Int? = {
                guard let ot = openTotal, let oib = openInBed, oib > 0 else { return nil }
                return Int(((Double(ot) / Double(oib)) * 100.0).rounded())
            }()
            let awEff: Int? = {
                guard let at = awTotal, let aib = awInBed, aib > 0 else { return nil }
                return Int(((Double(at) / Double(aib)) * 100.0).rounded())
            }()
            sleepMetricRow(
                title: "Sleep Efficiency",
                algoVal: algoEff.map { "\($0)%" } ?? "--",
                openVal: openEff.map { "\($0)%" } ?? "--",
                watchVal: awEff.map { "\($0)%" } ?? "--"
            )

            Divider()

            if let algoWatch {
                agreementDetailRow(label: "Algorithm vs Watch (\(algoWatch.comparedMinutes)m)", agreement: algoWatch)
            }
            if let openWatch {
                agreementDetailRow(label: "Open-Science vs Watch (\(openWatch.comparedMinutes)m)", agreement: openWatch)
            }
            if let algoOpen {
                agreementDetailRow(label: "Algorithm vs Open-Science (\(algoOpen.comparedMinutes)m)", agreement: algoOpen)
            }
        }
    }

    private func agreementDetailRow(label: String, agreement: HypnogramAgreementResult) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(Int(agreement.agreementPercent.rounded()))% · Sleep/Wake \(Int(agreement.sleepWakeAgreementPercent.rounded()))%")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .padding(.top, 2)
    }

    private func sleepMetricRow(
        title: String,
        algoVal: String,
        openVal: String,
        watchVal: String
    ) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
            HStack(spacing: 12) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(algoVal)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.orange)
                    Text("Algo")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .trailing, spacing: 1) {
                    Text(openVal)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.green)
                    Text("Open")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .trailing, spacing: 1) {
                    Text(watchVal)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.blue)
                    Text("Watch")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private static func stage(at date: Date, in intervals: [SleepStageInterval]) -> SleepStageCategory? {
        intervals.first { $0.startDate <= date && $0.endDate >= date }?.stage
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    // MARK: - Hour-by-Hour Steps Comparison

    private struct HourlyStepPoint: Identifiable {
        let id: String
        let hour: Int
        let source: String
        let steps: Int
    }

    private var stepsComparisonCard: some View {
        let algoHourly: [Int] = algorithmEval.map {
            HealthMetricsEngine.hourlyStepTotals(from: $0.stepBuckets, dayKey: store.selectedDayKey)
        } ?? (ringSummary.map {
            HealthMetricsEngine.hourlyStepTotals(from: $0.stepBuckets, dayKey: store.selectedDayKey)
        } ?? [Int](repeating: 0, count: 24))
        let openHourly: [Int] = openScienceEval.map {
            HealthMetricsEngine.hourlyStepTotals(from: $0.stepBuckets, dayKey: store.selectedDayKey)
        } ?? [Int](repeating: 0, count: 24)
        let algoDisplayTotal = algorithmEval?.estimatedSteps ?? ringSummary?.estimatedSteps ?? 0
        let openDisplayTotal = openScienceEval?.estimatedSteps

        let hkHourly: [Int] = {
            if let list = hk.metrics?.hourlySteps, list.count == 24 {
                return list.map(\.steps)
            }
            return [Int](repeating: 0, count: 24)
        }()
        let watchLabel = watchOnly ? "Apple Watch" : "Apple Health"

        var chartPoints: [HourlyStepPoint] = []
        chartPoints.reserveCapacity(72)
        for h in 0..<24 {
            chartPoints.append(HourlyStepPoint(id: "a_\(h)", hour: h, source: "Algorithm", steps: algoHourly[h]))
            chartPoints.append(HourlyStepPoint(id: "o_\(h)", hour: h, source: "Open-Science", steps: openHourly[h]))
            chartPoints.append(HourlyStepPoint(id: "h_\(h)", hour: h, source: watchLabel, steps: hkHourly[h]))
        }
        let maxHourSteps = max(100, (algoHourly + openHourly + hkHourly).max() ?? 100)

        let selHour = max(0, min(23, selectedStepHour))
        let selAlgo = algoHourly[selHour]
        let selOpen = openHourly[selHour]
        let selHk = hkHourly[selHour]

        return FRCard(
            title: "Hour-by-Hour Steps vs \(watchLabel)",
            subtitle: {
                if let aw = hk.metrics, aw.watchSteps > 0 || aw.phoneSteps > 0 {
                    return "Watch: \(aw.watchSteps) · iPhone: \(aw.phoneSteps)"
                }
                return "Calendar day 00:00–24:00"
            }()
        ) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Algorithm", systemImage: "function")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                    Text("\(algoDisplayTotal)")
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                Spacer()
                if let openDisplayTotal {
                    VStack(spacing: 2) {
                        Label("Open-Science", systemImage: "waveform.path.ecg")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                        Text("\(openDisplayTotal)")
                            .font(.title3.weight(.bold).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    Spacer()
                }
                VStack(alignment: .trailing, spacing: 2) {
                    Label(watchLabel, systemImage: "applewatch")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.blue)
                    Text(hk.metrics.map { "\($0.steps)" } ?? "--")
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
            }

            if algoHourly.allSatisfy({ $0 == 0 }) && openHourly.allSatisfy({ $0 == 0 }) && hkHourly.allSatisfy({ $0 == 0 }) {
                Text("No hourly step buckets yet for this day.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 18)
            } else {
                Chart {
                    RuleMark(x: .value("Selected", selHour))
                        .foregroundStyle(Color.accentColor.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    ForEach(chartPoints) { pt in
                        BarMark(
                            x: .value("Hour", pt.hour),
                            y: .value("Steps", pt.steps)
                        )
                        .foregroundStyle(by: .value("Source", pt.source))
                        .position(by: .value("Source", pt.source))
                        .cornerRadius(2)
                    }
                }
                .chartForegroundStyleScale([
                    "Algorithm": Color.orange,
                    "Open-Science": Color.green,
                    watchLabel: Color.blue
                ])
                .chartXScale(domain: -0.5...23.5)
                .chartXAxis {
                    AxisMarks(values: [0, 4, 8, 12, 16, 20, 23]) { val in
                        AxisGridLine()
                        AxisValueLabel {
                            if let h = val.as(Int.self) {
                                Text(String(format: "%02d", h))
                                    .font(.caption2.monospacedDigit())
                            }
                        }
                    }
                }
                .chartLegend(position: .top, alignment: .leading)
                .chartXSelection(value: Binding(
                    get: { Optional(selectedStepHour) },
                    set: { if let h = $0 { selectedStepHour = max(0, min(23, h)) } }
                ))
                .frame(height: 175)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(String(format: "%02d:00 – %02d:59", selHour, selHour))
                            .font(.caption.weight(.semibold).monospacedDigit())
                        Spacer()
                        Text("Algo: \(selAlgo)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.orange)
                        Text("Open: \(selOpen)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.green)
                        Text("\(watchOnly ? "Watch" : "Health"): \(selHk)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.blue)
                        if hk.metrics != nil {
                            let d = selAlgo - selHk
                            Text("(\(d >= 0 ? "+\(d)" : "\(d)"))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

                    Slider(
                        value: Binding(
                            get: { Double(selectedStepHour) },
                            set: { selectedStepHour = max(0, min(23, Int($0.rounded()))) }
                        ),
                        in: 0...23,
                        step: 1
                    )
                    .tint(.accentColor)

                    HStack(spacing: 2) {
                        ForEach(0..<24, id: \.self) { h in
                            let aRatio = CGFloat(algoHourly[h]) / CGFloat(maxHourSteps)
                            let oRatio = CGFloat(openHourly[h]) / CGFloat(maxHourSteps)
                            let hRatio = CGFloat(hkHourly[h]) / CGFloat(maxHourSteps)
                            Button {
                                selectedStepHour = h
                            } label: {
                                VStack(spacing: 1) {
                                    ZStack(alignment: .bottom) {
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(Color.secondary.opacity(0.12))
                                            .frame(height: 18)
                                        HStack(spacing: 0.5) {
                                            Rectangle()
                                                .fill(Color.orange.opacity(h == selHour ? 1.0 : 0.75))
                                                .frame(height: max(aRatio > 0 ? 2 : 0, 18 * aRatio))
                                            Rectangle()
                                                .fill(Color.green.opacity(h == selHour ? 1.0 : 0.75))
                                                .frame(height: max(oRatio > 0 ? 2 : 0, 18 * oRatio))
                                            Rectangle()
                                                .fill(Color.blue.opacity(h == selHour ? 1.0 : 0.75))
                                                .frame(height: max(hRatio > 0 ? 2 : 0, 18 * hRatio))
                                        }
                                    }
                                    Text(h % 4 == 0 ? "\(h)" : "")
                                        .font(.system(size: 8, design: .monospaced))
                                        .foregroundStyle(h == selHour ? .primary : .secondary)
                                }
                                .padding(.vertical, 2)
                                .background(
                                    h == selHour
                                        ? Color.accentColor.opacity(0.18)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 3)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Vitals & Activity Metrics Comparison

    private var comparisonTableCard: some View {
        let ring = ringSummary
        let aw = hk.metrics
        let algo = algorithmEval
        let open = openScienceEval
        return FRCard(
            title: "Vitals & Activity vs Apple Health",
            subtitle: aw?.sourcesSeen.isEmpty == false ? "Sources: \(aw!.sourcesSeen.joined(separator: ", "))" : nil
        ) {
            compareRow(
                metric: "Sleeping / Lowest HR",
                ringVal: ring?.lowestSleepingHrBpm.map { String(format: "%.0f bpm", $0) } ?? "--",
                hkVal: aw?.minHrBpm.map { String(format: "%.0f bpm", $0) } ?? "--"
            )
            compareRow(
                metric: "HRV (Ring RMSSD vs HK SDNN)",
                ringVal: ring?.averageHrvMs.map { String(format: "%.0f ms", $0) } ?? "--",
                hkVal: aw?.avgHrvSdnnMs.map { String(format: "%.0f ms", $0) } ?? "--"
            )
            compareRow(
                metric: "Steps",
                ringVal: ring.map { "\($0.estimatedSteps)" } ?? "--",
                hkVal: aw.map { "\($0.steps)" } ?? "--",
                algoVal: algo.map { "\($0.estimatedSteps)" },
                openVal: open.map { "\($0.estimatedSteps)" }
            )
            compareRow(
                metric: "Active Energy",
                ringVal: ring.map { "\(Int($0.activeCaloriesKcal.rounded())) kcal" } ?? "--",
                hkVal: aw.map { "\(Int($0.activeCaloriesKcal.rounded())) kcal" } ?? "--",
                algoVal: algo.map { "\(Int($0.activeCaloriesKcal.rounded())) kcal" },
                openVal: open.map { "\(Int($0.activeCaloriesKcal.rounded())) kcal" }
            )
            compareRow(
                metric: "SpO2",
                ringVal: ring?.averageSpo2Percent.map { String(format: "%.1f%%", $0) } ?? "--",
                hkVal: aw?.avgSpo2Percent.map { String(format: "%.1f%%", $0) } ?? "--"
            )
            if let algo, let open {
                compareRow(
                    metric: "Daytime Stress / Restored",
                    ringVal: "\(Int((ring?.stressedMinutes ?? 0).rounded()))m/\(Int((ring?.restoredMinutes ?? 0).rounded()))m",
                    hkVal: "--",
                    algoVal: "\(Int(algo.stressedMinutes.rounded()))m/\(Int(algo.restoredMinutes.rounded()))m",
                    openVal: "\(Int(open.arousedMinutes.rounded()))m/\(Int(open.restoredMinutes.rounded()))m"
                )
            }
        }
    }

    private func compareRow(
        metric: String,
        ringVal: String,
        hkVal: String,
        algoVal: String? = nil,
        openVal: String? = nil
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(metric)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                Label(ringVal, systemImage: "circle.circle")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.purple)
                Spacer()
                if let algoVal {
                    Label(algoVal, systemImage: "function")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.orange)
                    Spacer()
                }
                if let openVal {
                    Label(openVal, systemImage: "waveform.path.ecg")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.green)
                    Spacer()
                }
                Label(hkVal, systemImage: "applewatch")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.blue)
            }
            Divider()
        }
    }

    // MARK: - Heart Rate Overlay

    private var heartRateOverlayCard: some View {
        var ptsByTs: [Int64: Double] = [:]
        for (idx, ep) in (ringSummary?.sleepEpochs ?? []).enumerated() {
            guard idx % 4 == 0, let hr = ep.hrBpm, hr > 25 else { continue }
            ptsByTs[ep.timestampMs] = Double(hr)
        }
        for row in (store.selectedDaySleepRows + store.selectedDayRows) {
            switch row.record {
            case .sleepPeriodInfo(let s) where s.averageHrBpm > 25:
                ptsByTs[s.timestampMs] = Double(s.averageHrBpm)
            case .hrvEvent(let h) where h.averageHrBpm > 25:
                ptsByTs[h.timestampMs] = Double(h.averageHrBpm)
            default:
                break
            }
        }
        let ringHrs: [(date: Date, bpm: Double)] = ptsByTs.keys.sorted().map { ts in
            (Date(timeIntervalSince1970: Double(ts) / 1000.0), ptsByTs[ts]!)
        }
        let awHrs = hk.metrics?.hrSeries ?? []

        let overlaySub: String? = {
            if let sel = selectedOverlayHrDate {
                let tsMs = Int64(sel.timeIntervalSince1970 * 1000.0)
                let ringNear = ringHrs.min { abs($0.date.timeIntervalSince(sel)) < abs($1.date.timeIntervalSince(sel)) }
                let awNear = awHrs.min { abs($0.date.timeIntervalSince(sel)) < abs($1.date.timeIntervalSince(sel)) }
                let rStr = ringNear.map { "\(Int($0.bpm.rounded())) bpm" } ?? "--"
                let aStr = awNear.map { "\(Int($0.bpm.rounded())) bpm" } ?? "--"
                return "\(FRTheme.formatShortDayAndClock(ms: tsMs)) · Ring \(rStr) · Watch \(aStr)"
            }
            return nil
        }()

        return FRCard(title: "Heart Rate Overlay", subtitle: overlaySub) {
            if ringHrs.isEmpty && awHrs.isEmpty {
                Text("Authorize HealthKit or load a ring day to view the HR overlay.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                Chart {
                    ForEach(Array(ringHrs.enumerated()), id: \.offset) { _, pt in
                        PointMark(x: .value("Time", pt.date), y: .value("BPM", pt.bpm))
                            .foregroundStyle(.purple)
                    }
                    ForEach(awHrs) { pt in
                        LineMark(x: .value("Time", pt.date), y: .value("BPM", pt.bpm))
                            .foregroundStyle(.blue)
                    }
                    if let sel = selectedOverlayHrDate {
                        RuleMark(x: .value("Selected", sel))
                            .foregroundStyle(Color.accentColor.opacity(0.7))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    }
                }
                .chartXSelection(value: $selectedOverlayHrDate)
                .frame(height: 180)
            }
        }
    }

    // MARK: - Algorithm Breakdown & Cross-Check Disclosure

    @ViewBuilder
    private var algorithmBreakdownCard: some View {
        if let comp = store.selectedDayComparison {
            FRCard(title: "Algorithm Logic & Cross-Check", subtitle: "Pure-Swift Rules & Open-Science Comparison") {
                DisclosureGroup("Inspect Rules & Open-Science Diff", isExpanded: $showAlgorithmDetails) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(comp.crossChecks) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(item.metric)
                                        .font(.caption.weight(.bold))
                                    Spacer()
                                    Text(item.status.rawValue)
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background((item.status == .aligned ? Color.green : Color.orange).opacity(0.15))
                                        .foregroundStyle(item.status == .aligned ? .green : .orange)
                                        .clipShape(Capsule())
                                }
                                Text("Algo: \(item.algorithmValue) · Open: \(item.openScienceValue) (\(item.deltaSummary))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(item.note)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Divider()
                        }

                        ForEach(comp.algorithm.stageSummaries) { st in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(st.stageName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                Text(st.ruleSummary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(st.resultSummary)
                                    .font(.caption2.weight(.medium).monospacedDigit())
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.subheadline.weight(.medium))
            }
        }
    }
}
#endif
