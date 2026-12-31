import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI
import UIKit

struct BackupView: View {
    @Bindable var model: PhotoBackupModel
    let isEncrypted: Bool
    /// A change to encryption that the server has not finished.
    let change: KeyChange?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if !model.settings.isOn {
                        Text("Photo backup is off. Turn it on in Settings.")
                    }
                } footer: {
                    Text(
                        isEncrypted
                            ? "Encrypted on this iPhone before it is sent. The number of files, their approximate sizes and when they were sent stay visible."
                            : "Encryption is off, so whoever runs the server can see what you back up.")
                }
                encryptionChange
                if model.settings.isOn {
                    progress
                    categories
                    entries
                }
            }
            .navigationTitle("Backup")
            .backupMessage(model)
        }
    }

    /// Why nothing is being sent just now, if there is something to say.
    private var notice: String? {
        // The state itself says this below.
        if model.state == .waitingForWiFi { return nil }
        if model.isHeldBack { return "Waiting for Wi-Fi. Wi-Fi only is on in Settings." }
        if model.isOffline { return "No connection. Uploading carries on when it returns." }
        if model.isUnreachable { return "Cannot reach the server. It is tried again by itself." }
        if let problem = model.passingProblem { return "\(problem) It is tried again by itself." }
        if let problem = model.problem { return problem }
        guard let seconds = model.status.retryingIn else { return nil }
        // Before anything is counted, what failed is reaching the server.
        let problem = model.status.total == 0 ? "Cannot reach the server yet." : "A temporary problem."
        return "\(problem) Trying again in \(seconds) seconds."
    }

    @ViewBuilder private var encryptionChange: some View {
        if let change, change.progress.isUnderWay {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(EncryptionModel.title(of: change.progress.state)).font(.headline)
                    Text("\(change.progress.remaining) left to do")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(
                    change.progress.error != nil
                        ? "The server's storage is full, so this has stopped. Ask whoever runs it to make room."
                        : (change.progress.state == .replacing ? "Keep your old key until this is finished. " : "")
                            + "Open FreeHold now and then so it can do its part. Details are in Settings.")
            }
        }
    }

    private var progress: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                if model.isRunning && !model.isDisconnected && (model.totals?.total ?? 0) == 0 {
                    // A large library takes a while to read, and until then there is nothing to count.
                    Text("Checking your photos...")
                        .font(.headline)
                } else if let totals = model.totals {
                    Text("\(totals.backedUp) of \(totals.total) backed up")
                        .font(.headline)
                } else {
                    Text("Not counted yet. The counts appear once FreeHold has reached the server.")
                        .foregroundStyle(.secondary)
                }
                if let lastBackup = model.lastBackup {
                    Text("Last complete backup \(lastBackup.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // Kept counts that are newer than that date need a date of their own.
                if !model.isCounted, let totals = model.totals, totals.at > (model.lastBackup ?? .distantPast) {
                    Text("Counts as of \(totals.at.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let name = model.status.sending, !model.isDisconnected {
                VStack(alignment: .leading) {
                    Text(name).lineLimit(1)
                    ProgressView(value: model.status.fraction)
                }
            }
            if let notice {
                Text(notice)
                    .foregroundStyle(.secondary)
            }
            switch model.state {
            case .running:
                Button("Pause") { model.pause() }
            case .paused:
                Button("Resume") { model.resume() }
            case .waitingForWiFi:
                Text("Waiting for Wi-Fi. Wi-Fi only is on in Settings.")
                Button("Try again") { model.resume() }
            case .stopped:
                Button("Try again") { model.resume() }
            case .upToDate:
                Button("Check again") { model.resume() }
            case .off:
                EmptyView()
            }
        } footer: {
            VStack(alignment: .leading) {
                if model.isRunning {
                    Text(
                        "The file being sent carries on if you go to the Home Screen. Swiping FreeHold away pauses "
                            + "uploads until you open it again.")
                }
                if model.isLimited {
                    Text("Only the photos you selected are backed up.")
                    if let settings = URL(string: UIApplication.openSettingsURLString) {
                        Link("Allow all photos in Settings", destination: settings)
                    }
                }
            }
        }
    }

    /// Large buttons, two to a row, each with its count.
    private var categories: some View {
        Section {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(BackupCategory.allCases, id: \.self) { category in
                    Button {
                        model.category = category
                    } label: {
                        VStack {
                            Text(model.count(category).map { "\($0)" } ?? "–")
                                .font(.title2.bold())
                                .foregroundStyle(
                                    category == .failed && model.status.failed > 0 ? Color.red : Color.primary)
                            Text(title(of: category))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .background(
                            model.category == category ? Color.accentColor.opacity(0.18) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                    }
                    // Keeps each button its own target inside one row of the list.
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.category == category ? .isSelected : [])
                }
            }
        }
    }

    private var entries: some View {
        Section {
            if model.category == .failed && model.status.failed > 0 {
                Button("Retry failed") { model.retryFailed() }
            }
            if model.shown.isEmpty {
                Text(emptyList).foregroundStyle(.secondary)
            }
            ForEach(model.shown) { entry in
                EntryRow(entry: entry)
            }
        } header: {
            Text(title(of: model.category))
        }
    }

    private var emptyList: String {
        switch model.count(model.category) {
        case nil: "Not counted yet"
        case 0: "Nothing here"
        default: "These are listed once FreeHold has reached the server."
        }
    }

    private func title(of category: BackupCategory) -> String {
        switch category {
        case .failed: "Failed"
        case .waiting: "Waiting"
        case .uploading: "Uploading"
        case .backedUp: "Backed up"
        }
    }
}

private struct EntryRow: View {
    let entry: BackupEntry

    var body: some View {
        HStack {
            Image(systemName: entry.isVideo ? "video" : "photo")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading) {
                Text(entry.name).lineLimit(1)
                if let takenAt = entry.takenAt {
                    Text(takenAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if case .failed(let reason) = entry.state, let text = errorText(for: reason) {
                    Text(text).font(.caption).foregroundStyle(.red)
                }
            }
        }
    }
}
