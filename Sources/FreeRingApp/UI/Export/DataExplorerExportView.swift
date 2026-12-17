#if DEBUG
import SwiftUI
import UIKit
import FreeRingProtocol
import FreeRingCore

struct DataExplorerExportView: View {
    @EnvironmentObject private var store: RingStore
    @Environment(\.dismiss) private var dismiss
    var showsDismissButton: Bool = false
    @State private var inspectorMode: InspectorTab = .records
    @State private var searchQuery: String = ""
    @State private var shareItem: ExportedFileItem?
    @State private var logFilter: DiagnosticsLogFilter = .all
    @State private var copiedLogsBanner = false

    enum InspectorTab: String, CaseIterable, Identifiable {
        case records = "Records"
        case protocolLog = "Protocol TX/RX"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                exportBanner

                Picker("Inspector", selection: $inspectorMode) {
                    ForEach(InspectorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                switch inspectorMode {
                case .records:
                    decodedRecordsList
                case .protocolLog:
                    protocolLogsList
                }
            }
            .navigationTitle("Data & Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .searchable(text: $searchQuery, prompt: "Filter events, tags, logs…")
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
            }
        }
    }

    private var exportBanner: some View {
        HStack(spacing: 10) {
            Button {
                exportCurrentDay(asCSV: false)
            } label: {
                Label("Day JSON", systemImage: "doc.text")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.selectedDaySummary == nil)

            Button {
                exportCurrentDay(asCSV: true)
            } label: {
                Label("Day CSV", systemImage: "tablecells")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.selectedDaySummary == nil)

            Spacer()

            Button {
                Task { await exportFullZIP() }
            } label: {
                Label("Export All .zip", systemImage: "archivebox.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(store.availableDays.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(FRTheme.cardBackground)
    }

    private var filteredRows: [StoredEventRow] {
        if searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            return store.selectedDayRows
        }
        let q = searchQuery.lowercased()
        return store.selectedDayRows.filter { row in
            let tagHex = String(format: "0x%02x", row.tag)
            return row.record.categoryName.lowercased().contains(q)
                || tagHex.contains(q)
                || FramingHelpers.hexString(row.rawBytes).contains(q)
        }
    }

    private var decodedRecordsList: some View {
        List(filteredRows, id: \.id) { row in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(row.record.categoryName)
                        .font(.subheadline.weight(.semibold))
                    Text(String(format: "0x%02X", row.tag))
                        .font(.caption2.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(FRTheme.elevatedSurface)
                        .clipShape(Capsule())
                    Spacer()
                    Text(FRTheme.formatClock(ms: row.timestampMs))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(describe(record: row.record))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(FramingHelpers.spacedHexString(row.rawBytes))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
            .padding(.vertical, 2)
        }
    }

    private var filteredProtocolLogs: [ProtocolLogEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.protocolLogs.reversed().filter { entry in
            switch logFilter {
            case .all: break
            case .packets: if entry.direction != "TX" && entry.direction != "RX" { return false }
            case .ble: if entry.direction != "BLE" && entry.direction != "INFO" { return false }
            case .errors: if entry.direction != "ERR" { return false }
            }
            if q.isEmpty { return true }
            return entry.note.lowercased().contains(q)
                || entry.hex.lowercased().contains(q)
                || entry.direction.lowercased().contains(q)
        }
    }

    private var protocolLogsList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Log Filter", selection: $logFilter) {
                    ForEach(DiagnosticsLogFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)

                Button {
                    UIPasteboard.general.string = store.formattedDiagnosticsDump()
                    copiedLogsBanner = true
                } label: {
                    Image(systemName: copiedLogsBanner ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    exportDiagnosticsTxt()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    store.clearProtocolLogs()
                    copiedLogsBanner = false
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.protocolLogs.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)

            List(filteredProtocolLogs) { entry in
                ProtocolLogRowView(entry: entry)
            }
            .listStyle(.plain)
        }
    }

    private func exportDiagnosticsTxt() {
        let text = store.formattedDiagnosticsDump()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("freering_ble_diagnostics_\(Int(Date().timeIntervalSince1970)).txt")
        if (try? text.data(using: .utf8)?.write(to: url, options: .atomic)) != nil {
            shareItem = ExportedFileItem(url: url)
        }
    }

    private func describe(record: DecodedRingRecord) -> String {
        switch record {
        case .sleepPeriodInfo(let s):
            return "HR \(Int(s.averageHrBpm)) bpm (min \(Int(s.lowestHrBpm))) · HRV \(Int(s.rmssdMs)) ms · BR \(String(format: "%.1f", s.breathRateRpm)) · Stage \(s.sleepStateCode)"
        case .ibiAndAmplitude(let s, let isGreen):
            return "\(isGreen ? "Green " : "")IBI \(s.ibiMs) ms · Amp \(s.amplitude) · Val \(s.validity)"
        case .sleepTemp(_, let c):
            return String(format: "Skin Temp %.2f °C", c)
        case .tempPeriod(let t):
            return String(format: "Temp %.2f °C", t.temp1Celsius)
        case .activityInfo(_, let flags, let mets):
            let avg = mets.isEmpty ? 0 : mets.reduce(0, +) / Float(mets.count)
            return String(format: "%d MET samples (avg %.2f, flags 0x%02X)", mets.count, avg, flags)
        case .hrvEvent(let h):
            return "HR \(h.averageHrBpm) bpm · RMSSD \(h.rmssdMs) ms"
        case .spo2Event(let s):
            return "SpO2 \(s.spo2Percent)%"
        case .bedtimePeriod(_, let s, let e):
            return "Bedtime \(FRTheme.formatClock(ms: s)) – \(FRTheme.formatClock(ms: e))"
        case .debugData(let d):
            return d.summary
        case .featureSession(let f):
            return "Cap \(f.capability?.displayName ?? String(f.capabilityId)) · status \(f.statusCode)"
        default:
            return record.categoryName
        }
    }

    private func exportCurrentDay(asCSV: Bool) {
        guard let summary = store.selectedDaySummary else { return }
        do {
            let url = try store.exportDayFile(dayKey: store.selectedDayKey, summary: summary, rows: store.selectedDayRows, asCSV: asCSV)
            shareItem = ExportedFileItem(url: url)
        } catch {
            store.lastErrorMessage = error.localizedDescription
        }
    }

    private func exportFullZIP() async {
        do {
            let url = try await store.exportFullArchiveZIP()
            shareItem = ExportedFileItem(url: url)
        } catch {
            store.lastErrorMessage = error.localizedDescription
        }
    }
}
#endif
