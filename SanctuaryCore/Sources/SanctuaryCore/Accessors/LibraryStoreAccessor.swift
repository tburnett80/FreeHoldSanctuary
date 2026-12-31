import Foundation

/// The server's list of files as kept on the device: an index, and two lists for each month. The full one is what the
/// Library shows. The short one leaves out names and keys, and is what everything is compared with.
public protocol LibraryStoreAccessor: Sendable {
    /// Nil when nothing is kept. Throws when what is kept cannot be read.
    func index() throws -> LibraryIndex?
    func save(_ index: LibraryIndex) throws
    func files(inMonth month: String) throws -> [RemoteFile]
    func shortFiles(inMonth month: String) throws -> [RemoteFile]
    /// Replaces a month's lists. Empty ones remove the month.
    func save(_ files: [RemoteFile], short: [RemoteFile], inMonth month: String) throws
    /// The folders the server keeps, so that empty ones show without it.
    func folders() throws -> [String]
    func save(folders: [String]) throws
    func remove()
}

/// Each list is a file of its own, encrypted with a key that stays on the device, and left out of the device's backups.
public struct DiskLibraryStoreAccessor: LibraryStoreAccessor {
    private let folder: URL
    private let crypto: any CryptoPrimitives
    private let key: @Sendable () throws -> Data

    public init(folder: URL, crypto: any CryptoPrimitives, key: @escaping @Sendable () throws -> Data) {
        self.folder = folder
        self.crypto = crypto
        self.key = key
    }

    public func index() throws -> LibraryIndex? {
        try read(LibraryIndex.self, "index")
    }

    public func save(_ index: LibraryIndex) throws {
        try write(index, "index")
    }

    public func files(inMonth month: String) throws -> [RemoteFile] {
        try read([RemoteFile].self, "full-" + month) ?? []
    }

    public func shortFiles(inMonth month: String) throws -> [RemoteFile] {
        try read([RemoteFile].self, "short-" + month) ?? []
    }

    public func save(_ files: [RemoteFile], short: [RemoteFile], inMonth month: String) throws {
        if files.isEmpty {
            try? FileManager.default.removeItem(at: folder.appending(path: "full-" + month))
            try? FileManager.default.removeItem(at: folder.appending(path: "short-" + month))
        } else {
            try write(files, "full-" + month)
            try write(short, "short-" + month)
        }
    }

    public func folders() throws -> [String] {
        try read([String].self, "folders") ?? []
    }

    public func save(folders: [String]) throws {
        try write(folders, "folders")
    }

    public func remove() {
        try? FileManager.default.removeItem(at: folder)
    }

    private static let nonceBytes = 12

    private func read<Value: Decodable>(_ type: Value.Type, _ name: String) throws -> Value? {
        let file = folder.appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            let stored = try Data(contentsOf: file)
            guard stored.count > Self.nonceBytes else { throw SanctuaryError.deviceStorage }
            let plain = try crypto.open(
                Data(stored.dropFirst(Self.nonceBytes)), key: key(), nonce: Data(stored.prefix(Self.nonceBytes)))
            return try JSONDecoder().decode(Value.self, from: plain)
        } catch {
            throw SanctuaryError.deviceStorage
        }
    }

    /// Each file is written whole, so one cut short is never seen.
    private func write(_ value: some Encodable, _ name: String) throws {
        do {
            try prepare()
            var random = SystemRandomNumberGenerator()
            let nonce = Data((0..<Self.nonceBytes).map { _ in UInt8.random(in: .min ... .max, using: &random) })
            let sealed = try crypto.seal(JSONEncoder().encode(value), key: key(), nonce: nonce)
            try (nonce + sealed).write(to: folder.appending(path: name), options: .atomic)
        } catch {
            throw SanctuaryError.deviceStorage
        }
    }

    private func prepare() throws {
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if canImport(Darwin)
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        #endif
    }
}
