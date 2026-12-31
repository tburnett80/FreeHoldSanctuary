import Foundation
import Observation
import SanctuaryCore

/// Turning sync on for contacts or the calendar, keeping it going, and bringing deleted records back.
@MainActor
@Observable
public final class SyncModel {
    public let kind: SyncKind
    public private(set) var isOn = false
    public private(set) var isWorking = false
    /// What turning on would do, while the user decides.
    public private(set) var preview: SyncPreview?
    /// The near matches the user says are the same. None unless they say so: keeping both loses nothing.
    public var merging: Set<UUID> = []
    public private(set) var result: SyncResult?
    public private(set) var deleted: [DeletedRecord] = []
    public private(set) var message: String?
    /// What the server has, for looking through. Nil until it has been read.
    public private(set) var entries: [ListedRecord]?
    /// Why it could not be read.
    public private(set) var entriesProblem: String?

    private let manager: any SyncManager
    private let onSignInExpired: @MainActor () -> Void
    private let onAccountChanged: @MainActor () -> Void

    /// Returns once it is known that sending is right.
    private let confirm: @MainActor () async throws -> Void

    public init(
        kind: SyncKind, manager: any SyncManager, confirm: @escaping @MainActor () async throws -> Void = {},
        onAccountChanged: @escaping @MainActor () -> Void = {},
        onSignInExpired: @escaping @MainActor () -> Void
    ) {
        self.onAccountChanged = onAccountChanged
        self.confirm = confirm
        self.kind = kind
        self.manager = manager
        self.onSignInExpired = onSignInExpired
        isOn = (try? manager.isOn()) ?? false
    }

    /// Looks at both sides before anything changes.
    public func prepare() async {
        await work {
            self.merging = []
            self.preview = try await self.manager.preview()
        }
    }

    public func cancel() {
        preview = nil
    }

    public func turnOn() async {
        guard let preview else { return }
        await work {
            try await self.confirm()
            let matches = preview.nearMatches.filter { self.merging.contains($0.id) }
            self.result = try await self.manager.turnOn(merging: matches)
            self.isOn = true
            self.preview = nil
        }
    }

    public func turnOff() {
        do {
            try manager.turnOff()
            isOn = false
            result = nil
            message = nil
        } catch {
            message = errorText(for: error)
        }
    }

    public func sync(allowingManyDeletes: Bool = false) async {
        guard isOn else { return }
        await work {
            try await self.confirm()
            self.result = try await self.manager.sync(allowingManyDeletes: allowingManyDeletes)
        }
    }

    public func loadDeleted() async {
        await work { self.deleted = try await self.manager.deleted() }
    }

    public func restore(_ record: DeletedRecord) async {
        await work {
            try await self.confirm()
            try await self.manager.restore(record)
            self.deleted.removeAll { $0.id == record.id }
            if self.isOn {
                self.result = try await self.manager.sync(allowingManyDeletes: false)
            }
        }
    }

    /// Reads what the server has, whether or not sync is on.
    public func loadEntries() async {
        entriesProblem = nil
        do {
            entries = try await manager.entries()
        } catch SanctuaryError.signInExpired {
            onSignInExpired()
        } catch where isAboutTheAccount(error) {
            onAccountChanged()
        } catch {
            entriesProblem = errorText(for: error)
        }
    }

    private func work(_ action: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        message = nil
        defer { isWorking = false }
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
