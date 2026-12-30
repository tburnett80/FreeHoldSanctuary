import SanctuaryScreenModels
import SwiftUI

struct ConnectView: View {
    @Bindable var app: AppModel

    var body: some View {
        NavigationStack {
            Form {
                if !app.isSigningInAgain {
                    SetupStepHeader(
                        step: 1, title: "Connect to your server",
                        why: "FreeHold keeps your backup on a server that you or someone you trust runs. "
                            + "Give its address and sign in.")
                }
                Section {
                    TextField("freehold.example.com", text: $app.serverAddress)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(signIn)
                        .disabled(app.isWorking)
                } header: {
                    Text("Server address")
                } footer: {
                    Text("Ask whoever runs your FreeHold server for its address.")
                }

                Section {
                    Button(action: signIn) {
                        HStack {
                            Text("Sign in")
                            Spacer()
                            if app.isWorking {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(!app.canSignIn)
                } footer: {
                    if let message = app.message {
                        Text(message).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(app.isSigningInAgain ? "FreeHold" : "Setup")
        }
    }

    private func signIn() {
        Task { await app.signIn() }
    }
}
