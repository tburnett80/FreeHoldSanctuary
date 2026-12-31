import Foundation

/// Each file gets a folder of its own inside `root`, so names never clash.
public struct DiskLocalFileAccessor: LocalFileAccessor {
    private static let chunkBytes = 1024 * 1024
    private static let maxNameBytes = 200

    private let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    public func read(_ url: URL, consume: (Data) throws -> Void) throws {
        let file = try onDevice { try FileHandle(forReadingFrom: url) }
        defer { try? file.close() }
        while let chunk = try releasingMemory({ try onDevice { try file.read(upToCount: Self.chunkBytes) } }),
            !chunk.isEmpty
        {
            try releasingMemory { try consume(chunk) }
        }
    }

    public func write(_ destination: URL, _ body: ((Data) throws -> Void) throws -> Void) throws {
        try onDevice { try Data().write(to: destination) }
        let target = try onDevice { try FileHandle(forWritingTo: destination) }
        defer { try? target.close() }
        try body { piece in
            try releasingMemory { try onDevice { try target.write(contentsOf: piece) } }
        }
    }

    public func copy(_ url: URL, from offset: Int64, to destination: URL) throws {
        #if canImport(Darwin)
        // A file picked in Files belongs to another app, and can be read only while this is held.
        let isScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isScoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        #endif
        let source = try onDevice { try FileHandle(forReadingFrom: url) }
        defer { try? source.close() }
        try onDevice {
            try source.seek(toOffset: UInt64(offset))
            try Data().write(to: destination)
        }
        let target = try onDevice { try FileHandle(forWritingTo: destination) }
        defer { try? target.close() }
        while let chunk = try releasingMemory({ try onDevice { try source.read(upToCount: Self.chunkBytes) } }),
            !chunk.isEmpty
        {
            try releasingMemory { try onDevice { try target.write(contentsOf: chunk) } }
        }
    }

    public func newFile() throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try onDevice { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        return folder.appendingPathComponent("content", isDirectory: false)
    }

    public func rename(_ url: URL, to name: String) throws -> URL {
        let target = url.deletingLastPathComponent().appendingPathComponent(Self.safeName(name), isDirectory: false)
        if target != url {
            try onDevice { try FileManager.default.moveItem(at: url, to: target) }
        }
        return target
    }

    public func remove(_ url: URL) {
        let folder = url.standardizedFileURL.deletingLastPathComponent()
        if folder.deletingLastPathComponent().path == root.path {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Keeps a name from the server from pointing anywhere else or being refused by the file system.
    static func safeName(_ name: String) -> String {
        var safe = String(name.map { character in
            let isUnsafe = "/\\:".contains(character)
                || character.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            return isUnsafe ? "_" : character
        })
        if safe.hasPrefix(".") {
            safe = "_" + safe.dropFirst()
        }
        guard safe.utf8.count > maxNameBytes else {
            return safe.isEmpty ? "file" : safe
        }

        // Shorten the start and keep the extension, which decides what can open the file.
        let dot = safe.lastIndex(of: ".") ?? safe.endIndex
        let ending = safe[dot...].utf8.count <= 20 ? String(safe[dot...]) : ""
        var start = String(safe[..<(ending.isEmpty ? safe.endIndex : dot)])
        while start.utf8.count + ending.utf8.count > maxNameBytes {
            start.removeLast()
        }
        return start + ending
    }

    private func onDevice<Result>(_ work: () throws -> Result) throws -> Result {
        do {
            return try work()
        } catch {
            throw SanctuaryError.deviceStorage
        }
    }

    /// On Apple platforms each chunk would otherwise stay in memory until the whole file has been read.
    private func releasingMemory<Result>(_ work: () throws -> Result) rethrows -> Result {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: work)
        #else
        return try work()
        #endif
    }
}
