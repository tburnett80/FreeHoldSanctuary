import Foundation

/// Keeps the list on the device in step with the server, by asking only for what changed.
public protocol LibraryEngine: Sendable {
    /// What is kept for the signed-in server, without asking it. Nil when there is nothing yet.
    func saved() async -> LibraryIndex?
    /// Applies what changed since last time, and returns the list as it then is. A first time, or a list that no longer
    /// fits the server's, is read from the start. One that was interrupted carries on where it was.
    @discardableResult
    func update(report: @escaping @Sendable (LibraryProgress) -> Void) async throws -> LibraryIndex
    /// The folders the server said it has, empty ones included, without asking it.
    func savedFolders() async -> [String]
    /// Asks the server for them and keeps the answer.
    func updateFolders() async throws -> [String]
    /// Takes in a file the server has just stored, ahead of the next update.
    func add(_ file: RemoteFile) async throws
    /// A month's files with everything about them.
    func files(inMonth month: String) async throws -> [RemoteFile]
    /// Every file by month, newest month first, deleted ones too, with what comparing them takes.
    func shortMonths() async throws -> [[RemoteFile]]
}

extension LibraryEngine {
    @discardableResult
    public func update() async throws -> LibraryIndex { try await update { _ in } }

    /// Every file, deleted ones too, with what comparing them takes.
    public func shortFiles() async throws -> [RemoteFile] {
        try await shortMonths().flatMap { $0 }
    }
}

public actor DefaultLibraryEngine: LibraryEngine {
    /// Pages applied between writes, after the first. Writing each would rewrite large months over and over.
    static let pagesPerWrite = 10

    private let accessTokens: any AccessTokenEngine
    private let accounts: any AccountAccessor
    private let remoteFiles: any RemoteFileAccessor
    private let store: any LibraryStoreAccessor
    private let vaults: any VaultEngine
    private let now: @Sendable () -> Date
    /// The update under way, so two never write at once.
    private var running: Task<LibraryIndex, any Error>?
    private var listeners: [@Sendable (LibraryProgress) -> Void] = []

    public init(
        accessTokens: any AccessTokenEngine, accounts: any AccountAccessor, remoteFiles: any RemoteFileAccessor,
        store: any LibraryStoreAccessor, vaults: any VaultEngine, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.accessTokens = accessTokens
        self.accounts = accounts
        self.remoteFiles = remoteFiles
        self.store = store
        self.vaults = vaults
        self.now = now
    }

    public func saved() -> LibraryIndex? {
        guard let server = try? accounts.load()?.connection.server, (try? vaults.current()) != nil,
            let index = try? store.index(), index.server == server
        else { return nil }
        return index
    }

    public func update(report: @escaping @Sendable (LibraryProgress) -> Void) async throws -> LibraryIndex {
        // Joins one already under way. It asked the server moments ago.
        listeners.append(report)
        if let running {
            return try await running.value
        }
        let task = Task { try await bringUpToDate() }
        running = task
        defer {
            running = nil
            listeners = []
        }
        return try await task.value
    }

    public func savedFolders() -> [String] {
        guard saved() != nil else { return [] }
        return (try? store.folders()) ?? []
    }

    public func updateFolders() async throws -> [String] {
        let access = try await accessTokens.access()
        let vault = try vaults.current()
        let paths: [String]
        if vault.isEncrypting {
            // The server does not know their names. One that cannot be read is left out, and those that hold files are
            // known from the files.
            paths = try await remoteFiles.storedFolders(on: access.server, accessToken: access.accessToken)
                .compactMap { folder in folder.info.flatMap { try? vault.folderPath($0, key: folder.key) } }
        } else {
            paths = try await remoteFiles.folders(on: access.server, accessToken: access.accessToken) ?? []
        }
        let folders = Set(paths.map(Folders.browsed)).subtracting([""]).sorted()
        // Signed out, or signed in elsewhere, while the server was asked.
        guard try accounts.load()?.connection.server == access.server else { throw SanctuaryError.signInExpired }
        try store.save(folders: folders)
        return folders
    }

    public func files(inMonth month: String) throws -> [RemoteFile] {
        try store.files(inMonth: month)
    }

    public func shortMonths() async throws -> [[RemoteFile]] {
        guard let index = saved() else { return [] }
        return try await readShort(index.months.keys.sorted(by: >))
    }

    /// At once, as each month is a file of its own and there are many.
    private func readShort(_ months: [String]) async throws -> [[RemoteFile]] {
        try await withThrowingTaskGroup(of: (Int, [RemoteFile]).self) { [store] group in
            for (position, month) in months.enumerated() {
                group.addTask { (position, try store.shortFiles(inMonth: month)) }
            }
            var files = [[RemoteFile]](repeating: [], count: months.count)
            for try await (position, month) in group {
                files[position] = month
            }
            return files
        }
    }

    public func add(_ file: RemoteFile) throws {
        // An update under way gets it from the server.
        guard running == nil, var index = saved() else { return }
        // A file only just stored is new, or already in its month, so no other month needs reading.
        var places: [UUID: String] = [:]
        try apply([Self.read(.file(file), vaults.current())], to: &index, &places)
        try store.save(index)
    }

    private func bringUpToDate() async throws -> LibraryIndex {
        // Once more from the start when what is kept turns out not to fit.
        do {
            return try await readChanges()
        } catch SanctuaryError.listReset, SanctuaryError.deviceStorage {
            store.remove()
            return try await readChanges()
        }
    }

    private func readChanges() async throws -> LibraryIndex {
        var access = try await accessTokens.access()
        var index: LibraryIndex
        if let kept = try store.index(), kept.server == access.server {
            index = kept
        } else {
            store.remove()
            index = LibraryIndex(server: access.server)
        }
        var places: [UUID: String]?
        var waiting: [FileChange] = []
        var pages = 0
        while true {
            try Task.checkCancellation()
            // Each time, because a first read outlasts a token.
            access = try await accessTokens.access()
            let page = try await remoteFiles.changes(
                list: index.list, after: index.after, on: access.server, accessToken: access.accessToken)
            let vault = try vaults.current()
            waiting += page.changes.map { Self.read($0, vault) }
            pages += 1
            let isLast = !page.more || page.changes.isEmpty
            guard isLast || pages % Self.pagesPerWrite == 1 else {
                index.list = page.list
                index.after = page.next
                continue
            }
            index.list = page.list
            index.after = page.next
            if !waiting.isEmpty {
                if places == nil {
                    places = try await self.places(index)
                }
                try apply(waiting, to: &index, &places!)
                waiting = []
            }
            if isLast {
                // What is kept must add up to what the server says it has.
                guard index.files == page.liveCount else { throw SanctuaryError.listReset }
                index.isComplete = true
                index.asOf = now()
            }
            // Signed out, or signed in elsewhere, while this was going on.
            guard try accounts.load()?.connection.server == access.server else {
                throw SanctuaryError.signInExpired
            }
            // Last, so that an update cut short asks for the same changes again.
            try store.save(index)
            for listener in listeners {
                listener(LibraryProgress(index: index, expected: page.liveCount))
            }
            if isLast {
                return index
            }
        }
    }

    /// Which month each file kept is in.
    private func places(_ index: LibraryIndex) async throws -> [UUID: String] {
        let months = Array(index.months.keys)
        var places: [UUID: String] = [:]
        for (month, files) in zip(months, try await readShort(months)) {
            for file in files {
                places[file.id] = month
            }
        }
        return places
    }

    /// Writes the months the changes touch. Applying a change twice does no harm.
    private func apply(_ changes: [FileChange], to index: inout LibraryIndex, _ places: inout [UUID: String]) throws {
        // The last word on each file.
        let latest = Dictionary(changes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var added: [String: [RemoteFile]] = [:]
        var touched: Set<String> = []
        for (id, change) in latest {
            if let month = places.removeValue(forKey: id) {
                touched.insert(month)
            }
            if case .file(let file) = change {
                let month = file.takenMonth ?? ""
                places[id] = month
                touched.insert(month)
                added[month, default: []].append(file)
            }
        }
        for month in touched {
            var files = try store.files(inMonth: month).filter { latest[$0.id] == nil }
            files += added[month] ?? []
            try store.save(files, short: files.map(Self.short), inMonth: month)
            if files.isEmpty {
                index.months[month] = nil
            } else {
                var summary = Self.summary(of: files)
                // Not a count, which would start over with the list and pass for one already read.
                summary.revision = Int.random(in: 1 ... .max)
                index.months[month] = summary
            }
        }
    }

    /// With encrypted details read, once. What was read is kept and the encrypted copy of it is not.
    private static func read(_ change: FileChange, _ vault: Vault) -> FileChange {
        guard case .file(var file) = change else { return change }
        file = vault.reveal(file)
        if !file.isUnreadable {
            file.info = nil
        }
        return .file(file)
    }

    private static func short(_ file: RemoteFile) -> RemoteFile {
        var file = file
        // A camera format known only by its name is still a picture once the name is left out.
        if file.isMedia, !file.isVideo, !file.contentType.hasPrefix("image/"), !file.isUnreadable {
            file.contentType = "image/x-unknown"
        }
        file.name = ""
        file.key = nil
        file.info = nil
        return file
    }

    private static func summary(of files: [RemoteFile]) -> MonthSummary {
        let live = files.filter { $0.deletedAt == nil }
        let items = BackedUpItem.grouping(live)
        return MonthSummary(items: items.count, paths: Set(items.map(\.folderPath)), files: live.count)
    }
}
