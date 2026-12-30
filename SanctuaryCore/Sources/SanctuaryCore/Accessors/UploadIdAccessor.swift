import Foundation

/// Remembers the ID each upload was started under, so that one cut off by closing the app can be continued.
public protocol UploadIdAccessor: Sendable {
    func load() throws -> [FileChecksum: UUID]
    func save(_ id: UUID, for checksum: FileChecksum) throws
    /// Forgets them all, as when what would be sent changes.
    func removeAll() throws
}

/// One entry to a line, added at the end. The last one for a file counts.
public struct DiskUploadIdAccessor: UploadIdAccessor {
    private struct Entry: Codable {
        let checksum: FileChecksum
        let id: UUID
    }

    private let file: URL

    public init(file: URL) {
        self.file = file
    }

    public func load() throws -> [FileChecksum: UUID] {
        guard FileManager.default.fileExists(atPath: file.path) else {
            return [:]
        }
        let text = try onDevice { try Data(contentsOf: file) }
        var ids: [FileChecksum: UUID] = [:]
        for line in text.split(separator: UInt8(ascii: "\n")) {
            if let entry = try? JSONDecoder().decode(Entry.self, from: Data(line)) {
                ids[entry.checksum] = entry.id
            }
        }
        return ids
    }

    public func save(_ id: UUID, for checksum: FileChecksum) throws {
        try onDevice {
            // Starts with a new line, so an earlier line that was cut short does not swallow this one.
            var line = Data("\n".utf8)
            line += try JSONEncoder().encode(Entry(checksum: checksum, id: id))
            if !FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try line.write(to: file)
                return
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        }
    }

    public func removeAll() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try onDevice { try FileManager.default.removeItem(at: file) }
    }

    private func onDevice<Result>(_ work: () throws -> Result) throws -> Result {
        do {
            return try work()
        } catch {
            throw SanctuaryError.deviceStorage
        }
    }
}
