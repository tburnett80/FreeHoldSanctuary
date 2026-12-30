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
    @Environment(\.scenePhase) private var scenePhase

    init(server: URL, setup: AppSetup) {
        self.server = server
        self.setup = setup
        _backup = State(initialValue: setup.makeBackupModel())
        _library = State(initialValue: setup.makeLibraryModel())
        _transfers = State(initialValue: setup.makeTransferModel())
    }

    var body: some View {
        TabView {
            BackupView(model: backup)
                .tabItem { Label("Backup", systemImage: "arrow.up.circle") }
            LibraryView(model: library, transfers: transfers)
                .tabItem { Label("Library", systemImage: "photo.on.rectangle") }
            SettingsView(server: server, app: setup.app, backup: backup)
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .onAppear { backup.appeared() }
        // New photos are picked up each time the app comes to the front.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                backup.appeared()
            }
        }
        // iOS pauses uploads when the phone locks itself.
        .onChange(of: backup.isRunning || transfers.isSending) { _, isSending in
            UIApplication.shared.isIdleTimerDisabled = isSending
        }
        // Signed out: stop sending.
        .onDisappear {
            backup.pause()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
