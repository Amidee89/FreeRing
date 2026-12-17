import XCTest
import Foundation
@testable import FreeRingProtocol
@testable import FreeRingCore

final class StorageExporterTests: XCTestCase {

    func testSQLitePersistenceAndDataExporterFormats() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("freering_test_\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = try SQLiteStore(databaseURL: tempURL)
        let profile = StoredRingProfile(
            peripheralId: "RING-TEST-001",
            serialNumber: "4TESTSERIAL",
            displayName: "FreeRing Test",
            hardwareType: "Gen 4",
            firmwareVersion: "1.2.3",
            capabilities: [CapabilityEntry(id: FeatureCapabilityId.spo2.rawValue, version: 1)]
        )
        let authKey = Data((0..<16).map { UInt8($0 + 1) })
        try await store.upsertProfile(profile, authKey: authKey)

        let loadedProfiles = try await store.listProfiles()
        XCTAssertEqual(loadedProfiles.count, 1)
        XCTAssertEqual(loadedProfiles.first?.serialNumber, "4TESTSERIAL")
        let loadedKey = await store.loadAuthKey(peripheralId: "RING-TEST-001")
        XCTAssertEqual(loadedKey, authKey)

        // Create sample sleep + activity + temp + hrv records
        let sampleDay = "2026-12-06"
        let baseMs: Int64 = 1_796_520_000_000
        let sampleRecords: [(rawBytes: Data, ringTimeMs: Int64, record: DecodedRingRecord)] = [
            (
                Data([0x6a, 0x0a, 1, 0, 0, 0, 56, 52, 48, 60, 0x20, 0x01]),
                1000,
                .sleepPeriodInfo(SleepPeriodSample(
                    timestampMs: baseMs,
                    averageHrBpm: 56, lowestHrBpm: 52, rmssdMs: 60,
                    breathRateRpm: 14.5, motionCount: 1, sleepStateCode: 0, cv: 0.05
                ))
            ),
            (
                Data([0x75, 0x06, 2, 0, 0, 0, 0x24, 0x0e]),
                2000,
                .sleepTemp(timestampMs: baseMs + 30_000, tempCelsius: 36.20)
            ),
            (
                Data([0x50, 0x08, 3, 0, 0, 0, 0x00, 15, 25, 40]),
                3000,
                .activityInfo(timestampMs: baseMs + 60_000, flags: 0, metValues: [1.5, 2.5, 4.0])
            )
        ]

        let touchedDays = try await store.insertEvents(ringId: profile.peripheralId, items: sampleRecords)
        XCTAssertFalse(touchedDays.isEmpty)
        let dayKey = touchedDays.sorted().first ?? sampleDay

        let rows = try await store.loadEvents(dayKey: dayKey, ringId: profile.peripheralId)
        XCTAssertEqual(rows.count, 3)

        let summary = HealthMetricsEngine.summarize(
            dayKey: dayKey,
            records: rows.map(\.record),
            profile: UserBiometricsProfile()
        )
        try await store.saveDailySummary(summary, ringId: profile.peripheralId)
        let loadedSummary = try await store.loadDailySummary(dayKey: dayKey, ringId: profile.peripheralId)
        XCTAssertGreaterThan(loadedSummary?.totalSleepMinutes ?? 0, 0)
        XCTAssertGreaterThan(loadedSummary?.deepMinutes ?? 0, 0)
        XCTAssertEqual(loadedSummary?.skinTempMedianCelsius ?? 0, 36.20, accuracy: 0.01)

        // JSON export
        let jsonData = try DataExporter.exportDayJSON(dayKey: dayKey, summary: summary, rows: rows)
        let jsonObj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        XCTAssertEqual(jsonObj?["dayKey"] as? String, dayKey)

        // CSV export (every row must have exact 10 columns matching header)
        let csvData = DataExporter.exportDayCSV(dayKey: dayKey, summary: summary, rows: rows)
        let csvString = String(decoding: csvData, as: UTF8.self)
        let lines = csvString.split(separator: "\n")
        XCTAssertGreaterThan(lines.count, 3)
        for line in lines {
            XCTAssertEqual(line.split(separator: ",", omittingEmptySubsequences: false).count, 10, "Bad CSV line: \(line)")
        }

        // PKZIP export signature check (starts with PK\x03\x04 and ends with End of Central Directory PK\x05\x06)
        let zipData = try DataExporter.exportArchiveZIP(
            profile: profile,
            days: [(dayKey: dayKey, summary: summary, rows: rows)],
            protocolLogs: []
        )
        XCTAssertGreaterThan(zipData.count, 60)
        XCTAssertEqual(Array(zipData.prefix(4)), [0x50, 0x4b, 0x03, 0x04])
        XCTAssertTrue(zipData.count >= 22)
        let eocdOffset = zipData.count - 22
        XCTAssertEqual(Array(zipData[eocdOffset..<(eocdOffset + 4)]), [0x50, 0x4b, 0x05, 0x06])
    }
}
