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
        /// As filtered. Empty while the month is closed, and until it has been read.
        public let items: [BackedUpItem]
        /// How many there are as filtered, known without opening it.
        public let count: Int
    }

    public struct Year: Identifiable, Equatable, Sendable {
        /// Such as "2026". Empty for items with no date.
        public let id: String
        public let months: [Month]

        public var itemCount: Int { months.reduce(0) { $0 + $1.count } }
    }

    public enum Filter: CaseIterable, Sendable {
        case all, photos, videos, notOnPhone
    }

    /// The months as filtered, newest first. Worked out when something changes, not each time the screen is drawn.
    public private(set) var shown: [Month] = []
    public var years: [Year] {
        Dictionary(grouping: shown) { String($0.id.prefix(4)) }
            .map { Year(id: $0.key, months: $0.value) }
            .sorted { $0.id > $1.id }
    }
    public var filter = Filter.all {
        didSet { refilter() }
    }
    /// Whether there is anything, whatever the filter.
    public var hasItems: Bool { index?.months.values.contains { $0.items.all > 0 } == true }
    /// The folders of the user's own that hold something.
    public private(set) var folders: [String] = []
    /// Only what is in this folder is shown. Nil shows everything.
    public var folder: String? {
        didSet { refilter() }
    }
    /// How far the first reading of the whole list is, in files. Nil once it has been read.
    public private(set) var reading: (done: Int, of: Int)?
    /// Items on the server that are not on this device.
    public var missingCount: Int { missing.values.reduce(0) { $0 + $1.count } }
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
    /// Why the list could not be brought up to date, to be said on the screen rather than in an alert.
    public private(set) var problem: String?
    /// The months opened, and the years closed.
    public private(set) var folding: Set<String>
    /// Whether the last load brought the list up to date. Until it has, the list shown is a saved one.
    public private(set) var isCurrent = false
    /// When the list shown was last up to date.
    public private(set) var asOf: Date?

    private var index: LibraryIndex?
    /// The items of the months read, each as of the revision it had.
    private var loaded: [String: (revision: Int, items: [BackedUpItem])] = [:]
    /// By month, what is not on the device, with no names.
    private var missing: [String: [BackedUpItem]] = [:]
    private var hasFolding: Bool
    private let foldings: any LibraryFoldingAccessor
    private let library: any LibraryManager
    private let restores: any PhotoRestoreManager
    private let backup: any PhotoBackupManager
    private let device: any PhotoDeviceManager
    private let photos: any PhotoLibraryAccessor
    private let now: @Sendable () -> Date
    private let onSignInExpired: @MainActor () -> Void
    private let onAccountChanged: @MainActor () -> Void

    public init(
        library: any LibraryManager, restores: any PhotoRestoreManager, backup: any PhotoBackupManager,
        device: any PhotoDeviceManager, photos: any PhotoLibraryAccessor, folding: any LibraryFoldingAccessor,
        now: @escaping @Sendable () -> Date = { Date() },
        onAccountChanged: @escaping @MainActor () -> Void = {}, onSignInExpired: @escaping @MainActor () -> Void
    ) {
        self.onAccountChanged = onAccountChanged
        foldings = folding
        let kept = folding.load()
        hasFolding = kept != nil
        self.folding = kept ?? []
        self.library = library
        self.restores = restores
        self.backup = backup
        self.device = device
        self.photos = photos
        self.now = now
        self.onSignInExpired = onSignInExpired
    }

    public var isRestoring: Bool { restored != nil }
    public var isBusy: Bool { isRestoring || isRemoving }
    private var selected: [BackedUpItem] {
        loaded.values.flatMap(\.items).filter { selection.contains($0.id) }.sorted {
            ($0.takenAt ?? .distantPast) > ($1.takenAt ?? .distantPast)
        }
    }

    public func isCollapsed(_ month: Month) -> Bool { !folding.contains(month.id) }
    public func isCollapsed(_ year: Year) -> Bool { folding.contains(Self.key(year.id)) }

    public func toggleCollapsed(_ month: Month) async {
        await fold(month.id)
    }

    public func toggleCollapsed(_ year: Year) async {
        await fold(Self.key(year.id))
    }

    /// Opens a month, and the year it is in.
    public func expand(_ month: Month) async {
        folding.insert(month.id)
        folding.remove(Self.key(String(month.id.prefix(4))))
        foldings.save(folding)
        await readOpenMonths()
    }

    private func fold(_ key: String) async {
        folding.formSymmetricDifference([key])
        foldings.save(folding)
        await readOpenMonths()
    }

    /// Kept apart from the months, as items with no date have an empty month and year.
    private static func key(_ year: String) -> String { "year " + year }

    public func selectedCount(in year: Year) -> Int {
        year.months.reduce(0) { $0 + selectedCount(in: $1) }
    }

    public func selectedCount(in month: Month) -> Int {
        loaded[month.id]?.items.count { selection.contains($0.id) } ?? 0
    }

    public func load() async {
        isLoading = true
        problem = nil
        defer { isLoading = false }
        do {
            // What was listed last is shown at once, as the server can take long to answer, or never does.
            if index == nil, let saved = await library.saved() {
                await show(saved)
            }
            let (progress, send) = AsyncStream.makeStream(of: LibraryProgress.self)
            let updating = Task { [library] in
                defer { send.finish() }
                return try await library.update { send.yield($0) }
            }
            // With a list already there, the device can be looked at while the server is asked.
            if !isCurrent, index != nil {
                try await lookAtDevice()
            }
            try await withTaskCancellationHandler {
                for await step in progress {
                    reading = step.index.isComplete ? nil : (step.index.files, step.expected)
                    await show(step.index)
                }
                let updated = try await updating.value
                isCurrent = true
                reading = nil
                await show(updated)
            } onCancel: {
                updating.cancel()
            }
            try await lookAtDevice()
        } catch {
            isCurrent = false
            reading = nil
            // The screen says so itself when the server is out of reach.
            if error as? SanctuaryError != .unreachable { note(error) }
        }
    }

    private func show(_ index: LibraryIndex) async {
        self.index = index
        asOf = index.asOf
        folders = Set(index.months.values.flatMap(\.folders.keys)).sorted()
        if let folder, !folders.contains(folder) {
            self.folder = nil
        }
        openFirstMonth(index)
        loaded = loaded.filter { index.months[$0.key] != nil }
        await readOpenMonths()
    }

    /// The first time, this month is open, or the newest there is.
    private func openFirstMonth(_ index: LibraryIndex) {
        // Not until it is known what there is.
        guard !hasFolding, index.isComplete || !index.months.isEmpty else { return }
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: now())
        let current = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
        guard let month = index.months[current] != nil ? current : index.months.keys.max() else { return }
        folding.insert(month)
        foldings.save(folding)
        hasFolding = true
    }

    /// Reads what has been opened or has changed, and lets go of what has been closed.
    private func readOpenMonths() async {
        refilter()
        guard let index else { return }
        let open = Set(index.months.keys.filter(isOpen))
        device.show(months: open)
        // A closed month with something selected is kept, so the selection can still be acted on.
        loaded = loaded.filter { open.contains($0.key) || $0.value.items.contains { selection.contains($0.id) } }
        for month in open.union(loaded.keys).sorted(by: >) {
            guard let revision = index.months[month]?.revision, loaded[month]?.revision != revision else { continue }
            do {
                loaded[month] = (revision, try await library.items(inMonth: month))
            } catch {
                note(error)
            }
            refilter()
        }
    }

    private func isOpen(_ month: String) -> Bool {
        folding.contains(month) && !folding.contains(Self.key(String(month.prefix(4))))
    }

    private func lookAtDevice() async throws {
        let all = try await library.allItems()
        presence = try await device.presence(of: all)
        isLimited = photos.access() == .limited
        missing = presence.isKnown
            ? Dictionary(grouping: all.filter { $0.isMedia && presence.onDevice[$0.id] == nil }) { $0.month ?? "" } : [:]
        selection.formIntersection(all.map(\.id))
        refilter()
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
        var items: [BackedUpItem] = []
        do {
            for month in missing.keys.sorted(by: >) {
                let wanted = Set(missing[month, default: []].map(\.id))
                items += try await library.items(inMonth: month).filter { wanted.contains($0.id) }
            }
        } catch {
            return show(error)
        }
        await restore(items)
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
        let months = index?.months ?? [:]
        shown = months.keys.sorted(by: >).compactMap { id in
            let count = count(inMonth: id, months[id]!)
            guard count > 0 else { return nil }
            let items = isOpen(id) ? (loaded[id]?.items ?? []).filter(matches) : []
            return Month(id: id, items: items, count: count)
        }
    }

    private func matches(_ item: BackedUpItem) -> Bool {
        if let folder, item.ownFolder != folder { return false }
        return switch filter {
        case .all: true
        case .photos: !item.isOnlyVideo
        case .videos: item.isOnlyVideo
        case .notOnPhone: item.isMedia && presence.isKnown && presence.onDevice[item.id] == nil
        }
    }

    private func count(inMonth id: String, _ summary: MonthSummary) -> Int {
        let items = folder.map { summary.folders[$0] ?? ItemCount() } ?? summary.items
        return switch filter {
        case .all: items.all
        case .photos: items.all - items.videos
        case .videos: items.videos
        case .notOnPhone: missing[id, default: []].count(where: matches)
        }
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
        if result.notMedia > 0 {
            let was = result.notMedia == 1 ? "is not a photo or video, so it was" : "are not photos or videos, so they were"
            parts.append(
                "\(result.notMedia) \(was) not added to Photos. Touch and hold to save or share a copy.")
        }
        return parts.joined(separator: " ")
    }

    /// Something nobody asked for failed, so no alert is put in the way.
    private func note(_ error: any Error) {
        if error as? SanctuaryError == .signInExpired {
            onSignInExpired()
        } else if isAboutTheAccount(error) {
            onAccountChanged()
        } else {
            problem = passingText(for: error)
        }
    }

    private func show(_ error: any Error) {
        if error as? SanctuaryError == .signInExpired {
            onSignInExpired()
        } else if isAboutTheAccount(error) {
            onAccountChanged()
        } else if let text = errorText(for: error) {
            message = text
        }
    }
}
