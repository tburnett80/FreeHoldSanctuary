import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI

/// Every switch for what is backed up and how, for Settings and the last step of setup.
struct BackupSwitches: View {
    let backup: PhotoBackupModel
    let contacts: SyncModel
    let events: SyncModel
    /// The sync being turned on, which first shows what that would do. The screen around these switches opens it,
    /// with `syncBeingTurnedOn`, as a section of a list cannot.
    @Binding var opened: SyncKind?

    var body: some View {
        Section {
            Toggle(
                "Back up photos",
                isOn: Binding(
                    get: { backup.settings.isOn },
                    set: { isOn in
                        if isOn {
                            Task { await backup.turnOn() }
                        } else {
                            backup.turnOff()
                        }
                    }))
            Toggle(
                "Include videos",
                isOn: Binding(
                    get: { backup.settings.includesVideos },
                    set: { value in backup.change { $0.includesVideos = value } }))
            Toggle(
                "Wi-Fi only",
                isOn: Binding(
                    get: { backup.settings.wifiOnly },
                    set: { value in backup.change { $0.wifiOnly = value } }))
        } header: {
            Text("Photos and videos")
        } footer: {
            Text("Wi-Fi only also covers +, restoring, and saving or sharing a copy.")
        }
        Section {
            sync("Sync contacts", contacts)
            sync("Sync calendar", events)
            if contacts.isOn {
                NavigationLink("Contacts sync details") { SyncView(model: contacts) }
            }
            if events.isOn {
                NavigationLink("Calendar sync details") { SyncView(model: events) }
            }
        } header: {
            Text("Contacts and calendar")
        } footer: {
            Text("Switching one on first shows what it would change.")
        }
    }

    private func sync(_ title: String, _ model: SyncModel) -> some View {
        Toggle(
            title,
            isOn: Binding(
                get: { model.isOn },
                set: { isOn in
                    if isOn {
                        opened = model.kind
                        Task { await model.prepare() }
                    } else {
                        model.turnOff()
                    }
                }))
    }
}

extension View {
    func syncBeingTurnedOn(_ opened: Binding<SyncKind?>, contacts: SyncModel, events: SyncModel) -> some View {
        navigationDestination(item: opened) { kind in
            SyncView(model: kind == .contacts ? contacts : events)
        }
    }

    /// What the backup has to tell, such as that the app may not see the photos.
    func backupMessage(_ backup: PhotoBackupModel) -> some View {
        alert(
            "FreeHold",
            isPresented: Binding(get: { backup.message != nil }, set: { if !$0 { backup.message = nil } }),
            presenting: backup.message
        ) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
    }
}
