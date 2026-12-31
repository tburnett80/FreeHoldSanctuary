import SanctuaryCore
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
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Your sign-in has expired").font(.title3.bold())
                            Text(
                                "Sign in again with the same account to carry on. Nothing on this iPhone or on the "
                                    + "server has been removed, and backup waits until you do."
                            )
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                    }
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
                            Text(app.isWorking ? "Signing in…" : "Sign in")
                            Spacer()
                            if app.isWorking {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(!app.canSignIn)
                } footer: {
                    if let message = app.message, !app.isSigningInAgain || message != errorText(for: SanctuaryError.signInExpired) {
                        Text(message).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(app.isSigningInAgain ? "Sign in again" : "Setup")
        }
    }

    private func signIn() {
        Task { await app.signIn() }
    }
}
