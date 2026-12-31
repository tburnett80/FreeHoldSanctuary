import SanctuaryCore
import Photos
import PhotosUI
import SanctuaryScreenModels
import SwiftUI
import UIKit

/// What is on the server, one folder at a time, as the web app shows it.
struct LibraryView: View {
    @Bindable var model: PhotoLibraryModel
    @Bindable var transfers: TransferModel
    let contacts: SyncModel
    let events: SyncModel
    @State private var picked: PhotosPickerItem?
    @State private var picksPhoto = false
    @State private var picksFile = false
    @State private var deleting: BackedUpItem?
    @State private var asksToRestoreMissing = false
    @State private var asksForNewFolder = false
    @State private var renaming: String?
    @State private var typedName = ""
    @State private var moving: Move?
    @State private var renamingItem: BackedUpItem?
    @State private var deletingSelection = false
    @State private var deletingFolder: PhotoLibraryModel.FolderDeletion?

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 2)]
    private let folderColumns = [GridItem(.adaptive(minimum: 100), spacing: 8)]

    // Each alert and sheet is on a view of its own, so they do not get in each other's way. They are in three parts,
    // or the compiler gives up on the types.
    var body: some View {
        uploads
            .background { newFolderAlert }
            .background { renameAlert }
            .background { moveSheet }
            .background { deleteFolderAlert }
    }

    private var uploads: some View {
        files
            .background { transferAlert }
            .background { removalAlert }
            .background { accessAlert }
            .background { folderSheet }
            .background { takenNameAlert }
    }

    private var files: some View {
        pickers
            .background { renameItemAlert }
            .background { nameQuestionAlert }
            .background { deleteSelectionAlert }
    }

    /// The screen, with what picks something to upload and what shows a download.
    private var pickers: some View {
        screen
            .task { await model.load() }
            // Only the item's ID is used, which the picker gives for the shared library.
            .photosPicker(
                isPresented: $picksPhoto, selection: $picked, matching: .any(of: [.images, .videos]),
                photoLibrary: .shared()
            )
            .fileImporter(isPresented: $picksFile, allowedContentTypes: [.item]) { result in
                guard case .success(let url) = result else { return }
                Task {
                    await transfers.uploadFile(at: url, openFolder: model.uploadFolder)
                    await reloadAfterUpload()
                }
            }
            .onChange(of: picked) { _, item in
                guard let item else { return }
                picked = nil
                Task {
                    await transfers.uploadPicked(libraryID: item.itemIdentifier, openFolder: model.uploadFolder)
                    await reloadAfterUpload()
                }
            }
            .sheet(item: $transfers.download) { download in
                DownloadView(download: download)
            }
            .alert("FreeHold", isPresented: showsMessage, presenting: model.message) { _ in
                Button("OK") {}
            } message: { message in
                Text(message)
            }
    }

    private var screen: some View {
        NavigationStack {
            grid
                .toolbar { buttons }
                .navigationTitle("My files")
                .navigationBarTitleDisplayMode(.inline)
                .alert("Restore \(model.missingCount) items?", isPresented: $asksToRestoreMissing) {
                    Button("Restore") {
                        Task { await model.restoreMissing() }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(restoreWarning)
                }
        }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                summary
                if model.isAtRoot, model.filter == .all {
                    root
                } else if !model.folders.isEmpty {
                    LazyVGrid(columns: folderColumns, spacing: 8) {
                        ForEach(model.folders, id: \.self) { folder in
                            tile(folder)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(model.items) { item in
                        cell(item)
                    }
                }
            }
        }
        // Each folder starts at its top.
        .id(model.isAtLibraryTop ? "Library" : "folder " + model.folder)
        .modifier(HardTopEdge())
        .overlay {
            if !model.isAtRoot {
                empty
            }
        }
        .refreshable { await model.load() }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if model.isInLibrary {
                    filters
                }
                // The root needs no way back, and its name is the title.
                if !model.isAtRoot {
                    trail
                }
                outOfDate
                firstReading
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actions }
    }

    /// The three folders there always are, which cannot be renamed, moved or deleted, and then the user's own.
    private var root: some View {
        LazyVGrid(columns: folderColumns, spacing: 8) {
            NavigationLink {
                RecordListView(model: contacts)
            } label: {
                folderLabel("Contacts")
            }
            NavigationLink {
                RecordListView(model: events)
            } label: {
                folderLabel("Calendar")
            }
            Button {
                Task { await model.openLibrary() }
            } label: {
                folderLabel("Library")
            }
            ForEach(model.folders, id: \.self) { folder in
                tile(folder)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.top, 8)
    }

    private func folderLabel(_ name: String) -> some View {
        VStack(spacing: 6) {
            FolderIcon()
            Text(name).font(.subheadline).lineLimit(1)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .frame(height: 96)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Folder \(name)")
    }

    /// Where the folder shown is, each step a way back.
    private var trail: some View {
        // "Not on phone" is one list for the whole Library, so it is in no folder of it.
        let steps = model.filter != .notOnPhone ? Folders.trail(to: model.folder) : []
        return ScrollView(.horizontal) {
            HStack(spacing: 6) {
                Button("My files") { open("") }
                if model.isInLibrary {
                    chevron
                    if model.isAtLibraryTop || model.filter == .notOnPhone {
                        Text("Library").bold().accessibilityAddTraits(.isHeader)
                    } else {
                        Button("Library") { Task { await model.openLibrary() } }
                    }
                }
                ForEach(steps, id: \.self) { step in
                    chevron
                    if step == model.folder {
                        Text(Folders.name(of: step)).bold().accessibilityAddTraits(.isHeader)
                    } else {
                        Button(Folders.name(of: step)) { open(step) }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        // A deep path starts at the folder shown, and a short one at the left like the rest.
        .defaultScrollAnchor(.leading, for: .alignment)
        .defaultScrollAnchor(.trailing, for: .initialOffset)
        .scrollIndicators(.hidden)
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
    }

    /// How many items are shown, and what can be done with all of them.
    @ViewBuilder private var summary: some View {
        if !model.items.isEmpty || model.canRestoreFolder {
            HStack(spacing: 12) {
                if !model.items.isEmpty {
                    Text(model.items.count == 1 ? "1 item" : "\(model.items.count) items")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !model.items.isEmpty {
                    if model.isSelecting {
                        Button("Select all") { model.selectAll() }
                            .disabled(model.isBusy)
                        Button("Done") { model.isSelecting = false }
                    } else {
                        Button("Select") { model.isSelecting = true }
                            .disabled(model.isBusy)
                    }
                }
                if model.canRestoreFolder {
                    Button("Restore folder") {
                        Task { await model.restoreFolder() }
                    }
                    .disabled(model.isBusy || !model.isCurrent)
                }
            }
            .font(.subheadline)
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }

    /// Every folder has a tile of the same size, whatever its name.
    private func tile(_ folder: String) -> some View {
        Button {
            open(folder)
        } label: {
            folderLabel(Folders.name(of: folder))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Group {
                Button("Rename", systemImage: "pencil") {
                    typedName = Folders.lastPart(of: folder)
                    renaming = folder
                }
                Button("Move", systemImage: "folder") {
                    Task {
                        if let destinations = await model.destinations(for: folder) {
                            moving = Move(
                                title: "Move \"\(Folders.lastPart(of: folder))\"", start: Folders.parent(of: folder),
                                destinations: destinations
                            ) { parent in
                                Task { await model.moveFolder(folder, into: parent) }
                            }
                        }
                    }
                }
                Button("Delete", systemImage: "trash", role: .destructive) {
                    Task { deletingFolder = await model.deletion(of: folder) }
                }
            }
            .disabled(!canChangeFolders)
        }
    }

    private var canChangeFolders: Bool { model.isCurrent && !model.isBusy }

    private var newFolderAlert: some View {
        Color.clear
            .alert("New folder", isPresented: $asksForNewFolder) {
                TextField("Name of the new folder", text: $typedName)
                Button("Create") {
                    Task { await model.makeFolder(named: typedName) }
                }
                Button("Cancel", role: .cancel) {}
            }
    }

    private var renameAlert: some View {
        Color.clear
            .alert("Rename folder", isPresented: asksToRename, presenting: renaming) { folder in
                TextField("New name", text: $typedName)
                Button("Rename") {
                    Task { await model.renameFolder(folder, to: typedName) }
                }
                Button("Cancel", role: .cancel) {}
            }
    }

    private var moveSheet: some View {
        Color.clear
            .sheet(item: $moving) { move in
                MoveView(move: move) { moving = nil }
            }
    }

    private var deleteFolderAlert: some View {
        Color.clear
            .alert(
                "Delete the folder \"\(Folders.lastPart(of: deletingFolder?.folder ?? ""))\"?",
                isPresented: asksToDeleteFolder, presenting: deletingFolder
            ) { deletion in
                Button("Delete", role: .destructive) {
                    Task { await model.deleteFolder(deletion.folder) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { deletion in
                Text(deletion.message)
            }
    }

    private var renameItemAlert: some View {
        Color.clear
            .alert("Rename", isPresented: asksToRenameItem, presenting: renamingItem) { item in
                TextField("New name", text: $typedName)
                Button("Rename") {
                    Task { await model.rename(item, to: typedName) }
                }
                Button("Cancel", role: .cancel) {}
            }
    }

    private var nameQuestionAlert: some View {
        Color.clear
            .alert("Name already used", isPresented: asksAboutNames, presenting: model.nameQuestion) { _ in
                Button("Replace") {
                    Task { await model.replace() }
                }
                Button("Keep both") {
                    Task { await model.keepBoth() }
                }
                Button("Cancel", role: .cancel) { model.cancelNameQuestion() }
            } message: { question in
                Text(question.message)
            }
    }

    private var deleteSelectionAlert: some View {
        Color.clear
            .alert(
                "Delete \(model.selection.count) from the server?", isPresented: $deletingSelection
            ) {
                Button("Delete", role: .destructive) {
                    let items = model.selectedItems
                    Task { await model.delete(items) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "You can recover them from Recently deleted until the server erases them. Copies still on this "
                        + "iPhone stay in Photos and are not backed up again.")
            }
    }

    private func rename(_ item: BackedUpItem) {
        typedName = item.files.first?.name ?? ""
        renamingItem = item
    }

    private func move(_ items: [BackedUpItem]) {
        Task {
            guard let destinations = await model.allDestinations() else { return }
            let title = items.count == 1 ? "Move 1 item" : "Move \(items.count) items"
            moving = Move(title: title, start: model.folder, destinations: destinations) { folder in
                Task { await model.move(items, into: folder) }
            }
        }
    }

    private var asksToRenameItem: Binding<Bool> {
        Binding(get: { renamingItem != nil }, set: { if !$0 { renamingItem = nil } })
    }

    private var asksAboutNames: Binding<Bool> {
        // A button answers it, which has then already taken the question.
        Binding(get: { model.nameQuestion != nil }, set: { _ in })
    }

    private var asksToRename: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var asksToDeleteFolder: Binding<Bool> {
        Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } })
    }

    private func open(_ folder: String) {
        Task { await model.open(folder) }
    }

    @ToolbarContentBuilder private var buttons: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            NavigationLink {
                RecentlyDeletedView(model: model)
            } label: {
                Label("Recently deleted", systemImage: "trash")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("Add", systemImage: "plus") {
                Button("Photo or video", systemImage: "photo") { picksPhoto = true }
                    .disabled(!transfers.canUpload)
                Button("File", systemImage: "doc") { picksFile = true }
                    .disabled(!transfers.canUpload)
                Button("New folder", systemImage: "folder.badge.plus") {
                    typedName = ""
                    asksForNewFolder = true
                }
                .disabled(!canChangeFolders || model.filter == .notOnPhone || model.isAtLibraryTop)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Restore everything not on this iPhone") { asksToRestoreMissing = true }
                    .disabled(model.missingCount == 0 || model.isBusy || model.isLoading || !model.isCurrent)
            }
        }
    }

    private var transferAlert: some View {
        Color.clear
            .alert("FreeHold", isPresented: showsTransferMessage, presenting: transfers.message) { _ in
                Button("OK") {}
            } message: { message in
                Text(message)
            }
    }

    private var folderSheet: some View {
        Color.clear
            .sheet(isPresented: asksForFolder) {
                if let choice = transfers.choice {
                    FolderChoiceView(choice: choice) { name, folder in
                        Task {
                            await transfers.sendPicked(as: name, to: folder)
                            await reloadAfterUpload()
                        }
                    } cancel: {
                        transfers.cancelChoice()
                    }
                }
            }
    }

    private var takenNameAlert: some View {
        Color.clear
            .alert(
                "That name is taken", isPresented: asksAboutName, presenting: transfers.takenName
            ) { _ in
                Button("Replace") {
                    Task {
                        await transfers.replace()
                        await reloadAfterUpload()
                    }
                }
                Button("Keep both") {
                    Task {
                        await transfers.keepBoth()
                        await reloadAfterUpload()
                    }
                }
                Button("Cancel", role: .cancel) { transfers.cancelTakenName() }
            } message: { taken in
                Text(
                    "\(taken.folder == Folders.top ? "My files" : taken.folder) already has "
                        + "\(taken.name). Replace moves the old one to Recently deleted. Keep both names the new one "
                        + "\(taken.keepBoth).")
            }
    }

    private var accessAlert: some View {
        Color.clear
            .alert(
                "Allow FreeHold to see this photo?", isPresented: asksForAccess, presenting: transfers.needsAccess
            ) { id in
                Button("Choose photos") {
                    Task {
                        await transfers.allowAndUpload(id) { await choosePhotos() }
                        await reloadAfterUpload()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(
                    "FreeHold only uploads originals, and you have not allowed it to see the one you picked. Select it "
                        + "on the next screen. Nothing is uploaded otherwise.")
            }
    }

    /// Shows the system's screen for choosing the photos the app may see, until it is closed.
    private func choosePhotos() async {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        var top = window?.rootViewController
        // The alert may still be closing, and nothing can be shown from it.
        while let next = top?.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        guard let top else { return }
        _ = await PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    }

    private var removalAlert: some View {
        Color.clear
            .alert(
                "Remove \(model.removal?.candidates.count ?? 0) from this iPhone?", isPresented: asksToRemove,
                presenting: model.removal
            ) { plan in
                Button("Remove from iPhone", role: .destructive) {
                    Task { await model.remove(plan) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { plan in
                let copies = PhotoLibraryModel.copiesNote(plan)
                Text(
                    (copies.isEmpty ? "" : copies + "\n\n") + "The server holds them complete. iOS keeps them in Recently Deleted for a while. With iCloud "
                        + "Photos on, this also removes them from iCloud and your other devices. Albums and "
                        + "favourites are not backed up. An edited item comes back as one finished edit, which can "
                        + "be reverted to the original. "
                        + PhotoLibraryModel.kept(plan))
            }
    }

    private var filters: some View {
        Picker(
            "Show",
            selection: Binding(get: { model.filter }, set: { filter in Task { await model.show(filter) } })
        ) {
            Text("All").tag(PhotoLibraryModel.Filter.all)
            Text("Photos").tag(PhotoLibraryModel.Filter.photos)
            Text("Videos").tag(PhotoLibraryModel.Filter.videos)
            Text("Not on phone").tag(PhotoLibraryModel.Filter.notOnPhone)
        }
        .pickerStyle(.segmented)
        .padding(8)
        .background(.bar)
    }

    /// The whole list is read once, which takes a while for a large library.
    @ViewBuilder private var firstReading: some View {
        if let reading = model.reading {
            ProgressView(value: Double(min(reading.done, reading.of)), total: Double(max(1, reading.of))) {
                Text("Reading your library: \(reading.done) of \(reading.of) files")
                    .font(.subheadline)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private func cell(_ item: BackedUpItem) -> some View {
        Button {
            if model.isSelecting {
                model.selection.formSymmetricDifference([item.id])
            } else {
                // Downloaded and checked, then offered to the apps on this iPhone.
                Task { await transfers.save(item) }
            }
        } label: {
            ItemCell(
                model: model, item: item, isSelected: model.selection.contains(item.id),
                isOnPhone: !model.presence.isKnown || model.presence.onDevice[item.id] != nil)
        }
        .buttonStyle(.plain)
        .disabled(model.isBusy)
        .contextMenu {
            Button("Save or share a copy", systemImage: "square.and.arrow.up") {
                Task { await transfers.save(item) }
            }
            .disabled(transfers.downloading != nil || !model.isCurrent)
            Group {
                Button("Rename", systemImage: "pencil") { rename(item) }
                Button("Move to…", systemImage: "folder") { move([item]) }
            }
            .disabled(!canChangeFolders)
            Button("Delete from server", systemImage: "trash", role: .destructive) { deleting = item }
                .disabled(!model.isCurrent)
        }
        // On the item itself, so it points at the right one.
        .confirmationDialog("Delete from the server?", isPresented: asksToDelete(item), titleVisibility: .visible) {
            Button("Delete from server", role: .destructive) {
                Task { await model.delete(item) }
            }
        } message: {
            Text(
                "You can recover it from Recently deleted until the server erases it. A copy still on this iPhone "
                    + "stays in Photos and is not backed up again.")
        }
    }

    @ViewBuilder private var actions: some View {
        VStack(spacing: 8) {
            upload
            if transfers.downloading != nil {
                ProgressView("Downloading to check and share…")
            }
            if let work = model.folderWork {
                ProgressView(Self.text(of: work))
            } else if let done = model.restored {
                ProgressView(value: Double(done), total: Double(max(1, model.restoring))) {
                    Text("Restoring \(done) of \(model.restoring)")
                }
            } else if model.isRemoving {
                ProgressView("Checking with the server…")
            } else if !model.selection.isEmpty {
                HStack {
                    Text("\(model.selection.count) selected")
                    Spacer()
                    Button("Clear") { model.isSelecting = false }
                }
                HStack {
                    Button {
                        Task { await model.restoreSelection() }
                    } label: {
                        Text("Restore").frame(maxWidth: .infinity)
                    }
                    Button(role: .destructive) {
                        Task { await model.planRemoval() }
                    } label: {
                        Text("Remove from iPhone").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!model.isCurrent)
                HStack {
                    Button {
                        let items = model.selectedItems
                        Task { await transfers.save(items) }
                    } label: {
                        Text("Share").frame(maxWidth: .infinity)
                    }
                    .disabled(transfers.downloading != nil)
                    Button {
                        move(model.selectedItems)
                    } label: {
                        Text("Move to…").lineLimit(1).frame(maxWidth: .infinity)
                    }
                    Button {
                        if let item = model.selectedItems.first { rename(item) }
                    } label: {
                        Text("Rename").lineLimit(1).frame(maxWidth: .infinity)
                    }
                    .disabled(model.selection.count != 1)
                    Button(role: .destructive) {
                        deletingSelection = true
                    } label: {
                        Text("Delete").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!model.isCurrent)
            }
        }
        .padding(
            model.isBusy || !model.selection.isEmpty || transfers.upload != .none || transfers.downloading != nil
                ? 12 : 0)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private static func text(of work: PhotoLibraryModel.FolderWork) -> String {
        switch work {
        case .creating: "Creating the folder…"
        case .renaming: "Renaming…"
        case .deleting: "Deleting…"
        case .moving(nil): "Moving… Keep the app open."
        case .moving(let left?): "\(left) \(left == 1 ? "file" : "files") left to move… Keep the app open."
        }
    }

    /// A file picked by hand, on its way.
    @ViewBuilder private var upload: some View {
        switch transfers.upload {
        case .none:
            EmptyView()
        case .preparing:
            ProgressView("Preparing…")
        case .choosingFolder, .nameTaken:
            EmptyView()
        case .waitingForWiFi(let file):
            Text("\(file.name) is waiting for Wi-Fi. Keep the app open, or turn off Wi-Fi only in Settings.")
            Button("Cancel this upload", role: .destructive) { transfers.discardUpload() }
        case .sending(let file, let fraction):
            ProgressView(value: fraction) {
                Text("Backing up \(file.name). Keep the app open.").lineLimit(2)
            }
        case .failed(let file):
            Text("\(file.name) was not backed up").lineLimit(2)
            HStack {
                Button("Try again") {
                    Task {
                        await transfers.retryUpload()
                        await reloadAfterUpload()
                    }
                }
                Spacer()
                Button("Cancel this upload", role: .destructive) { transfers.discardUpload() }
            }
        }
    }

    private func reloadAfterUpload() async {
        if transfers.upload == .none {
            await model.load()
        }
    }

    private var showsTransferMessage: Binding<Bool> {
        Binding(get: { transfers.message != nil }, set: { if !$0 { transfers.message = nil } })
    }

    @ViewBuilder private var empty: some View {
        if model.items.isEmpty && (model.folders.isEmpty || model.filter == .notOnPhone) {
            if model.isLoading || (model.isOpening && model.problem == nil) {
                ProgressView("Loading your library…")
            } else if model.hasItems && model.filter != .all {
                ContentUnavailableView("Nothing matches", systemImage: "line.3.horizontal.decrease.circle")
            } else if !model.folder.isEmpty {
                ContentUnavailableView("This folder is empty", systemImage: "folder")
            } else if model.isCurrent {
                ContentUnavailableView(
                    "Nothing backed up yet", systemImage: "photo.on.rectangle",
                    description: Text("Turn on backup, or tap + to upload a file."))
            } else {
                ContentUnavailableView(
                    "The Library could not be loaded", systemImage: "exclamationmark.icloud",
                    description: Text(
                        (model.problem.map { $0 + " " } ?? "")
                            + "Once it has loaded, it can be looked through without the server. Pull down to try again."))
            }
        }
    }

    /// Above a saved list, while the server has not sent a newer one.
    @ViewBuilder private var outOfDate: some View {
        if !model.isCurrent, model.hasItems, let asOf = model.asOf {
            HStack {
                if model.isLoading {
                    ProgressView()
                } else {
                    Image(systemName: "exclamationmark.icloud")
                }
                let date = asOf.formatted(date: .abbreviated, time: .shortened)
                Text(
                    (model.isLoading ? "Updating." : model.problem ?? "Cannot reach the server.")
                        + " Showing the list as of \(date).")
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private var restoreWarning: String {
        var text = "They are added to Photos."
        if !model.presence.isKnown {
            text += " The app has not been allowed to see your photos, so some may already be on this iPhone."
        }
        if model.presence.unchecked > 0 {
            text += " \(model.presence.unchecked) photos or videos on this iPhone have not been read yet, so some of "
                + "these may be added a second time. Let a backup finish first to avoid that."
        }
        if model.isLimited {
            text += " The app can only see the photos you selected, so others on this iPhone may be added again."
        }
        return text
    }

    private func asksToDelete(_ item: BackedUpItem) -> Binding<Bool> {
        Binding(get: { deleting?.id == item.id }, set: { if !$0 { deleting = nil } })
    }

    private var asksForFolder: Binding<Bool> {
        Binding(get: { transfers.choice != nil }, set: { if !$0 { transfers.cancelChoice() } })
    }

    private var asksAboutName: Binding<Bool> {
        // Every button answers it, so closing it changes nothing by itself.
        Binding(get: { transfers.takenName != nil }, set: { _ in })
    }

    private var asksForAccess: Binding<Bool> {
        Binding(get: { transfers.needsAccess != nil }, set: { if !$0 { transfers.needsAccess = nil } })
    }

    private var asksToRemove: Binding<Bool> {
        Binding(get: { model.removal != nil }, set: { if !$0 { model.removal = nil } })
    }

    private var showsMessage: Binding<Bool> {
        Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })
    }
}

/// Left to itself, iOS 26 turns the title and status bar white once dark pictures pass under them, though the bar
/// stays light. With a hard edge nothing shows through, so they keep their colour.
private struct HardTopEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            content
        }
    }
}

/// A folder, drawn as the web app draws it: its back with the tab and, over that, its front.
private struct FolderIcon: View {
    var body: some View {
        Canvas { context, size in
            // The web app's drawing is 64 by 48.
            context.scaleBy(x: size.width / 64, y: size.height / 48)
            var back = Path()
            back.move(to: CGPoint(x: 3, y: 8))
            back.addArc(tangent1End: CGPoint(x: 3, y: 4), tangent2End: CGPoint(x: 7, y: 4), radius: 4)
            back.addLine(to: CGPoint(x: 23, y: 4))
            back.addLine(to: CGPoint(x: 30, y: 10))
            back.addArc(tangent1End: CGPoint(x: 61, y: 10), tangent2End: CGPoint(x: 61, y: 14), radius: 4)
            back.addArc(tangent1End: CGPoint(x: 61, y: 46), tangent2End: CGPoint(x: 57, y: 46), radius: 4)
            back.addArc(tangent1End: CGPoint(x: 3, y: 46), tangent2End: CGPoint(x: 3, y: 42), radius: 4)
            back.closeSubpath()
            context.fill(back, with: .color(Color(red: 0xc9 / 255, green: 0x8a / 255, blue: 0x1b / 255)))
            context.fill(
                Path(roundedRect: CGRect(x: 3, y: 15, width: 58, height: 31), cornerRadius: 4, style: .circular),
                with: .color(Color(red: 0xf0 / 255, green: 0xb7 / 255, blue: 0x3f / 255)))
        }
        .frame(width: 72, height: 54)
        .accessibilityHidden(true)
    }
}

/// A square of the grid: the picture when there is one, and otherwise the name.
private struct ItemCell: View {
    let model: PhotoLibraryModel
    let item: BackedUpItem
    let isSelected: Bool
    let isOnPhone: Bool
    @State private var picture: UIImage?

    var body: some View {
        Color(.secondarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            // A page is known by its top, a photo by its middle.
            .overlay(alignment: picture != nil && !item.isMedia ? .top : .center) {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFill()
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: isVideo ? "video" : item.isMedia ? "photo" : "doc").font(.title2)
                        Text(name).font(.caption2).lineLimit(2)
                    }
                    .foregroundStyle(.secondary)
                    .padding(4)
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if isVideo {
                    badge("video.fill")
                } else if !item.isMedia && picture != nil {
                    // A page looks like a photo of one, so it is marked.
                    badge("doc.fill", .gray)
                }
            }
            .overlay(alignment: .topTrailing) {
                if !isOnPhone {
                    badge("icloud")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(4)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name)\(isOnPhone ? "" : ", not on this iPhone")")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            // Again when another version is now the one to show, such as after an edit was undone.
            .task(id: "\(isOnPhone) \(item.shownVersion) \(model.isCurrent)") {
                if let data = await model.thumbnail(of: item) {
                    picture = UIImage(data: data)
                }
            }
    }

    private var isVideo: Bool { item.files.allSatisfy(\.isVideo) }
    private var name: String { item.files.first?.name ?? "" }

    private func badge(_ symbol: String, _ color: Color = .white) -> some View {
        Image(systemName: symbol)
            .font(.caption)
            .foregroundStyle(color)
            .shadow(radius: 2)
            .padding(5)
    }
}

/// A row of Recently deleted.
struct ItemRow: View {
    let item: BackedUpItem

    var body: some View {
        HStack {
            Image(systemName: item.files.allSatisfy(\.isVideo) ? "video" : item.isMedia ? "photo" : "doc")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading) {
                Text(item.files.first?.name ?? "").lineLimit(1)
                Text(details).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var details: String {
        let size = sizeText(item.files.reduce(0) { $0 + $1.sizeBytes })
        var parts = [size]
        if let takenAt = item.takenAt {
            parts.append(takenAt.formatted(date: .abbreviated, time: .shortened))
        }
        if let eraseAt = item.eraseAt {
            parts.append("erased \(eraseAt.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.joined(separator: " · ")
    }
}
