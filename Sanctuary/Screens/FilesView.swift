import PhotosUI
import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI
import UIKit

struct FilesView: View {
    let server: URL
    let app: AppModel
    @State private var model: FilesModel
    @State private var picked: PhotosPickerItem?

    init(server: URL, app: AppModel, model: FilesModel) {
        self.server = server
        self.app = app
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            List {
                UploadSection(model: model)
                Section {
                    ForEach(model.files) { file in
                        Button {
                            Task { await model.download(file) }
                        } label: {
                            FileRow(file: file, isDownloading: model.downloading == file.id)
                        }
                        .disabled(model.downloading != nil)
                    }
                } footer: {
                    if !model.files.isEmpty {
                        Text("Tap a file to download it and check that it is identical to the original.")
                    }
                }
            }
            .overlay {
                if model.files.isEmpty && model.canUpload {
                    if model.isLoading {
                        ProgressView()
                    } else {
                        ContentUnavailableView(
                            "No files yet", systemImage: "photo.on.rectangle",
                            description: Text("Tap + to back up a photo or video."))
                    }
                }
            }
            .navigationTitle("Backed up")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu("Account", systemImage: "person.circle") {
                        Text(server.host() ?? server.absoluteString)
                        Button("Sign out", role: .destructive) {
                            Task { await app.signOut() }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // "Current" asks for the file as it was taken, instead of a converted copy.
                    PhotosPicker(
                        selection: $picked, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current
                    ) {
                        Label("Back up a photo or video", systemImage: "plus")
                    }
                    .disabled(!model.canUpload)
                }
            }
            .refreshable { await model.load() }
        }
        .task { await model.load() }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                await model.uploadPicked { try await item.loadTransferable(type: PickedFile.self)?.file }
            }
        }
        // iOS pauses the upload when the phone locks itself.
        .onChange(of: model.isSending) { _, isSending in
            UIApplication.shared.isIdleTimerDisabled = isSending
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .alert("FreeHold Sanctuary", isPresented: showsMessage, presenting: model.message) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
        .sheet(item: $model.download) { download in
            DownloadView(download: download)
        }
    }

    private var showsMessage: Binding<Bool> {
        Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })
    }
}

private struct UploadSection: View {
    let model: FilesModel

    var body: some View {
        switch model.upload {
        case .none:
            EmptyView()
        case .preparing:
            Section {
                HStack {
                    Text("Preparing…")
                    Spacer()
                    ProgressView()
                }
            }
        case .sending(let file, let fraction):
            Section {
                VStack(alignment: .leading) {
                    Text(file.name).lineLimit(1)
                    ProgressView(value: fraction)
                }
            } footer: {
                Text("Keep the app open until this finishes.")
            }
        case .failed(let file):
            Section {
                Text("\(file.name) was not backed up").lineLimit(2)
                Button("Try again") {
                    Task { await model.retryUpload() }
                }
                Button("Cancel this upload", role: .destructive) {
                    model.discardUpload()
                }
            }
        }
    }
}

private struct FileRow: View {
    let file: RemoteFile
    let isDownloading: Bool

    var body: some View {
        HStack {
            Image(systemName: file.contentType.hasPrefix("video/") ? "video" : "photo")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading) {
                Text(file.name).lineLimit(1).foregroundStyle(.primary)
                Text("\(sizeText(file.sizeBytes)) · \(file.uploadedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isDownloading {
                ProgressView()
            }
        }
        .tint(.primary)
    }
}
