import SanctuaryScreenModels
import SwiftUI
import UniformTypeIdentifiers

/// Making a backup of the private key, and reading it back to check it. Sections of a form.
struct KeyBackupSections: View {
    @Bindable var model: EncryptionModel

    var body: some View {
        Section {
            SecureField("Password (optional)", text: $model.password)
            if !model.password.isEmpty {
                SecureField("Password again", text: $model.passwordAgain)
            }
            if let backup = model.backup {
                ShareLink("Save the backup", item: backup)
            } else {
                Button("Make the backup") { Task { await model.makeBackup() } }
                    .disabled(model.passwordsDiffer || model.isWorking)
            }
        } header: {
            Text("1. Save a backup")
        } footer: {
            Text(
                "A password is worth adding: whoever finds the file then cannot use it. If you forget the password, the "
                    + "backup is useless.\n\nYour key stays on this iPhone. An iCloud backup will not carry it to a new "
                    + "one. Save this backup somewhere else, such as a password manager, iCloud Drive or a printout.")
        }

        if model.backup != nil {
            Section {
                if model.isBackupChecked {
                    Label("The backup is good", systemImage: "checkmark.circle.fill")
                } else {
                    KeyEntryFields(model: model, button: "Check") { await model.checkBackup() }
                }
            } header: {
                Text("2. Check it")
            } footer: {
                if !model.isBackupChecked {
                    Text("Paste what you saved, or open the file, to be sure it can be read.")
                }
            }
        }
    }
}

/// Where a key or its backup is pasted or opened, with its password when it has one.
struct KeyEntryFields: View {
    @Bindable var model: EncryptionModel
    let button: String
    let use: () async -> Void
    @State private var opensFile = false

    var body: some View {
        if model.openedBackup == nil {
            SecureField("Paste it here", text: $model.typedKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } else {
            LabeledContent("Backup file", value: "Opened")
        }
        Button("Open a backup file") { opensFile = true }
            .fileImporter(isPresented: $opensFile, allowedContentTypes: [.item]) { result in
                guard case .success(let file) = result else { return }
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                // A key backup is a few hundred bytes. Anything large is something else.
                guard let handle = try? FileHandle(forReadingFrom: file) else { return }
                defer { try? handle.close() }
                if let data = try? handle.read(upToCount: 16 * 1024), !data.isEmpty {
                    model.open(backupFile: data)
                }
            }
        if model.needsPassword {
            SecureField("Password of the backup", text: $model.typedPassword)
        }
        Button(button) { Task { await use() } }
            .disabled(!model.canUseTypedKey)
    }
}

/// Backing up the key of an account that is already encrypted.
struct KeyBackupView: View {
    @Bindable var model: EncryptionModel

    var body: some View {
        Form {
            KeyBackupSections(model: model)
            if let message = model.message {
                Section {
                    Text(message).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Back up your key")
        .onAppear { model.startBackup() }
        .onDisappear { model.startBackup() }
    }
}
