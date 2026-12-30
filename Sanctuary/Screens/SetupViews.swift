import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI

/// The top of each step of the first-run setup: where the user is, and what is being decided.
struct SetupStepHeader: View {
    static let total = 3

    let step: Int
    let title: String
    let why: String

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Step \(step) of \(Self.total)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ProgressView(value: Double(step), total: Double(Self.total))
                Text(title).font(.title3.bold())
                Text(why).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The last step of setup: what to back up. Everything here can be changed later in Settings.
struct ChooseBackupView: View {
    let app: AppModel
    let backup: PhotoBackupModel
    let contacts: SyncModel
    let events: SyncModel
    @State private var openedSync: SyncKind?

    var body: some View {
        NavigationStack {
            Form {
                SetupStepHeader(
                    step: 3, title: "Choose what to back up",
                    why: "Nothing is sent until you switch it on. You can change these at any time in Settings.")
                BackupSwitches(backup: backup, contacts: contacts, events: events, opened: $openedSync)
                Section {
                    Button("Finish setup") { app.finishSetup() }
                }
            }
            .navigationTitle("Setup")
            .syncBeingTurnedOn($openedSync, contacts: contacts, events: events)
            .backupMessage(backup)
        }
    }
}
