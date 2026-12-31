import Foundation

/// Creating, renaming, moving and deleting folders, and renaming and moving files, as the web app does it. Paths are as the Library is browsed, where
/// the top is "" and a path is "Family/Scans".
public protocol FolderManager: Sendable {
    /// Every folder there is, empty ones included.
    func all() async throws -> [String]
    /// The files in a folder and in the folders below it, without those in Recently deleted.
    func files(under folder: String) async throws -> [RemoteFile]
    /// Creates an empty folder.
    func create(_ path: String) async throws
    /// Makes folders that are about to be emptied stay.
    func keep(_ folders: [String]) async throws
    /// Renames or moves a folder and everything in it, one file after the other. `left` is told how many are left.
    /// Stopped halfway, what went over stays there and the rest stays where it was.
    func move(_ from: String, to: String, left: @escaping @Sendable (Int) -> Void) async throws
    /// Removes what keeps a folder, and those below it, while empty. Never a file.
    func forget(_ folder: String) async throws
    /// How many would get a name that another file in their folder has.
    func clashes(_ changes: [Relocation]) async throws -> Int
    /// Renames and moves files. Where a name is taken, the file is numbered when `keepingBoth`, and otherwise the other
    /// one is replaced: those are given back, whole items, for the caller to move to Recently deleted.
    func relocate(
        _ changes: [Relocation], keepingBoth: Bool, left: @escaping @Sendable (Int) -> Void
    ) async throws -> [RemoteFile]
    /// How long what is deleted can be recovered. Nil when the server does not say.
    func retentionDays() async -> Int?
}

public struct DefaultFolderManager: FolderManager {
    private let accessTokens: any AccessTokenEngine
    private let remoteFiles: any RemoteFileAccessor
    private let accounts: any RemoteAccountAccessor
    private let vaults: any VaultEngine
    private let library: any LibraryEngine

    public init(
        accessTokens: any AccessTokenEngine, remoteFiles: any RemoteFileAccessor,
        accounts: any RemoteAccountAccessor, vaults: any VaultEngine, library: any LibraryEngine
    ) {
        self.accessTokens = accessTokens
        self.remoteFiles = remoteFiles
        self.accounts = accounts
        self.vaults = vaults
        self.library = library
    }

    public func all() async throws -> [String] {
        let paths: [String]
        if try vaults.current().isEncrypting {
            // The server does not know the folders of encrypted files, or the names of encrypted folders.
            try await library.update()
            let live = try await library.shortFiles().filter { $0.deletedAt == nil }
            paths = live.map(Self.folder) + (try await stored().map(\.path))
        } else {
            let access = try await accessTokens.access()
            paths = try await remoteFiles.folders(on: access.server, accessToken: access.accessToken) ?? []
        }
        return Set(paths.flatMap { Folders.trail(to: $0) }).sorted { $0.localizedCompare($1) == .orderedAscending }
    }

    public func files(under folder: String) async throws -> [RemoteFile] {
        try await library.update()
        var found: [RemoteFile] = []
        // Only the full list has names.
        for month in (await library.saved()?.months.keys).map(Array.init) ?? [] {
            found += try await library.files(inMonth: month).filter {
                $0.deletedAt == nil && Folders.isWithin(Self.folder($0), folder)
            }
        }
        return found
    }

    public func create(_ path: String) async throws {
        let wanted = Folders.sameName(path)
        guard try await !all().contains(where: { Folders.sameName($0) == wanted }) else {
            throw SanctuaryError.folderNameTaken
        }
        try await save(UUID(), path)
    }

    public func keep(_ folders: [String]) async throws {
        let wanted = Set(folders).filter { !$0.isEmpty && !Folders.isDateFolder($0) }
        guard !wanted.isEmpty else { return }
        let made = Set(try await stored().map { Folders.sameName($0.path) })
        for folder in wanted.sorted() where !made.contains(Folders.sameName(folder)) {
            try await save(UUID(), folder)
        }
    }

    public func move(_ from: String, to: String, left: @escaping @Sendable (Int) -> Void) async throws {
        guard from != to else { return }
        // Its name in another case is a rename, not a move into itself.
        if Folders.isWithin(to, from), Folders.sameName(to) != Folders.sameName(from) {
            throw SanctuaryError.folderIntoItself
        }
        let wanted = Folders.sameName(to)
        let others = try await all().filter { !Folders.isWithin($0, from) }
        guard !others.contains(where: { Folders.sameName($0) == wanted }) else {
            throw SanctuaryError.folderNameTaken
        }
        let files = try await files(under: from)
        // Before anything is changed, so that nothing is left half done over a file that could never be.
        guard !files.contains(where: \.isUnreadable) else { throw SanctuaryError.fileUnreadable }
        let made = try await stored().filter { Folders.isWithin($0.path, from) }
        // Stored first, so that the folder is there whole if this stops halfway.
        try await keep([Folders.parent(of: from)])
        if !made.contains(where: { $0.path == from }) {
            try await save(UUID(), to)
        }
        var remaining = files.count
        for file in files {
            left(remaining)
            remaining -= 1
            try await setDetails(file, name: file.name, folder: to + Self.folder(file).dropFirst(from.count))
        }
        for folder in made {
            try await save(folder.id, to + folder.path.dropFirst(from.count))
        }
    }

    public func forget(_ folder: String) async throws {
        for stored in try await stored() where Folders.isWithin(stored.path, folder) {
            let access = try await accessTokens.access()
            try await remoteFiles.deleteFolder(id: stored.id, on: access.server, accessToken: access.accessToken)
        }
    }

    public func clashes(_ changes: [Relocation]) async throws -> Int {
        let others = try await neighbours(of: changes)
        return changes.count { change in
            others[change.folder, default: []].contains { Folders.sameName($0.name) == Folders.sameName(change.name) }
        }
    }

    public func relocate(
        _ changes: [Relocation], keepingBoth: Bool, left: @escaping @Sendable (Int) -> Void
    ) async throws -> [RemoteFile] {
        let others = try await neighbours(of: changes)
        var used: [String: Set<String>] = [:]
        var replaced: [UUID: RemoteFile] = [:]
        var remaining = changes.count
        for change in changes {
            let there = others[change.folder, default: []]
            var names = used[change.folder] ?? Set(there.map { Folders.sameName($0.name) })
            var name = change.name
            if keepingBoth, names.contains(Folders.sameName(name)) {
                var number = 1
                let parts = FileNames.split(change.name)
                repeat {
                    name = "\(parts.stem) (\(number))\(parts.ending)"
                    number += 1
                } while names.contains(Folders.sameName(name))
            }
            names.insert(Folders.sameName(name))
            used[change.folder] = names
            left(remaining)
            remaining -= 1
            try await apply(change.file, name: name, folder: change.folder)
            if !keepingBoth {
                // Its own other half is not replaced.
                let strangers = there.filter { change.file.groupID == nil || $0.groupID != change.file.groupID }
                for item in BackedUpItem.grouping(strangers)
                where item.files.contains(where: { Folders.sameName($0.name) == Folders.sameName(change.name) }) {
                    for file in item.files {
                        replaced[file.id] = file
                    }
                }
            }
        }
        return Array(replaced.values)
    }

    /// The files in each folder something goes to, those being changed left out.
    private func neighbours(of changes: [Relocation]) async throws -> [String: [RemoteFile]] {
        let moving = Set(changes.map(\.file.id))
        let folders = Set(changes.map(\.folder))
        // Everything is within the top.
        let all = try await files(under: "")
        return Dictionary(
            grouping: all.filter { folders.contains(Self.folder($0)) && !moving.contains($0.id) }, by: Self.folder)
    }

    private func apply(_ file: RemoteFile, name: String, folder: String) async throws {
        let from = Self.folder(file)
        guard name != file.name || folder != from else { return }
        if folder != from {
            try await keep([from])
        }
        try await setDetails(file, name: name, folder: folder)
    }

    public func retentionDays() async -> Int? {
        guard let access = try? await accessTokens.access() else { return nil }
        return try? await accounts.usage(on: access.server, accessToken: access.accessToken)?.deletedRetentionDays
    }

    private static func folder(_ file: RemoteFile) -> String {
        Folders.browsed(
            file.folder ?? file.takenMonth.map { $0.replacingOccurrences(of: "-", with: "/") } ?? "Undated")
    }

    /// The folders kept by themselves, with their paths opened. One that cannot be read is left out.
    private func stored() async throws -> [(id: UUID, path: String)] {
        let vault = try vaults.current()
        let access = try await accessTokens.access()
        return try await remoteFiles.storedFolders(on: access.server, accessToken: access.accessToken)
            .compactMap { folder in
                let path = folder.path ?? folder.info.flatMap { try? vault.folderPath($0, key: folder.key) }
                return path.map { (folder.id, Folders.browsed($0)) }
            }
    }

    private func save(_ id: UUID, _ path: String) async throws {
        let vault = try vaults.current()
        let sealed = vault.isEncrypting ? try vault.sealFolder(path) : nil
        let access = try await accessTokens.access()
        try await remoteFiles.saveFolder(
            id: id, path: sealed == nil ? path : nil, sealed: sealed, on: access.server,
            accessToken: access.accessToken)
    }

    /// Only what differs is sent for a plain file. An encrypted one's details all go anew.
    private func setDetails(_ file: RemoteFile, name: String, folder: String) async throws {
        let vault = try vaults.current()
        let sealed = vault.isEncrypting ? try vault.sealDetails(of: file, name: name, folder: folder) : nil
        let access = try await accessTokens.access()
        try await remoteFiles.setDetails(
            of: file.id, name: sealed != nil || name == file.name ? nil : name,
            folder: sealed != nil || folder == Self.folder(file) ? nil : folder.isEmpty ? Folders.top : folder,
            sealed: sealed, on: access.server, accessToken: access.accessToken)
    }
}
