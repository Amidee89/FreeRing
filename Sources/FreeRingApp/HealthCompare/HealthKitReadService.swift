import Foundation
import HealthKit
import FreeRingProtocol
import FreeRingCore

#if DEBUG

public struct HealthKitSleepSession: Sendable {
    public var totalSleepMinutes: Int = 0
    public var timeInBedMinutes: Int = 0
    public var deepMinutes: Int = 0
    public var coreLightMinutes: Int = 0
    public var remMinutes: Int = 0
    public var awakeMinutes: Int = 0
    public var awakeningsCount: Int = 0
    public var startDate: Date?
    public var endDate: Date?
    public var intervals: [SleepStageInterval] = []
    public var sourceName: String = ""
}

public struct HealthCompareDayMetrics: Sendable {
    public let dayKey: String
    public var watchOnlyFilter: Bool

    public var totalSleepMinutes: Int = 0
    public var timeInBedMinutes: Int = 0
    public var deepMinutes: Int = 0
    public var coreLightMinutes: Int = 0
    public var remMinutes: Int = 0
    public var awakeMinutes: Int = 0
    public var sleepAwakeningsCount: Int = 0
    public var sleepStartDate: Date?
    public var sleepEndDate: Date?
    public var sleepIntervals: [SleepStageInterval] = []
    public var ouraSleep: HealthKitSleepSession?

    public var avgHrBpm: Double?
    public var minHrBpm: Double?
    public var avgHrvSdnnMs: Double?
    public var steps: Int = 0
    public var activeCaloriesKcal: Double = 0
    public var avgSpo2Percent: Double?
    public var avgBreathRateRpm: Double?

    public struct HourlyStepCount: Identifiable, Sendable {
        public var id: Int { hour }
        public let hour: Int
        public let steps: Int
        public let date: Date
    }

    public struct HRSamplePoint: Identifiable, Sendable {
        public let id = UUID()
        public let date: Date
        public let bpm: Double
        public let sourceName: String
    }

    public var hourlySteps: [HourlyStepCount] = []
    public var watchSteps: Int = 0
    public var phoneSteps: Int = 0
    public var hrSeries: [HRSamplePoint] = []
    public var sourcesSeen: [String] = []
}

/// Strictly read-only HealthKit reader compiled ONLY in `#if DEBUG` builds for comparing
/// Apple Watch / HealthKit metrics against FreeRing telemetry. NEVER writes to HealthKit.
@MainActor
public final class HealthKitReadService: ObservableObject {
    @Published public private(set) var authorizationRequested = false
    @Published public private(set) var isLoading = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var metrics: HealthCompareDayMetrics?

    private let store = HKHealthStore()

    public var isAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    private var readTypes: Set<HKObjectType> {
        var types = Set<HKObjectType>()
        if let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { types.insert(sleep) }
        let quantityIds: [HKQuantityTypeIdentifier] = [
            .heartRate,
            .heartRateVariabilitySDNN,
            .stepCount,
            .activeEnergyBurned,
            .oxygenSaturation,
            .respiratoryRate
        ]
        for id in quantityIds {
            if let q = HKObjectType.quantityType(forIdentifier: id) {
                types.insert(q)
            }
        }
        return types
    }

    public func requestReadOnlyAuthorization() async {
        guard isAvailable else {
            lastError = "HealthKit not available on this device/simulator."
            return
        }
        lastError = nil
        do {
            // Strictly read-only: `toShare: nil` guarantees zero write permissions requested.
            try await store.requestAuthorization(toShare: [], read: readTypes)
            authorizationRequested = true
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func fetchDay(dayKey: String, watchOnly: Bool = true) async {
        guard isAvailable else {
            lastError = "HealthKit unavailable on this hardware."
            return
        }
        isLoading = true
        lastError = nil
        defer { isLoading = false }

        let (dayStart, dayEnd, sleepStart, sleepEnd) = windows(for: dayKey)
        var result = HealthCompareDayMetrics(dayKey: dayKey, watchOnlyFilter: watchOnly)
        var sources = Set<String>()

        do {
            // 1. Sleep Analysis: read both Apple Watch (or primary non-Oura) and Oura App HealthKit sleep sessions
            let allExternalSleep = try await queryCategories(.sleepAnalysis, start: sleepStart, end: sleepEnd)
                .filter { $0.sourceRevision.source.bundleIdentifier != Bundle.main.bundleIdentifier }

            for s in allExternalSleep {
                sources.insert(s.sourceRevision.source.name)
            }

            let watchSleepSamples = allExternalSleep.filter { isAppleWatchSource($0.sourceRevision) }
            let primarySamples: [HKCategorySample]
            if !watchSleepSamples.isEmpty || watchOnly {
                primarySamples = watchSleepSamples
            } else {
                let nonOura = allExternalSleep.filter { !isOuraSource($0.sourceRevision) }
                primarySamples = nonOura.isEmpty ? allExternalSleep : nonOura
            }

            if let sleepSession = Self.extractPrimarySleepSession(from: primarySamples) {
                result.sleepStartDate = sleepSession.startDate
                result.sleepEndDate = sleepSession.endDate
                result.timeInBedMinutes = sleepSession.timeInBedMinutes
                result.totalSleepMinutes = sleepSession.totalSleepMinutes
                result.deepMinutes = sleepSession.deepMinutes
                result.coreLightMinutes = sleepSession.coreLightMinutes
                result.remMinutes = sleepSession.remMinutes
                result.awakeMinutes = sleepSession.awakeMinutes
                result.sleepAwakeningsCount = sleepSession.awakeningsCount
                result.sleepIntervals = sleepSession.intervals
            }

            let ouraSleepSamples = allExternalSleep.filter { isOuraSource($0.sourceRevision) }
            result.ouraSleep = Self.extractPrimarySleepSession(from: ouraSleepSamples)

            // 2. Heart Rate
            let hrUnit = HKUnit.count().unitDivided(by: .minute())
            let hrStart = min(dayStart, result.sleepStartDate ?? sleepStart)
            let hrEnd = max(dayEnd, result.sleepEndDate ?? sleepEnd)
            let hrSamples = try await queryQuantities(.heartRate, start: hrStart, end: hrEnd)
            let filteredHr = hrSamples.filter { !watchOnly || isAppleWatchSource($0.sourceRevision) }
            let hrVals = filteredHr.map { $0.quantity.doubleValue(for: hrUnit) }
            if !hrVals.isEmpty {
                result.avgHrBpm = hrVals.reduce(0, +) / Double(hrVals.count)
                result.minHrBpm = hrVals.min()
                result.hrSeries = filteredHr.prefix(400).map {
                    sources.insert($0.sourceRevision.source.name)
                    return HealthCompareDayMetrics.HRSamplePoint(
                        date: $0.startDate,
                        bpm: $0.quantity.doubleValue(for: hrUnit),
                        sourceName: $0.sourceRevision.source.name
                    )
                }
            }

            // 3. HRV SDNN
            let msUnit = HKUnit.secondUnit(with: .milli)
            let hrvSamples = try await queryQuantities(.heartRateVariabilitySDNN, start: dayStart, end: dayEnd)
                .filter { !watchOnly || isAppleWatchSource($0.sourceRevision) }
            let hrvVals = hrvSamples.map { $0.quantity.doubleValue(for: msUnit) }
            if !hrvVals.isEmpty {
                result.avgHrvSdnnMs = hrvVals.reduce(0, +) / Double(hrvVals.count)
            }

            // 4. Steps (calendar day 00:00..24:00 to match Health app & hour-by-hour chart)
            let cal = Calendar.current
            let stepDayStart = RingTimeResolver.date(fromDayKey: dayKey, calendar: cal) ?? cal.startOfDay(for: dayStart)
            let stepDayEnd = cal.date(byAdding: .day, value: 1, to: stepDayStart) ?? stepDayStart.addingTimeInterval(86_400)
            let stepSamples = try await queryQuantities(.stepCount, start: stepDayStart, end: stepDayEnd)
                .filter { $0.sourceRevision.source.bundleIdentifier != Bundle.main.bundleIdentifier }
            let watchStepSamples = stepSamples.filter { isAppleWatchSource($0.sourceRevision) }
            let phoneStepSamples = stepSamples.filter { !isAppleWatchSource($0.sourceRevision) && !isOuraSource($0.sourceRevision) }
            for s in watchStepSamples { sources.insert(s.sourceRevision.source.name) }
            if !watchOnly {
                for s in phoneStepSamples { sources.insert(s.sourceRevision.source.name) }
            }

            result.watchSteps = Int(watchStepSamples.reduce(0.0) { $0 + $1.quantity.doubleValue(for: .count()) }.rounded())
            result.phoneSteps = Int(phoneStepSamples.reduce(0.0) { $0 + $1.quantity.doubleValue(for: .count()) }.rounded())

            if watchOnly {
                result.steps = result.watchSteps
                result.hourlySteps = Self.bucketHourlySteps(
                    from: watchStepSamples,
                    midnight: stepDayStart,
                    calendar: cal
                )
            } else {
                if let stepSum = try await queryStatisticsSum(.stepCount, unit: .count(), start: stepDayStart, end: stepDayEnd, watchOnly: false) {
                    result.steps = Int(stepSum.rounded())
                }
                result.hourlySteps = try await queryHourlyDeDuplicatedSteps(midnight: stepDayStart, end: stepDayEnd, calendar: cal)
            }

            // 5. Active Energy
            if let kcal = try await queryStatisticsSum(.activeEnergyBurned, unit: .kilocalorie(), start: dayStart, end: dayEnd, watchOnly: watchOnly) {
                result.activeCaloriesKcal = kcal
            }

            // 6. SpO2 & Breath Rate
            let spo2Samples = try await queryQuantities(.oxygenSaturation, start: sleepStart, end: sleepEnd)
                .filter { !watchOnly || isAppleWatchSource($0.sourceRevision) }
            let spo2Vals = spo2Samples.map { $0.quantity.doubleValue(for: .percent()) * 100.0 }
            if !spo2Vals.isEmpty {
                result.avgSpo2Percent = spo2Vals.reduce(0, +) / Double(spo2Vals.count)
            }

            let brUnit = HKUnit.count().unitDivided(by: .minute())
            let brSamples = try await queryQuantities(.respiratoryRate, start: sleepStart, end: sleepEnd)
                .filter { !watchOnly || isAppleWatchSource($0.sourceRevision) }
            let brVals = brSamples.map { $0.quantity.doubleValue(for: brUnit) }
            if !brVals.isEmpty {
                result.avgBreathRateRpm = brVals.reduce(0, +) / Double(brVals.count)
            }

            result.sourcesSeen = Array(sources).sorted()
            metrics = result
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Private Read Queries

    private static func extractPrimarySleepSession(from samples: [HKCategorySample]) -> HealthKitSleepSession? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted { $0.startDate < $1.startDate }

        // Group into nights using a 3.5h gap boundary so naps stay separate from main sleep
        var sessions: [[HKCategorySample]] = []
        var current: [HKCategorySample] = []
        var maxEnd = Date.distantPast
        for s in sorted {
            if !current.isEmpty && s.startDate.timeIntervalSince(maxEnd) > 3.5 * 3600 {
                sessions.append(current)
                current = [s]
                maxEnd = s.endDate
            } else {
                current.append(s)
                if s.endDate > maxEnd { maxEnd = s.endDate }
            }
        }
        if !current.isEmpty { sessions.append(current) }

        return sessions
            .compactMap { parseSleepSession($0) }
            .max { lhs, rhs in
                if lhs.totalSleepMinutes != rhs.totalSleepMinutes {
                    return lhs.totalSleepMinutes < rhs.totalSleepMinutes
                }
                return lhs.timeInBedMinutes < rhs.timeInBedMinutes
            }
    }

    private static func parseSleepSession(_ session: [HKCategorySample]) -> HealthKitSleepSession? {
        guard !session.isEmpty else { return nil }
        let hasStages = session.contains {
            let v = HKCategoryValueSleepAnalysis(rawValue: $0.value)
            return v == .asleepDeep || v == .asleepCore || v == .asleepREM
        }

        let inBedSeconds = session.reduce(0.0) { acc, s in
            HKCategoryValueSleepAnalysis(rawValue: s.value) == .inBed
                ? acc + max(0, s.endDate.timeIntervalSince(s.startDate))
                : acc
        }

        // Drop outer `.inBed` spans when Watch sleep stage intervals exist
        let stageSamples = hasStages
            ? session.filter { HKCategoryValueSleepAnalysis(rawValue: $0.value) != .inBed }
            : session

        var deepSec = 0.0
        var coreSec = 0.0
        var remSec = 0.0
        var awakeSec = 0.0
        var rawIntervals: [SleepStageInterval] = []

        for s in stageSamples {
            let dur = max(0, s.endDate.timeIntervalSince(s.startDate))
            guard dur > 0 else { continue }
            switch HKCategoryValueSleepAnalysis(rawValue: s.value) {
            case .asleepDeep:
                deepSec += dur
                rawIntervals.append(SleepStageInterval(stage: .deep, startDate: s.startDate, endDate: s.endDate))
            case .asleepCore, .asleepUnspecified:
                coreSec += dur
                rawIntervals.append(SleepStageInterval(stage: .light, startDate: s.startDate, endDate: s.endDate))
            case .asleepREM:
                remSec += dur
                rawIntervals.append(SleepStageInterval(stage: .rem, startDate: s.startDate, endDate: s.endDate))
            case .awake:
                awakeSec += dur
                rawIntervals.append(SleepStageInterval(stage: .awake, startDate: s.startDate, endDate: s.endDate))
            default:
                break
            }
        }

        let merged = HealthMetricsEngine.mergeSleepIntervals(rawIntervals)
        let sleepOnly = merged.filter { $0.stage != .awake }
        guard let startDate = sleepOnly.map(\.startDate).min() ?? merged.map(\.startDate).min() ?? stageSamples.map(\.startDate).min(),
              let endDate = sleepOnly.map(\.endDate).max() ?? merged.map(\.endDate).max() ?? stageSamples.map(\.startDate).max(),
              endDate > startDate else {
            return nil
        }

        let totalSleepSec = deepSec + coreSec + remSec
        let effectiveInBedSec = max(inBedSeconds > totalSleepSec ? inBedSeconds : (totalSleepSec + awakeSec), endDate.timeIntervalSince(startDate))
        let awakenings = merged.filter { $0.stage == .awake && $0.startDate >= startDate && $0.endDate <= endDate }.count
        let srcName = session.first?.sourceRevision.source.name ?? ""

        return HealthKitSleepSession(
            totalSleepMinutes: Int((totalSleepSec / 60.0).rounded()),
            timeInBedMinutes: Int((effectiveInBedSec / 60.0).rounded()),
            deepMinutes: Int((deepSec / 60.0).rounded()),
            coreLightMinutes: Int((coreSec / 60.0).rounded()),
            remMinutes: Int((remSec / 60.0).rounded()),
            awakeMinutes: Int((awakeSec / 60.0).rounded()),
            awakeningsCount: awakenings,
            startDate: startDate,
            endDate: endDate,
            intervals: merged,
            sourceName: srcName
        )
    }

    private func isAppleWatchSource(_ rev: HKSourceRevision) -> Bool {
        if let product = rev.productType, product.localizedCaseInsensitiveContains("Watch") {
            return true
        }
        return rev.source.name.localizedCaseInsensitiveContains("Watch")
    }

    private func isOuraSource(_ rev: HKSourceRevision) -> Bool {
        rev.source.name.localizedCaseInsensitiveContains("Oura")
            || rev.source.bundleIdentifier.localizedCaseInsensitiveContains("ouraring")
            || rev.source.bundleIdentifier.localizedCaseInsensitiveContains(".oura")
    }

    private func windows(for dayKey: String) -> (Date, Date, Date, Date) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        let midnight = f.date(from: dayKey) ?? Calendar.current.startOfDay(for: Date())
        let cal = Calendar.current
        let dayStart = cal.date(byAdding: .hour, value: 4, to: midnight) ?? midnight
        let dayEnd = cal.date(byAdding: .hour, value: 24, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
        let sleepStart = cal.date(byAdding: .hour, value: -6, to: midnight) ?? midnight.addingTimeInterval(-21_600)
        let sleepEnd = cal.date(byAdding: .hour, value: 14, to: midnight) ?? midnight.addingTimeInterval(50_400)
        return (dayStart, dayEnd, sleepStart, sleepEnd)
    }

    private func queryQuantities(_ identifier: HKQuantityTypeIdentifier, start: Date, end: Date) async throws -> [HKQuantitySample] {
        guard let qType = HKObjectType.quantityType(forIdentifier: identifier) else { return [] }
        let pred = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(
                sampleType: qType,
                predicate: pred,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: (samples as? [HKQuantitySample]) ?? [])
                }
            }
            store.execute(q)
        }
    }

    private func queryCategories(_ identifier: HKCategoryTypeIdentifier, start: Date, end: Date) async throws -> [HKCategorySample] {
        guard let cType = HKObjectType.categoryType(forIdentifier: identifier) else { return [] }
        let pred = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(
                sampleType: cType,
                predicate: pred,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: (samples as? [HKCategorySample]) ?? [])
                }
            }
            store.execute(q)
        }
    }

    private static func bucketHourlySteps(
        from samples: [HKQuantitySample],
        midnight: Date,
        calendar: Calendar
    ) -> [HealthCompareDayMetrics.HourlyStepCount] {
        var totals = [Double](repeating: 0, count: 24)
        let unit = HKUnit.count()
        for sample in samples {
            let count = sample.quantity.doubleValue(for: unit)
            guard count > 0 else { continue }
            let span = sample.endDate.timeIntervalSince(sample.startDate)
            if span <= 1 {
                let h = max(0, min(23, calendar.component(.hour, from: sample.startDate)))
                totals[h] += count
                continue
            }
            for h in 0..<24 {
                guard let hStart = calendar.date(byAdding: .hour, value: h, to: midnight),
                      let hEnd = calendar.date(byAdding: .hour, value: h + 1, to: midnight) else { continue }
                let overlapStart = max(sample.startDate, hStart)
                let overlapEnd = min(sample.endDate, hEnd)
                let overlap = overlapEnd.timeIntervalSince(overlapStart)
                if overlap > 0 {
                    totals[h] += count * (overlap / span)
                }
            }
        }
        return (0..<24).map { h in
            let hDate = calendar.date(byAdding: .hour, value: h, to: midnight) ?? midnight
            return HealthCompareDayMetrics.HourlyStepCount(hour: h, steps: Int(totals[h].rounded()), date: hDate)
        }
    }

    private func queryHourlyDeDuplicatedSteps(
        midnight: Date,
        end: Date,
        calendar: Calendar
    ) async throws -> [HealthCompareDayMetrics.HourlyStepCount] {
        guard let qType = HKObjectType.quantityType(forIdentifier: .stepCount) else { return [] }
        let pred = HKQuery.predicateForSamples(withStart: midnight, end: end, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { cont in
            let q = HKStatisticsCollectionQuery(
                quantityType: qType,
                quantitySamplePredicate: pred,
                options: .cumulativeSum,
                anchorDate: midnight,
                intervalComponents: DateComponents(hour: 1)
            )
            q.initialResultsHandler = { _, collection, error in
                if let error {
                    cont.resume(throwing: error)
                    return
                }
                var byHour = [Int: Int](uniqueKeysWithValues: (0..<24).map { ($0, 0) })
                if let collection {
                    collection.enumerateStatistics(from: midnight, to: end.addingTimeInterval(-1)) { stats, _ in
                        let h = calendar.component(.hour, from: stats.startDate)
                        if let val = stats.sumQuantity()?.doubleValue(for: .count()), h >= 0, h < 24 {
                            byHour[h] = Int(val.rounded())
                        }
                    }
                }
                let result = (0..<24).map { h in
                    let hDate = calendar.date(byAdding: .hour, value: h, to: midnight) ?? midnight
                    return HealthCompareDayMetrics.HourlyStepCount(hour: h, steps: byHour[h] ?? 0, date: hDate)
                }
                cont.resume(returning: result)
            }
            store.execute(q)
        }
    }

    private func queryStatisticsSum(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        start: Date,
        end: Date,
        watchOnly: Bool
    ) async throws -> Double? {
        guard let qType = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        if !watchOnly {
            let pred = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
            return try await withCheckedThrowingContinuation { cont in
                let q = HKStatisticsQuery(quantityType: qType, quantitySamplePredicate: pred, options: .cumulativeSum) { _, stats, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else {
                        cont.resume(returning: stats?.sumQuantity()?.doubleValue(for: unit))
                    }
                }
                store.execute(q)
            }
        } else {
            let samples = try await queryQuantities(identifier, start: start, end: end)
                .filter { isAppleWatchSource($0.sourceRevision) }
            guard !samples.isEmpty else { return nil }
            return samples.reduce(0.0) { $0 + $1.quantity.doubleValue(for: unit) }
        }
    }
}
#endif

// MARK: - Opt-In Apple Health Write Sync (Available in Release & Debug Settings)

/// Opt-in Apple Health writer disabled by default (`isWriteEnabled == false`).
/// Writes deduplicated Sleep, HR, SDNN HRV, Steps, Active Energy, SpO2, Breath Rate, and Temperature
/// when explicitly enabled by the user in Settings.
@MainActor
public final class HealthKitSyncService: ObservableObject {
    public static let shared = HealthKitSyncService()

    private enum Keys {
        static let writeEnabled = "freering.hk.writeEnabled"
        static let syncSleep = "freering.hk.syncSleep"
        static let syncCardio = "freering.hk.syncCardio"
        static let syncActivity = "freering.hk.syncActivity"
        static let syncVitals = "freering.hk.syncVitals"
    }

    @Published public var isWriteEnabled: Bool {
        didSet { UserDefaults.standard.set(isWriteEnabled, forKey: Keys.writeEnabled) }
    }
    @Published public var syncSleep: Bool {
        didSet { UserDefaults.standard.set(syncSleep, forKey: Keys.syncSleep) }
    }
    @Published public var syncCardio: Bool {
        didSet { UserDefaults.standard.set(syncCardio, forKey: Keys.syncCardio) }
    }
    @Published public var syncActivity: Bool {
        didSet { UserDefaults.standard.set(syncActivity, forKey: Keys.syncActivity) }
    }
    @Published public var syncVitals: Bool {
        didSet { UserDefaults.standard.set(syncVitals, forKey: Keys.syncVitals) }
    }

    @Published public private(set) var isSyncing = false
    @Published public private(set) var lastStatusMessage: String?
    @Published public private(set) var lastSyncDate: Date?

    private let store = HKHealthStore()

    public init() {
        let d = UserDefaults.standard
        self.isWriteEnabled = d.object(forKey: Keys.writeEnabled) as? Bool ?? false
        self.syncSleep = d.object(forKey: Keys.syncSleep) as? Bool ?? true
        self.syncCardio = d.object(forKey: Keys.syncCardio) as? Bool ?? true
        self.syncActivity = d.object(forKey: Keys.syncActivity) as? Bool ?? true
        self.syncVitals = d.object(forKey: Keys.syncVitals) as? Bool ?? true
    }

    public var isAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    private var shareTypes: Set<HKSampleType> {
        var types = Set<HKSampleType>()
        if let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { types.insert(sleep) }
        let ids: [HKQuantityTypeIdentifier] = [
            .heartRate,
            .heartRateVariabilitySDNN,
            .stepCount,
            .activeEnergyBurned,
            .oxygenSaturation,
            .respiratoryRate,
            .bodyTemperature
        ]
        for id in ids {
            if let q = HKObjectType.quantityType(forIdentifier: id) {
                types.insert(q)
            }
        }
        return types
    }

    public func requestWriteAuthorization() async -> Bool {
        guard isAvailable else {
            lastStatusMessage = "Apple Health unavailable on this device."
            return false
        }
        do {
            try await store.requestAuthorization(toShare: shareTypes, read: Set<HKObjectType>(shareTypes))
            lastStatusMessage = "Apple Health write permissions updated."
            return true
        } catch {
            lastStatusMessage = "Authorization failed: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    public func writeDayToHealthKit(
        summary: DailyMetricsSummary,
        dayRows: [StoredEventRow],
        sleepRows: [StoredEventRow],
        force: Bool = false
    ) async -> Int {
        guard (force || isWriteEnabled), isAvailable else { return 0 }
        isSyncing = true
        defer { isSyncing = false }

        let samples = buildHealthKitSamples(summary: summary, dayRows: dayRows, sleepRows: sleepRows)
        guard !samples.isEmpty else {
            lastStatusMessage = "No new telemetry to export for \(summary.dayKey)."
            return 0
        }

        let writable = samples.filter { store.authorizationStatus(for: $0.sampleType) == .sharingAuthorized }
        guard !writable.isEmpty else {
            lastStatusMessage = "Grant Apple Health write access in iOS Health Settings first."
            return 0
        }

        do {
            try await store.save(writable)
            lastSyncDate = Date()
            lastStatusMessage = "Saved \(writable.count) sample(s) for \(summary.dayKey)."
            return writable.count
        } catch {
            lastStatusMessage = "Health save failed: \(error.localizedDescription)"
            return 0
        }
    }

    public func syncAllDays(store ringStore: RingStore) async {
        guard isAvailable else {
            lastStatusMessage = "Apple Health unavailable."
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        let authorized = await requestWriteAuthorization()
        guard authorized else { return }

        var totalWritten = 0
        let days = ringStore.availableDays.sorted()
        for dayKey in days {
            var loadedSummary = try? await ringStore.db.loadDailySummary(dayKey: dayKey, ringId: ringStore.activeProfile?.peripheralId)
            if loadedSummary == nil {
                loadedSummary = try? await ringStore.db.loadDailySummary(dayKey: dayKey, ringId: nil)
            }
            guard let summary = loadedSummary else { continue }
            let dRows = (try? await ringStore.db.loadEvents(dayKey: dayKey, ringId: ringStore.activeProfile?.peripheralId)) ?? []
            var sRows: [StoredEventRow] = []
            if let bounds = RingTimeResolver.sleepWindowBoundsMs(for: dayKey) {
                sRows = (try? await ringStore.db.loadEvents(startMs: bounds.startMs, endMs: bounds.endMs, ringId: ringStore.activeProfile?.peripheralId)) ?? []
            }
            totalWritten += await writeDayToHealthKit(summary: summary, dayRows: dRows, sleepRows: sRows.isEmpty ? dRows : sRows, force: true)
        }
        lastSyncDate = Date()
        lastStatusMessage = "Synced \(totalWritten) sample(s) across \(days.count) day(s) to Apple Health."
    }

    private func dedupMetadata(id: String) -> [String: Any] {
        [
            HKMetadataKeyExternalUUID: id,
            HKMetadataKeySyncIdentifier: id,
            HKMetadataKeySyncVersion: 1
        ]
    }

    private func buildHealthKitSamples(
        summary: DailyMetricsSummary,
        dayRows: [StoredEventRow],
        sleepRows: [StoredEventRow]
    ) -> [HKSample] {
        var samples: [HKSample] = []
        let sleepRecords = RingRecordDecoder.expandStoredRecords(sleepRows.isEmpty ? dayRows : sleepRows)
        let dayRecords = RingRecordDecoder.expandStoredRecords(dayRows)

        // 1. Sleep Stages
        if syncSleep, let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) {
            let intervals = HealthMetricsEngine.buildSleepIntervals(
                from: summary.sleepEpochs,
                bedtimeEndMs: summary.bedtimeEndMs
            )
            for item in intervals where item.endDate > item.startDate {
                let hkValue: HKCategoryValueSleepAnalysis = {
                    switch item.stage {
                    case .awake: return .awake
                    case .light: return .asleepCore
                    case .deep: return .asleepDeep
                    case .rem: return .asleepREM
                    }
                }()
                let id = "freering-sleep-\(Int64(item.startDate.timeIntervalSince1970 * 1000))-\(item.stage.rawValue)"
                samples.append(HKCategorySample(
                    type: sleepType,
                    value: hkValue.rawValue,
                    start: item.startDate,
                    end: item.endDate,
                    metadata: dedupMetadata(id: id)
                ))
            }
            for nap in summary.naps where nap.endMs > nap.startMs {
                let sDate = Date(timeIntervalSince1970: Double(nap.startMs) / 1000.0)
                let eDate = Date(timeIntervalSince1970: Double(nap.endMs) / 1000.0)
                let id = "freering-nap-\(nap.startMs)"
                samples.append(HKCategorySample(
                    type: sleepType,
                    value: HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                    start: sDate,
                    end: eDate,
                    metadata: dedupMetadata(id: id)
                ))
            }
        }

        // 2. Heart Rate & HRV SDNN (5-min nocturnal windows + daytime 5-min windows)
        if syncCardio {
            let hrUnit = HKUnit.count().unitDivided(by: .minute())
            let msUnit = HKUnit.secondUnit(with: .milli)
            let overnightWindows = HealthMetricsEngine.computeOvernightHrvSeries(
                from: sleepRecords,
                bedtimeStartMs: summary.bedtimeStartMs,
                bedtimeEndMs: summary.bedtimeEndMs
            )
            if let hrType = HKObjectType.quantityType(forIdentifier: .heartRate) {
                for w in overnightWindows {
                    if let bpm = w.hrBpm, bpm >= 30, bpm <= 200 {
                        let start = w.date
                        let end = start.addingTimeInterval(300)
                        samples.append(HKQuantitySample(
                            type: hrType,
                            quantity: HKQuantity(unit: hrUnit, doubleValue: bpm),
                            start: start,
                            end: end,
                            metadata: dedupMetadata(id: "freering-hr-night-\(w.timestampMs)")
                        ))
                    }
                }
                // Daytime 5-min median HR bins from green/IR IBIs
                let bedEnd = summary.bedtimeEndMs ?? Int64.min
                var dayBins: [Int64: [IbiAmplitudeSample]] = [:]
                for rec in dayRecords {
                    if case .ibiAndAmplitude(let s, _) = rec,
                       s.timestampMs > bedEnd, s.validity == 1, s.ibiMs >= 300, s.ibiMs <= 2000 {
                        dayBins[(s.timestampMs / 300_000) * 300_000, default: []].append(s)
                    }
                }
                for (binTs, ibis) in dayBins where ibis.count >= 5 {
                    if let medIbi = HealthMetricsEngine.median(ibis.map { Double($0.ibiMs) }), medIbi > 0 {
                        let bpm = 60_000.0 / medIbi
                        let start = Date(timeIntervalSince1970: Double(binTs) / 1000.0)
                        samples.append(HKQuantitySample(
                            type: hrType,
                            quantity: HKQuantity(unit: hrUnit, doubleValue: bpm),
                            start: start,
                            end: start.addingTimeInterval(300),
                            metadata: dedupMetadata(id: "freering-hr-day-\(binTs)")
                        ))
                    }
                }
            }
            if let hrvType = HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN) {
                for w in overnightWindows {
                    if let sdnn = w.sdnnMs, sdnn > 1, sdnn < 300 {
                        let start = w.date
                        samples.append(HKQuantitySample(
                            type: hrvType,
                            quantity: HKQuantity(unit: msUnit, doubleValue: sdnn),
                            start: start,
                            end: start.addingTimeInterval(300),
                            metadata: dedupMetadata(id: "freering-sdnn-\(w.timestampMs)")
                        ))
                    }
                }
            }
        }

        // 3. Steps & Active Energy (Hourly step buckets)
        if syncActivity, let midnight = RingTimeResolver.date(fromDayKey: summary.dayKey) {
            let hourly = HealthMetricsEngine.hourlyStepTotals(from: summary.stepBuckets, dayKey: summary.dayKey)
            if let stepType = HKObjectType.quantityType(forIdentifier: .stepCount) {
                let cal = Calendar.current
                for h in 0..<24 where hourly[h] > 0 {
                    if let hStart = cal.date(byAdding: .hour, value: h, to: midnight),
                       let hEnd = cal.date(byAdding: .hour, value: h + 1, to: midnight) {
                        samples.append(HKQuantitySample(
                            type: stepType,
                            quantity: HKQuantity(unit: .count(), doubleValue: Double(hourly[h])),
                            start: hStart,
                            end: hEnd,
                            metadata: dedupMetadata(id: "freering-steps-\(summary.dayKey)-\(h)")
                        ))
                    }
                }
            }
            if summary.activeCaloriesKcal > 1,
               let calType = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) {
                let start = RingTimeResolver.ouraDayStartMs(for: summary.dayKey)
                    .map { Date(timeIntervalSince1970: Double($0) / 1000.0) } ?? midnight
                let end = min(Date(), start.addingTimeInterval(23 * 3600))
                if end > start {
                    samples.append(HKQuantitySample(
                        type: calType,
                        quantity: HKQuantity(unit: .kilocalorie(), doubleValue: summary.activeCaloriesKcal),
                        start: start,
                        end: end,
                        metadata: dedupMetadata(id: "freering-activecal-\(summary.dayKey)")
                    ))
                }
            }
        }

        // 4. SpO2, Respiratory Rate & Skin Temp during nocturnal window
        if syncVitals {
            let sampleDate = summary.bedtimeEndMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
                ?? RingTimeResolver.date(fromDayKey: summary.dayKey)
                ?? Date()
            let sampleStart = summary.bedtimeStartMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
                ?? sampleDate.addingTimeInterval(-3600)

            if let spo2 = summary.averageSpo2Percent, spo2 >= 70, spo2 <= 100,
               let spo2Type = HKObjectType.quantityType(forIdentifier: .oxygenSaturation) {
                samples.append(HKQuantitySample(
                    type: spo2Type,
                    quantity: HKQuantity(unit: .percent(), doubleValue: spo2 / 100.0),
                    start: sampleStart,
                    end: sampleDate,
                    metadata: dedupMetadata(id: "freering-spo2-\(summary.dayKey)")
                ))
            }
            if let br = summary.averageBreathRateRpm, br >= 6, br <= 35,
               let brType = HKObjectType.quantityType(forIdentifier: .respiratoryRate) {
                let brUnit = HKUnit.count().unitDivided(by: .minute())
                samples.append(HKQuantitySample(
                    type: brType,
                    quantity: HKQuantity(unit: brUnit, doubleValue: br),
                    start: sampleStart,
                    end: sampleDate,
                    metadata: dedupMetadata(id: "freering-breath-\(summary.dayKey)")
                ))
            }
            if let temp = summary.skinTempMedianCelsius, temp >= 30, temp <= 42,
               let tempType = HKObjectType.quantityType(forIdentifier: .bodyTemperature) {
                samples.append(HKQuantitySample(
                    type: tempType,
                    quantity: HKQuantity(unit: .degreeCelsius(), doubleValue: temp),
                    start: sampleDate.addingTimeInterval(-60),
                    end: sampleDate,
                    metadata: dedupMetadata(id: "freering-temp-\(summary.dayKey)")
                ))
            }
        }

        return samples
    }
}
