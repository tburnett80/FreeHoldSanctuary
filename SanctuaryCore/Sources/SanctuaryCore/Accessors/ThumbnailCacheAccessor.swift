import Foundation

/// Small pictures of originals, kept on the device in a folder per month and found by the original's checksum.
public protocol ThumbnailCacheAccessor: Sendable {
    func load(_ checksum: FileChecksum) -> Data?
    /// A picture that cannot be saved is made again another time.
    func save(_ picture: Data, for checksum: FileChecksum, month: String?)
    /// Says which months the Library has open, whose pictures are not to be cleared away.
    func show(_ months: Set<String>)
}

public final class DiskThumbnailCacheAccessor: ThumbnailCacheAccessor, @unchecked Sendable {
    private struct Picture {
        var month: String
        var bytes: Int64
        var usedAt: Date
    }

    /// Where items with no date go.
    private static let undated = "undated"
    private static let shownFile = "shown"

    private let folder: URL
    private let limit: ThumbnailLimit
    private let cap: ThumbnailCapEngine
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    /// What is on disk, read on first use.
    private var pictures: [String: Picture]?
    private var total = (count: 0, bytes: Int64(0))
    private var shown: [String: Date] = [:]
    private var onScreen: Set<String> = []

    public init(
        folder: URL, limit: ThumbnailLimit = .standard, cap: ThumbnailCapEngine = ThumbnailCapEngine(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.folder = folder
        self.limit = limit
        self.cap = cap
        self.now = now
    }

    public func load(_ checksum: FileChecksum) -> Data? {
        lock.withLock {
            read()
            let name = Self.name(checksum)
            guard let picture = pictures?[name], let data = try? Data(contentsOf: file(name, picture.month)) else {
                return nil
            }
            let used = now()
            pictures?[name]?.usedAt = used
            try? FileManager.default.setAttributes(
                [.modificationDate: used], ofItemAtPath: file(name, picture.month).path)
            return data
        }
    }

    public func save(_ data: Data, for checksum: FileChecksum, month: String?) {
        lock.withLock {
            read()
            let name = Self.name(checksum)
            let month = month.flatMap { $0.isEmpty ? nil : $0 } ?? Self.undated
            let file = file(name, month)
            try? FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? data.write(to: file, options: .atomic)) != nil else { return }
            forget(name, keeping: month)
            pictures?[name] = Picture(month: month, bytes: Int64(data.count), usedAt: now())
            total.count += 1
            total.bytes += Int64(data.count)
            trim()
        }
    }

    public func show(_ months: Set<String>) {
        lock.withLock {
            read()
            onScreen = Set(months.map { $0.isEmpty ? Self.undated : $0 })
            let time = now()
            for month in onScreen {
                shown[month] = time
            }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(shown).write(to: folder.appending(path: Self.shownFile), options: .atomic)
            trim()
        }
    }

    private func trim() {
        guard total.count > limit.count || total.bytes > limit.bytes, let pictures else { return }
        let months = Dictionary(grouping: pictures) { $0.value.month }
        let clearing = cap.clearing(
            months.map { month, held in
                CachedMonth(
                    month: month, count: held.count, bytes: held.reduce(0) { $0 + $1.value.bytes },
                    shownAt: shown[month])
            }, onScreen: onScreen, limit: limit)
        for month in clearing.remove {
            for (name, _) in months[month] ?? [] {
                delete(name)
            }
        }
        for (month, keep) in clearing.shrink {
            var count = 0
            var bytes = Int64(0)
            for (name, picture) in (months[month] ?? []).sorted(by: { $0.value.usedAt > $1.value.usedAt }) {
                count += 1
                bytes += picture.bytes
                if count > keep.count || bytes > keep.bytes {
                    delete(name)
                }
            }
        }
    }

    private func delete(_ name: String) {
        guard let picture = pictures?.removeValue(forKey: name) else { return }
        try? FileManager.default.removeItem(at: file(name, picture.month))
        total.count -= 1
        total.bytes -= picture.bytes
    }

    /// Drops what is counted under a name, and its file when that is in another month.
    private func forget(_ name: String, keeping month: String) {
        guard let old = pictures?.removeValue(forKey: name) else { return }
        if old.month != month {
            try? FileManager.default.removeItem(at: file(name, old.month))
        }
        total.count -= 1
        total.bytes -= old.bytes
    }

    private func read() {
        guard pictures == nil else { return }
        var found: [String: Picture] = [:]
        let files = FileManager.default
        shown = (try? Data(contentsOf: folder.appending(path: Self.shownFile)))
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        for entry in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where entry != Self.shownFile {
            var isFolder: ObjCBool = false
            let path = folder.appending(path: entry)
            guard files.fileExists(atPath: path.path, isDirectory: &isFolder) else { continue }
            // Kept by an earlier version straight in the folder.
            if !isFolder.boolValue {
                let target = file(entry, Self.undated)
                try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? files.moveItem(at: path, to: target)
            }
        }
        for month in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where month != Self.shownFile {
            for name in (try? files.contentsOfDirectory(atPath: folder.appending(path: month).path)) ?? [] {
                let attributes = try? files.attributesOfItem(atPath: file(name, month).path)
                found[name] = Picture(
                    month: month, bytes: (attributes?[.size] as? NSNumber)?.int64Value ?? 0,
                    usedAt: attributes?[.modificationDate] as? Date ?? .distantPast)
            }
        }
        pictures = found
        total = (found.count, found.values.reduce(0) { $0 + $1.bytes })
    }

    private func file(_ name: String, _ month: String) -> URL {
        folder.appending(path: month).appending(path: name)
    }

    private static func name(_ checksum: FileChecksum) -> String {
        checksum.sha256.map { String(format: "%02x", $0) }.joined()
    }
}
