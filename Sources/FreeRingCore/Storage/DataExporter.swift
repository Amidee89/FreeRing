import Foundation
import zlib
import FreeRingProtocol

public struct DayExportDocument: Codable, Sendable {
    public let exportedAtIso8601: String
    public let dayKey: String
    public let summary: DailyMetricsSummary
    public let records: [DecodedRingRecord]
    public let rawPacketsHex: [String]
}

/// Day-by-day and multi-day ZIP / JSON / CSV exporter implemented cleanly in Swift + system zlib.
public enum DataExporter {

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public static func exportDayJSON(
        dayKey: String,
        summary: DailyMetricsSummary,
        rows: [StoredEventRow]
    ) throws -> Data {
        let payload = DayExportDocument(
            exportedAtIso8601: isoFormatter.string(from: Date()),
            dayKey: dayKey,
            summary: summary,
            records: rows.map(\.record),
            rawPacketsHex: rows.map { FramingHelpers.hexString($0.rawBytes) }
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(payload)
    }

    public static func exportDayCSV(
        dayKey: String,
        summary: DailyMetricsSummary,
        rows: [StoredEventRow]
    ) -> Data {
        var lines: [String] = []
        lines.append("day_key,timestamp_iso,timestamp_ms,category,metric,value_1,value_2,value_3,value_4,raw_hex")

        // Emit decoded events chronologically
        for row in rows {
            let ts = row.timestampMs
            let iso = isoFormatter.string(from: Date(timeIntervalSince1970: Double(ts) / 1000.0))
            let hex = FramingHelpers.hexString(row.rawBytes)
            switch row.record {
            case .sleepPeriodInfo(let s):
                lines.append("\(dayKey),\(iso),\(ts),sleep_period,hr_hrv_br_state,\(s.averageHrBpm),\(s.rmssdMs),\(s.breathRateRpm),\(s.sleepStateCode),\(hex)")
            case .ibiAndAmplitude(let s, let isGreen):
                lines.append("\(dayKey),\(iso),\(ts),\(isGreen ? "daytime_ibi" : "sleep_ibi"),ibi_amp_val,\(s.ibiMs),\(s.amplitude),\(s.validity),,\(hex)")
            case .sleepTemp(_, let c):
                lines.append("\(dayKey),\(iso),\(ts),temperature,sleep_temp_c,\(String(format: "%.2f", c)),,,,\(hex)")
            case .tempPeriod(let t):
                lines.append("\(dayKey),\(iso),\(ts),temperature,temp_period_c,\(String(format: "%.2f", t.temp1Celsius)),,,,\(hex)")
            case .hrvEvent(let h):
                lines.append("\(dayKey),\(iso),\(ts),hrv,hr_rmssd,\(h.averageHrBpm),\(h.rmssdMs),,,\(hex)")
            case .activityInfo(_, let flags, let mets):
                let avg = mets.isEmpty ? 0 : mets.reduce(0, +) / Float(mets.count)
                lines.append("\(dayKey),\(iso),\(ts),activity,met_avg_count,\(avg),\(mets.count),\(flags),,\(hex)")
            case .spo2Event(let s):
                lines.append("\(dayKey),\(iso),\(ts),spo2,percent,\(s.spo2Percent),\(s.durationSeconds ?? 0),,,\(hex)")
            case .bedtimePeriod(_, let start, let end):
                lines.append("\(dayKey),\(iso),\(ts),bedtime,window_ms,\(start),\(end),,,\(hex)")
            default:
                lines.append("\(dayKey),\(iso),\(ts),\(row.record.categoryName),event,0x\(String(format: "%02X", row.tag)),,,,\(hex)")
            }
        }

        // Emit computed sleep epochs
        for ep in summary.sleepEpochs {
            let iso = isoFormatter.string(from: Date(timeIntervalSince1970: Double(ep.timestampMs) / 1000.0))
            lines.append("\(dayKey),\(iso),\(ep.timestampMs),computed_sleep_epoch,\(ep.stage.displayName),\(ep.confidence),\(ep.hrBpm ?? -1),\(ep.rmssdMs ?? -1),\(ep.spo2Percent ?? -1),")
        }

        // Emit step buckets
        for b in summary.stepBuckets {
            let iso = isoFormatter.string(from: Date(timeIntervalSince1970: Double(b.startMs) / 1000.0))
            lines.append("\(dayKey),\(iso),\(b.startMs),computed_steps,bucket,\(b.steps),\(b.endMs),,,")
        }

        return Data(lines.joined(separator: "\n").utf8)
    }

    public static func exportArchiveZIP(
        profile: StoredRingProfile?,
        days: [(dayKey: String, summary: DailyMetricsSummary, rows: [StoredEventRow])],
        protocolLogs: [ProtocolLogEntry]
    ) throws -> Data {
        var entries: [ZipWriter.Entry] = []
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]

        let manifest: [String: Any] = [
            "app": "FreeRing",
            "exported_at": isoFormatter.string(from: Date()),
            "ring_serial": profile?.serialNumber ?? "unknown",
            "firmware": profile?.firmwareVersion ?? "unknown",
            "day_count": days.count,
            "days": days.map(\.dayKey)
        ]
        if let manifestData = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]) {
            entries.append(.init(path: "manifest.json", data: manifestData))
        }
        if let profile, let profData = try? enc.encode(profile) {
            entries.append(.init(path: "ring_profile.json", data: profData))
        }
        if let logData = try? enc.encode(protocolLogs) {
            entries.append(.init(path: "protocol_log.json", data: logData))
        }

        for day in days {
            let json = try exportDayJSON(dayKey: day.dayKey, summary: day.summary, rows: day.rows)
            let csv = exportDayCSV(dayKey: day.dayKey, summary: day.summary, rows: day.rows)
            entries.append(.init(path: "days/\(day.dayKey)/day.json", data: json))
            entries.append(.init(path: "days/\(day.dayKey)/telemetry.csv", data: csv))
        }

        return try ZipWriter.buildArchive(entries: entries)
    }
}

/// Minimal standards-compliant PKZIP archive builder using system zlib deflate & CRC-32.
public enum ZipWriter {
    public struct Entry: Sendable {
        public let path: String
        public let data: Data
        public init(path: String, data: Data) {
            self.path = path
            self.data = data
        }
    }

    public static func buildArchive(entries: [Entry]) throws -> Data {
        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameData = Data(entry.path.utf8)
            let crc = computeCRC32(entry.data)
            let uncompressedSize = UInt32(clamping: entry.data.count)
            let (payload, method): (Data, UInt16) = {
                if let compressed = deflateRaw(entry.data), compressed.count < entry.data.count {
                    return (compressed, 8) // Deflate
                }
                return (entry.data, 0) // Store
            }()
            let compressedSize = UInt32(clamping: payload.count)
            let localHeaderOffset = UInt32(clamping: archive.count)

            // Local file header (30 bytes + filename)
            appendUInt32LE(0x04034b50, to: &archive)
            appendUInt16LE(20, to: &archive) // version needed
            appendUInt16LE(1 << 11, to: &archive) // UTF-8 flag
            appendUInt16LE(method, to: &archive)
            appendUInt16LE(0, to: &archive) // mod time
            appendUInt16LE(0x5421, to: &archive) // mod date
            appendUInt32LE(crc, to: &archive)
            appendUInt32LE(compressedSize, to: &archive)
            appendUInt32LE(uncompressedSize, to: &archive)
            appendUInt16LE(UInt16(nameData.count), to: &archive)
            appendUInt16LE(0, to: &archive) // extra length
            archive.append(nameData)
            archive.append(payload)

            // Central directory file header (46 bytes + filename)
            appendUInt32LE(0x02014b50, to: &centralDirectory)
            appendUInt16LE(20, to: &centralDirectory)
            appendUInt16LE(20, to: &centralDirectory)
            appendUInt16LE(1 << 11, to: &centralDirectory)
            appendUInt16LE(method, to: &centralDirectory)
            appendUInt16LE(0, to: &centralDirectory)
            appendUInt16LE(0x5421, to: &centralDirectory)
            appendUInt32LE(crc, to: &centralDirectory)
            appendUInt32LE(compressedSize, to: &centralDirectory)
            appendUInt32LE(uncompressedSize, to: &centralDirectory)
            appendUInt16LE(UInt16(nameData.count), to: &centralDirectory)
            appendUInt16LE(0, to: &centralDirectory)
            appendUInt16LE(0, to: &centralDirectory)
            appendUInt16LE(0, to: &centralDirectory)
            appendUInt16LE(0, to: &centralDirectory)
            appendUInt32LE(0, to: &centralDirectory)
            appendUInt32LE(localHeaderOffset, to: &centralDirectory)
            centralDirectory.append(nameData)
        }

        let cdOffset = UInt32(clamping: archive.count)
        let cdSize = UInt32(clamping: centralDirectory.count)
        let entryCount = UInt16(clamping: entries.count)
        archive.append(centralDirectory)

        // End of central directory record (22 bytes)
        appendUInt32LE(0x06054b50, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(entryCount, to: &archive)
        appendUInt16LE(entryCount, to: &archive)
        appendUInt32LE(cdSize, to: &archive)
        appendUInt32LE(cdOffset, to: &archive)
        appendUInt16LE(0, to: &archive)

        return archive
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { ptr -> UInt32 in
            guard let base = ptr.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, base, uInt(data.count)))
        }
    }

    private static func deflateRaw(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let statusInit = deflateInit2_(
            &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)
        )
        guard statusInit == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data(count: max(128, data.count + 64))
        var result: Int32 = Z_OK
        data.withUnsafeBytes { srcPtr in
            guard let srcBase = srcPtr.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: srcBase)
            stream.avail_in = uInt(data.count)
            output.withUnsafeMutableBytes { dstPtr in
                guard let dstBase = dstPtr.bindMemory(to: Bytef.self).baseAddress else { return }
                stream.next_out = dstBase
                stream.avail_out = uInt(dstPtr.count)
                result = zlib.deflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END else { return nil }
        return output.prefix(Int(stream.total_out))
    }

    private static func appendUInt16LE(_ v: UInt16, to d: inout Data) { RingCommands.appendLE(v, to: &d) }
    private static func appendUInt32LE(_ v: UInt32, to d: inout Data) { RingCommands.appendLE(v, to: &d) }
}
