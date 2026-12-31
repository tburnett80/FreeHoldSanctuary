import Foundation
import Observation
import SanctuaryCore

/// What is on the server, one folder at a time, and restoring or removing from the device a selection of it.
@MainActor
@Observable
public final class PhotoLibraryModel {
    /// What is being done to a folder, which takes a while when it holds much.
    public enum FolderWork: Equatable, Sendable {
        case creating, renaming, deleting
        /// How many files are left to move. Nil until they have been counted.
        case moving(left: Int?)
    }

    /// A folder about to be deleted, and what is to be said first.
    public struct FolderDeletion: Equatable, Sendable {
        public let folder: String
        public let message: String
    }

    /// Files about to be renamed or moved to where their names are taken, while the user decides what to do.
    public struct NameQuestion: Equatable, Sendable {
        let changes: [Relocation]
        let doing: FolderWork
        public let message: String
    }

    public enum Filter: CaseIterable, Sendable {
        case all, photos, videos, notOnPhone
    }

    /// What is in the folder shown, as filtered, newest first. With "Not on phone" it is all of the Library that is not
    /// on this device. Worked out when something changes, not each time the screen is drawn.
    public private(set) var items: [BackedUpItem] = []
    /// The folders directly in the one shown, as paths. None with "Not on phone".
    public private(set) var folders: [String] = []
    /// The folder shown, such as "2026/12". Empty at the root and at the top of the Library.
    public private(set) var folder = ""
    /// Whether the Library itself is open, which holds the folders photo backup makes.
    public private(set) var isAtLibraryTop = false
    /// Whether what is shown is at the root, beside Contacts, Calendar and the Library.
    public var isAtRoot: Bool { folder.isEmpty && !isAtLibraryTop }
    public var isInLibrary: Bool { isAtLibraryTop || Folders.isBackup(folder) }
    public private(set) var filter = Filter.all
    /// Where something picked now would be sent.
    public var uploadFolder: String { folder.isEmpty ? Folders.top : folder }
    /// Whether there is anything at all, wherever it is.
    public var hasItems: Bool { index?.months.values.contains { $0.items > 0 } == true }
    /// Whether what belongs on the screen is still being read.
    public var isOpening: Bool { shownMonths.contains { loaded[$0] == nil } }
    /// Whether there is a folder to restore.
    public var canRestoreFolder: Bool {
        !folder.isEmpty && filter != .notOnPhone && !(items.isEmpty && folders.isEmpty)
    }
    /// How far the first reading of the whole list is, in files. Nil once it has been read.
    public private(set) var reading: (done: Int, of: Int)?
    /// Items on the server that are not on this device.
    public var missingCount: Int { missing.values.reduce(0) { $0 + $1.count } }
    /// Not known until the device has been looked at, which takes a while with many photos.
    public private(set) var presence = DevicePresence(isKnown: false)
    /// Whether only the photos the user picked can be seen, so others look as if they were not on the phone.
    public private(set) var isLimited = false
    public private(set) var isLoading = false
    /// What is in Recently deleted.
    public private(set) var deleted: [BackedUpItem] = []
    /// The number of items dealt with while restoring, and nil otherwise.
    public private(set) var restored: Int?
    /// The number of items being restored.
    public private(set) var restoring = 0
    /// Checking the device and the server before or while removing.
    public private(set) var isRemoving = false
    /// What would be removed, while the user is asked.
    public var removal: RemovalPlan?
    public var selection: Set<UUID> = []
    public var message: String?
    /// Why the list could not be brought up to date, to be said on the screen rather than in an alert.
    public private(set) var problem: String?
    /// Whether the last load brought the list up to date. Until it has, the list shown is a saved one.
    public private(set) var isCurrent = false
    /// When the list shown was last up to date.
    public private(set) var asOf: Date?

    private var index: LibraryIndex?
    /// The items of the months read, each as of the revision it had.
    private var loaded: [String: (revision: Int, items: [BackedUpItem])] = [:]
    /// By month, what is not on the device, with no names.
    private var missing: [String: [BackedUpItem]] = [:]
    /// The folders the server said it has, which includes the empty ones.
    private var kept: [String] = []
    public private(set) var folderWork: FolderWork?
    public private(set) var nameQuestion: NameQuestion?
    /// Whether tapping an item selects it, rather than opening it.
    public var isSelecting = false {
        didSet {
            if !isSelecting { selection = [] }
        }
    }
    private let folderChanges: any FolderManager
    private let library: any LibraryManager
    private let restores: any PhotoRestoreManager
    private let backup: any PhotoBackupManager
    private let device: any PhotoDeviceManager
    private let photos: any PhotoLibraryAccessor
    private let onSignInExpired: @MainActor () -> Void
    private let onAccountChanged: @MainActor () -> Void

    public init(
        library: any LibraryManager, restores: any PhotoRestoreManager, backup: any PhotoBackupManager,
        device: any PhotoDeviceManager, photos: any PhotoLibraryAccessor, folders: any FolderManager,
        onAccountChanged: @escaping @MainActor () -> Void = {}, onSignInExpired: @escaping @MainActor () -> Void
    ) {
        self.onAccountChanged = onAccountChanged
        self.library = library
        self.restores = restores
        self.backup = backup
        self.device = device
        self.photos = photos
        folderChanges = folders
        self.onSignInExpired = onSignInExpired
    }

    public var isRestoring: Bool { restored != nil }
    public var isBusy: Bool { isRestoring || isRemoving || folderWork != nil }
    public var selectedItems: [BackedUpItem] {
        loaded.values.flatMap(\.items).filter { selection.contains($0.id) }.sorted {
            ($0.takenAt ?? .distantPast) > ($1.takenAt ?? .distantPast)
        }
    }

    /// Opens a folder, or the root when it is empty.
    public func open(_ folder: String) async {
        // What is selected is acted on where it can be seen.
        isSelecting = false
        self.folder = folder
        isAtLibraryTop = false
        // The filters are the Library's.
        if folder.isEmpty { filter = .all }
        await readShown()
    }

    public func openLibrary() async {
        isSelecting = false
        folder = ""
        isAtLibraryTop = true
        await readShown()
    }

    public func show(_ filter: Filter) async {
        if (filter == .notOnPhone) != (self.filter == .notOnPhone) { isSelecting = false }
        self.filter = filter
        await readShown()
    }

    public func load() async {
        isLoading = true
        problem = nil
        defer { isLoading = false }
        do {
            // What was listed last is shown at once, as the server can take long to answer, or never does.
            if index == nil, let saved = await library.saved() {
                kept = await library.savedFolders()
                await show(saved)
            }
            let (progress, send) = AsyncStream.makeStream(of: LibraryProgress.self)
            let updating = Task { [library] in
                defer { send.finish() }
                return try await library.update { send.yield($0) }
            }
            // With a list already there, the device can be looked at while the server is asked.
            if !isCurrent, index != nil {
                try await lookAtDevice()
            }
            try await withTaskCancellationHandler {
                for await step in progress {
                    reading = step.index.isComplete ? nil : (step.index.files, step.expected)
                    await show(step.index)
                }
                let updated = try await updating.value
                isCurrent = true
                reading = nil
                // Only empty folders depend on it, so what was kept will do when it fails.
                if let folders = try? await library.updateFolders() { kept = folders }
                await show(updated)
            } onCancel: {
                updating.cancel()
            }
            try await lookAtDevice()
        } catch {
            isCurrent = false
            reading = nil
            // The screen says so itself when the server is out of reach.
            if error as? SanctuaryError != .unreachable { note(error) }
        }
    }

    private func show(_ index: LibraryIndex) async {
        self.index = index
        asOf = index.asOf
        loaded = loaded.filter { index.months[$0.key] != nil }
        await readShown()
    }

    /// The months with something that belongs on the screen.
    private var shownMonths: Set<String> {
        if filter == .notOnPhone {
            return Set(missing.filter { !$0.value.isEmpty }.keys)
        }
        // The top of the Library has folders only.
        if isAtLibraryTop { return [] }
        return Set((index?.months ?? [:]).filter { $0.value.paths.contains(folder) }.keys)
    }

    /// Reads what belongs on the screen or has changed, and lets go of the rest.
    private func readShown() async {
        refilter()
        guard let index else { return }
        let shown = shownMonths
        device.show(months: shown)
        // A month with something selected is kept, so the selection can still be acted on.
        loaded = loaded.filter { shown.contains($0.key) || $0.value.items.contains { selection.contains($0.id) } }
        for month in shown.union(loaded.keys).sorted(by: >) {
            guard let revision = index.months[month]?.revision, loaded[month]?.revision != revision else { continue }
            do {
                loaded[month] = (revision, try await library.items(inMonth: month))
            } catch {
                note(error)
            }
            refilter()
        }
    }

    private func lookAtDevice() async throws {
        let all = try await library.allItems()
        presence = try await device.presence(of: all)
        isLimited = photos.access() == .limited
        missing = presence.isKnown
            ? Dictionary(grouping: all.filter { $0.isMedia && presence.onDevice[$0.id] == nil }) { $0.month ?? "" } : [:]
        selection.formIntersection(all.map(\.id))
        await readShown()
    }

    public func thumbnail(of item: BackedUpItem) async -> Data? {
        await device.thumbnail(of: item, onDeviceAs: presence.onDevice[item.id])
    }

    /// Selects everything on the screen.
    public func selectAll() {
        isSelecting = true
        selection.formUnion(items.map(\.id))
    }

    public func restoreSelection() async {
        await restore(selectedItems)
    }

    /// Restores what is in the folder shown and in the folders below it, of the kind the filter shows.
    public func restoreFolder() async {
        guard canRestoreFolder else { return }
        let folder = folder
        var found: [BackedUpItem] = []
        do {
            for month in (index?.months ?? [:]).keys.sorted(by: >)
            where index?.months[month]?.paths.contains(where: { Folders.isWithin($0, folder) }) == true {
                found += try await library.items(inMonth: month).filter {
                    Folders.isWithin($0.folderPath, folder) && isShownKind($0)
                }
            }
        } catch {
            return show(error)
        }
        await restore(found)
    }

    public func restoreMissing() async {
        var items: [BackedUpItem] = []
        do {
            for month in missing.keys.sorted(by: >) {
                let wanted = Set(missing[month, default: []].map(\.id))
                items += try await library.items(inMonth: month).filter { wanted.contains($0.id) }
            }
        } catch {
            return show(error)
        }
        await restore(items)
    }

    private func restore(_ items: [BackedUpItem]) async {
        guard !items.isEmpty, !isBusy else { return }
        restored = 0
        restoring = items.count
        do {
            let result = try await restores.restore(items) { [weak self] done in
                Task { @MainActor in
                    if let self, let shown = self.restored, done > shown { self.restored = done }
                }
            }
            restored = nil
            selection = []
            message = Self.summary(result)
            await load()
        } catch {
            restored = nil
            show(error)
        }
    }

    /// Works out what of the selection can safely be removed from the device, for the user to agree to.
    public func planRemoval() async {
        let items = selectedItems
        guard !items.isEmpty, !isBusy else { return }
        isRemoving = true
        defer { isRemoving = false }
        do {
            let plan = try await device.planRemoval(of: items)
            if plan.candidates.isEmpty {
                message = "Nothing was removed. " + Self.kept(plan)
            } else {
                removal = plan
            }
        } catch {
            show(error)
        }
    }

    /// Removes what was agreed to. The system asks once more.
    public func remove(_ plan: RemovalPlan) async {
        guard !isBusy else { return }
        removal = nil
        isRemoving = true
        defer { isRemoving = false }
        do {
            let count = try await device.remove(plan)
            selection = []
            message = count == 0
                ? "Nothing was removed, because something changed. Try again."
                : "\(count) removed from this iPhone. iOS keeps what it removed in Recently Deleted for a while."
            await load()
        } catch {
            show(error)
        }
    }

    /// Says so when something is on the device more than once, as every copy goes. Empty otherwise.
    public static func copiesNote(_ plan: RemovalPlan) -> String {
        let copies = plan.copies
        guard let first = copies.first else { return "" }
        if copies.count == 1, first == plan.candidates.count {
            return first == 2
                ? "This photo is on your iPhone twice. Both copies will be removed."
                : "This photo is on your iPhone \(first) times. All \(first) copies will be removed."
        }
        return (copies.count == 1 ? "1 photo is" : "\(copies.count) photos are")
            + " on your iPhone more than once. Every copy will be removed."
    }

    /// Why some of the selection stays on the device. Empty when all of it can go.
    public static func kept(_ plan: RemovalPlan) -> String {
        var parts: [String] = []
        if plan.edited > 0 {
            parts.append("\(plan.edited) kept: edited, or with parts that are not backed up.")
        }
        if plan.notBackedUp > 0 {
            parts.append("\(plan.notBackedUp) kept: not completely on the server.")
        }
        if plan.unreadable > 0 {
            parts.append("\(plan.unreadable) kept: could not be read to check.")
        }
        if parts.isEmpty && plan.candidates.isEmpty {
            parts.append("None of the selection was recognised on this iPhone.")
        }
        return parts.joined(separator: " ")
    }

    /// Moves one item to Recently deleted. The caller asks the user first.
    public func delete(_ item: BackedUpItem) async {
        await change {
            // As the web app does, a folder stays when its last file goes.
            try await folderChanges.keep([item.folderPath])
            try await backup.remove(item)
        }
    }

    /// Renames one item. Where the name is taken, the user is asked first.
    public func rename(_ item: BackedUpItem, to name: String) async {
        if let problem = FileNames.problem(name) { return message = problem }
        await relocate(FileNames.relocations(renaming: item, to: name), .renaming)
    }

    /// - Parameter target: The folder to move them into, empty for the top.
    public func move(_ items: [BackedUpItem], into target: String) async {
        let changes = items.flatMap { item in
            item.files.compactMap { file -> Relocation? in
                let from = file.folder.map(Folders.browsed) ?? item.folderPath
                return from == target ? nil : Relocation(file: file, name: file.name, folder: target)
            }
        }
        await relocate(changes, .moving(left: nil))
    }

    /// Where files can be moved: the root and every folder. Nil when it is not known.
    public func allDestinations() async -> [String]? {
        await destinations(for: nil)
    }

    public func keepBoth() async {
        await answer(keepingBoth: true)
    }

    public func replace() async {
        await answer(keepingBoth: false)
    }

    public func cancelNameQuestion() {
        nameQuestion = nil
    }

    private func answer(keepingBoth: Bool) async {
        guard let question = nameQuestion else { return }
        nameQuestion = nil
        await apply(question.changes, question.doing, keepingBoth: keepingBoth)
    }

    private func relocate(_ changes: [Relocation], _ doing: FolderWork) async {
        guard !changes.isEmpty, !isBusy else { return }
        do {
            let taken = try await folderChanges.clashes(changes)
            guard taken == 0 else {
                return nameQuestion = NameQuestion(
                    changes: changes, doing: doing,
                    message: "\(taken) \(taken == 1 ? "name" : "names") already used there.")
            }
        } catch {
            return show(error)
        }
        await apply(changes, doing, keepingBoth: true)
    }

    private func apply(_ changes: [Relocation], _ doing: FolderWork, keepingBoth: Bool) async {
        await changeFolders(doing) {
            let replaced = try await folderChanges.relocate(changes, keepingBoth: keepingBoth) { left in
                Task { @MainActor [weak self] in self?.moved(left: left) }
            }
            // Only once the new ones are in their place.
            for item in BackedUpItem.grouping(replaced) {
                try await backup.remove(item)
            }
        }
    }

    /// Moves items to Recently deleted. The caller asks the user first.
    public func delete(_ items: [BackedUpItem]) async {
        await changeFolders(.deleting) {
            try await folderChanges.keep(Set(items.map(\.folderPath)).sorted())
            for item in items {
                try await backup.remove(item)
            }
        }
    }

    /// Creates a folder in the one shown.
    public func makeFolder(named name: String) async {
        // New folders are made at the root or in a folder, not beside the years.
        guard !isAtLibraryTop else { return }
        if let problem = Folders.nameProblem(name) { return message = problem }
        let path = Folders.join(folder, name)
        guard !isFixed(path) else { return message = errorText(for: SanctuaryError.folderNameTaken) }
        if let problem = Folders.pathProblem(path) { return message = problem }
        await changeFolders(.creating) { try await folderChanges.create(path) }
    }

    public func renameFolder(_ path: String, to name: String) async {
        guard name != Folders.lastPart(of: path) else { return }
        if let problem = Folders.nameProblem(name) { return message = problem }
        await moveFolder(path, toPath: Folders.join(Folders.parent(of: path), name))
    }

    /// - Parameter parent: The folder to move it into, empty for the top.
    public func moveFolder(_ path: String, into parent: String) async {
        guard parent != Folders.parent(of: path) else { return }
        await moveFolder(path, toPath: Folders.join(parent, Folders.lastPart(of: path)))
    }

    /// Where a folder can be moved: the top, and every folder but itself and those in it. Nil when it is not known.
    public func destinations(for path: String?) async -> [String]? {
        do {
            return [""] + (try await folderChanges.all()).filter { folder in
                path.map { !Folders.isWithin(folder, $0) } ?? true
            }
        } catch {
            show(error)
            return nil
        }
    }

    /// What to ask before deleting a folder. Nil when what is in it is not known.
    public func deletion(of path: String) async -> FolderDeletion? {
        do {
            let count = try await folderChanges.files(under: path).count
            guard count > 0 else { return FolderDeletion(folder: path, message: "It is empty.") }
            let days = await folderChanges.retentionDays()
            let until = days.map { "for \($0) days" } ?? "until the server erases them"
            return FolderDeletion(
                folder: path,
                message: "It has \(count) \(count == 1 ? "file" : "files") in it. They go to Recently deleted, "
                    + "where you can recover them \(until). Copies on this iPhone stay in Photos and are not "
                    + "backed up again.")
        } catch {
            show(error)
            return nil
        }
    }

    /// Its files go to Recently deleted. The caller asks the user first.
    public func deleteFolder(_ path: String) async {
        await changeFolders(.deleting) {
            try await folderChanges.keep([Folders.parent(of: path)])
            // Item by item, as deleting one is, so that automatic backup does not send any of them again.
            for item in BackedUpItem.grouping(try await folderChanges.files(under: path)) {
                try await backup.remove(item)
            }
            try await folderChanges.forget(path)
        }
    }

    /// Whether a folder at the root would have the name of one that is always there.
    private func isFixed(_ path: String) -> Bool {
        Folders.fixed.contains { Folders.sameName($0) == Folders.sameName(path) }
    }

    private func moveFolder(_ path: String, toPath target: String) async {
        guard !isFixed(target) else { return message = errorText(for: SanctuaryError.folderNameTaken) }
        if let problem = Folders.pathProblem(target) { return message = problem }
        await changeFolders(.moving(left: nil)) {
            try await folderChanges.move(path, to: target) { left in
                Task { @MainActor [weak self] in self?.moved(left: left) }
            }
        }
    }

    private func moved(left: Int) {
        // Reports can arrive out of order, or after the end.
        if case .moving(let before) = folderWork, left < before ?? .max {
            folderWork = .moving(left: left)
        }
    }

    private func changeFolders(_ doing: FolderWork, _ work: () async throws -> Void) async {
        guard !isBusy else { return }
        isSelecting = false
        folderWork = doing
        do {
            try await work()
        } catch {
            show(error)
        }
        folderWork = nil
        // Also after an error, since part of it may be done.
        await load()
    }

    public func loadDeleted() async {
        do {
            deleted = try await backup.deleted()
        } catch {
            show(error)
        }
    }

    public func recover(_ item: BackedUpItem) async {
        await change { try await backup.recover(item) }
        await loadDeleted()
    }

    /// Erases one item for good. The caller asks the user first.
    public func erase(_ item: BackedUpItem) async {
        await change { try await backup.erase(item) }
        await loadDeleted()
    }

    /// Erases everything in Recently deleted. The caller asks the user first.
    public func emptyDeleted() async {
        await change { try await backup.emptyDeleted() }
        await loadDeleted()
    }

    private func change(_ work: () async throws -> Void) async {
        guard !isBusy else { return }
        do {
            try await work()
        } catch {
            show(error)
        }
        // Also after an error, since part of it may be done.
        await load()
    }

    private func refilter() {
        items = loaded.keys.sorted(by: >).flatMap { loaded[$0]?.items.filter(matches) ?? [] }
        var shown = filter == .notOnPhone
            ? [] : Folders.children(of: folder, among: (index?.months.values.flatMap(\.paths) ?? []) + kept)
        if folder.isEmpty {
            shown = shown.filter { Folders.isBackup($0) == isAtLibraryTop }
        }
        folders = shown
    }

    private func matches(_ item: BackedUpItem) -> Bool {
        if filter == .notOnPhone {
            return item.isMedia && presence.isKnown && presence.onDevice[item.id] == nil
        }
        return !isAtLibraryTop && item.folderPath == folder && isShownKind(item)
    }

    private func isShownKind(_ item: BackedUpItem) -> Bool {
        switch filter {
        case .all, .notOnPhone: true
        case .photos: !item.isOnlyVideo
        case .videos: item.isOnlyVideo
        }
    }

    private static func summary(_ result: RestoreResult) -> String {
        var parts = ["\(result.restored) put back into Photos."]
        if result.alreadyOnDevice > 0 {
            let was = result.alreadyOnDevice == 1 ? "was" : "were"
            parts.append("\(result.alreadyOnDevice) \(was) already on this device.")
        }
        if result.failed > 0 {
            parts.append("\(result.failed) could not be restored.")
        }
        if result.notMedia > 0 {
            let was = result.notMedia == 1 ? "is not a photo or video, so it was" : "are not photos or videos, so they were"
            parts.append(
                "\(result.notMedia) \(was) not added to Photos. Touch and hold to save or share a copy.")
        }
        return parts.joined(separator: " ")
    }

    /// Something nobody asked for failed, so no alert is put in the way.
    private func note(_ error: any Error) {
        if error as? SanctuaryError == .signInExpired {
            onSignInExpired()
        } else if isAboutTheAccount(error) {
            onAccountChanged()
        } else {
            problem = passingText(for: error)
        }
    }

    private func show(_ error: any Error) {
        if error as? SanctuaryError == .signInExpired {
            onSignInExpired()
        } else if isAboutTheAccount(error) {
            onAccountChanged()
        } else if let text = errorText(for: error) {
            message = text
        }
    }
}
