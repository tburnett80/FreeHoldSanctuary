import SanctuaryCore
import Photos
import PhotosUI
import SanctuaryScreenModels
import SwiftUI
import UIKit

/// What is on the server, as a grid by month.
struct LibraryView: View {
    @Bindable var model: PhotoLibraryModel
    @Bindable var transfers: TransferModel
    @State private var picked: PhotosPickerItem?
    @State private var picksPhoto = false
    @State private var picksFile = false
    @State private var deleting: BackedUpItem?
    @State private var asksToRestoreMissing = false

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 2)]

    var body: some View {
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
                    await transfers.uploadFile(at: url, openFolder: model.folder)
                    await reloadAfterUpload()
                }
            }
            .onChange(of: picked) { _, item in
                guard let item else { return }
                picked = nil
                Task {
                    await transfers.uploadPicked(libraryID: item.itemIdentifier, openFolder: model.folder)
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
            // Each on a view of its own, so the alerts do not get in each other's way.
            .background { transferAlert }
            .background { removalAlert }
            .background { accessAlert }
            .background { folderSheet }
            .background { takenNameAlert }
    }

    private var screen: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                grid
                    .toolbar { buttons(proxy) }
            }
            .navigationTitle("Library")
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
            LazyVGrid(columns: columns, spacing: 2, pinnedViews: .sectionHeaders) {
                ForEach(model.years) { year in
                    // Items with no date have no year to go under.
                    if !year.id.isEmpty {
                        Section {
                        } header: {
                            header(year)
                        }
                    }
                    if year.id.isEmpty || !model.isCollapsed(year) {
                        ForEach(year.months) { month in
                            Section {
                                if !model.isCollapsed(month) {
                                    ForEach(month.items) { item in
                                        cell(item)
                                    }
                                }
                            } header: {
                                header(month)
                            }
                        }
                    }
                }
            }
        }
        .overlay { empty }
        .refreshable { await model.load() }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                filters
                shownFolder
                outOfDate
                firstReading
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actions }
    }

    @ToolbarContentBuilder private func buttons(_ proxy: ScrollViewProxy) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            NavigationLink {
                RecentlyDeletedView(model: model)
            } label: {
                Label("Recently deleted", systemImage: "trash")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            jump(proxy)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("Upload a file", systemImage: "plus") {
                Button("Photo or video", systemImage: "photo") { picksPhoto = true }
                Button("File", systemImage: "doc") { picksFile = true }
            }
            .disabled(!transfers.canUpload)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis.circle") {
                if !model.folders.isEmpty {
                    Picker("Folders", systemImage: "folder", selection: $model.folder) {
                        Text("Everything").tag(String?.none)
                        ForEach(model.folders, id: \.self) { folder in
                            Text(Folders.title(of: folder)).tag(String?.some(folder))
                        }
                    }
                    .pickerStyle(.menu)
                }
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
                    "\(taken.folder == Folders.top ? "The top of the Library" : taken.folder) already has "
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
        Picker("Show", selection: $model.filter) {
            Text("All").tag(PhotoLibraryModel.Filter.all)
            Text("Photos").tag(PhotoLibraryModel.Filter.photos)
            Text("Videos").tag(PhotoLibraryModel.Filter.videos)
            Text("Not on phone").tag(PhotoLibraryModel.Filter.notOnPhone)
        }
        .pickerStyle(.segmented)
        .padding(8)
        .background(.bar)
    }

    @ViewBuilder private var shownFolder: some View {
        if let folder = model.folder {
            HStack {
                Label(Folders.title(of: folder), systemImage: "folder").lineLimit(1).truncationMode(.head)
                Spacer()
                Button("Show all") { model.folder = nil }
            }
            .font(.subheadline)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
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

    /// Year, then month.
    private func jump(_ proxy: ScrollViewProxy) -> some View {
        Menu("Jump to month", systemImage: "calendar") {
            ForEach(model.years) { year in
                Menu(year.id.isEmpty ? "No date" : year.id) {
                    ForEach(year.months) { month in
                        Button(title(of: month.id)) {
                            Task {
                                await model.expand(month)
                                proxy.scrollTo(month.id, anchor: .top)
                            }
                        }
                    }
                }
            }
        }
    }

    private func header(_ year: PhotoLibraryModel.Year) -> some View {
        let isCollapsed = model.isCollapsed(year)
        return Button {
            Task { await model.toggleCollapsed(year) }
        } label: {
            HStack {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(year.id).font(.title2.bold())
                if isCollapsed {
                    Text(count(year.itemCount, selected: model.selectedCount(in: year)))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isCollapsed ? "Shows this year" : "Hides this year")
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func header(_ month: PhotoLibraryModel.Month) -> some View {
        let isCollapsed = model.isCollapsed(month)
        return HStack {
            Button {
                Task { await model.toggleCollapsed(month) }
            } label: {
                HStack {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(title(of: month.id)).font(.headline)
                    if isCollapsed {
                        Text(count(month.count, selected: model.selectedCount(in: month))).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isCollapsed ? "Shows this month" : "Hides this month")
            // Only for what can be seen.
            if !isCollapsed {
                Button("Select all") { model.toggle(month) }
                Button("Restore month") {
                    Task { await model.restore(month) }
                }
                .disabled(model.isBusy || !model.isCurrent)
            }
        }
        .font(.subheadline)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func count(_ total: Int, selected: Int) -> String {
        let items = total == 1 ? "1 item" : "\(total) items"
        return selected == 0 ? items : "\(items), \(selected) selected"
    }

    private func cell(_ item: BackedUpItem) -> some View {
        Button {
            model.selection.formSymmetricDifference([item.id])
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
            if let done = model.restored {
                ProgressView(value: Double(done), total: Double(max(1, model.restoring))) {
                    Text("Restoring \(done) of \(model.restoring)")
                }
            } else if model.isRemoving {
                ProgressView("Checking with the server…")
            } else if !model.selection.isEmpty {
                HStack {
                    Text("\(model.selection.count) selected")
                    Spacer()
                    Button("Clear") { model.selection = [] }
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
            }
        }
        .padding(
            model.isBusy || !model.selection.isEmpty || transfers.upload != .none || transfers.downloading != nil
                ? 12 : 0)
        .frame(maxWidth: .infinity)
        .background(.bar)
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
        if model.shown.isEmpty {
            if model.isLoading {
                ProgressView("Loading your library…")
            } else if model.hasItems {
                ContentUnavailableView("Nothing matches", systemImage: "line.3.horizontal.decrease.circle")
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

    /// "2026-12" as "December 2026".
    private func title(of month: String) -> String {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2,
            let date = Calendar(identifier: .gregorian).date(
                from: DateComponents(year: parts[0], month: parts[1], day: 1))
        else {
            return "No date"
        }
        return date.formatted(.dateTime.month(.wide).year())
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
