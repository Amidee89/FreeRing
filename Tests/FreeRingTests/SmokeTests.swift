import XCTest
import SwiftUI
import UIKit
import FreeRingProtocol
import FreeRingCore
@testable import FreeRing

final class SmokeTests: XCTestCase {
    func testModuleVersions() {
        XCTAssertEqual(FreeRingProtocolInfo.version, "1.0.0")
        XCTAssertEqual(FreeRingCoreInfo.version, "1.0.0")
    }

    func testAppIconAssetMappingAndBundleRegistration() throws {
        XCTAssertEqual(AppIconPreset.allCases.count, 8)
        XCTAssertTrue(AppIconPreset.allCases.contains(.lilacPop))
        XCTAssertTrue(AppIconPreset.allCases.contains(.lilacRing))
        XCTAssertTrue(AppIconPreset.allCases.contains(.nightLilac))
        XCTAssertTrue(AppIconPreset.allCases.contains(.lilacCloud))

        let iconsDict = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any])
        let primaryIcon = try XCTUnwrap(iconsDict["CFBundlePrimaryIcon"] as? [String: Any])
        XCTAssertEqual(primaryIcon["CFBundleIconName"] as? String, "AppIcon")

        let alternateIcons = try XCTUnwrap(iconsDict["CFBundleAlternateIcons"] as? [String: Any])
        XCTAssertEqual(alternateIcons.count, AppIconPreset.allCases.count - 1)

        for preset in AppIconPreset.allCases {
            let assetName = preset.assetName
            XCTAssertEqual(AppIconPreset.from(assetName: assetName), preset)

            if preset == .classic {
                XCTAssertNil(assetName)
            } else {
                let unwrappedName = try XCTUnwrap(assetName)
                XCTAssertNotNil(alternateIcons[unwrappedName], "Missing alternate icon \(unwrappedName) in Info.plist")
            }
        }
    }

    @MainActor
    func testAppIconManagerSelectionState() {
        let manager = AppIconManager.shared
        manager.syncFromSystem()
        let savedOriginal = manager.selectedPreset
        defer { manager.selectedPreset = savedOriginal }

        XCTAssertEqual(manager.selectedPreset, manager.activePreset)
        XCTAssertFalse(manager.hasPendingChanges)

        manager.selectedPreset = .lilacRing
        XCTAssertTrue(manager.hasPendingChanges)

        manager.selectedPreset = savedOriginal
        XCTAssertFalse(manager.hasPendingChanges)
    }

    @MainActor
    func testVectorIconRendersDistinctPresetsAndAppearances() throws {
        let lightClassic = ImageRenderer(
            content: FreeRingVectorIconView(palette: AppIconPreset.classic.palette(for: .light))
                .frame(width: 128, height: 128)
        )
        let darkClassic = ImageRenderer(
            content: FreeRingVectorIconView(palette: AppIconPreset.classic.palette(for: .dark))
                .frame(width: 128, height: 128)
        )
        let lightLilacRing = ImageRenderer(
            content: FreeRingVectorIconView(palette: AppIconPreset.lilacRing.palette(for: .light))
                .frame(width: 128, height: 128)
        )

        let lightClassicBytes = try XCTUnwrap(XCTUnwrap(lightClassic.cgImage).dataProvider?.data as Data?)
        let darkClassicBytes = try XCTUnwrap(XCTUnwrap(darkClassic.cgImage).dataProvider?.data as Data?)
        let lilacRingBytes = try XCTUnwrap(XCTUnwrap(lightLilacRing.cgImage).dataProvider?.data as Data?)
        XCTAssertNotEqual(lightClassicBytes, darkClassicBytes)
        XCTAssertNotEqual(lightClassicBytes, lilacRingBytes)
    }

    func testOnboardingBiometricsParserValidation() {
        var base = UserBiometricsProfile()
        base.ringGeneration = 4
        base.ringSize = 9

        let valid = OnboardingBiometricsParser.validatedProfile(
            base: base,
            ageYears: 31,
            biologicalSex: .female,
            heightText: "168,5",
            weightText: "62.4"
        )
        XCTAssertEqual(valid?.ageYears, 31)
        XCTAssertEqual(valid?.biologicalSex, .female)
        XCTAssertEqual(valid?.heightCm ?? 0, 168.5, accuracy: 0.001)
        XCTAssertEqual(valid?.weightKg ?? 0, 62.4, accuracy: 0.001)
        XCTAssertEqual(valid?.ringGeneration, 4)
        XCTAssertEqual(valid?.ringSize, 9)

        XCTAssertNil(OnboardingBiometricsParser.validatedProfile(
            base: base,
            ageYears: 31,
            biologicalSex: .male,
            heightText: "80",
            weightText: "70"
        ))
        XCTAssertNil(OnboardingBiometricsParser.validatedProfile(
            base: base,
            ageYears: 31,
            biologicalSex: .male,
            heightText: "175",
            weightText: "abc"
        ))
        XCTAssertNil(OnboardingBiometricsParser.validatedProfile(
            base: base,
            ageYears: 31,
            biologicalSex: .male,
            heightText: "175",
            weightText: "320"
        ))
        XCTAssertEqual(OnboardingBiometricsParser.formatDecimal(175.0), "175")
        XCTAssertEqual(OnboardingBiometricsParser.formatDecimal(72.5), "72.5")
    }

    @MainActor
    func testOnboardingStepPersistenceAndExistingProfileCompatibility() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("freering_onboarding_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let freshDBURL = tempDir.appendingPathComponent("fresh.sqlite3")
        let freshStore = try RingStore(databaseURL: freshDBURL)
        await freshStore.loadInitialDatabaseState()
        XCTAssertEqual(freshStore.onboardingStep, .biometrics)
        XCTAssertFalse(freshStore.hasAttachedRing)

        let updatedBio = UserBiometricsProfile(
            ageYears: 28,
            biologicalSex: .female,
            heightCm: 165,
            weightKg: 58,
            ringGeneration: 4,
            ringSize: 7
        )
        await freshStore.completeBiometricsOnboarding(with: updatedBio)
        XCTAssertEqual(freshStore.onboardingStep, .ringEnrollmentCheck)
        XCTAssertEqual(freshStore.biometricsProfile, updatedBio)

        let reloadedEnrollmentStore = try RingStore(databaseURL: freshDBURL)
        XCTAssertEqual(reloadedEnrollmentStore.onboardingStep, .ringEnrollmentCheck)
        XCTAssertEqual(reloadedEnrollmentStore.biometricsProfile, updatedBio)

        reloadedEnrollmentStore.returnToBiometricsOnboarding()
        XCTAssertEqual(reloadedEnrollmentStore.onboardingStep, .biometrics)
        reloadedEnrollmentStore.reopenEnrollmentCheck()
        XCTAssertEqual(reloadedEnrollmentStore.onboardingStep, .ringEnrollmentCheck)
        reloadedEnrollmentStore.completeEnrollmentCheck()
        XCTAssertEqual(reloadedEnrollmentStore.onboardingStep, .complete)
        XCTAssertFalse(reloadedEnrollmentStore.hasAttachedRing)

        try await Task.sleep(for: .milliseconds(100))
        let reloadedCompleteStore = try RingStore(databaseURL: freshDBURL)
        XCTAssertEqual(reloadedCompleteStore.onboardingStep, .complete)
        XCTAssertFalse(reloadedCompleteStore.hasAttachedRing)

        // Existing database with a paired ring skips onboarding automatically even without an explicit flag.
        let existingDBURL = tempDir.appendingPathComponent("existing.sqlite3")
        let existingDB = try SQLiteStore(databaseURL: existingDBURL)
        let profile = StoredRingProfile(peripheralId: UUID().uuidString, displayName: "Existing Ring")
        try await existingDB.upsertProfile(profile)

        let existingStore = try RingStore(databaseURL: existingDBURL)
        XCTAssertEqual(existingStore.onboardingStep, .complete)
        XCTAssertTrue(existingStore.hasAttachedRing)

        // Unpairing that existing ring keeps onboarding complete so the user goes straight to the pair card.
        await existingStore.removeLocalProfile(profile)
        XCTAssertFalse(existingStore.hasAttachedRing)
        let afterUnpairStore = try RingStore(databaseURL: existingDBURL)
        XCTAssertEqual(afterUnpairStore.onboardingStep, .complete)
        XCTAssertFalse(afterUnpairStore.hasAttachedRing)
    }
}
