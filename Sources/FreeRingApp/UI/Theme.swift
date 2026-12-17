import SwiftUI
import UIKit
import FreeRingProtocol
import FreeRingCore

public enum FRTheme {
    // Crisp dark-first palette with clean light-mode fallback via system materials
    public static let cardBackground = Color(.secondarySystemGroupedBackground)
    public static let elevatedSurface = Color(.tertiarySystemGroupedBackground)
    public static let groupedBackground = Color(.systemGroupedBackground)

    public static let deepSleep = Color(red: 0.34, green: 0.36, blue: 0.90)
    public static let remSleep = Color(red: 0.14, green: 0.68, blue: 0.86)
    public static let lightSleep = Color(red: 0.45, green: 0.67, blue: 0.96)
    public static let awake = Color(red: 0.94, green: 0.44, blue: 0.38)

    public static let heartRate = Color(red: 0.93, green: 0.28, blue: 0.38)
    public static let hrv = Color(red: 0.16, green: 0.78, blue: 0.62)
    public static let temperature = Color(red: 0.95, green: 0.62, blue: 0.22)
    public static let steps = Color(red: 0.25, green: 0.75, blue: 0.44)
    public static let spo2 = Color(red: 0.30, green: 0.58, blue: 0.96)
    public static let stress = Color(red: 0.92, green: 0.48, blue: 0.28)
    public static let restored = Color(red: 0.22, green: 0.80, blue: 0.66)

    public static func color(for stage: SleepStageCategory) -> Color {
        switch stage {
        case .deep: return deepSleep
        case .light: return lightSleep
        case .rem: return remSleep
        case .awake: return awake
        }
    }

    private static let dayDisplayIn: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let dayDisplayOut: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d, yyyy"
        return f
    }()

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    public static func formatDayTitle(_ dayKey: String) -> String {
        guard let d = dayDisplayIn.date(from: dayKey) else { return dayKey }
        return dayDisplayOut.string(from: d)
    }

    private static let compactDayOut: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d"
        return f
    }()

    public static func formatCompactDayTitle(_ dayKey: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let d = dayDisplayIn.date(from: dayKey) else { return dayKey }
        let todayKey = RingTimeResolver.ouraDayKey(for: now, calendar: calendar)
        if dayKey == todayKey { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           dayKey == RingTimeResolver.ouraDayKey(for: yesterday, calendar: calendar) {
            return "Yesterday"
        }
        return compactDayOut.string(from: d)
    }

    public static func formatClock(ms: Int64) -> String {
        shortTimeFormatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }

    public static func formatDuration(minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    private static let shortDayClockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, HH:mm"
        return f
    }()

    private static let dayOfWeekShortClockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d · HH:mm"
        return f
    }()

    public static func formatShortDayAndClock(ms: Int64) -> String {
        shortDayClockFormatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }

    /// Formats a sleep span explicitly marking both dates whenever bedtime crosses midnight (`Sun, Dec 6 · 23:45 → Mon, Dec 7 · 07:18`).
    public static func formatTwoDaySpan(startMs: Int64, endMs: Int64, calendar: Calendar = .current) -> String {
        let start = Date(timeIntervalSince1970: Double(startMs) / 1000.0)
        let end = Date(timeIntervalSince1970: Double(endMs) / 1000.0)
        if calendar.isDate(start, inSameDayAs: end) {
            return "\(dayOfWeekShortClockFormatter.string(from: start)) → \(shortTimeFormatter.string(from: end))"
        }
        return "\(dayOfWeekShortClockFormatter.string(from: start)) → \(dayOfWeekShortClockFormatter.string(from: end))"
    }
}

public enum DaySection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case sleep = "Sleep"
    case activity = "Activity"
    case vitals = "Vitals & Stress"
    public var id: String { rawValue }
}

public enum TimeHorizonScope: String, CaseIterable, Identifiable {
    case day = "Day"
    case week = "Week"
    case month = "Month"
    public var id: String { rawValue }
}

public struct CardInfoContent: Identifiable, Sendable {
    public var id: String { title }
    public let title: String
    public let summary: String
    public let expectedRange: String
    public let lifestyleNotes: String
}

public struct FRCard<Content: View>: View {
    private let title: String?
    private let subtitle: String?
    private let info: CardInfoContent?
    private let trailing: AnyView?
    private let content: Content
    @State private var showingInfo = false

    public init(
        title: String? = nil,
        subtitle: String? = nil,
        info: CardInfoContent? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.info = info
        self.trailing = nil
        self.content = content()
    }

    public init<Trailing: View>(
        title: String,
        subtitle: String? = nil,
        info: CardInfoContent? = nil,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.info = info
        self.trailing = AnyView(trailing())
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.headline)
                        if let subtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let trailing {
                        trailing
                    }
                    if let info {
                        Button {
                            showingInfo = true
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(title) info")
                        .popover(isPresented: $showingInfo) {
                            CardInfoPopoverView(info: info)
                                .presentationCompactAdaptation(.popover)
                        }
                    }
                }
            } else if let info {
                HStack {
                    Spacer()
                    Button {
                        showingInfo = true
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showingInfo) {
                        CardInfoPopoverView(info: info)
                            .presentationCompactAdaptation(.popover)
                    }
                }
            }
            content
        }
        .padding(16)
        .background(FRTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct CardInfoPopoverHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CardInfoPopoverView: View {
    let info: CardInfoContent
    @Environment(\.colorScheme) private var colorScheme
    @State private var measuredHeight: CGFloat = 0

    private let popoverWidth: CGFloat = 340
    private let maxPopoverHeight: CGFloat = 560

    private var bodyInk: Color {
        colorScheme == .dark ? .white : .primary
    }

    var body: some View {
        Group {
            if measuredHeight > maxPopoverHeight {
                ScrollView(.vertical, showsIndicators: true) {
                    popoverContent
                }
                .frame(width: popoverWidth, height: maxPopoverHeight)
            } else {
                popoverContent
                    .frame(width: popoverWidth)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxHeight: maxPopoverHeight)
            }
        }
        .onPreferenceChange(CardInfoPopoverHeightKey.self) { h in
            let ceiled = ceil(h)
            if abs(measuredHeight - ceiled) > 0.5 {
                measuredHeight = ceiled
            }
        }
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(info.title, systemImage: "info.circle.fill")
                .font(.headline)
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 6) {
                Text("What It Shows")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.accentColor)
                Text(info.summary)
                    .font(.subheadline)
                    .foregroundStyle(bodyInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Expected For Your Profile")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.accentColor)
                Text(info.expectedRange)
                    .font(.subheadline)
                    .foregroundStyle(bodyInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Text("Lifestyle & Context")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.accentColor)
                Text(info.lifestyleNotes)
                    .font(.subheadline)
                    .foregroundStyle(bodyInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(18)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .preference(key: CardInfoPopoverHeightKey.self, value: proxy.size.height)
            }
        }
    }
}

public struct FRStatTile: View {
    public let title: String
    public let value: String
    public let unit: String?
    public let tint: Color
    public let systemImage: String
    public let deltaText: String?
    public let deltaColor: Color

    public init(
        title: String,
        value: String,
        unit: String? = nil,
        tint: Color = .primary,
        systemImage: String,
        deltaText: String? = nil,
        deltaColor: Color = .secondary
    ) {
        self.title = title
        self.value = value
        self.unit = unit
        self.tint = tint
        self.systemImage = systemImage
        self.deltaText = deltaText
        self.deltaColor = deltaColor
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let unit, !unit.isEmpty {
                    Text(unit)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let deltaText, !deltaText.isEmpty {
                    Spacer(minLength: 2)
                    Text(deltaText)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(deltaColor)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(FRTheme.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

public struct ExportedFileItem: Identifiable {
    public let id = UUID()
    public let url: URL
}

public struct ShareSheet: UIViewControllerRepresentable {
    public let items: [Any]

    public init(items: [Any]) {
        self.items = items
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Card Organization & Personalized Guidance Catalog

public enum ExplorerCardID: String, CaseIterable, Codable, Identifiable {
    // Overview
    case overviewBiomarkers
    case overviewRecoveryHrv
    case overviewHypnogram
    case overviewMovementSummary

    // Sleep
    case sleepArchitecture
    case sleepHypnogram
    case sleepOvernightHrvSwitchable
    case sleepOvernightHrvSdnn
    case sleepOvernightHrCurve
    case sleepTempBreathSpo2
    case sleepNaps

    // Activity
    case activitySummary
    case activityStepsTimeline
    case activityHourlyCadence
    case activityMetIntensity

    // Vitals & Stress
    case vitalsDaytimeGrid
    case vitalsDaytimeHrHrvChart
    case vitalsPersonalBaselines
    case vitalsUserBiometrics

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .overviewBiomarkers: return "Daily Biomarkers & Summary"
        case .overviewRecoveryHrv: return "Sleep HRV (RMSSD)"
        case .overviewHypnogram: return "Overnight Hypnogram"
        case .overviewMovementSummary: return "Movement & Energy Snapshot"
        case .sleepArchitecture: return "Sleep Architecture"
        case .sleepHypnogram: return "Sleep Stages Hypnogram"
        case .sleepOvernightHrvSwitchable: return "Sleep HRV (RMSSD)"
        case .sleepOvernightHrvSdnn: return "Overnight HRV (SDNN)"
        case .sleepOvernightHrCurve: return "Overnight Heart Rate & Nadir"
        case .sleepTempBreathSpo2: return "Sleep Temp, Breath Rate & SpO2"
        case .sleepNaps: return "Daytime Naps & Rest Periods"
        case .activitySummary: return "Daily Movement & Energy"
        case .activityStepsTimeline: return "Steps Timeline"
        case .activityHourlyCadence: return "Hour-by-Hour Steps"
        case .activityMetIntensity: return "MET Intensity Curve"
        case .vitalsDaytimeGrid: return "Daytime Vitals, Stress & Trends"
        case .vitalsDaytimeHrHrvChart: return "Daytime 5-Min HR & HRV"
        case .vitalsPersonalBaselines: return "Personal Rolling Baselines"
        case .vitalsUserBiometrics: return "Personal Profile & Calibration"
        }
    }

    public static func defaults(for section: DaySection) -> [ExplorerCardID] {
        switch section {
        case .overview:
            return [.overviewBiomarkers, .overviewRecoveryHrv, .overviewHypnogram, .overviewMovementSummary]
        case .sleep:
            return [.sleepArchitecture, .sleepHypnogram, .sleepOvernightHrvSwitchable, .sleepOvernightHrCurve, .sleepTempBreathSpo2, .sleepNaps, .sleepOvernightHrvSdnn]
        case .activity:
            return [.activitySummary, .activityHourlyCadence, .activityStepsTimeline, .activityMetIntensity]
        case .vitals:
            return [.vitalsDaytimeGrid, .vitalsDaytimeHrHrvChart, .vitalsPersonalBaselines, .vitalsUserBiometrics]
        }
    }
}

@MainActor
public final class CardLayoutStore: ObservableObject {
    public static let shared = CardLayoutStore()
    @Published public private(set) var visibleBySection: [DaySection: [ExplorerCardID]] = [:]

    private init() {
        for sec in DaySection.allCases {
            visibleBySection[sec] = Self.load(section: sec)
        }
    }

    public func cards(for section: DaySection) -> [ExplorerCardID] {
        visibleBySection[section] ?? ExplorerCardID.defaults(for: section)
    }

    public func hiddenCards(for section: DaySection) -> [ExplorerCardID] {
        let active = Set(cards(for: section))
        return ExplorerCardID.defaults(for: section).filter { !active.contains($0) }
    }

    public func remove(_ card: ExplorerCardID, from section: DaySection) {
        var list = cards(for: section)
        list.removeAll { $0 == card }
        set(list, for: section)
    }

    public func add(_ card: ExplorerCardID, to section: DaySection) {
        var list = cards(for: section)
        guard !list.contains(card) else { return }
        list.append(card)
        set(list, for: section)
    }

    public func move(_ card: ExplorerCardID, delta: Int, in section: DaySection) {
        var list = cards(for: section)
        guard let idx = list.firstIndex(of: card) else { return }
        let target = idx + delta
        guard target >= 0 && target < list.count else { return }
        list.swapAt(idx, target)
        set(list, for: section)
    }

    public func reorder(dragging sourceId: ExplorerCardID, onto targetId: ExplorerCardID, in section: DaySection) {
        guard sourceId != targetId else { return }
        var list = cards(for: section)
        guard let from = list.firstIndex(of: sourceId),
              let to = list.firstIndex(of: targetId) else { return }
        let item = list.remove(at: from)
        list.insert(item, at: to)
        set(list, for: section)
    }

    public func reset(section: DaySection) {
        set(ExplorerCardID.defaults(for: section), for: section)
    }

    public func resetAll() {
        for sec in DaySection.allCases {
            reset(section: sec)
        }
    }

    private func set(_ cards: [ExplorerCardID], for section: DaySection) {
        visibleBySection[section] = cards
        UserDefaults.standard.set(cards.map(\.rawValue), forKey: "freering.cardLayout.\(section.rawValue)")
    }

    private static func load(section: DaySection) -> [ExplorerCardID] {
        guard let raw = UserDefaults.standard.stringArray(forKey: "freering.cardLayout.\(section.rawValue)") else {
            return ExplorerCardID.defaults(for: section)
        }
        var decoded = raw.compactMap { ExplorerCardID(rawValue: $0) }
        if section == .sleep && !UserDefaults.standard.bool(forKey: "freering.cardLayout.migratedSdnnV1") {
            UserDefaults.standard.set(true, forKey: "freering.cardLayout.migratedSdnnV1")
            if !decoded.contains(.sleepOvernightHrvSdnn) {
                decoded.append(.sleepOvernightHrvSdnn)
                UserDefaults.standard.set(decoded.map(\.rawValue), forKey: "freering.cardLayout.\(section.rawValue)")
            }
        }
        return decoded.isEmpty ? ExplorerCardID.defaults(for: section) : decoded
    }
}

public enum CardInfoCatalog {
    public static func info(for card: ExplorerCardID, profile: UserBiometricsProfile) -> CardInfoContent {
        let age = profile.ageYears
        let sex = profile.biologicalSex
        let bmi = profile.bmi
        let rmssdRange: String = {
            if age < 30 { return "40–85 ms" }
            if age < 45 { return "30–65 ms" }
            if age < 60 { return "22–52 ms" }
            return "16–40 ms"
        }()
        let sdnnRange: String = {
            if age < 30 { return "55–110 ms" }
            if age < 45 { return "45–90 ms" }
            if age < 60 { return "35–75 ms" }
            return "28–60 ms"
        }()
        let rhrRange: String = sex == .female ? "52–68 bpm" : "48–64 bpm"
        let bmrApprox = Int((sex == .female
            ? (14.818 * profile.weightKg + 486.6)
            : (15.057 * profile.weightKg + 692.2)).rounded())
        let stepGoal = age >= 65 ? "6,500–8,500" : "8,000–10,000"

        switch card {
        case .overviewBiomarkers:
            return CardInfoContent(
                title: "Daily Biomarkers & Summary",
                summary: "Snapshot of your overnight sleep duration, lowest resting heart rate, overnight HRV recovery, daily steps, nocturnal skin temperature, and active burn.",
                expectedRange: "For age \(age) (\(sex.label)): typical sleeping lowest HR \(rhrRange), RMSSD HRV \(rmssdRange), sleep 7–9h, and \(stepGoal) daily steps.",
                lifestyleNotes: "Consistent bedtimes, daytime movement, avoiding alcohol near sleep, and cool room temperatures strongly improve recovery balance."
            )
        case .overviewRecoveryHrv, .sleepOvernightHrvSwitchable:
            return CardInfoContent(
                title: "Sleep HRV (RMSSD · Recommended for Ring)",
                summary: "5-minute nocturnal RMSSD measures rapid beat-to-beat parasympathetic vagal recovery. RMSSD is the right metric for Oura ring optical IBIs because it is natively robust to short windows, motion gaps, and slow HR drift across sleep cycles.",
                expectedRange: "At age \(age), overnight RMSSD is typically \(rmssdRange); compare primarily against your own 14-night rolling median rather than single nights or SDNN.",
                lifestyleNotes: "High evening training load, alcohol, late heavy meals, dehydration, fever, or stress often suppress RMSSD and raise resting HR overnight."
            )
        case .sleepOvernightHrvSdnn:
            return CardInfoContent(
                title: "Overnight HRV — SDNN (Secondary / Watch Comparison)",
                summary: "5-minute nocturnal SDNN captures overall interval standard deviation. Because slow heart-rate shifts, sleep-stage swings, and optical packet gaps inflate or distort short-window SDNN, SDNN is NOT recommended as your primary ring recovery metric.",
                expectedRange: "At age \(age), 5-min nocturnal SDNN typically ranges \(sdnnRange). Provided separately here purely for cross-checking against Apple Watch / Apple Health (.heartRateVariabilitySDNN).",
                lifestyleNotes: "For true autonomic recovery tracking from a smart ring, rely on the Sleep HRV (RMSSD) card above."
            )
        case .overviewHypnogram, .sleepHypnogram:
            return CardInfoContent(
                title: "Sleep Hypnogram",
                summary: "30-second sleep stages spanning from evening sleep onset through morning wake (plus any daytime naps), with Deep, Core/Light, REM, and Awake tiers.",
                expectedRange: "Typical healthy distribution: ~15–23% Deep (physical restoration), ~20–25% REM (memory/mood), ~50–60% Core/Light, >= 85% efficiency.",
                lifestyleNotes: "Deep sleep front-loads earlier in the night; REM concentrates toward early morning. Morning sunlight and regular wake times anchor both."
            )
        case .sleepArchitecture:
            return CardInfoContent(
                title: "Sleep Architecture & Efficiency",
                summary: "Total time asleep, sleep efficiency (% of bedtime spent asleep), stage balance, and breathing disturbance estimate across your sleep window.",
                expectedRange: "Adults typically thrive with 7h–9h sleep, >= 85% sleep efficiency, and breathing index <= 5 events/hr.",
                lifestyleNotes: "Side sleeping, nasal patency, avoiding sedatives before bed, and keeping your bedroom cool (~18°C) support deep, uninterrupted sleep."
            )
        case .sleepOvernightHrCurve:
            return CardInfoContent(
                title: "Overnight Heart Rate & Nadir",
                summary: "Tracks how quickly your heart rate drops into rest after sleep onset and when it reaches its overnight minimum (nadir) before waking.",
                expectedRange: "Expected sleeping nadir at age \(age) (\(sex.label)): \(rhrRange). Ideal timing is reaching your lowest HR in the first half to middle of the night.",
                lifestyleNotes: "A late HR nadir ('hammock' vs late ramp-down) frequently reflects late dinner, alcohol, high evening stress, or late intense workouts."
            )
        case .sleepTempBreathSpo2:
            return CardInfoContent(
                title: "Sleep Temp, Breath Rate & SpO2",
                summary: "Nocturnal peripheral skin temperature trend inside the sleep window, respiratory rate (breaths/min), and blood oxygen saturation.",
                expectedRange: "Resting breath rate: 12–20 rpm (stable +/- 1 rpm night-to-night); SpO2: 95–100%; skin temperature variation: within +/- 0.35°C of your baseline.",
                lifestyleNotes: "Sustained skin temp rises (+0.5°C+) or elevated breath rate can reflect viral immune load, menstrual cycle phase, or overtraining."
            )
        case .sleepNaps:
            return CardInfoContent(
                title: "Daytime Naps & Rest Periods",
                summary: "Captures sleep sessions >= 15 minutes occurring after morning wake up to the next 04:00 AM day boundary.",
                expectedRange: "Short power naps (15–30 min) restore alertness without sleep inertia; longer naps (60–90 min) can complement restricted overnight sleep.",
                lifestyleNotes: "Napping after ~15:00 can reduce nighttime sleep pressure and delay Deep sleep onset."
            )
        case .overviewMovementSummary, .activitySummary:
            return CardInfoContent(
                title: "Movement, Zones & Energy",
                summary: "Combines daily step counts, active burn above your resting metabolic rate, sedentary vs active zones, and detected off-finger non-wear minutes.",
                expectedRange: "Target \(stepGoal) steps/day. Estimated resting energy for \(Int(profile.weightKg)) kg (\(String(format: "%.1f", bmi)) BMI) is ~\(bmrApprox) kcal/24h plus active calories.",
                lifestyleNotes: "Breaking up multi-hour sitting blocks with 2–5 min walking bursts improves glucose regulation independently of workouts."
            )
        case .activityStepsTimeline, .activityHourlyCadence:
            return CardInfoContent(
                title: "Steps & Hourly Distribution",
                summary: "Shows when movement accumulated across your day in short intervals and 24-hour buckets (00:00–23:59).",
                expectedRange: "Spreading 250+ steps across most waking hours minimizes prolonged sedentary stagnation toward your \(stepGoal) step target.",
                lifestyleNotes: "Tap or drag across any bar to inspect exact step counts for that window."
            )
        case .activityMetIntensity:
            return CardInfoContent(
                title: "MET Activity Intensity",
                summary: "Metabolic Equivalent of Task per minute: ~1.0 resting/sitting, 1.5–2.9 light housework/strolling, 3.0–5.9 brisk walking/cycling, >= 6.0 vigorous exertion.",
                expectedRange: "Aim for >= 150 min/week moderate (3–5.9 MET) or >= 75 min/week vigorous (6+ MET) cardiovascular movement.",
                lifestyleNotes: "Tap any point on the curve to check intensity at that exact minute."
            )
        case .vitalsDaytimeGrid, .vitalsDaytimeHrHrvChart:
            return CardInfoContent(
                title: "Daytime Vitals & Stress Balance",
                summary: "5-minute daytime HR, daytime HRV, cumulative stressed vs restorative physiological minutes, and multi-biomarker strain index.",
                expectedRange: "Quiet seated daytime HR typically sits 5–20 bpm above sleeping nadir; daytime HRV \(rmssdRange) varies with posture, breathing, and cognitive load.",
                lifestyleNotes: "Physiological 'stress' reflects autonomic arousal (even from workouts or caffeine), balanced by restorative low-HR/high-HRV parasympathetic pauses."
            )
        case .vitalsPersonalBaselines, .vitalsUserBiometrics:
            return CardInfoContent(
                title: "Personal Rolling Baselines & Profile",
                summary: "Compares each night's Resting HR, Sleep HRV, Skin Temperature, Breath Rate, and Sleep Duration against your own trailing 14-day median (rather than generic population averages).",
                expectedRange: "Profile: Age \(age), \(sex.label), \(Int(profile.heightCm)) cm, \(String(format: "%.1f", profile.weightKg)) kg (BMI \(String(format: "%.1f", bmi))). Baselines stabilize after 7 nights.",
                lifestyleNotes: "Update age, height, or weight in Settings or here whenever your fitness or profile changes meaningfully."
            )
        }
    }
}

public struct EditableCardContainer<Content: View>: View {
    let cardId: ExplorerCardID
    let section: DaySection
    let isEditing: Bool
    @ObservedObject var layoutStore: CardLayoutStore
    @ViewBuilder let content: () -> Content

    public var body: some View {
        let cards = layoutStore.cards(for: section)
        let index = cards.firstIndex(of: cardId) ?? 0

        VStack(spacing: 6) {
            if isEditing {
                HStack(spacing: 10) {
                    Button(role: .destructive) {
                        withAnimation { layoutStore.remove(cardId, from: section) }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)

                    Image(systemName: "line.3.horizontal")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text(cardId.displayName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)

                    Spacer()

                    Button {
                        withAnimation { layoutStore.move(cardId, delta: -1, in: section) }
                    } label: {
                        Image(systemName: "chevron.up.circle")
                            .font(.subheadline)
                    }
                    .disabled(index <= 0)

                    Button {
                        withAnimation { layoutStore.move(cardId, delta: 1, in: section) }
                    } label: {
                        Image(systemName: "chevron.down.circle")
                            .font(.subheadline)
                    }
                    .disabled(index >= cards.count - 1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            content()
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(isEditing ? Color.accentColor.opacity(0.6) : Color.clear, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                )
        }
        .if(isEditing) { view in
            view
                .draggable(cardId.rawValue)
                .dropDestination(for: String.self) { items, _ in
                    guard let first = items.first, let sourceId = ExplorerCardID(rawValue: first) else { return false }
                    withAnimation(.spring(response: 0.25)) {
                        layoutStore.reorder(dragging: sourceId, onto: cardId, in: section)
                    }
                    return true
                }
        }
    }
}

private extension View {
    @ViewBuilder
    func `if`<Transformed: View>(_ condition: Bool, transform: (Self) -> Transformed) -> some View {
        if condition { transform(self) } else { self }
    }
}
