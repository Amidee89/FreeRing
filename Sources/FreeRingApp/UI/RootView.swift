import SwiftUI
import FreeRingProtocol
import FreeRingCore

struct RootView: View {
    @EnvironmentObject private var store: RingStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: DaySection = .overview
    @State private var viewScope: TimeHorizonScope = .day
    @State private var isEditingCards = false
    @State private var showRingSheet = false
    @State private var showSettingsSheet = false
    @State private var showCompareSheet = false
    @State private var showDataSheet = false

    var body: some View {
        TabView(selection: $selectedTab) {
            DayExplorerView(
                section: .overview,
                viewScope: $viewScope,
                isEditingCards: $isEditingCards,
                showRingSheet: $showRingSheet,
                showSettingsSheet: $showSettingsSheet,
                showCompareSheet: $showCompareSheet,
                showDataSheet: $showDataSheet
            )
            .tag(DaySection.overview)
            .tabItem {
                Label("Overview", systemImage: "square.grid.2x2.fill")
            }

            DayExplorerView(
                section: .sleep,
                viewScope: $viewScope,
                isEditingCards: $isEditingCards,
                showRingSheet: $showRingSheet,
                showSettingsSheet: $showSettingsSheet,
                showCompareSheet: $showCompareSheet,
                showDataSheet: $showDataSheet
            )
            .tag(DaySection.sleep)
            .tabItem {
                Label("Sleep", systemImage: "bed.double.fill")
            }

            DayExplorerView(
                section: .activity,
                viewScope: $viewScope,
                isEditingCards: $isEditingCards,
                showRingSheet: $showRingSheet,
                showSettingsSheet: $showSettingsSheet,
                showCompareSheet: $showCompareSheet,
                showDataSheet: $showDataSheet
            )
            .tag(DaySection.activity)
            .tabItem {
                Label("Activity", systemImage: "figure.walk")
            }

            DayExplorerView(
                section: .vitals,
                viewScope: $viewScope,
                isEditingCards: $isEditingCards,
                showRingSheet: $showRingSheet,
                showSettingsSheet: $showSettingsSheet,
                showCompareSheet: $showCompareSheet,
                showDataSheet: $showDataSheet
            )
            .tag(DaySection.vitals)
            .tabItem {
                Label("Vitals & Stress", systemImage: "heart.text.square.fill")
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                store.noteUserActivity()
            }
        )
        .onChange(of: selectedTab) { _, _ in
            store.noteUserActivity()
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                Task {
                    await handleInactivityCheck()
                    await store.autoSyncIfNeeded(
                        minIntervalSeconds: RingStore.autoSyncIntervalSeconds,
                        isBackground: false
                    )
                }
            case .background:
                BackgroundSyncScheduler.scheduleNextRefresh()
            default:
                break
            }
        }
        .task {
            await handleInactivityCheck()
            BackgroundSyncScheduler.scheduleNextRefresh()
            await store.autoSyncIfNeeded(
                minIntervalSeconds: RingStore.autoSyncIntervalSeconds,
                isBackground: false
            )
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                if scenePhase == .active {
                    await handleInactivityCheck()
                    await store.autoSyncIfNeeded(
                        minIntervalSeconds: RingStore.autoSyncIntervalSeconds,
                        isBackground: false
                    )
                }
            }
        }
        .sheet(isPresented: $showRingSheet) {
            RingControlView(showsDismissButton: true)
                .environmentObject(store)
        }
        .sheet(isPresented: $showSettingsSheet) {
            AppSettingsView()
                .environmentObject(store)
        }
        #if DEBUG
        .sheet(isPresented: $showCompareSheet) {
            CompareView(showsDismissButton: true)
                .environmentObject(store)
        }
        .sheet(isPresented: $showDataSheet) {
            DataExplorerExportView(showsDismissButton: true)
                .environmentObject(store)
        }
        #endif
        .sheet(item: externalClaimedRingBinding) { claimed in
            ClaimedRingResetSheet(peripheral: claimed)
                .environmentObject(store)
        }
    }

    private var externalClaimedRingBinding: Binding<DiscoveredRingPeripheral?> {
        Binding(
            get: { showRingSheet ? nil : store.claimedRingPrompt },
            set: { newVal in
                if newVal == nil { store.dismissClaimedRingPrompt() }
            }
        )
    }

    @MainActor
    private func handleInactivityCheck() async {
        let didReset = await store.evaluateInactivityAndResetToTodayIfNeeded()
        if didReset {
            selectedTab = .overview
            viewScope = .day
            isEditingCards = false
        }
    }
}

// MARK: - App Settings & Apple Health Sync Sheet

struct AppSettingsView: View {
    @EnvironmentObject private var store: RingStore
    @ObservedObject private var hkSync = HealthKitSyncService.shared
    @ObservedObject private var layoutStore = CardLayoutStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Write Data to Apple Health", isOn: Binding(
                        get: { hkSync.isWriteEnabled },
                        set: { newVal in
                            hkSync.isWriteEnabled = newVal
                            if newVal {
                                Task { _ = await hkSync.requestWriteAuthorization() }
                            }
                        }
                    ))

                    if hkSync.isWriteEnabled {
                        Toggle("Sleep Stages & Naps", isOn: $hkSync.syncSleep)
                        Toggle("Heart Rate & HRV (SDNN)", isOn: $hkSync.syncCardio)
                        Toggle("Steps & Active Energy", isOn: $hkSync.syncActivity)
                        Toggle("Temperature, Breath & SpO2", isOn: $hkSync.syncVitals)

                        Button {
                            Task { await hkSync.syncAllDays(store: store) }
                        } label: {
                            HStack {
                                Label("Sync Stored Days to Apple Health", systemImage: "heart.text.square.fill")
                                Spacer()
                                if hkSync.isSyncing { ProgressView() }
                            }
                        }
                        .disabled(hkSync.isSyncing || store.availableDays.isEmpty)
                    }

                    if let status = hkSync.lastStatusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Apple Health Sync")
                } footer: {
                    Text("Optional one-way export using deduplicated external identifiers so re-syncing never creates duplicate Health samples.")
                }

                Section("Personal Profile (Expected Ranges & Baselines)") {
                    Stepper("Age: \(store.biometricsProfile.ageYears) years", value: $store.biometricsProfile.ageYears, in: 10...110)
                    Picker("Biological Sex", selection: $store.biometricsProfile.biologicalSex) {
                        ForEach(UserBiometricsProfile.BiologicalSex.allCases, id: \.self) { sex in
                            Text(sex.label).tag(sex)
                        }
                    }
                    HStack {
                        Text("Height (cm)")
                        Spacer()
                        TextField("cm", value: $store.biometricsProfile.heightCm, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("Weight (kg)")
                        Spacer()
                        TextField("kg", value: $store.biometricsProfile.weightKg, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Stepper("Ring Size: \(store.biometricsProfile.ringSize)", value: $store.biometricsProfile.ringSize, in: 4...15)
                }

                Section("Layout & Data") {
                    Button("Reset Card Layouts to Default") {
                        layoutStore.resetAll()
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
