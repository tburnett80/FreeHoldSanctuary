import SanctuaryScreenModels
import SwiftUI

/// Shown after signing in until encryption is settled for the account.
struct EncryptionSetupView: View {
    @Bindable var model: EncryptionModel
    let app: AppModel

    var body: some View {
        NavigationStack {
            Form {
                switch model.status {
                case .undecided:
                    if let key = model.newKey {
                        NewKeySections(model: model, identity: key.identity, button: "Turn on encryption")
                    } else {
                        choosing
                    }
                case .needsKey:
                    importing("This account is encrypted. Paste or open your backup of its private key.")
                default:
                    Section {
                        if model.isWorking {
                            ProgressView()
                        } else {
                            Button("Try again") { Task { await model.load() } }
                        }
                    }
                }

                Section {
                    Button("Sign out", role: .destructive) { Task { await app.signOut() } }
                } footer: {
                    if let message = model.message {
                        Text(message).foregroundStyle(model.isRefused ? Color.secondary : Color.red)
                    }
                }
            }
            .navigationTitle(model.status == .needsKey ? "Your key" : "Encryption")
            .disabled(model.isWorking)
        }
        .task { await model.load() }
    }

    @ViewBuilder private var choosing: some View {
        Section {
            Button("Create a key") { Task { await model.makeKey() } }
        } header: {
            Text("Encrypt your backup")
        } footer: {
            Text(
                "Your photos and videos are encrypted on this iPhone before they are sent, so whoever runs the server "
                    + "cannot see them, or their names, dates and folders. The number of files, their approximate "
                    + "sizes and when they were sent stay visible. If you lose the key, nobody can get your backup back.")
        }

        importing("Already have an age key? Paste or open it to use it.")

        Section {
            Button("Continue without encryption") { Task { await model.turnOff() } }
        } footer: {
            Text(
                "Whoever runs the server, or gets hold of its disk, can then read your photos, videos, contacts and "
                    + "calendar. You can turn encryption on later.")
        }
    }

    private func importing(_ explanation: String) -> some View {
        Section {
            KeyEntryFields(model: model, button: "Use this key") { await model.useTypedKey() }
        } footer: {
            Text(explanation)
        }
    }
}
