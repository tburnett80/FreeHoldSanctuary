import SanctuaryScreenModels
import SwiftUI

struct SettingsView: View {
    let server: URL
    let app: AppModel
    let backup: PhotoBackupModel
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
    }
}
