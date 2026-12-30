import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI
import UIKit

struct BackupView: View {
    @Bindable var model: PhotoBackupModel
    let isEncrypted: Bool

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
        guard let seconds = model.status.retryingIn else { return nil }
        // Before anything is counted, what failed is reaching the server.
        let problem = model.status.total == 0 ? "Cannot reach the server yet." : "A temporary problem."
        return "\(problem) Trying again in \(seconds) seconds."
    }

    private var isNotCounted: Bool {
        model.status.total == 0 && (notice != nil || model.state == .waitingForWiFi)
    }

    private var progress: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                // Nothing has been counted when a run could not start, and "0 of 0" would say nothing.
                if !isNotCounted {
                    // A large library takes a while to read, and until then there is nothing to count.
                    Text(
                        model.isRunning && model.status.total == 0
                            ? "Checking your photos..."
                            : "\(model.status.backedUp) of \(model.status.total) backed up"
                    )
                    .font(.headline)
                }
                if let lastBackup = model.lastBackup {
                    Text("Last complete backup \(lastBackup.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let name = model.status.sending {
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
                            Text("\(model.status.count(category))")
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
            if model.status.count(model.category) == 0 {
                Text("Nothing here").foregroundStyle(.secondary)
            }
            ForEach(model.shown) { entry in
                EntryRow(entry: entry)
            }
        } header: {
            Text(title(of: model.category))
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
