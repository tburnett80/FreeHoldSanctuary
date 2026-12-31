import SanctuaryScreenModels
import SwiftUI
import UIKit

/// The signed-in app. Backup and uploads live here, so they carry on while the user looks at another tab.
struct MainView: View {
    let server: URL
    let setup: AppSetup
    @State private var backup: PhotoBackupModel
    @State private var library: PhotoLibraryModel
    @State private var transfers: TransferModel
    @State private var encryption: EncryptionModel
    @State private var contacts: SyncModel
    @State private var events: SyncModel
    @State private var usage: UsageModel
    /// Time asked of iOS to finish a send after the app is left.
    @State private var lastSend = UIBackgroundTaskIdentifier.invalid
    @Environment(\.scenePhase) private var scenePhase

    init(server: URL, setup: AppSetup) {
        self.server = server
        self.setup = setup
        _backup = State(initialValue: setup.makeBackupModel())
        _library = State(initialValue: setup.makeLibraryModel())
        _transfers = State(initialValue: setup.makeTransferModel())
        _encryption = State(initialValue: setup.makeEncryptionModel())
        _contacts = State(initialValue: setup.makeSyncModel(.contacts))
        _events = State(initialValue: setup.makeSyncModel(.events))
        _usage = State(initialValue: setup.makeUsageModel())
    }

    var body: some View {
        Group {
            if !encryption.isReady {
                EncryptionSetupView(model: encryption, app: setup.app)
            } else if setup.app.isSettingUp {
                ChooseBackupView(app: setup.app, backup: backup, contacts: contacts, events: events)
            } else {
                tabs
            }
        }
        .task { await backup.watchConnection() }
    }

    private func endLastSend() {
        guard lastSend != .invalid else { return }
        UIApplication.shared.endBackgroundTask(lastSend)
        lastSend = .invalid
    }

    private func syncRecords() {
        Task {
            await contacts.sync()
            await events.sync()
        }
    }

    private var tabs: some View {
        TabView {
            BackupView(model: backup, isEncrypted: encryption.isEncrypted, change: encryption.change)
                .tabItem { Label("Backup", systemImage: "arrow.up.circle") }
            LibraryView(model: library, transfers: transfers, contacts: contacts, events: events)
                .tabItem { Label("My files", systemImage: "folder") }
            SettingsView(server: server, app: setup.app, backup: backup, encryption: encryption, contacts: contacts, events: events, usage: usage)
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .onAppear {
            backup.appeared()
            syncRecords()
        }
        // Finishes this iPhone's part of turning encryption on or swapping keys, if that was cut short.
        .task {
            try? await encryption.confirm()
            await encryption.follow()
        }
        // New photos are picked up each time the app comes to the front.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, encryption.isReady {
                Task {
                    // Another device may have turned encryption on since, so nothing is sent before this is known.
                    await encryption.load()
                    if encryption.isReady {
                        backup.appeared()
                        syncRecords()
                        await encryption.follow()
                    }
                }
            }
        }
        // Leaving the app does not cut a send short, as far as iOS allows.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                setup.scheduleBackgroundBackup()
            }
            if phase == .background, backup.isRunning || transfers.isSending {
                lastSend = UIApplication.shared.beginBackgroundTask { endLastSend() }
            } else if phase == .active {
                endLastSend()
            }
        }
        // iOS pauses uploads when the phone locks itself.
        .onChange(of: backup.isRunning || transfers.isSending) { _, isSending in
            UIApplication.shared.isIdleTimerDisabled = isSending
            if !isSending {
                endLastSend()
            }
        }
        // Signed out: stop sending.
        .onDisappear {
            // Not merely put away by iOS while the app is in the background.
            if setup.app.server == nil {
                backup.pause()
                setup.forgetAccountModels()
            }
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
