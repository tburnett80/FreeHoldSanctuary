import SanctuaryScreenModels
import SwiftUI

struct SettingsView: View {
    let server: URL
    let app: AppModel
    let backup: PhotoBackupModel
    let encryption: EncryptionModel
    let contacts: SyncModel
    let events: SyncModel
    let usage: UsageModel
    @State private var userName: String?
    @State private var asksToSignOut = false

    var body: some View {
        NavigationStack {
            List {
                Section("Account") {
                    LabeledContent("Server", value: server.absoluteString)
                    LabeledContent("Signed in as", value: userName ?? "Not known yet")
                    Button("Sign out", role: .destructive) { asksToSignOut = true }
                        .confirmationDialog("Sign out?", isPresented: $asksToSignOut, titleVisibility: .visible) {
                            Button("Sign out", role: .destructive) {
                                Task { await app.signOut() }
                            }
                        }
                }
                if let used = usage.usageText, let current = usage.usage?.deletedRetentionDays {
                    Section {
                        LabeledContent("Used on the server", value: used)
                        Picker(
                            "Keep deleted items",
                            selection: Binding(
                                get: { current },
                                set: { days in Task { await usage.keepDeleted(days: days) } })
                        ) {
                            ForEach(usage.retentionChoices, id: \.self) { Text("\($0) days").tag($0) }
                        }
                    } header: {
                        Text("Storage")
                    } footer: {
                        if let message = usage.message {
                            Text(message).foregroundStyle(.red)
                        }
                    }
                }
                Section("Sync") {
                    NavigationLink {
                        SyncView(model: contacts)
                    } label: {
                        LabeledContent("Contacts", value: contacts.isOn ? "On" : "Off")
                    }
                    NavigationLink {
                        SyncView(model: events)
                    } label: {
                        LabeledContent("Calendar", value: events.isOn ? "On" : "Off")
                    }
                }
                EncryptionSettingsSection(model: encryption)
                Section {
                    Toggle(
                        "Wi-Fi only",
                        isOn: Binding(
                            get: { backup.settings.wifiOnly },
                            set: { value in backup.change { $0.wifiOnly = value } }))
                    Toggle(
                        "Include videos",
                        isOn: Binding(
                            get: { backup.settings.includesVideos },
                            set: { value in backup.change { $0.includesVideos = value } }))
                } header: {
                    Text("Backup")
                } footer: {
                    Text("Wi-Fi only also covers +, restoring, and saving or sharing a copy.")
                }
            }
            .navigationTitle("Settings")
        }
        .onAppear { userName = app.userName() }
        .task { await usage.load() }
    }
}
