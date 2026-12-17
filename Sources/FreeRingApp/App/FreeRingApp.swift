import SwiftUI
import BackgroundTasks
import FreeRingProtocol
import FreeRingCore

enum BackgroundSyncScheduler {
    static let taskIdentifier = "com.freering.app.sync"

    static func scheduleNextRefresh(afterSeconds interval: TimeInterval = 20 * 60) {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: max(15 * 60, interval))
        try? BGTaskScheduler.shared.submit(request)
    }
}

@main
struct FreeRingApp: App {
    @StateObject private var store: RingStore

    init() {
        let initialized: RingStore
        do {
            initialized = try RingStore()
        } catch {
            fatalError("Failed to initialize FreeRing database: \(error)")
        }
        initialized.onDaySummaryPersisted = { summary, dayRows, sleepRows in
            _ = await HealthKitSyncService.shared.writeDayToHealthKit(
                summary: summary,
                dayRows: dayRows,
                sleepRows: sleepRows
            )
        }
        _store = StateObject(wrappedValue: initialized)
    }

    var body: some Scene {
        let syncStore = store
        let bleTransport = store.transport
        WindowGroup {
            RootView()
                .environmentObject(store)
        }
        .backgroundTask(.appRefresh(BackgroundSyncScheduler.taskIdentifier)) {
            BackgroundSyncScheduler.scheduleNextRefresh()
            _ = await withTaskCancellationHandler {
                await syncStore.autoSyncIfNeeded(
                    minIntervalSeconds: RingStore.autoSyncIntervalSeconds,
                    isBackground: true
                )
            } onCancel: {
                bleTransport.disconnect()
            }
        }
    }
}
