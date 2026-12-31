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
        /// The originals are ready and the user is asked where they go.
        case choosingFolder
        /// "Wi-Fi only" is on and there is no Wi-Fi. Goes on by itself.
        case waitingForWiFi(FileToUpload)
        case sending(FileToUpload, fraction: Double)
        /// Can be tried again with the same file.
        case failed(FileToUpload)
    }

    /// Checked copies of an item's files, to save or share.
    public struct Download: Identifiable, Equatable {
        public let item: BackedUpItem
        public let copies: [URL]
        public var id: UUID { item.id }
    }

    /// Where a picked item can go.
    public struct FolderChoice: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let name: String
        /// Where it goes unless another folder is chosen, such as "2026/12".
        public let month: String
        /// The user's own folders.
        public let folders: [String]
        /// Why the folder chosen before could not be used.
        public var problem: String?
    }

    public private(set) var upload = Upload.none
    public private(set) var choice: FolderChoice?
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
        let name: String
        var queue: [FileToUpload]
        /// Set once something was sent, to its month, which may be unknown.
        var sentMonth: String??
        var isDeleted = false
        /// Where it was found, when it was there already.
        var foundIn: String?
        var folder: String?
        var choice: FolderChoice?
    }

    private var batch: Batch?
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
        case .none, .failed, .waitingForWiFi, .choosingFolder: false
        }
    }

    /// Sends the originals of a picked item, and nothing when the app may not see it. The picker's own copy can
    /// differ from the original, so it is never sent.
    /// - Parameter libraryID: The picked item in Photos.
    public func uploadPicked(libraryID: String?) async {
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
            guard let first = files.first else {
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
            batch = Batch(name: first.name, queue: files)
            // Nothing to ask when the server has all of it: it stays where it is.
            var isNew = false
            for file in files where !isNew {
                isNew = try await backup.existing(file) == nil
            }
            if isNew, let folders = try await backup.folders() {
                ask(
                    FolderChoice(
                        id: UUID(), name: first.name, month: Self.monthFolder(first.takenAt),
                        folders: folders.filter { !Self.isDateFolder($0) }))
            } else {
                await sendAll()
            }
        } catch {
            batch?.queue.forEach { backup.discard($0.url) }
            batch = nil
            upload = .none
            show(error)
        }
    }

    /// Sends the picked item once the user has said where to.
    /// - Parameter folder: Nil, or empty, files it by when it was taken.
    public func sendPicked(to folder: String?) async {
        guard upload == .choosingFolder, choice != nil else { return }
        choice = nil
        let typed = folder?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.newlines))
        let chosen = typed?.isEmpty == false ? typed : nil
        batch?.folder = chosen
        if let count = batch?.queue.count {
            for index in 0..<count {
                batch?.queue[index].folder = chosen
            }
        }
        await sendAll()
    }

    /// The user chose no folder, so nothing is sent. Does nothing once one has been chosen.
    public func cancelChoice() {
        guard choice != nil else { return }
        discardUpload()
    }

    private func ask(_ choice: FolderChoice) {
        batch?.choice = choice
        self.choice = choice
        upload = .choosingFolder
    }

    private static func monthFolder(_ takenAt: Date?) -> String {
        guard let takenAt else { return "Undated" }
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: takenAt)
        return String(format: "%04d/%02d", parts.year ?? 0, parts.month ?? 0)
    }

    /// One the server makes by itself.
    private static func isDateFolder(_ folder: String) -> Bool {
        folder == "Undated" || folder.wholeMatch(of: /[0-9]{4}(\/(0[1-9]|1[0-2]))?/) != nil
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
        case .failed, .waitingForWiFi, .choosingFolder: break
        case .none, .preparing, .sending: return
        }
        batch?.queue.forEach { backup.discard($0.url) }
        batch = nil
        choice = nil
        upload = .none
    }

    /// Downloads every file of an item. Nothing is offered unless all of them are identical to what was uploaded.
    public func save(_ item: BackedUpItem) async {
        guard downloading == nil else { return }
        downloading = item.id
        defer { downloading = nil }
        var copies: [URL] = []
        do {
            for file in item.files {
                copies.append(try await backup.download(file))
            }
            download = Download(item: item, copies: copies)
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
        batch = nil
        upload = .none
        message =
            if done.sentMonth != nil, let folder = done.folder {
                "\(done.name) is backed up, in \(folder)."
            } else if let month = done.sentMonth {
                month == nil
                    ? "\(done.name) is backed up. It has no date, so it is under No date at the end of the Library."
                    : "\(done.name) is backed up, under the month it was taken."
            } else if done.isDeleted {
                "\(done.name) is in Recently deleted on the server, so it was not sent again. Recover it there."
            } else {
                "\(done.name) is already backed up\(done.foundIn.map { ", in \($0)" } ?? ""), so it was not sent again."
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
