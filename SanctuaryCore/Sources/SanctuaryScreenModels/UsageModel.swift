import Foundation
import Observation
import SanctuaryCore

/// How much of the server the account uses, and how long it keeps what was deleted.
@MainActor
@Observable
public final class UsageModel {
    public private(set) var usage: AccountUsage?
    public private(set) var message: String?

    private let manager: any UsageManager
    private let onSignInExpired: @MainActor () -> Void
    private let onAccountChanged: @MainActor () -> Void

    public init(
        manager: any UsageManager, onAccountChanged: @escaping @MainActor () -> Void = {},
        onSignInExpired: @escaping @MainActor () -> Void
    ) {
        self.onAccountChanged = onAccountChanged
        self.manager = manager
        self.onSignInExpired = onSignInExpired
    }

    public var usageText: String? {
        usage.map { usage in
            sizeText(usage.usedBytes) + (usage.limitBytes.map { " of \(sizeText($0))" } ?? "")
        }
    }

    /// The usual choices, with what is set now.
    public var retentionChoices: [Int] {
        Set([7, 30, 90, 365] + [usage?.deletedRetentionDays].compactMap { $0 }).sorted()
    }

    public func load() async {
        await work { self.usage = try await self.manager.usage() }
    }

    public func keepDeleted(days: Int) async {
        await work {
            try await self.manager.keepDeleted(days: days)
            self.usage = try await self.manager.usage()
        }
    }

    private func work(_ action: () async throws -> Void) async {
        message = nil
        do {
            try await action()
        } catch SanctuaryError.signInExpired {
            onSignInExpired()
        } catch where isAboutTheAccount(error) {
            onAccountChanged()
        } catch {
            message = errorText(for: error)
        }
    }
}
