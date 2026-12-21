import SwiftUI
import UIKit

public struct AppIconPalette: Equatable, Sendable {
    public let backgroundTop: Color
    public let backgroundBottom: Color
    public let ring: Color
    public let sunglasses: Color
    public let skateboard: Color
    public let wheelsAndLines: Color
    public let glare: Color

    public init(
        background: Color,
        ring: Color,
        sunglasses: Color,
        skateboard: Color,
        wheelsAndLines: Color,
        glare: Color
    ) {
        self.backgroundTop = background
        self.backgroundBottom = background
        self.ring = ring
        self.sunglasses = sunglasses
        self.skateboard = skateboard
        self.wheelsAndLines = wheelsAndLines
        self.glare = glare
    }

    public init(
        backgroundTop: Color,
        backgroundBottom: Color,
        ring: Color,
        sunglasses: Color,
        skateboard: Color,
        wheelsAndLines: Color,
        glare: Color
    ) {
        self.backgroundTop = backgroundTop
        self.backgroundBottom = backgroundBottom
        self.ring = ring
        self.sunglasses = sunglasses
        self.skateboard = skateboard
        self.wheelsAndLines = wheelsAndLines
        self.glare = glare
    }
}

public enum AppIconPreset: String, CaseIterable, Identifiable, Sendable {
    case classic
    case lilacPop = "lilac-pop"
    case lilacRing = "lilac-ring"
    case nightLilac = "night-lilac"
    case lilacCloud = "lilac-cloud"
    case sky
    case mint
    case peach

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classic: return "Classic"
        case .lilacPop: return "Lilac Pop"
        case .lilacRing: return "Lilac Ring"
        case .nightLilac: return "Night Lilac"
        case .lilacCloud: return "Lilac Cloud"
        case .sky: return "Sky"
        case .mint: return "Mint"
        case .peach: return "Peach"
        }
    }

    public var assetName: String? {
        switch self {
        case .classic: return nil
        default: return "AppIcon-\(rawValue)"
        }
    }

    public static func from(assetName: String?) -> AppIconPreset {
        guard let assetName else { return .classic }
        let prefix = "AppIcon-"
        guard assetName.hasPrefix(prefix) else { return .classic }
        let suffix = String(assetName.dropFirst(prefix.count))
        return AppIconPreset(rawValue: suffix) ?? .classic
    }

    private static let darkTop = Self.hex(0x222226)
    private static let darkBottom = Self.hex(0x0D0D10)
    private static let ink = Self.hex(0x11100C)
    private static let darkGlare = Self.hex(0x18181B)
    private static let warmGlare = Self.hex(0xFEF3DF)
    private static let darkWhite = Self.hex(0xF4F4F6)
    private static let darkSilver = Self.hex(0xD4D4D8)

    public func palette(for colorScheme: ColorScheme) -> AppIconPalette {
        colorScheme == .dark ? darkPalette : lightPalette
    }

    public var lightPalette: AppIconPalette {
        switch self {
        case .classic:
            return AppIconPalette(background: Self.hex(0xFCCB04), ring: Self.ink, sunglasses: Self.ink, skateboard: Self.hex(0xEA0522), wheelsAndLines: Self.ink, glare: Self.warmGlare)
        case .lilacPop:
            return AppIconPalette(background: Self.hex(0xCFA8F5), ring: Self.ink, sunglasses: Self.ink, skateboard: Self.hex(0xEA0522), wheelsAndLines: Self.ink, glare: Self.warmGlare)
        case .lilacRing:
            return AppIconPalette(background: .white, ring: Self.hex(0xB78AF2), sunglasses: Self.ink, skateboard: Self.hex(0x0D9488), wheelsAndLines: Self.ink, glare: Self.warmGlare)
        case .nightLilac:
            return AppIconPalette(background: Self.hex(0x16141C), ring: Self.hex(0xCFA8F5), sunglasses: Self.hex(0xF8F7FC), skateboard: Self.hex(0xFCCB04), wheelsAndLines: Self.hex(0xE6E2F0), glare: Self.hex(0x16141C))
        case .lilacCloud:
            return AppIconPalette(background: Self.hex(0xCFA8F5), ring: .white, sunglasses: Self.ink, skateboard: Self.hex(0x2563EB), wheelsAndLines: Self.ink, glare: Self.warmGlare)
        case .sky:
            return AppIconPalette(background: Self.hex(0x7DD3FC), ring: Self.ink, sunglasses: Self.ink, skateboard: Self.hex(0xFCCB04), wheelsAndLines: Self.ink, glare: Self.warmGlare)
        case .mint:
            return AppIconPalette(background: Self.hex(0x6EE7B7), ring: Self.ink, sunglasses: Self.ink, skateboard: Self.hex(0xF97316), wheelsAndLines: Self.ink, glare: Self.warmGlare)
        case .peach:
            return AppIconPalette(background: Self.hex(0xFDBA74), ring: Self.ink, sunglasses: Self.ink, skateboard: Self.hex(0x9333EA), wheelsAndLines: Self.ink, glare: Self.warmGlare)
        }
    }

    public var darkPalette: AppIconPalette {
        switch self {
        case .classic:
            return AppIconPalette(backgroundTop: Self.darkTop, backgroundBottom: Self.darkBottom, ring: Self.hex(0xFCCB04), sunglasses: Self.darkWhite, skateboard: Self.hex(0xEA0522), wheelsAndLines: Self.darkSilver, glare: Self.darkGlare)
        case .lilacPop:
            return AppIconPalette(backgroundTop: Self.darkTop, backgroundBottom: Self.darkBottom, ring: Self.hex(0xCFA8F5), sunglasses: Self.darkWhite, skateboard: Self.hex(0xEA0522), wheelsAndLines: Self.darkSilver, glare: Self.darkGlare)
        case .lilacRing:
            return AppIconPalette(backgroundTop: Self.darkTop, backgroundBottom: Self.darkBottom, ring: Self.hex(0xC49BF7), sunglasses: Self.darkWhite, skateboard: Self.hex(0x14B8A6), wheelsAndLines: Self.darkSilver, glare: Self.darkGlare)
        case .nightLilac:
            return AppIconPalette(backgroundTop: Self.darkTop, backgroundBottom: Self.darkBottom, ring: Self.hex(0xCFA8F5), sunglasses: Self.hex(0xF8F7FC), skateboard: Self.hex(0xFCCB04), wheelsAndLines: Self.hex(0xE6E2F0), glare: Self.hex(0x16141C))
        case .lilacCloud:
            return AppIconPalette(backgroundTop: Self.darkTop, backgroundBottom: Self.darkBottom, ring: .white, sunglasses: Self.hex(0xCFA8F5), skateboard: Self.hex(0x3B82F6), wheelsAndLines: Self.darkSilver, glare: Self.darkGlare)
        case .sky:
            return AppIconPalette(backgroundTop: Self.darkTop, backgroundBottom: Self.darkBottom, ring: Self.hex(0x7DD3FC), sunglasses: Self.darkWhite, skateboard: Self.hex(0xFCCB04), wheelsAndLines: Self.darkSilver, glare: Self.darkGlare)
        case .mint:
            return AppIconPalette(backgroundTop: Self.darkTop, backgroundBottom: Self.darkBottom, ring: Self.hex(0x6EE7B7), sunglasses: Self.darkWhite, skateboard: Self.hex(0xF97316), wheelsAndLines: Self.darkSilver, glare: Self.darkGlare)
        case .peach:
            return AppIconPalette(backgroundTop: Self.darkTop, backgroundBottom: Self.darkBottom, ring: Self.hex(0xFDBA74), sunglasses: Self.darkWhite, skateboard: Self.hex(0xB57AF7), wheelsAndLines: Self.darkSilver, glare: Self.darkGlare)
        }
    }

    private static func hex(_ value: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0,
            opacity: 1
        )
    }
}

@MainActor
public final class AppIconManager: ObservableObject {
    public static let shared = AppIconManager()

    @Published public var selectedPreset: AppIconPreset
    @Published public private(set) var activePreset: AppIconPreset
    @Published public private(set) var isUpdating: Bool = false
    @Published public var lastError: String?

    public var hasPendingChanges: Bool {
        selectedPreset != activePreset
    }

    public var isDefaultSelection: Bool {
        selectedPreset == .classic && activePreset == .classic
    }

    public var supportsAlternateIcons: Bool {
        UIApplication.shared.supportsAlternateIcons
    }

    private init() {
        let current = AppIconPreset.from(assetName: UIApplication.shared.alternateIconName)
        self.activePreset = current
        self.selectedPreset = current
    }

    public func syncFromSystem() {
        let hadPending = hasPendingChanges
        let current = AppIconPreset.from(assetName: UIApplication.shared.alternateIconName)
        activePreset = current
        if !hadPending {
            selectedPreset = current
        }
    }

    public func applySelectedIcon() async {
        await apply(selectedPreset)
    }

    public func resetToDefault() async {
        selectedPreset = .classic
        await apply(.classic)
    }

    public func apply(_ preset: AppIconPreset) async {
        let targetName = preset.assetName
        selectedPreset = preset
        lastError = nil

        guard UIApplication.shared.supportsAlternateIcons else {
            lastError = "Alternate app icons are not supported on this device."
            return
        }

        if UIApplication.shared.alternateIconName == targetName {
            activePreset = preset
            return
        }

        isUpdating = true
        defer { isUpdating = false }

        do {
            try await UIApplication.shared.setAlternateIconName(targetName)
            activePreset = preset
        } catch {
            lastError = error.localizedDescription
        }
    }
}

/// Vector SwiftUI rendering matching Resources/AppIcon.svg on a 1024x1024 coordinate space.
public struct FreeRingVectorIconView: View {
    public let palette: AppIconPalette

    public init(palette: AppIconPalette) {
        self.palette = palette
    }

    public var body: some View {
        Canvas { context, size in
            let scaleX = size.width / 1024.0
            let scaleY = size.height / 1024.0
            context.scaleBy(x: scaleX, y: scaleY)

            let bgRect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
            let isSolid = palette.backgroundTop == palette.backgroundBottom
            if isSolid {
                context.fill(Path(bgRect), with: .color(palette.backgroundTop))
            } else {
                let gradient = Gradient(colors: [palette.backgroundTop, palette.backgroundBottom])
                context.fill(
                    Path(bgRect),
                    with: .linearGradient(gradient, startPoint: CGPoint(x: 512, y: 0), endPoint: CGPoint(x: 512, y: 1024))
                )
            }

            // Skateboard wheels (behind deck)
            context.fill(Self.wheelsPath, with: .color(palette.wheelsAndLines), style: FillStyle(eoFill: true))

            // Skateboard deck
            context.fill(Self.skateboardPath, with: .color(palette.skateboard))

            // Ring body with clean sunglasses cutout (reveals gradient or solid background underneath)
            context.drawLayer { layerCtx in
                layerCtx.fill(Self.ringPath, with: .color(palette.ring), style: FillStyle(eoFill: true))
                layerCtx.blendMode = .destinationOut
                layerCtx.stroke(
                    Self.sunglassesPath,
                    with: .color(.black),
                    style: StrokeStyle(lineWidth: 22, lineCap: .round, lineJoin: .round)
                )
                layerCtx.fill(Self.sunglassesPath, with: .color(.black))
            }

            // Sunglasses frame
            context.fill(Self.sunglassesPath, with: .color(palette.sunglasses))

            // Lens glare highlights
            context.stroke(
                Self.glarePath,
                with: .color(palette.glare),
                style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
            )
            context.fill(Self.glarePath, with: .color(palette.glare))

            // Motion speed streaks
            context.fill(Self.speedLinesPath, with: .color(palette.wheelsAndLines))
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private static let wheelsPath: Path = {
        var p = Path()
        p.addEllipse(in: CGRect(x: 285, y: 798, width: 140, height: 124))
        p.addEllipse(in: CGRect(x: 334, y: 839, width: 42, height: 40))
        p.addEllipse(in: CGRect(x: 702, y: 713, width: 140, height: 126))
        p.addEllipse(in: CGRect(x: 751, y: 753, width: 42, height: 40))
        return p
    }()

    private static let skateboardPath: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 197, y: 754))
        p.addCurve(to: CGPoint(x: 256, y: 709), control1: CGPoint(x: 197, y: 724), control2: CGPoint(x: 224, y: 708))
        p.addCurve(to: CGPoint(x: 318, y: 734), control1: CGPoint(x: 282, y: 709), control2: CGPoint(x: 294, y: 725))
        p.addCurve(to: CGPoint(x: 456, y: 724), control1: CGPoint(x: 348, y: 744), control2: CGPoint(x: 396, y: 735))
        p.addCurve(to: CGPoint(x: 578, y: 718), control1: CGPoint(x: 492, y: 720), control2: CGPoint(x: 528, y: 728))
        p.addCurve(to: CGPoint(x: 762, y: 644), control1: CGPoint(x: 638, y: 705), control2: CGPoint(x: 704, y: 678))
        p.addCurve(to: CGPoint(x: 874, y: 567), control1: CGPoint(x: 806, y: 618), control2: CGPoint(x: 836, y: 570))
        p.addCurve(to: CGPoint(x: 907, y: 621), control1: CGPoint(x: 902, y: 565), control2: CGPoint(x: 916, y: 588))
        p.addCurve(to: CGPoint(x: 816, y: 709), control1: CGPoint(x: 893, y: 668), control2: CGPoint(x: 861, y: 694))
        p.addCurve(to: CGPoint(x: 614, y: 758), control1: CGPoint(x: 752, y: 731), control2: CGPoint(x: 684, y: 743))
        p.addCurve(to: CGPoint(x: 314, y: 814), control1: CGPoint(x: 516, y: 779), control2: CGPoint(x: 412, y: 802))
        p.addCurve(to: CGPoint(x: 197, y: 754), control1: CGPoint(x: 254, y: 821), control2: CGPoint(x: 198, y: 796))
        p.closeSubpath()
        return p
    }()

    private static let ringPath: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 524, y: 107))
        p.addCurve(to: CGPoint(x: 814, y: 412), control1: CGPoint(x: 690, y: 107), control2: CGPoint(x: 814, y: 242))
        p.addCurve(to: CGPoint(x: 514, y: 725), control1: CGPoint(x: 814, y: 584), control2: CGPoint(x: 682, y: 725))
        p.addCurve(to: CGPoint(x: 226, y: 420), control1: CGPoint(x: 350, y: 725), control2: CGPoint(x: 226, y: 588))
        p.addCurve(to: CGPoint(x: 524, y: 107), control1: CGPoint(x: 226, y: 246), control2: CGPoint(x: 358, y: 107))
        p.closeSubpath()

        p.move(to: CGPoint(x: 524, y: 204))
        p.addCurve(to: CGPoint(x: 336, y: 414), control1: CGPoint(x: 418, y: 204), control2: CGPoint(x: 336, y: 298))
        p.addCurve(to: CGPoint(x: 520, y: 610), control1: CGPoint(x: 336, y: 524), control2: CGPoint(x: 416, y: 610))
        p.addCurve(to: CGPoint(x: 706, y: 412), control1: CGPoint(x: 624, y: 610), control2: CGPoint(x: 706, y: 524))
        p.addCurve(to: CGPoint(x: 524, y: 204), control1: CGPoint(x: 706, y: 296), control2: CGPoint(x: 628, y: 204))
        p.closeSubpath()
        return p
    }()

    private static let sunglassesPath: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 229, y: 258))
        p.addCurve(to: CGPoint(x: 266, y: 238), control1: CGPoint(x: 228, y: 242), control2: CGPoint(x: 236, y: 240))
        p.addCurve(to: CGPoint(x: 466, y: 237), control1: CGPoint(x: 336, y: 234), control2: CGPoint(x: 418, y: 232))
        p.addCurve(to: CGPoint(x: 550, y: 237), control1: CGPoint(x: 502, y: 240), control2: CGPoint(x: 524, y: 243))
        p.addCurve(to: CGPoint(x: 774, y: 186), control1: CGPoint(x: 608, y: 221), control2: CGPoint(x: 704, y: 191))
        p.addCurve(to: CGPoint(x: 807, y: 210), control1: CGPoint(x: 800, y: 184), control2: CGPoint(x: 809, y: 189))
        p.addCurve(to: CGPoint(x: 790, y: 238), control1: CGPoint(x: 806, y: 226), control2: CGPoint(x: 799, y: 232))
        p.addCurve(to: CGPoint(x: 782, y: 256), control1: CGPoint(x: 786, y: 240), control2: CGPoint(x: 785, y: 247))
        p.addCurve(to: CGPoint(x: 658, y: 362), control1: CGPoint(x: 763, y: 312), control2: CGPoint(x: 728, y: 356))
        p.addCurve(to: CGPoint(x: 548, y: 296), control1: CGPoint(x: 596, y: 367), control2: CGPoint(x: 568, y: 334))
        p.addCurve(to: CGPoint(x: 508, y: 298), control1: CGPoint(x: 538, y: 278), control2: CGPoint(x: 520, y: 278))
        p.addCurve(to: CGPoint(x: 396, y: 389), control1: CGPoint(x: 484, y: 342), control2: CGPoint(x: 460, y: 388))
        p.addCurve(to: CGPoint(x: 258, y: 302), control1: CGPoint(x: 324, y: 390), control2: CGPoint(x: 284, y: 352))
        p.addCurve(to: CGPoint(x: 245, y: 290), control1: CGPoint(x: 254, y: 294), control2: CGPoint(x: 250, y: 291))
        p.addCurve(to: CGPoint(x: 229, y: 258), control1: CGPoint(x: 234, y: 289), control2: CGPoint(x: 230, y: 278))
        p.closeSubpath()
        return p
    }()

    private static let glarePath: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 366, y: 263))
        p.addLine(to: CGPoint(x: 390, y: 263))
        p.addLine(to: CGPoint(x: 348, y: 331))
        p.addLine(to: CGPoint(x: 325, y: 331))
        p.closeSubpath()

        p.move(to: CGPoint(x: 727, y: 222))
        p.addLine(to: CGPoint(x: 751, y: 222))
        p.addLine(to: CGPoint(x: 705, y: 297))
        p.addLine(to: CGPoint(x: 682, y: 297))
        p.closeSubpath()
        return p
    }()

    private static let speedLinesPath: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 60, y: 688))
        p.addCurve(to: CGPoint(x: 66, y: 681), control1: CGPoint(x: 58, y: 686), control2: CGPoint(x: 60, y: 683))
        p.addLine(to: CGPoint(x: 216, y: 648))
        p.addCurve(to: CGPoint(x: 232, y: 661), control1: CGPoint(x: 228, y: 646), control2: CGPoint(x: 234, y: 653))
        p.addCurve(to: CGPoint(x: 211, y: 674), control1: CGPoint(x: 230, y: 669), control2: CGPoint(x: 222, y: 672))
        p.addLine(to: CGPoint(x: 66, y: 692))
        p.addCurve(to: CGPoint(x: 60, y: 688), control1: CGPoint(x: 62, y: 692), control2: CGPoint(x: 60, y: 690))
        p.closeSubpath()

        p.move(to: CGPoint(x: 34, y: 758))
        p.addCurve(to: CGPoint(x: 40, y: 751), control1: CGPoint(x: 32, y: 756), control2: CGPoint(x: 34, y: 753))
        p.addLine(to: CGPoint(x: 155, y: 724))
        p.addCurve(to: CGPoint(x: 171, y: 737), control1: CGPoint(x: 167, y: 722), control2: CGPoint(x: 173, y: 729))
        p.addCurve(to: CGPoint(x: 150, y: 750), control1: CGPoint(x: 169, y: 745), control2: CGPoint(x: 161, y: 748))
        p.addLine(to: CGPoint(x: 40, y: 762))
        p.addCurve(to: CGPoint(x: 34, y: 758), control1: CGPoint(x: 36, y: 762), control2: CGPoint(x: 34, y: 760))
        p.closeSubpath()
        return p
    }()
}

/// Settings section offering 8 curated FreeRing app icons with Light, Dark, and Tinted variants.
struct AppIconSettingsSection: View {
    @ObservedObject private var iconManager = AppIconManager.shared
    @Environment(\.colorScheme) private var colorScheme

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        Section {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(AppIconPreset.allCases) { preset in
                    let isSelected = iconManager.selectedPreset == preset
                    let isActive = iconManager.activePreset == preset
                    Button {
                        iconManager.selectedPreset = preset
                    } label: {
                        VStack(spacing: 6) {
                            ZStack(alignment: .topTrailing) {
                                FreeRingVectorIconView(palette: preset.palette(for: colorScheme))
                                    .frame(width: 60, height: 60)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                                    )
                                    .padding(3)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                                            .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2.5)
                                    )

                                if isActive {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption.weight(.bold))
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .green)
                                        .offset(x: 2, y: -2)
                                }
                            }

                            Text(preset.displayName)
                                .font(.caption2.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(preset.displayName)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .disabled(iconManager.isUpdating)
                }
            }
            .padding(.vertical, 6)

            HStack(spacing: 12) {
                Button {
                    Task { await iconManager.applySelectedIcon() }
                } label: {
                    if iconManager.isUpdating {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("Update App Icon", systemImage: "app.badge.checkmark")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!iconManager.hasPendingChanges || iconManager.isUpdating || !iconManager.supportsAlternateIcons)

                if !iconManager.isDefaultSelection {
                    Button("Reset") {
                        Task { await iconManager.resetToDefault() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(iconManager.isUpdating)
                }
            }
            .padding(.vertical, 2)

            if let error = iconManager.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("App Icon")
        } footer: {
            Text(
                iconManager.supportsAlternateIcons
                    ? "Includes tailored Dark Mode and iOS Tinted Home Screen appearances."
                    : "Alternate app icons are not supported on this device."
            )
        }
        .onAppear {
            iconManager.syncFromSystem()
        }
    }
}
