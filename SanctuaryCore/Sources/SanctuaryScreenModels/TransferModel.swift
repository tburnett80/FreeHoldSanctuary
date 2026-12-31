import Foundation
import Observation
import SanctuaryCore

/// What the user sends or fetches by hand: one picked file up, and one item down to be saved or shared.
@MainActor
@Observable
public final class TransferModel {
    public enum Upload: Equatable {
        case none
        case preparing
        /// The originals are ready and the user is asked what they are called and where they go.
        case choosingFolder
        /// The folder has a file of that name, and the user is asked what to do.
        case nameTaken
        /// "Wi-Fi only" is on and there is no Wi-Fi. Goes on by itself.
        case waitingForWiFi(FileToUpload)
        case sending(FileToUpload, fraction: Double)
        /// Can be tried again with the same file.
        case failed(FileToUpload)
    }

    /// Checked copies of the files of one or more items, to save, share or open in another app.
    public struct Download: Identifiable, Equatable {
        public let items: [BackedUpItem]
        public let copies: [URL]
        public var id: UUID { items[0].id }
    }

    /// What a picked item is called and where it can go.
    public struct FolderChoice: Identifiable, Equatable, Sendable {
        public let id: UUID
        /// Its original name, or the one chosen before. It can be changed.
        public var name: String
        /// Where it goes unless another folder is chosen: the folder the Library shows, or its top.
        public var folder: String
        /// The folders there are, apart from the top.
        public let folders: [String]
        /// Why it could not be sent as chosen before.
        public var problem: String?
    }

    /// A name that is in the folder already.
    public struct TakenName: Equatable, Sendable {
        public let name: String
        public let folder: String
        /// What it is sent as to keep both.
        public let keepBoth: String
    }

    public private(set) var upload = Upload.none
    public private(set) var choice: FolderChoice?
    public private(set) var takenName: TakenName?
    /// The item being downloaded.
    public private(set) var downloading: UUID?
    /// The last download. Set to nil when the user is done with it.
    public var download: Download? {
        didSet {
            if let old = oldValue, old != download {
                old.copies.forEach(backup.discard)
            }
        }
    }
    public var message: String?
    /// A picked item the app was not allowed to see. The user is asked to allow it.
    public var needsAccess: String?

    /// What is left to send of one picked item. A Live Photo is two files.
    private struct Batch {
        var name: String
        var queue: [FileToUpload]
        /// The folder the Library showed when the item was picked.
        var openFolder: String?
        var clash: NameClash?
        /// Moved to Recently deleted once the new files are stored.
        var replaced: [RemoteFile] = []
        /// Of this item's files, those the server had already.
        var found: Set<UUID> = []
        /// Set once something was sent, to its month, which may be unknown.
        var sentMonth: String??
        var isDeleted = false
        /// Where it was found, when it was there already.
        var foundIn: String?
        var folder: String?
        var choice: FolderChoice?
    }

    private var batch: Batch?
    private var openFolder: String?
    private let backup: any BackupManager
    private let photos: any PhotoLibraryAccessor
    private let onSignInExpired: @MainActor () -> Void
    private let onAccountChanged: @MainActor () -> Void
    private let pause: @Sendable () async -> Void
    /// Returns once it is known that sending is right.
    private let confirm: @MainActor () async throws -> Void

    /// - Parameter pause: Waits between two looks at the connection.
    public init(
        backup: any BackupManager, photos: any PhotoLibraryAccessor,
        confirm: @escaping @MainActor () async throws -> Void = {},
        onAccountChanged: @escaping @MainActor () -> Void = {},
        onSignInExpired: @escaping @MainActor () -> Void,
        pause: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(3)) }
    ) {
        self.photos = photos
        self.pause = pause
        self.confirm = confirm
        self.onAccountChanged = onAccountChanged
        self.backup = backup
        self.onSignInExpired = onSignInExpired
    }

    public var canUpload: Bool { upload == .none }
    /// True while the phone should stay awake.
    public var isSending: Bool {
        switch upload {
        case .preparing, .sending: true
        case .none, .failed, .waitingForWiFi, .choosingFolder, .nameTaken: false
        }
    }

    /// Sends the originals of a picked item, and nothing when the app may not see it. The picker's own copy can
    /// differ from the original, so it is never sent.
    /// - Parameter libraryID: The picked item in Photos.
    /// - Parameter openFolder: The folder the Library shows. Nil when it shows everything.
    public func uploadPicked(libraryID: String?, openFolder: String? = nil) async {
        self.openFolder = openFolder
        await upload(libraryID, afterChoosing: false)
    }

    /// Lets the user add the item to the photos the app may see, then sends it.
    /// - Parameter choose: Shows the system's screen for choosing those photos, and returns when it is closed.
    public func allowAndUpload(_ libraryID: String, choose: () async -> Void) async {
        needsAccess = nil
        guard canUpload else { return }
        await choose()
        await upload(libraryID, afterChoosing: true)
    }

    /// Sends a file picked in Files.
    /// - Parameter openFolder: The folder the Library shows. Nil when it shows everything.
    public func uploadFile(at url: URL, openFolder: String? = nil) async {
        guard canUpload else { return }
        self.openFolder = openFolder
        upload = .preparing
        do {
            try await offer([try await backup.copy(ofFile: url)])
        } catch {
            giveUp(error)
        }
    }

    /// Asks what the picked files are called and where they go, or sends them when there is nothing to ask.
    private func offer(_ files: [FileToUpload]) async throws {
        guard let first = files.first else { return }
        batch = Batch(name: first.name, queue: files, openFolder: openFolder)
        // Nothing to ask when the server has all of it: it stays where it is.
        var isNew = false
        for file in files where !isNew {
            isNew = try await backup.existing(file) == nil
        }
        if isNew, let folders = try await backup.folders() {
            ask(
                FolderChoice(
                    id: UUID(), name: first.name, folder: batch?.openFolder ?? Folders.top,
                    folders: folders.filter { $0 != Folders.top }))
        } else {
            await sendAll()
        }
    }

    private func giveUp(_ error: any Error) {
        batch?.queue.forEach { backup.discard($0.url) }
        batch = nil
        upload = .none
        show(error)
    }

    private func upload(_ libraryID: String?, afterChoosing: Bool) async {
        guard canUpload else { return }
        upload = .preparing
        do {
            var access = photos.access()
            if access == .notAsked {
                access = await photos.requestAccess()
            }
            guard access == .full || access == .limited else {
                stop(
                    "Nothing was uploaded, because FreeHold is not allowed to see your photos. Allow it in iOS Settings, "
                        + "under Apps, FreeHold, Photos.")
                return
            }
            let files = if let libraryID { try await backup.originals(ofItem: libraryID) } else { [FileToUpload]() }
            guard !files.isEmpty else {
                if let libraryID, access == .limited, !afterChoosing {
                    upload = .none
                    needsAccess = libraryID
                } else {
                    stop(
                        "Nothing was uploaded, because FreeHold cannot see that item in Photos. If it is from a shared "
                            + "album, save it to your library first and pick the saved one.")
                }
                return
            }
            try await offer(files)
        } catch {
            giveUp(error)
        }
    }

    /// Sends the picked item once the user has said as what and where to.
    /// - Parameter name: Nothing typed keeps the original name.
    /// - Parameter folder: A path such as "Family/Scans". Nothing is the root.
    public func sendPicked(as name: String, to folder: String) async {
        guard upload == .choosingFolder, var asked = choice else { return }
        choice = nil
        upload = .preparing
        let chosen = Folders.path(fromTyped: folder)
        let queue = batch?.queue ?? []
        for (index, renamed) in FileNames.renamed(queue.map(\.name), to: name).enumerated() {
            batch?.queue[index].name = renamed
            batch?.queue[index].folder = chosen
        }
        batch?.folder = chosen
        let first = batch?.queue.first?.name ?? asked.name
        batch?.name = first
        do {
            let new = try await newFiles()
            if let clash = try await backup.clash(of: new.map(\.name), inFolder: chosen) {
                batch?.clash = clash
                takenName = TakenName(
                    name: new.first?.name ?? asked.name, folder: chosen, keepBoth: clash.keepBoth.first ?? "")
                upload = .nameTaken
                return
            }
        } catch {
            // Nothing was sent, so it can be chosen again.
            asked.folder = chosen
            asked.name = first
            asked.problem = errorText(for: error)
            ask(asked)
            if asked.problem == nil || isAboutTheAccount(error) || error as? SanctuaryError == .signInExpired {
                show(error)
            }
            return
        }
        await sendAll()
    }

    /// Sends it, and then moves what had the name to Recently deleted.
    public func replace() async {
        guard upload == .nameTaken, let clash = batch?.clash else { return }
        takenName = nil
        batch?.replaced = clash.replaced
        await sendAll()
    }

    /// Sends it under a numbered name.
    public func keepBoth() async {
        guard upload == .nameTaken, let clash = batch?.clash else { return }
        takenName = nil
        upload = .preparing
        do {
            let new = Set(try await newFiles().map(\.id))
            var names = clash.keepBoth
            for index in (batch?.queue ?? []).indices where new.contains(batch?.queue[index].id ?? UUID()) {
                guard !names.isEmpty else { break }
                batch?.queue[index].name = names.removeFirst()
            }
            let first = batch?.queue.first?.name ?? ""
            batch?.name = clash.keepBoth.first ?? first
        } catch {
            upload = .nameTaken
            takenName = TakenName(
                name: batch?.name ?? "", folder: batch?.folder ?? Folders.top, keepBoth: clash.keepBoth.first ?? "")
            show(error)
            return
        }
        await sendAll()
    }

    /// The files of the picked item that the server does not have. Only these get the name.
    private func newFiles() async throws -> [FileToUpload] {
        var new: [FileToUpload] = []
        for file in batch?.queue ?? [] where try await backup.existing(file) == nil {
            new.append(file)
        }
        return new
    }

    /// The user chose no folder or name, so nothing is sent. Does nothing once one has been chosen.
    public func cancelChoice() {
        guard choice != nil else { return }
        discardUpload()
    }

    /// The user would rather send nothing. Does nothing once one of the others has been chosen.
    public func cancelTakenName() {
        guard takenName != nil else { return }
        discardUpload()
    }

    private func ask(_ choice: FolderChoice) {
        batch?.choice = choice
        self.choice = choice
        upload = .choosingFolder
    }

    private static func place(_ folder: String) -> String {
        folder == Folders.top ? "in My files" : "in \(folder)"
    }

    private func stop(_ why: String) {
        upload = .none
        message = why
    }

    public func retryUpload() async {
        guard case .failed = upload else { return }
        await sendAll()
    }

    /// Gives up an upload that failed or is waiting.
    public func discardUpload() {
        switch upload {
        case .failed, .waitingForWiFi, .choosingFolder, .nameTaken: break
        case .none, .preparing, .sending: return
        }
        batch?.queue.forEach { backup.discard($0.url) }
        batch = nil
        choice = nil
        takenName = nil
        upload = .none
    }

    /// Downloads every file of an item. Nothing is offered unless all of them are identical to what was uploaded.
    public func save(_ item: BackedUpItem) async {
        await save([item])
    }

    public func save(_ items: [BackedUpItem]) async {
        guard downloading == nil, let first = items.first else { return }
        downloading = first.id
        defer { downloading = nil }
        var copies: [URL] = []
        do {
            for file in items.flatMap(\.files) {
                copies.append(try await backup.download(file))
            }
            download = Download(items: items, copies: copies)
        } catch {
            copies.forEach(backup.discard)
            show(error)
        }
    }

    /// Sends what is left of the picked item, and says how it went.
    private func sendAll() async {
        while let file = batch?.queue.first {
            guard await send(file) else { return }
        }
        guard let done = batch else { return }
        // Only once the new one is safely there.
        let replaced = done.sentMonth == nil ? [] : done.replaced.filter { !done.found.contains($0.id) }
        var isLeft = false
        if !replaced.isEmpty {
            upload = .preparing
            do {
                try await backup.delete(replaced)
            } catch {
                isLeft = true
            }
        }
        batch = nil
        upload = .none
        message =
            if done.sentMonth != nil, let folder = done.folder {
                "\(done.name) is backed up, \(Self.place(folder))."
                    + (isLeft
                        ? " The one it replaces could not be moved to Recently deleted. Delete it in the Library." : "")
            } else if let month = done.sentMonth {
                month == nil
                    ? "\(done.name) is backed up. It has no date, so it is under No date at the end of the Library."
                    : "\(done.name) is backed up, under the month it was taken."
            } else if done.isDeleted {
                "\(done.name) is in Recently deleted on the server, so it was not sent again. Recover it there."
            } else {
                "\(done.name) is already backed up\(done.foundIn.map { ", \(Self.place($0))" } ?? ""), so it was not sent again."
            }
    }

    /// False when it did not get through, or was given up.
    private func send(_ file: FileToUpload) async -> Bool {
        upload = .preparing
        do {
            // Looked for before anything is sent, under any name.
            if let found = try await backup.existing(file) {
                backup.discard(file.url)
                batch?.queue.removeFirst()
                if found.eraseAt != nil {
                    batch?.isDeleted = true
                    return true
                }
                batch?.foundIn = found.folder
                batch?.found.insert(found.id)
                if let group = found.groupID, let count = batch?.queue.count {
                    // The other half of a Live Photo joins the one that is there.
                    for index in 0..<count {
                        batch?.queue[index].groupID = group
                    }
                }
                return true
            }
            if await backup.isHeldBack() {
                upload = .waitingForWiFi(file)
                repeat {
                    await pause()
                    // Given up meanwhile.
                    guard upload == .waitingForWiFi(file) else { return false }
                } while await backup.isHeldBack()
            }
            try await confirm()
            upload = .sending(file, fraction: 0)
            let stored = try await backup.upload(file) { [weak self] fraction in
                Task { @MainActor in self?.sent(fraction, of: file) }
            }
            batch?.queue.removeFirst()
            batch?.sentMonth = .some(stored.takenMonth)
            return true
        } catch {
            // Wi-Fi went away on the way. What arrived is kept, so this goes on from there.
            if error as? SanctuaryError == .unreachable, await backup.isHeldBack() {
                return await send(file)
            }
            // Another folder can still be chosen.
            if [.invalidFolder, .folderUnavailable].contains(error as? SanctuaryError), var choice = batch?.choice {
                choice.problem = errorText(for: error)
                choice.folder = batch?.folder ?? choice.folder
                choice.name = batch?.queue.first?.name ?? choice.name
                batch?.replaced = []
                ask(choice)
                return false
            }
            upload = .failed(file)
            show(error)
            return false
        }
    }

    private func sent(_ fraction: Double, of file: FileToUpload) {
        // Reports can arrive late or out of order.
        if case .sending(file, let shown) = upload, fraction > shown {
            upload = .sending(file, fraction: fraction)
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
