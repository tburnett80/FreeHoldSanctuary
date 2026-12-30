import Foundation

/// Remembers whether the first-run setup is still to be finished.
public protocol SetupAccessor: Sendable {
    func isPending() -> Bool
    func setPending(_ pending: Bool)
}

public struct UserDefaultsSetupAccessor: SetupAccessor {
    private static let key = "setupPending"

    private let suite: String?

    public init(suite: String? = nil) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func isPending() -> Bool { defaults.bool(forKey: Self.key) }

    public func setPending(_ pending: Bool) { defaults.set(pending, forKey: Self.key) }
}
