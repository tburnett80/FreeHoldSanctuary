import Foundation

/// Remembers checksums of originals, so that each is read only once.
public protocol ChecksumCacheAccessor: Sendable {
    func load() throws -> [String: FileChecksum]
    func save(_ checksum: FileChecksum, for key: String) throws
}

/// One entry to a line, added at the end, so that saving stays quick with many entries.
public struct DiskChecksumCacheAccessor: ChecksumCacheAccessor {
    private struct Entry: Codable {
        let key: String
        let checksum: FileChecksum
    }

    private let file: URL

    public init(file: URL) {
        self.file = file
    }

    public func load() throws -> [String: FileChecksum] {
        guard FileManager.default.fileExists(atPath: file.path) else {
            return [:]
        }
        let text = try onDevice { try Data(contentsOf: file) }
        var checksums: [String: FileChecksum] = [:]
        // A line cut short when the app was stopped is skipped. That original is read again.
        for line in text.split(separator: UInt8(ascii: "\n")) {
            if let entry = try? JSONDecoder().decode(Entry.self, from: Data(line)) {
                checksums[entry.key] = entry.checksum
            }
        }
        return checksums
    }

    public func save(_ checksum: FileChecksum, for key: String) throws {
        try onDevice {
            // Starts with a new line, so an earlier line that was cut short does not swallow this one.
            var line = Data("\n".utf8)
            line += try JSONEncoder().encode(Entry(key: key, checksum: checksum))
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

    private func onDevice<Result>(_ work: () throws -> Result) throws -> Result {
        do {
            return try work()
        } catch {
            throw SanctuaryError.deviceStorage
        }
    }
}
