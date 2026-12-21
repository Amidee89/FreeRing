import Foundation
import CryptoKit
import Security
import SQLite3
import FreeRingProtocol

public struct StoredRingProfile: Equatable, Codable, Identifiable, Sendable {
    public var id: String { peripheralId }
    public let peripheralId: String
    public var serialNumber: String
    public var displayName: String
    public var hardwareType: String
    public var firmwareVersion: String
    public var productInfo: RingProductInfo
    public var capabilities: [CapabilityEntry]
    public var timeAnchors: [RingTimeAnchor]
    public var lastSyncRingMs: Int64
    public var lastSyncUtcMs: Int64

    public init(
        peripheralId: String,
        serialNumber: String = "",
        displayName: String = "Oura Ring",
        hardwareType: String = "",
        firmwareVersion: String = "",
        productInfo: RingProductInfo = RingProductInfo(),
        capabilities: [CapabilityEntry] = [],
        timeAnchors: [RingTimeAnchor] = [],
        lastSyncRingMs: Int64 = 0,
        lastSyncUtcMs: Int64 = 0
    ) {
        self.peripheralId = peripheralId
        self.serialNumber = serialNumber
        self.displayName = displayName
        self.hardwareType = hardwareType
        self.firmwareVersion = firmwareVersion
        self.productInfo = productInfo
        self.capabilities = capabilities
        self.timeAnchors = timeAnchors
        self.lastSyncRingMs = lastSyncRingMs
        self.lastSyncUtcMs = lastSyncUtcMs
    }
}

public struct StoredEventRow: Sendable {
    public let id: Int64
    public let ringId: String
    public let dayKey: String
    public let timestampMs: Int64
    public let ringTimeMs: Int64
    public let tag: UInt8
    public let rawBytes: Data
    public let record: DecodedRingRecord
}

public enum AuthKeyKeychain {
    private static let service = "com.freering.authkeys"

    public static func saveKey(_ key16: Data, forAccount account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = key16
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)
    }

    public static func loadKey(forAccount account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count == 16 else {
            return nil
        }
        return data
    }

    public static func deleteKey(forAccount account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

public enum SQLiteStoreError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let m): return "SQLite open failed: \(m)"
        case .prepareFailed(let m): return "SQLite prepare failed: \(m)"
        case .stepFailed(let m): return "SQLite step failed: \(m)"
        }
    }
}

public enum OnboardingStep: String, Codable, Equatable, Sendable {
    case biometrics
    case ringEnrollmentCheck
    case complete
}

public struct SQLiteStartupSnapshot: Sendable {
    public let profiles: [StoredRingProfile]
    public let biometricsProfile: UserBiometricsProfile
    public let onboardingStep: OnboardingStep
    public let availableDays: [String]
    public let allSummaries: [DailyMetricsSummary]
    public let selectedDaySummary: DailyMetricsSummary?
    #if DEBUG
    public let selectedDayComparison: StoredDayComparisonBundle?
    #endif
}

/// Persistent SQLite3 WAL store for ring profiles, auth keys (backup), raw packets, decoded records, and daily summaries.
public actor SQLiteStore {
    private var db: OpaquePointer?
    public nonisolated let dbURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public static func resolveDatabaseURL(_ databaseURL: URL? = nil) throws -> URL {
        if let databaseURL {
            return databaseURL
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = support.appendingPathComponent("FreeRing", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("freering.sqlite3")
    }

    /// Reads cached profiles, biometrics, available day keys, and summaries synchronously for zero-flash startup UI.
    public static func loadStartupSnapshotSync(
        databaseURL: URL? = nil,
        dayKey: String
    ) -> SQLiteStartupSnapshot? {
        guard let url = try? resolveDatabaseURL(databaseURL),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            return nil
        }
        defer { sqlite3_close(handle) }

        let decoder = JSONDecoder()
        let profiles = (try? queryProfiles(db: handle, decoder: decoder)) ?? []
        let biometrics = queryBiometricsProfile(db: handle, decoder: decoder)
        let onboardingStep = queryOnboardingStep(db: handle, hasSavedProfiles: !profiles.isEmpty)
        let ringId = profiles.first?.peripheralId

        var days = (try? queryAvailableDayKeys(db: handle, ringId: ringId)) ?? []
        if days.isEmpty, ringId != nil {
            days = (try? queryAvailableDayKeys(db: handle, ringId: nil)) ?? []
        }

        var summaries = (try? queryAllSummaries(db: handle, decoder: decoder, ringId: ringId)) ?? []
        if summaries.isEmpty, ringId != nil {
            summaries = (try? queryAllSummaries(db: handle, decoder: decoder, ringId: nil)) ?? []
        }

        var selected = try? queryDailySummary(db: handle, decoder: decoder, dayKey: dayKey, ringId: ringId)
        if selected == nil, ringId != nil {
            selected = try? queryDailySummary(db: handle, decoder: decoder, dayKey: dayKey, ringId: nil)
        }
        if let s = selected, (s.schemaVersion ?? 0) < DailyMetricsSummary.currentSchemaVersion {
            selected = nil
        }

        #if DEBUG
        var selectedComp = try? queryDayComparison(db: handle, decoder: decoder, dayKey: dayKey, ringId: ringId)
        if selectedComp == nil, ringId != nil {
            selectedComp = try? queryDayComparison(db: handle, decoder: decoder, dayKey: dayKey, ringId: nil)
        }
        if let c = selectedComp, c.version < StoredDayComparisonBundle.currentVersion {
            selectedComp = nil
        }

        return SQLiteStartupSnapshot(
            profiles: profiles,
            biometricsProfile: biometrics,
            onboardingStep: onboardingStep,
            availableDays: days,
            allSummaries: summaries,
            selectedDaySummary: selected,
            selectedDayComparison: selectedComp
        )
        #else
        return SQLiteStartupSnapshot(
            profiles: profiles,
            biometricsProfile: biometrics,
            onboardingStep: onboardingStep,
            availableDays: days,
            allSummaries: summaries,
            selectedDaySummary: selected
        )
        #endif
    }

    public init(databaseURL: URL? = nil) throws {
        self.dbURL = try Self.resolveDatabaseURL(databaseURL)
        var handle: OpaquePointer?
        if sqlite3_open_v2(self.dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            let err = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown"
            sqlite3_close(handle)
            throw SQLiteStoreError.openFailed(err)
        }
        self.db = handle
        try Self.bootstrapSchema(db: handle)
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private static func bootstrapSchema(db: OpaquePointer?) throws {
        let sql = """
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        CREATE TABLE IF NOT EXISTS ring_profiles (
            peripheral_id TEXT PRIMARY KEY,
            serial TEXT NOT NULL DEFAULT '',
            display_name TEXT NOT NULL DEFAULT 'Oura Ring',
            hardware_type TEXT NOT NULL DEFAULT '',
            firmware TEXT NOT NULL DEFAULT '',
            auth_key_hex TEXT NOT NULL DEFAULT '',
            last_sync_ring_ms INTEGER NOT NULL DEFAULT 0,
            last_sync_utc_ms INTEGER NOT NULL DEFAULT 0,
            product_json BLOB NOT NULL,
            capabilities_json BLOB NOT NULL,
            anchors_json BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ring_id TEXT NOT NULL,
            day_key TEXT NOT NULL,
            timestamp_ms INTEGER NOT NULL,
            ring_time_ms INTEGER NOT NULL,
            tag INTEGER NOT NULL,
            raw_bytes BLOB NOT NULL,
            decoded_json BLOB NOT NULL,
            raw_hash TEXT NOT NULL,
            UNIQUE(ring_id, ring_time_ms, raw_hash)
        );
        CREATE INDEX IF NOT EXISTS idx_events_ring_day_ts ON events(ring_id, day_key, timestamp_ms);
        CREATE INDEX IF NOT EXISTS idx_events_ring_ts ON events(ring_id, timestamp_ms);
        CREATE INDEX IF NOT EXISTS idx_events_ts ON events(timestamp_ms);
        CREATE TABLE IF NOT EXISTS daily_summaries (
            ring_id TEXT NOT NULL,
            day_key TEXT NOT NULL,
            summary_json BLOB NOT NULL,
            updated_ms INTEGER NOT NULL,
            PRIMARY KEY(ring_id, day_key)
        );
        CREATE TABLE IF NOT EXISTS day_comparisons (
            ring_id TEXT NOT NULL,
            day_key TEXT NOT NULL,
            bundle_json BLOB NOT NULL,
            updated_ms INTEGER NOT NULL,
            PRIMARY KEY(ring_id, day_key)
        );
        CREATE TABLE IF NOT EXISTS app_settings (
            key TEXT PRIMARY KEY,
            value BLOB NOT NULL
        );
        DELETE FROM ring_profiles WHERE peripheral_id = 'DEMO-RING-GEN4';
        DELETE FROM events WHERE ring_id = 'DEMO-RING-GEN4';
        DELETE FROM daily_summaries WHERE ring_id = 'DEMO-RING-GEN4';
        DELETE FROM day_comparisons WHERE ring_id = 'DEMO-RING-GEN4';
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "Schema error"
            sqlite3_free(errMsg)
            throw SQLiteStoreError.prepareFailed(msg)
        }
    }

    // MARK: - Ring Profile & Auth Keys

    public func upsertProfile(_ profile: StoredRingProfile, authKey: Data? = nil) throws {
        let prodData = try encoder.encode(profile.productInfo)
        let capData = try encoder.encode(profile.capabilities)
        let anchData = try encoder.encode(profile.timeAnchors)
        let keyHex = authKey.map(FramingHelpers.hexString) ?? loadAuthKeyHex(peripheralId: profile.peripheralId) ?? ""

        if let authKey {
            AuthKeyKeychain.saveKey(authKey, forAccount: profile.peripheralId)
            if !profile.serialNumber.isEmpty {
                AuthKeyKeychain.saveKey(authKey, forAccount: profile.serialNumber)
            }
        }

        let sql = """
        INSERT INTO ring_profiles(
            peripheral_id, serial, display_name, hardware_type, firmware, auth_key_hex,
            last_sync_ring_ms, last_sync_utc_ms, product_json, capabilities_json, anchors_json
        ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(peripheral_id) DO UPDATE SET
            serial = excluded.serial,
            display_name = excluded.display_name,
            hardware_type = excluded.hardware_type,
            firmware = excluded.firmware,
            auth_key_hex = CASE WHEN length(excluded.auth_key_hex) > 0 THEN excluded.auth_key_hex ELSE ring_profiles.auth_key_hex END,
            last_sync_ring_ms = excluded.last_sync_ring_ms,
            last_sync_utc_ms = excluded.last_sync_utc_ms,
            product_json = excluded.product_json,
            capabilities_json = excluded.capabilities_json,
            anchors_json = excluded.anchors_json;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(lastErr())
        }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, 1, profile.peripheralId)
        bindText(stmt, 2, profile.serialNumber)
        bindText(stmt, 3, profile.displayName)
        bindText(stmt, 4, profile.hardwareType)
        bindText(stmt, 5, profile.firmwareVersion)
        bindText(stmt, 6, keyHex)
        sqlite3_bind_int64(stmt, 7, profile.lastSyncRingMs)
        sqlite3_bind_int64(stmt, 8, profile.lastSyncUtcMs)
        bindBlob(stmt, 9, prodData)
        bindBlob(stmt, 10, capData)
        bindBlob(stmt, 11, anchData)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SQLiteStoreError.stepFailed(lastErr())
        }
    }

    public func loadAuthKey(peripheralId: String, serial: String? = nil) -> Data? {
        if let k = AuthKeyKeychain.loadKey(forAccount: peripheralId) { return k }
        if let serial, !serial.isEmpty, let k = AuthKeyKeychain.loadKey(forAccount: serial) { return k }
        if let hex = loadAuthKeyHex(peripheralId: peripheralId), let data = FramingHelpers.data(fromHexString: hex), data.count == 16 {
            return data
        }
        return nil
    }

    public func deleteAuthKey(peripheralId: String, serial: String? = nil) throws {
        AuthKeyKeychain.deleteKey(forAccount: peripheralId)
        if let serial, !serial.isEmpty { AuthKeyKeychain.deleteKey(forAccount: serial) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "UPDATE ring_profiles SET auth_key_hex = '' WHERE peripheral_id = ?;", -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(lastErr())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, peripheralId)
        sqlite3_step(stmt)
    }

    public func listProfiles() throws -> [StoredRingProfile] {
        try Self.queryProfiles(db: db, decoder: decoder)
    }

    private static func queryProfiles(db: OpaquePointer?, decoder: JSONDecoder) throws -> [StoredRingProfile] {
        let sql = """
        SELECT peripheral_id, serial, display_name, hardware_type, firmware, last_sync_ring_ms, last_sync_utc_ms,
               product_json, capabilities_json, anchors_json
        FROM ring_profiles ORDER BY last_sync_utc_ms DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(dbError(db))
        }
        defer { sqlite3_finalize(stmt) }

        var out: [StoredRingProfile] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let pid = stmtText(stmt, 0)
            let serial = stmtText(stmt, 1)
            let name = stmtText(stmt, 2)
            let hw = stmtText(stmt, 3)
            let fw = stmtText(stmt, 4)
            let syncR = sqlite3_column_int64(stmt, 5)
            let syncU = sqlite3_column_int64(stmt, 6)
            let prod = (try? decoder.decode(RingProductInfo.self, from: stmtBlob(stmt, 7))) ?? RingProductInfo()
            let caps = (try? decoder.decode([CapabilityEntry].self, from: stmtBlob(stmt, 8))) ?? []
            let anch = (try? decoder.decode([RingTimeAnchor].self, from: stmtBlob(stmt, 9))) ?? []
            out.append(StoredRingProfile(
                peripheralId: pid, serialNumber: serial, displayName: name, hardwareType: hw,
                firmwareVersion: fw, productInfo: prod, capabilities: caps, timeAnchors: anch,
                lastSyncRingMs: syncR, lastSyncUtcMs: syncU
            ))
        }
        return out
    }

    // MARK: - Events & Day Indexing

    @discardableResult
    public func insertEvents(
        ringId: String,
        items: [(rawBytes: Data, ringTimeMs: Int64, record: DecodedRingRecord)]
    ) throws -> Set<String> {
        guard !items.isEmpty else { return [] }
        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let sql = """
            INSERT OR IGNORE INTO events(ring_id, day_key, timestamp_ms, ring_time_ms, tag, raw_bytes, decoded_json, raw_hash)
            VALUES(?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SQLiteStoreError.prepareFailed(lastErr())
            }
            defer { sqlite3_finalize(stmt) }

            var touchedDays = Set<String>()
            for item in items {
                let tsMs = item.record.timestampMs
                let dayKey = RingTimeResolver.ouraDayKey(for: Date(timeIntervalSince1970: Double(tsMs) / 1000.0))
                let decodedBlob = try encoder.encode(item.record)
                let hash = SHA256.hash(data: item.rawBytes).compactMap { String(format: "%02x", $0) }.joined()
                let raw = item.rawBytes
                let tag: UInt8 = (raw.first == 0xFD && raw.count >= 3) ? raw[raw.startIndex + 2] : (raw.first ?? 0)

                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                bindText(stmt, 1, ringId)
                bindText(stmt, 2, dayKey)
                sqlite3_bind_int64(stmt, 3, tsMs)
                sqlite3_bind_int64(stmt, 4, item.ringTimeMs)
                sqlite3_bind_int(stmt, 5, Int32(tag))
                bindBlob(stmt, 6, item.rawBytes)
                bindBlob(stmt, 7, decodedBlob)
                bindText(stmt, 8, hash)
                if sqlite3_step(stmt) != SQLITE_DONE {
                    throw SQLiteStoreError.stepFailed(lastErr())
                }
                touchedDays.insert(dayKey)
            }
            try exec("COMMIT;")
            return touchedDays
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func availableDayKeys(ringId: String? = nil) throws -> [String] {
        try Self.queryAvailableDayKeys(db: db, ringId: ringId)
    }

    private static func queryAvailableDayKeys(db: OpaquePointer?, ringId: String?) throws -> [String] {
        let sql = ringId == nil
            ? "SELECT DISTINCT day_key FROM events ORDER BY day_key DESC;"
            : "SELECT DISTINCT day_key FROM events WHERE ring_id = ? ORDER BY day_key DESC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(dbError(db))
        }
        defer { sqlite3_finalize(stmt) }
        if let ringId { stmtBindText(stmt, 1, ringId) }

        var keys: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            keys.append(stmtText(stmt, 0))
        }
        return keys
    }

    public func loadEvents(dayKey: String, ringId: String? = nil) throws -> [StoredEventRow] {
        let sql = ringId == nil
            ? "SELECT id, ring_id, day_key, timestamp_ms, ring_time_ms, tag, raw_bytes, decoded_json FROM events WHERE day_key = ? ORDER BY timestamp_ms ASC, id ASC;"
            : "SELECT id, ring_id, day_key, timestamp_ms, ring_time_ms, tag, raw_bytes, decoded_json FROM events WHERE day_key = ? AND ring_id = ? ORDER BY timestamp_ms ASC, id ASC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(lastErr())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, dayKey)
        if let ringId { bindText(stmt, 2, ringId) }
        return readEventRows(stmt: stmt)
    }

    public func loadEvents(startMs: Int64, endMs: Int64, ringId: String? = nil) throws -> [StoredEventRow] {
        let sql = ringId == nil
            ? "SELECT id, ring_id, day_key, timestamp_ms, ring_time_ms, tag, raw_bytes, decoded_json FROM events WHERE timestamp_ms >= ? AND timestamp_ms <= ? ORDER BY timestamp_ms ASC, id ASC;"
            : "SELECT id, ring_id, day_key, timestamp_ms, ring_time_ms, tag, raw_bytes, decoded_json FROM events WHERE ring_id = ? AND timestamp_ms >= ? AND timestamp_ms <= ? ORDER BY timestamp_ms ASC, id ASC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(lastErr())
        }
        defer { sqlite3_finalize(stmt) }
        if let ringId {
            bindText(stmt, 1, ringId)
            sqlite3_bind_int64(stmt, 2, startMs)
            sqlite3_bind_int64(stmt, 3, endMs)
        } else {
            sqlite3_bind_int64(stmt, 1, startMs)
            sqlite3_bind_int64(stmt, 2, endMs)
        }
        return readEventRows(stmt: stmt)
    }

    private func readEventRows(stmt: OpaquePointer?) -> [StoredEventRow] {
        var rows: [StoredEventRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let rId = colText(stmt, 1)
            let dk = colText(stmt, 2)
            let ts = sqlite3_column_int64(stmt, 3)
            let rts = sqlite3_column_int64(stmt, 4)
            let tag = UInt8(clamping: sqlite3_column_int(stmt, 5))
            let raw = colBlob(stmt, 6)
            let decBlob = colBlob(stmt, 7)
            if let rec = try? decoder.decode(DecodedRingRecord.self, from: decBlob) {
                rows.append(StoredEventRow(
                    id: id, ringId: rId, dayKey: dk, timestampMs: ts, ringTimeMs: rts,
                    tag: tag, rawBytes: raw, record: rec
                ))
            }
        }
        return rows
    }

    public func saveDailySummary(_ summary: DailyMetricsSummary, ringId: String) throws {
        let data = try encoder.encode(summary)
        let sql = """
        INSERT INTO daily_summaries(ring_id, day_key, summary_json, updated_ms)
        VALUES(?, ?, ?, ?)
        ON CONFLICT(ring_id, day_key) DO UPDATE SET
            summary_json = excluded.summary_json,
            updated_ms = excluded.updated_ms;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(lastErr())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, ringId)
        bindText(stmt, 2, summary.dayKey)
        bindBlob(stmt, 3, data)
        sqlite3_bind_int64(stmt, 4, Int64(Date().timeIntervalSince1970 * 1000))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SQLiteStoreError.stepFailed(lastErr())
        }
    }

    public func loadDailySummary(dayKey: String, ringId: String? = nil) throws -> DailyMetricsSummary? {
        try Self.queryDailySummary(db: db, decoder: decoder, dayKey: dayKey, ringId: ringId)
    }

    public func loadAllSummaries(ringId: String? = nil) throws -> [DailyMetricsSummary] {
        try Self.queryAllSummaries(db: db, decoder: decoder, ringId: ringId)
    }

    #if DEBUG
    public func saveDayComparison(_ bundle: StoredDayComparisonBundle, ringId: String) throws {
        let data = try encoder.encode(bundle)
        let sql = """
        INSERT INTO day_comparisons(ring_id, day_key, bundle_json, updated_ms)
        VALUES(?, ?, ?, ?)
        ON CONFLICT(ring_id, day_key) DO UPDATE SET
            bundle_json = excluded.bundle_json,
            updated_ms = excluded.updated_ms;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(lastErr())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, ringId)
        bindText(stmt, 2, bundle.dayKey)
        bindBlob(stmt, 3, data)
        sqlite3_bind_int64(stmt, 4, Int64(Date().timeIntervalSince1970 * 1000))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SQLiteStoreError.stepFailed(lastErr())
        }
    }

    public func loadDayComparison(dayKey: String, ringId: String? = nil) throws -> StoredDayComparisonBundle? {
        try Self.queryDayComparison(db: db, decoder: decoder, dayKey: dayKey, ringId: ringId)
    }

    private static func queryDayComparison(
        db: OpaquePointer?,
        decoder: JSONDecoder,
        dayKey: String,
        ringId: String?
    ) throws -> StoredDayComparisonBundle? {
        let sql = ringId == nil
            ? "SELECT bundle_json FROM day_comparisons WHERE day_key = ? ORDER BY updated_ms DESC LIMIT 1;"
            : "SELECT bundle_json FROM day_comparisons WHERE day_key = ? AND ring_id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        stmtBindText(stmt, 1, dayKey)
        if let ringId { stmtBindText(stmt, 2, ringId) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return try decoder.decode(StoredDayComparisonBundle.self, from: stmtBlob(stmt, 0))
    }
    #endif

    private static func queryDailySummary(
        db: OpaquePointer?,
        decoder: JSONDecoder,
        dayKey: String,
        ringId: String?
    ) throws -> DailyMetricsSummary? {
        let sql = ringId == nil
            ? "SELECT summary_json FROM daily_summaries WHERE day_key = ? ORDER BY updated_ms DESC LIMIT 1;"
            : "SELECT summary_json FROM daily_summaries WHERE day_key = ? AND ring_id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(dbError(db))
        }
        defer { sqlite3_finalize(stmt) }
        stmtBindText(stmt, 1, dayKey)
        if let ringId { stmtBindText(stmt, 2, ringId) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return try decoder.decode(DailyMetricsSummary.self, from: stmtBlob(stmt, 0))
    }

    private static func queryAllSummaries(
        db: OpaquePointer?,
        decoder: JSONDecoder,
        ringId: String?
    ) throws -> [DailyMetricsSummary] {
        let sql = ringId == nil
            ? "SELECT summary_json FROM daily_summaries ORDER BY day_key DESC;"
            : "SELECT summary_json FROM daily_summaries WHERE ring_id = ? ORDER BY day_key DESC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(dbError(db))
        }
        defer { sqlite3_finalize(stmt) }
        if let ringId { stmtBindText(stmt, 1, ringId) }

        var list: [DailyMetricsSummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = try? decoder.decode(DailyMetricsSummary.self, from: stmtBlob(stmt, 0)) {
                list.append(item)
            }
        }
        return list
    }

    public func saveBiometricsProfile(_ profile: UserBiometricsProfile) throws {
        let data = try encoder.encode(profile)
        let sql = "INSERT INTO app_settings(key, value) VALUES('biometrics', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(lastErr())
        }
        defer { sqlite3_finalize(stmt) }
        bindBlob(stmt, 1, data)
        sqlite3_step(stmt)
    }

    public func loadBiometricsProfile() -> UserBiometricsProfile {
        Self.queryBiometricsProfile(db: db, decoder: decoder)
    }

    private static func queryBiometricsProfile(db: OpaquePointer?, decoder: JSONDecoder) -> UserBiometricsProfile {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM app_settings WHERE key = 'biometrics';", -1, &stmt, nil) == SQLITE_OK else {
            return UserBiometricsProfile()
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return UserBiometricsProfile() }
        return (try? decoder.decode(UserBiometricsProfile.self, from: stmtBlob(stmt, 0))) ?? UserBiometricsProfile()
    }

    public func saveOnboardingStep(_ step: OnboardingStep) throws {
        let data = Data(step.rawValue.utf8)
        let sql = "INSERT INTO app_settings(key, value) VALUES('onboarding_step', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(lastErr())
        }
        defer { sqlite3_finalize(stmt) }
        bindBlob(stmt, 1, data)
        sqlite3_step(stmt)
    }

    public func loadOnboardingStep(hasSavedProfiles: Bool) -> OnboardingStep {
        Self.queryOnboardingStep(db: db, hasSavedProfiles: hasSavedProfiles)
    }

    private static func queryOnboardingStep(db: OpaquePointer?, hasSavedProfiles: Bool) -> OnboardingStep {
        if hasSavedProfiles {
            return .complete
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM app_settings WHERE key = 'onboarding_step';", -1, &stmt, nil) == SQLITE_OK else {
            return .biometrics
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let raw = String(data: stmtBlob(stmt, 0), encoding: .utf8),
              let step = OnboardingStep(rawValue: raw) else {
            return .biometrics
        }
        return step
    }

    // MARK: - Helpers

    private func loadAuthKeyHex(peripheralId: String) -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT auth_key_hex FROM ring_profiles WHERE peripheral_id = ?;", -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, peripheralId)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let hex = colText(stmt, 0)
        return hex.isEmpty ? nil : hex
    }

    private func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "exec error"
            sqlite3_free(errMsg)
            throw SQLiteStoreError.stepFailed(msg)
        }
    }

    /// Deletes a detached ring profile row while preserving past synced health events & summaries.
    public func deleteProfile(peripheralId: String) throws {
        let sql = "DELETE FROM ring_profiles WHERE peripheral_id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(lastErr())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, peripheralId)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SQLiteStoreError.stepFailed(lastErr())
        }
    }

    private static func dbError(_ db: OpaquePointer?) -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
    }

    private func lastErr() -> String {
        Self.dbError(db)
    }

    private static func stmtBindText(_ stmt: OpaquePointer?, _ idx: Int32, _ text: String) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, idx, text, -1, transient)
    }

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ text: String) {
        Self.stmtBindText(stmt, idx, text)
    }

    private func bindBlob(_ stmt: OpaquePointer?, _ idx: Int32, _ data: Data) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        data.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, idx, ptr.baseAddress, Int32(data.count), transient)
        }
    }

    private static func stmtText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: cStr)
    }

    private func colText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        Self.stmtText(stmt, idx)
    }

    private static func stmtBlob(_ stmt: OpaquePointer?, _ idx: Int32) -> Data {
        let bytes = sqlite3_column_bytes(stmt, idx)
        guard bytes > 0, let ptr = sqlite3_column_blob(stmt, idx) else { return Data() }
        return Data(bytes: ptr, count: Int(bytes))
    }

    private func colBlob(_ stmt: OpaquePointer?, _ idx: Int32) -> Data {
        Self.stmtBlob(stmt, idx)
    }
}

extension RingRecordDecoder {
    /// Expands persisted `StoredEventRow` entries into full sample streams for biomarker evaluation.
    public static func expandStoredRecords(_ rows: [StoredEventRow]) -> [DecodedRingRecord] {
        expandRecords(rows.map { ($0.rawBytes, $0.timestampMs, $0.record) })
    }
}
