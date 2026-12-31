import Foundation

/// One change to the server's files.
public enum FileChange: Equatable, Sendable {
    /// Added or changed, as it is now. One in Recently deleted has a `deletedAt`.
    case file(RemoteFile)
    case erased(UUID)

    public var id: UUID {
        switch self {
        case .file(let file): file.id
        case .erased(let id): id
        }
    }
}

/// A page of what changed on the server.
public struct FileChanges: Equatable, Sendable {
    /// Which list the change numbers belong to. It is another one once the server's database is rebuilt.
    public let list: String
    public let changes: [FileChange]
    /// The change number to ask from next.
    public let next: Int64
    public let more: Bool
    /// How many files the server holds that are not deleted.
    public let liveCount: Int

    public init(list: String, changes: [FileChange], next: Int64, more: Bool, liveCount: Int) {
        self.list = list
        self.changes = changes
        self.next = next
        self.more = more
        self.liveCount = liveCount
    }
}

public struct ItemCount: Codable, Equatable, Sendable {
    public var all: Int
    /// Of them, those that are only video.
    public var videos: Int

    public init(all: Int = 0, videos: Int = 0) {
        self.all = all
        self.videos = videos
    }
}

/// What a month holds, known without opening it.
public struct MonthSummary: Codable, Equatable, Sendable {
    public var items: ItemCount
    /// Of the items the user put in a folder of their own, by folder.
    public var folders: [String: ItemCount]
    /// Files that are not deleted.
    public var files: Int
    /// Another number each time the month changes.
    public var revision: Int

    public init(items: ItemCount, folders: [String: ItemCount] = [:], files: Int, revision: Int = 0) {
        self.items = items
        self.folders = folders
        self.files = files
        self.revision = revision
    }
}

/// How far the list kept on the device is, and what is in it.
public struct LibraryIndex: Codable, Equatable, Sendable {
    public let server: URL
    /// Nil until the server has answered once.
    public var list: String?
    /// The change number the list is up to.
    public var after: Int64 = 0
    /// Whether every file has been received at least once.
    public var isComplete = false
    /// When the list was last brought up to date.
    public var asOf: Date?
    /// Such as "2026-12". Empty for files with no date.
    public var months: [String: MonthSummary] = [:]

    public init(server: URL) {
        self.server = server
    }

    /// Files held that are not deleted.
    public var files: Int { months.values.reduce(0) { $0 + $1.files } }
}

/// Sent while the list is brought up to date.
public struct LibraryProgress: Equatable, Sendable {
    public let index: LibraryIndex
    /// Files the server has, going by its last answer.
    public let expected: Int

    public init(index: LibraryIndex, expected: Int) {
        self.index = index
        self.expected = expected
    }
}
