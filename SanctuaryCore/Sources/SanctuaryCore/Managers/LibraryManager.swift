import Foundation

/// What is on the server, by month, from the list kept on the device.
public protocol LibraryManager: Sendable {
    /// Without asking the server. Nil when there is nothing kept yet.
    func saved() async -> LibraryIndex?
    /// Brings the list up to date with the server.
    func update(report: @escaping @Sendable (LibraryProgress) -> Void) async throws -> LibraryIndex
    /// The folders the server said it has, empty ones included, without asking it.
    func savedFolders() async -> [String]
    /// Asks the server for them and keeps the answer.
    func updateFolders() async throws -> [String]
    /// A month's items, newest first, without those in Recently deleted.
    func items(inMonth month: String) async throws -> [BackedUpItem]
    /// Every item, newest first, with only what comparing them with the device takes: no names.
    func allItems() async throws -> [BackedUpItem]
}

extension LibraryManager {
    /// Whether the whole list has been read once.
    public func hasWholeList() async -> Bool { await saved()?.isComplete == true }
}

public struct DefaultLibraryManager: LibraryManager {
    private let library: any LibraryEngine

    public init(library: any LibraryEngine) {
        self.library = library
    }

    public func saved() async -> LibraryIndex? {
        await library.saved()
    }

    public func update(report: @escaping @Sendable (LibraryProgress) -> Void) async throws -> LibraryIndex {
        try await library.update(report: report)
    }

    public func savedFolders() async -> [String] {
        await library.savedFolders()
    }

    public func updateFolders() async throws -> [String] {
        try await library.updateFolders()
    }

    public func items(inMonth month: String) async throws -> [BackedUpItem] {
        BackedUpItem.grouping(try await library.files(inMonth: month).filter { $0.deletedAt == nil })
    }

    public func allItems() async throws -> [BackedUpItem] {
        // The files of one item are all in one month, so the months can be done at once.
        let months = try await library.shortMonths()
        return await withTaskGroup(of: (Int, [BackedUpItem]).self) { group in
            for (position, files) in months.enumerated() {
                group.addTask { (position, BackedUpItem.grouping(files.filter { $0.deletedAt == nil })) }
            }
            var items = [[BackedUpItem]](repeating: [], count: months.count)
            for await (position, month) in group {
                items[position] = month
            }
            return items.flatMap { $0 }
        }
    }
}
