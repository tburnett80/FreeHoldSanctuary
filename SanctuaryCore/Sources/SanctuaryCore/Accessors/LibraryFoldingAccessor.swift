import Foundation

/// Remembers which months of the Library the user has opened, and which years closed.
public protocol LibraryFoldingAccessor: Sendable {
    /// Nil when nothing has been remembered yet.
    func load() -> Set<String>?
    func save(_ folding: Set<String>)
}

public struct UserDefaultsLibraryFoldingAccessor: LibraryFoldingAccessor {
    private static let key = "libraryFolding"

    private let suite: String?

    public init(suite: String? = nil) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func load() -> Set<String>? { defaults.stringArray(forKey: Self.key).map(Set.init) }

    public func save(_ folding: Set<String>) { defaults.set(folding.sorted(), forKey: Self.key) }
}
