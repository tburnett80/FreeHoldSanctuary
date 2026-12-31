import Foundation

@testable import SanctuaryCore

/// The server's list of changes, worked out from whatever a fake server holds when asked.
final class ChangeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [UUID: (version: Int64, file: RemoteFile?)] = [:]
    private var version: Int64 = 0
    var list = "list-1"
    var pageSize = 500
    /// Added to what the server says it holds, so the two do not add up.
    var miscount = 0
    /// Errors thrown once each, by request number.
    var failures: [Int: SanctuaryError] = [:]
    private(set) var asked: [(list: String?, after: Int64)] = []

    /// A database rebuilt: another list, numbered again.
    func rebuild() {
        lock.withLock {
            list += "+"
            seen = [:]
            version = 0
        }
    }

    func changes(live: [RemoteFile], deleted: [RemoteFile], list asked: String?, after: Int64) throws -> FileChanges {
        try lock.withLock {
            self.asked.append((asked, after))
            if let failure = failures.removeValue(forKey: self.asked.count) {
                throw failure
            }
            var held = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            for var file in deleted {
                file.deletedAt = Sample.now
                held[file.id] = file
            }
            for (id, file) in held.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where seen[id]?.file != file {
                version += 1
                seen[id] = (version, file)
            }
            for (id, entry) in seen where entry.file != nil && held[id] == nil {
                version += 1
                seen[id] = (version, nil)
            }
            if after > 0, asked != list || after > version {
                throw SanctuaryError.listReset
            }
            let newer = seen.filter { $0.value.version > after }.sorted { $0.value.version < $1.value.version }
            let page = newer.prefix(pageSize)
            return FileChanges(
                list: list, changes: page.map { id, entry in entry.file.map(FileChange.file) ?? .erased(id) },
                next: page.last?.value.version ?? after, more: newer.count > page.count,
                liveCount: live.count + miscount)
        }
    }
}

enum TestLibrary {
    static func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

    static func store(_ folder: URL = folder()) -> DiskLibraryStoreAccessor {
        DiskLibraryStoreAccessor(folder: folder, crypto: ToyCrypto(), key: { Data(repeating: 3, count: 32) })
    }

    static func account() -> FakeAccounts {
        FakeAccounts(
            Account(
                connection: Sample.connection,
                tokens: Tokens(accessToken: "access-1", refreshToken: nil, expiresAt: .distantFuture)))
    }
}

/// Every file that is not deleted, newest upload first, as the Library has them.
func listed(_ library: DefaultLibraryEngine) async throws -> [RemoteFile] {
    var files: [RemoteFile] = []
    for month in try await library.update().months.keys {
        files += try await library.files(inMonth: month)
    }
    return files.filter { $0.deletedAt == nil }.sorted { $0.uploadedAt > $1.uploadedAt }
}
