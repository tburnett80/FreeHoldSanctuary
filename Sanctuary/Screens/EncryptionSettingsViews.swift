import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI

/// Encryption in Settings: whether it is on, what is under way, and what can be done about the key.
struct EncryptionSettingsSection: View {
    @Bindable var model: EncryptionModel
    @State private var asksToRemoveKey = false

    var body: some View {
        Section {
            LabeledContent("Encryption", value: model.isEncrypted ? "On" : "Off")
            if let change = model.change, needsAttention(change) {
                NavigationLink(EncryptionModel.title(of: change.progress.state)) {
                    KeyChangeView(model: model)
                }
            }
            if model.isEncrypted {
                NavigationLink("Back up your key") {
                    KeyBackupView(model: model)
                }
                if model.change?.progress.isUnderWay != true {
                    NavigationLink("Replace your key") {
                        NewKeyView(model: model, title: "Replace your key", button: "Use the new key")
                    }
                }
                Button("Remove key from this iPhone", role: .destructive) { asksToRemoveKey = true }
                    .confirmationDialog("Remove the key?", isPresented: $asksToRemoveKey, titleVisibility: .visible) {
                        Button("Remove key", role: .destructive) { Task { await model.removeKey() } }
                    } message: {
                        Text(
                            "You will need your backup of the key to see or restore your files on this iPhone again. "
                                + "Without a backup they are lost for good.")
                    }
            } else {
                NavigationLink("Turn on encryption") {
                    NewKeyView(model: model, title: "Turn on encryption", button: "Turn on encryption")
                }
            }
        } footer: {
            VStack(alignment: .leading) {
                Text(
                    model.isEncrypted
                        ? "Names, dates and folders are encrypted too. Whoever runs the server can still see the number "
                            + "of files, their approximate sizes and when they were sent. Whoever has your private key "
                            + "can read your backup. Signing out keeps the key on this iPhone."
                        : "Whoever runs the server, or gets hold of its disk, can read your photos, videos, contacts "
                            + "and calendar.")
                if let message = model.changeMessage ?? model.message {
                    Text(message).foregroundStyle(.red)
                }
            }
        }
        .task { await model.follow() }
    }

    private func needsAttention(_ change: KeyChange) -> Bool {
        change.progress.isUnderWay || !change.progress.failed.isEmpty || change.others != nil
    }
}

/// A key that is made, saved and checked before it is used.
private struct NewKeyView: View {
    @Bindable var model: EncryptionModel
    let title: String
    let button: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let key = model.newKey {
                NewKeySections(model: model, identity: key.identity, button: button)
            } else {
                Section {
                    Button("Create a new key") { Task { await model.makeKey() } }
                } footer: {
                    Text(
                        model.isEncrypted
                            ? "Everything stored is locked to the new key by this iPhone. No file is sent again. Keep "
                                + "your old key until this has finished. Your other devices will ask for the new one."
                            : "What is on the server is encrypted there, and new items are encrypted on this iPhone. "
                                + "No file is sent again.")
                }
            }
            if let message = model.message {
                Section { Text(message).foregroundStyle(.red) }
            }
        }
        .navigationTitle(title)
        .disabled(model.isWorking)
        .onChange(of: model.newKey) { old, new in
            // Taken into use.
            if old != nil, new == nil, model.message == nil { dismiss() }
        }
        .onDisappear { model.discardNewKey() }
    }
}

/// The new key, the steps to back it up, and the button that takes it into use.
struct NewKeySections: View {
    @Bindable var model: EncryptionModel
    let identity: String
    let button: String
    @State private var asksToSkipCheck = false

    var body: some View {
        Section {
            Text(identity)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
        } header: {
            Text("Your private key")
        } footer: {
            Text(
                "It is the only way to restore your backup to another device. There is no way for anyone, FreeHold "
                    + "included, to get a lost key back: it is in your care alone.")
        }
        KeyBackupSections(model: model)
        Section {
            Button(button) {
                if model.isBackupChecked {
                    Task { await model.useNewKey() }
                } else {
                    asksToSkipCheck = true
                }
            }
            .confirmationDialog(
                "Go on without a checked backup?", isPresented: $asksToSkipCheck, titleVisibility: .visible
            ) {
                Button("Go on anyway", role: .destructive) { Task { await model.useNewKey() } }
            } message: {
                Text(
                    "If you lose this iPhone without a good backup of the key, your photos and videos are lost for "
                        + "good. Nobody can recover them.")
            }
            Button("Back") { model.discardNewKey() }
        }
    }
}

/// How an encryption change stands, and what only the user can decide.
private struct KeyChangeView: View {
    @Bindable var model: EncryptionModel
    @State private var asksToConsent = false
    @State private var asksToCancel = false
    @State private var erasing: KeyChangeProgress.FailedItem?

    var body: some View {
        List {
            if let change = model.change {
                progress(change)
                if change.needsSigningConsent { consent }
                if EncryptionModel.isFinished(change) { finished }
                items(
                    change.progress.failed + change.unverified,
                    footer: "These could not be encrypted or did not pass their check. If one still opens in your "
                        + "library, save a copy first. Nothing is deleted unless you say so.")
                if let others = change.others {
                    items(
                        others.files.map { .init(type: .file, id: $0.id, reason: "other key") }
                            + others.records.map { .init(type: .record, id: $0.id, kind: $0.kind, reason: "other key") }
                            + (others.folders ?? []).map { .init(type: .folder, id: $0.id, reason: "other key") }
                            + others.replaced.map {
                                .init(type: .replaced, id: $0.entryId, kind: $0.kind, reason: "other key")
                            },
                        footer: "These were stored with the new key while it was being swapped in. Without that key "
                            + "they cannot be opened.")
                }
            }
            if let message = model.changeMessage ?? model.message {
                Section { Text(message).foregroundStyle(.red) }
                Section { Button("Try again") { Task { await model.follow() } } }
            }
        }
        .navigationTitle(title)
        .disabled(model.isWorking)
        .task { await model.follow() }
        .confirmationDialog(
            "Delete for good?", isPresented: .init(get: { erasing != nil }, set: { if !$0 { erasing = nil } }),
            titleVisibility: .visible, presenting: erasing
        ) { item in
            Button("Delete for good", role: .destructive) { Task { await model.erase(item) } }
        } message: { item in
            Text(message(item))
        }
    }

    private var title: String {
        guard let change = model.change else { return "Encryption change" }
        return EncryptionModel.isFinished(change) ? "All done" : EncryptionModel.title(of: change.progress.state)
    }

    private var finished: some View {
        Section {
            Text("The change to your encryption is finished, and nothing needs your attention.")
        } footer: {
            Text("Go back to Settings. There is nothing else to do here.")
        }
    }

    private func message(_ item: KeyChangeProgress.FailedItem) -> String {
        switch item.type {
        case .file: "The photo or video is erased from the server. This cannot be undone."
        case .thumbnail: "Only the small picture is erased. The photo or video stays, and gets a new one later."
        case .record, .replaced: "The contact or event is erased from the server. This cannot be undone."
        case .folder: "Only the folder's name is erased. No file is deleted."
        }
    }

    @ViewBuilder private func progress(_ change: KeyChange) -> some View {
        if change.progress.isUnderWay {
            Section {
                LabeledContent("Left to do", value: "\(change.progress.remaining)")
                if change.progress.state == .replacing {
                    Button("Cancel the swap", role: .destructive) { asksToCancel = true }
                        .confirmationDialog(
                            "Go back to your old key?", isPresented: $asksToCancel, titleVisibility: .visible
                        ) {
                            Button("Go back to the old key", role: .destructive) {
                                Task { await model.cancelReplacement() }
                            }
                        } message: {
                            Text(
                                "Do this if the new key is lost. What was stored before the swap goes back to your old "
                                    + "key. Items first stored with the new key stay locked to it, and without it they "
                                    + "cannot be opened.")
                        }
                }
            } footer: {
                Text(
                    change.progress.error != nil
                        ? "The server's storage is full, so it has stopped. Ask whoever runs it to make room."
                        : (change.progress.state == .replacing ? "Keep your old key until this is finished. " : "")
                            + "You can leave this screen.")
            }
        }
    }

    private var consent: some View {
        Section {
            Button("I turned encryption on") { asksToConsent = true }
                .confirmationDialog(
                    "Did you turn encryption on yourself?", isPresented: $asksToConsent, titleVisibility: .visible
                ) {
                    Button("Yes, I did", role: .destructive) { Task { await model.consentToSigning() } }
                } message: {
                    Text("Only say yes if you did. Saying yes vouches with your key for what the server has made.")
                }
        } header: {
            Text("The server asks to sign")
        } footer: {
            Text(
                "This iPhone did not start this. It is expected if you turned encryption on from another phone, or "
                    + "before reinstalling FreeHold, and that one cannot finish. Otherwise do nothing: the server "
                    + "should not be asking.")
        }
    }

    @ViewBuilder private func items(_ items: [KeyChangeProgress.FailedItem], footer: String) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items, id: \.self) { item in
                    Button(role: .destructive) {
                        erasing = item
                    } label: {
                        LabeledContent(name(item), value: "Delete")
                    }
                }
            } footer: {
                Text(footer)
            }
        }
    }

    private func name(_ item: KeyChangeProgress.FailedItem) -> String {
        let kind =
            switch (item.type, item.kind) {
            case (.file, _): "Photo or video"
            case (.thumbnail, _): "Thumbnail of a photo"
            case (.folder, _): "Folder name"
            case (_, .contacts): "Contact"
            default: "Event"
            }
        return "\(kind) \(item.id.uuidString.prefix(8))"
    }
}
