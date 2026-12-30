import Foundation
import Observation
import SanctuaryCore

/// What is on the server, by month, and restoring or removing from the device a selection of it.
@MainActor
@Observable
public final class PhotoLibraryModel {
    public struct Month: Identifiable, Equatable, Sendable {
        /// Such as "2026-12". Empty for items with no date.
        public let id: String
        public let items: [BackedUpItem]
    }

    public enum Filter: CaseIterable, Sendable {
        case all, photos, videos, notOnPhone
    }

    /// Every month, newest first, whatever the filter.
    public private(set) var months: [Month] = []
    /// The months as filtered. Worked out when something changes, not each time the screen is drawn.
    public private(set) var shown: [Month] = []
    public var filter = Filter.all {
        didSet { refilter() }
    }
    /// The folders of the user's own that hold something.
    public private(set) var folders: [String] = []
    /// Only what is in this folder is shown. Nil shows everything.
    public var folder: String? {
        didSet { refilter() }
    }
    /// Not known until the device has been looked at, which takes a while with many photos.
    public private(set) var presence = DevicePresence(isKnown: false)
    /// Whether only the photos the user picked can be seen, so others look as if they were not on the phone.
    public private(set) var isLimited = false
    public private(set) var isLoading = false
    /// What is in Recently deleted.
    public private(set) var deleted: [BackedUpItem] = []
    /// The number of items dealt with while restoring, and nil otherwise.
    public private(set) var restored: Int?
    /// The number of items being restored.
    public private(set) var restoring = 0
    /// Checking the device and the server before or while removing.
    public private(set) var isRemoving = false
    /// What would be removed, while the user is asked.
    public var removal: RemovalPlan?
    public var selection: Set<UUID> = []
    public var message: String?

    private let files: any BackupManager
    private let restores: any PhotoRestoreManager
    private let backup: any PhotoBackupManager
    private let device: any PhotoDeviceManager
    private let photos: any PhotoLibraryAccessor
    private let onSignInExpired: @MainActor () -> Void

    public init(
        files: any BackupManager, restores: any PhotoRestoreManager, backup: any PhotoBackupManager,
        device: any PhotoDeviceManager, photos: any PhotoLibraryAccessor,
        onSignInExpired: @escaping @MainActor () -> Void
    ) {
        self.files = files
        self.restores = restores
        self.backup = backup
        self.device = device
        self.photos = photos
        self.onSignInExpired = onSignInExpired
    }

    public var isRestoring: Bool { restored != nil }
    public var isBusy: Bool { isRestoring || isRemoving }
    public var missingFromPhone: [BackedUpItem] {
        months.flatMap(\.items).filter { presence.onDevice[$0.id] == nil }
    }
    private var selected: [BackedUpItem] {
        months.flatMap(\.items).filter { selection.contains($0.id) }
    }

    public func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let items = BackedUpItem.grouping(try await files.files())
            months = Dictionary(grouping: items) { $0.month ?? "" }
                .map { Month(id: $0.key, items: $0.value) }
                .sorted { $0.id > $1.id }
            selection.formIntersection(items.map(\.id))
            folders = Set(items.compactMap(Self.ownFolder)).sorted()
            if let folder, !folders.contains(folder) {
                self.folder = nil
            }
            // Shown before the device is looked at, so there is something to see meanwhile.
            refilter()
            presence = try await device.presence(of: items)
            isLimited = photos.access() == .limited
            refilter()
        } catch {
            show(error)
        }
    }

    public func thumbnail(of item: BackedUpItem) async -> Data? {
        await device.thumbnail(of: item, onDeviceAs: presence.onDevice[item.id])
    }

    public func toggle(_ month: Month) {
        let ids = Set(month.items.map(\.id))
        if ids.isSubset(of: selection) {
            selection.subtract(ids)
        } else {
            selection.formUnion(ids)
        }
    }

    public func restoreSelection() async {
        await restore(selected)
    }

    /// Restores what the month shows.
    public func restore(_ month: Month) async {
        await restore(month.items)
    }

    public func restoreMissing() async {
        await restore(missingFromPhone)
    }

    private func restore(_ items: [BackedUpItem]) async {
        guard !items.isEmpty, !isBusy else { return }
        restored = 0
        restoring = items.count
        do {
            let result = try await restores.restore(items) { [weak self] done in
                Task { @MainActor in
                    if let self, let shown = self.restored, done > shown { self.restored = done }
                }
            }
            restored = nil
            selection = []
            message = Self.summary(result)
            await load()
        } catch {
            restored = nil
            show(error)
        }
    }

    /// Works out what of the selection can safely be removed from the device, for the user to agree to.
    public func planRemoval() async {
        let items = selected
        guard !items.isEmpty, !isBusy else { return }
        isRemoving = true
        defer { isRemoving = false }
        do {
            let plan = try await device.planRemoval(of: items)
            if plan.candidates.isEmpty {
                message = "Nothing was removed. " + Self.kept(plan)
            } else {
                removal = plan
            }
        } catch {
            show(error)
        }
    }

    /// Removes what was agreed to. The system asks once more.
    public func remove(_ plan: RemovalPlan) async {
        guard !isBusy else { return }
        removal = nil
        isRemoving = true
        defer { isRemoving = false }
        do {
            let count = try await device.remove(plan)
            selection = []
            message = count == 0
                ? "Nothing was removed, because something changed. Try again."
                : "\(count) removed from this iPhone. iOS keeps what it removed in Recently Deleted for a while."
            await load()
        } catch {
            show(error)
        }
    }

    /// Says so when something is on the device more than once, as every copy goes. Empty otherwise.
    public static func copiesNote(_ plan: RemovalPlan) -> String {
        let copies = plan.copies
        guard let first = copies.first else { return "" }
        if copies.count == 1, first == plan.candidates.count {
            return first == 2
                ? "This photo is on your iPhone twice. Both copies will be removed."
                : "This photo is on your iPhone \(first) times. All \(first) copies will be removed."
        }
        return (copies.count == 1 ? "1 photo is" : "\(copies.count) photos are")
            + " on your iPhone more than once. Every copy will be removed."
    }

    /// Why some of the selection stays on the device. Empty when all of it can go.
    public static func kept(_ plan: RemovalPlan) -> String {
        var parts: [String] = []
        if plan.edited > 0 {
            parts.append("\(plan.edited) kept: edited, or with parts that are not backed up.")
        }
        if plan.notBackedUp > 0 {
            parts.append("\(plan.notBackedUp) kept: not completely on the server.")
        }
        if plan.unreadable > 0 {
            parts.append("\(plan.unreadable) kept: could not be read to check.")
        }
        if parts.isEmpty && plan.candidates.isEmpty {
            parts.append("None of the selection was recognised on this iPhone.")
        }
        return parts.joined(separator: " ")
    }

    /// Moves one item to Recently deleted. The caller asks the user first.
    public func delete(_ item: BackedUpItem) async {
        await change { try await backup.remove(item) }
    }

    public func loadDeleted() async {
        do {
            deleted = try await backup.deleted()
        } catch {
            show(error)
        }
    }

    public func recover(_ item: BackedUpItem) async {
        await change { try await backup.recover(item) }
        await loadDeleted()
    }

    /// Erases one item for good. The caller asks the user first.
    public func erase(_ item: BackedUpItem) async {
        await change { try await backup.erase(item) }
        await loadDeleted()
    }

    /// Erases everything in Recently deleted. The caller asks the user first.
    public func emptyDeleted() async {
        await change { try await backup.emptyDeleted() }
        await loadDeleted()
    }

    private func change(_ work: () async throws -> Void) async {
        guard !isBusy else { return }
        do {
            try await work()
        } catch {
            show(error)
        }
        // Also after an error, since part of it may be done.
        await load()
    }

    private func refilter() {
        shown = months.compactMap { month in
            let items = month.items.filter { item in
                if let folder, Self.ownFolder(item) != folder { return false }
                return switch filter {
                case .all: true
                case .photos: !item.files.allSatisfy(\.isVideo)
                case .videos: item.files.allSatisfy(\.isVideo)
                case .notOnPhone: presence.isKnown && presence.onDevice[item.id] == nil
                }
            }
            return items.isEmpty ? nil : Month(id: month.id, items: items)
        }
    }

    /// The folder of an item the user put somewhere else than its month.
    private static func ownFolder(_ item: BackedUpItem) -> String? {
        let month = item.month.map { $0.replacingOccurrences(of: "-", with: "/") } ?? "Undated"
        return item.files.first?.folder.flatMap { $0 == month ? nil : $0 }
    }

    private static func summary(_ result: RestoreResult) -> String {
        var parts = ["\(result.restored) put back into Photos."]
        if result.alreadyOnDevice > 0 {
            let was = result.alreadyOnDevice == 1 ? "was" : "were"
            parts.append("\(result.alreadyOnDevice) \(was) already on this device.")
        }
        if result.failed > 0 {
            parts.append("\(result.failed) could not be restored.")
        }
        return parts.joined(separator: " ")
    }

    private func show(_ error: any Error) {
        if error as? SanctuaryError == .signInExpired {
            onSignInExpired()
        } else if let text = errorText(for: error) {
            message = text
        }
    }
}
