import SanctuaryScreenModels
import SwiftUI

/// Shown after signing in until encryption is settled for the account.
struct EncryptionSetupView: View {
    @Bindable var model: EncryptionModel
    let app: AppModel
    @State private var asksToSignOut = false

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Form {
                switch model.status {
                case .undecided:
                    header(2, "Protect your backup",
                        "Decide whether what you back up is encrypted, so that only you can read it.")
                    if let key = model.newKey {
                        NewKeySections(model: model, identity: key.identity, button: "Turn on encryption")
                    } else {
                        choosing
                    }
                case .needsKey:
                    header(2, "Add your key",
                        "Your backup is encrypted, and this iPhone does not have its key. Add your copy of the key "
                            + "to see your files and carry on backing up.")
                    importing("Paste your private key, or open the key backup you saved.")
                default:
                    holding
                }

                Section {
                    Button("Sign out", role: .destructive) { asksToSignOut = true }
                        .confirmationDialog("Sign out?", isPresented: $asksToSignOut, titleVisibility: .visible) {
                            Button("Sign out", role: .destructive) { Task { await app.signOut() } }
                        } message: {
                            Text(
                                "You do not need to sign out to fix this. After signing out, an encrypted backup may "
                                    + "ask for your saved key again.")
                        }
                } footer: {
                    if model.status != nil, let message = model.message {
                        Text(message).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .disabled(model.isWorking && model.status != nil)
        }
        // Carries on by itself once whatever is in the way has been put right.
        .task { await model.waitUntilLetIn() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await model.load() }
            }
        }
    }

    private var title: String {
        if app.isSettingUp { return "Setup" }
        return switch model.status {
        case .undecided: "Protect your backup"
        case .needsKey: "Add your key"
        default: "FreeHold"
        }
    }

    /// The step of setup, or outside it the same words without a number.
    @ViewBuilder private func header(_ step: Int, _ title: String, _ why: String) -> some View {
        if app.isSettingUp {
            SetupStepHeader(step: step, title: title, why: why)
        } else {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.title3.bold())
                    Text(why).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// Something keeps the app from being used: what it is, and what happens next.
    @ViewBuilder private var holding: some View {
        if let hold = model.hold {
            let words = words(for: hold)
            header(2, words.title, words.why)
            Section {
                Text(words.next)
            } header: {
                Text("What to do")
            }
            Section {
                Button(model.isWorking ? "Checking…" : "Check now") { Task { await model.load() } }
                    .disabled(model.isWorking)
            } footer: {
                Text("FreeHold also checks by itself every few seconds while this is open.")
            }
        } else {
            header(2, "Checking your account", "Asking your server how your account is set up.")
            Section {
                ProgressView("Contacting the server…")
            }
        }
    }

    private func words(for hold: EncryptionModel.Hold) -> (title: String, why: String, next: String) {
        let person = app.userName().map { " (\($0))" } ?? ""
        return switch hold {
        case .waitingForApproval:
            (
                "Waiting for approval",
                "You are signed in, but whoever runs the server has not approved your account yet. Nothing is backed "
                    + "up until they do.",
                "Ask whoever runs the server to approve your account\(person). That is their step. You can leave this "
                    + "screen open or close the app; it carries on once you are approved.")
        case .declined:
            (
                "Access declined", "Whoever runs the server has declined your account, so nothing is backed up.",
                "If this is a mistake, ask them to approve your account\(person). The app carries on once they do.")
        case .removed:
            (
                "Account removed",
                "Whoever runs the server has removed your account. Nothing new is backed up, and what you already "
                    + "backed up may be erased after a while.",
                "If this is a mistake, ask them soon to approve your account\(person) again. The photos on this iPhone "
                    + "are not touched.")
        case .unreachable:
            (
                "Cannot reach your server",
                "FreeHold has to ask \(app.server?.host() ?? "your server") how your account is set up, and it is not "
                    + "answering. Nothing has been lost.",
                "Check that this iPhone is online, and on the same network as the server if it is at home. If it "
                    + "still does not answer, ask whoever runs the server whether it is on.")
        case .serverOutOfDate:
            (
                "The server needs an update", "Your server is older than this version of the app can work with.",
                "Ask whoever runs the server to update it. That is their step.")
        case .keyMissingOnServer:
            (
                "The server no longer has your key",
                "This iPhone encrypts your backup, but the server has lost the record of your key while still holding "
                    + "files. Nothing is sent, so that nothing goes out unprotected.",
                "Ask whoever runs the server to look at your account\(person). Your key stays on this iPhone, so do "
                    + "not sign out or delete the app.")
        case .problem(let message):
            (
                "Cannot check your account", "\(message) Nothing has been lost.",
                "Wait a little. If it goes on, tell whoever runs the server what this screen says.")
        }
    }

    @ViewBuilder private var choosing: some View {
        if model.hasKeptKey {
            Section {
                Button("Use the key on this iPhone") { Task { await model.useKeptKey() } }
            } header: {
                Text("You have a key already")
            } footer: {
                Text(
                    "Your backup on this server was encrypted before, and its key is still on this iPhone. The server "
                        + "has no record of it now, as after it was set up anew. Choose it to carry on with the same "
                        + "key, or pick one of the choices below.")
            }
        }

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
