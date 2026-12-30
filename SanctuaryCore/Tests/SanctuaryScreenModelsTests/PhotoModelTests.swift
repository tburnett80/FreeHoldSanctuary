import Foundation
import SanctuaryCore
import Testing

@testable import SanctuaryScreenModels

private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private final class FakePhotoBackup: PhotoBackupManager {
    let result = Box<Result<BackupOutcome, SanctuaryError>>(.success(.finished))
    let settingsUsed = Box<[BackupSettings]>([])
    let report = Box<[BackupEvent]>([])
    let retriesUsed = Box<[Bool]>([])
    let removed = Box<[BackedUpItem]>([])
    let removeError = Box<SanctuaryError?>(nil)
    func remove(_ item: BackedUpItem) async throws {
        removed.value.append(item)
        if let error = removeError.value { throw error }
    }
    let binned = Box<[BackedUpItem]>([])
    let binCalls = Box<[String]>([])
    func deleted() async throws -> [BackedUpItem] {
        if let error = removeError.value { throw error }
        return binned.value
    }
    func recover(_ item: BackedUpItem) async throws { binCalls.value.append("recover") }
    func erase(_ item: BackedUpItem) async throws { binCalls.value.append("erase") }
    func emptyDeleted() async throws { binCalls.value.append("empty") }
    /// Holds a run open until it is cancelled.
    let hangs = Box(false)

    func run(
        _ settings: BackupSettings, retryRefused: Bool, report send: @escaping @Sendable (BackupEvent) -> Void
    ) async throws -> BackupOutcome {
        settingsUsed.value.append(settings)
        retriesUsed.value.append(retryRefused)
        report.value.forEach(send)
        if hangs.value { try await Task.sleep(for: .seconds(3600)) }
        return try result.value.get()
    }
}

private final class FakeLibrary: PhotoLibraryAccessor {
    let granted = Box(PhotoAccess.full)
    func access() -> PhotoAccess { granted.value }
    func requestAccess() async -> PhotoAccess { granted.value }
    func items() async throws -> [PhotoItem] { [] }
    func items(ids: [String]) async throws -> [PhotoItem] { [] }
    func export(_ resource: PhotoResource, ofItem id: String, to destination: URL) async throws {}
    func add(_ resources: [RestoredResource], takenAt: Date?) async throws -> String? { nil }
    func thumbnail(ofItem id: String) async -> Data? { nil }
    func remove(ids: [String]) async throws {}
}

private final class FakeDevice: PhotoDeviceManager {
    let here = Box(DevicePresence())
    let plan = Box<Result<RemovalPlan, SanctuaryError>>(.success(RemovalPlan()))
    let removes = Box<Result<Int, SanctuaryError>>(.success(1))
    let planned = Box<[BackedUpItem]>([])
    func presence(of items: [BackedUpItem]) async throws -> DevicePresence { here.value }
    func thumbnail(of item: BackedUpItem, onDeviceAs id: String?) async -> Data? { id.map { Data($0.utf8) } }
    func planRemoval(of items: [BackedUpItem]) async throws -> RemovalPlan {
        planned.value = items
        return try plan.value.get()
    }
    func remove(_ plan: RemovalPlan) async throws -> Int { try removes.value.get() }
}

private func entry(_ id: String, _ state: BackupEntry.State) -> BackupEntry {
    BackupEntry(id: id, name: id, isVideo: false, takenAt: nil, state: state)
}

private final class FakeSettings: BackupSettingsAccessor {
    let saved: Box<BackupSettings>
    init(_ settings: BackupSettings) { saved = Box(settings) }
    func load() -> BackupSettings { saved.value }
    func save(_ settings: BackupSettings) { saved.value = settings }
}

private final class FakeConnection: NetworkAccessor {
    let stream = AsyncStream<Connection>.makeStream()
    func isExpensive() async -> Bool { false }
    func updates() -> AsyncStream<Connection> { stream.stream }
}

@MainActor
private struct Setup {
    let backup = FakePhotoBackup()
    let photos = FakeLibrary()
    let settings: FakeSettings
    let signedOut = Box(false)
    let model: PhotoBackupModel
    let connection = FakeConnection()

    init(on: Bool = false, retryAfter: Duration = .seconds(3600)) {
        settings = FakeSettings(BackupSettings(isOn: on))
        model = PhotoBackupModel(
            backup: backup, photos: photos, settings: settings, network: connection, retryAfter: retryAfter,
            now: { Date(timeIntervalSince1970: 50) }
        ) { [signedOut] in
            signedOut.value = true
        }
    }
}

/// Waits for something that another task is about to do.
@MainActor
private func soon(_ isTrue: () -> Bool) async -> Bool {
    for _ in 0..<500 where !isTrue() {
        try? await Task.sleep(for: .milliseconds(5))
    }
    return isTrue()
}

@MainActor
struct PhotoBackupModelTests {
    @Test func watchConnection_WiFiReturns_CarriesOnByItself() async {
        let setup = Setup(on: true)
        setup.backup.result.value = .success(.waitingForWiFi)
        let watching = Task { await setup.model.watchConnection() }
        defer { watching.cancel() }
        setup.connection.stream.continuation.yield(.metered)
        #expect(await soon { setup.model.isHeldBack })
        setup.model.resume()
        await setup.model.finished()
        #expect(setup.model.state == .waitingForWiFi)

        setup.backup.result.value = .success(.finished)
        setup.connection.stream.continuation.yield(.none)
        #expect(await soon { setup.model.isOffline })
        #expect(setup.model.state == .waitingForWiFi)
        setup.connection.stream.continuation.yield(.unmetered)

        #expect(await soon { setup.model.state == .upToDate })
        #expect(!setup.model.isHeldBack)
    }

    @Test func watchConnection_UserPaused_StaysPaused() async {
        let setup = Setup(on: true)
        let watching = Task { await setup.model.watchConnection() }
        defer { watching.cancel() }
        setup.model.resume()
        setup.model.pause()
        setup.connection.stream.continuation.yield(.none)
        setup.connection.stream.continuation.yield(.unmetered)
        #expect(await soon { setup.model.connection == .unmetered })
        #expect(setup.model.state == .paused)
    }

    @Test func run_ServerCannotBeReached_IsSaidWithoutAnAlertAndTriedAgain() async {
        let setup = Setup(on: true, retryAfter: .milliseconds(20))
        setup.backup.result.value = .failure(.unreachable)
        setup.model.resume()
        await setup.model.finished()
        #expect(setup.model.state == .stopped && setup.model.isUnreachable && setup.model.message == nil)

        setup.backup.result.value = .success(.finished)

        #expect(await soon { setup.model.state == .upToDate })
        #expect(!setup.model.isUnreachable)
    }

    @Test func turnOn_WithAccess_SavesItAndRuns() async {
        let setup = Setup()
        #expect(setup.model.state == .off)
        setup.photos.granted.value = .limited

        await setup.model.turnOn()
        #expect(setup.model.isRunning)
        await setup.model.finished()

        #expect(setup.model.state == .upToDate && setup.model.isLimited)
        #expect(setup.settings.saved.value.isOn)
    }

    @Test func turnOn_WithoutAccess_StaysOffAndSaysWhy() async {
        let setup = Setup()
        setup.photos.granted.value = .denied

        await setup.model.turnOn()

        #expect(setup.model.state == .off && setup.model.message != nil)
        #expect(!setup.settings.saved.value.isOn)
    }

    @Test func resume_OnlyWhenOn_StartsOneRun() async {
        let off = Setup()
        off.model.resume()
        await off.model.finished()
        #expect(off.backup.settingsUsed.value.isEmpty)

        let on = Setup(on: true)
        #expect(on.model.state == .paused)
        on.model.resume()
        on.model.resume()
        await on.model.finished()
        #expect(on.backup.settingsUsed.value.count == 1)
    }

    @Test func pause_WhileRunning_StaysPaused() async {
        let setup = Setup(on: true)
        setup.backup.hangs.value = true
        setup.model.resume()

        setup.model.pause()
        setup.model.pause()
        // Coming back to the app must not undo the pause.
        setup.model.appeared()
        #expect(setup.model.state == .paused)

        setup.model.resume()
        #expect(setup.model.state == .running)
        setup.model.pause()
    }

    @Test func change_AChoice_StartsOverWithIt_AndTurnOffStops() async {
        let setup = Setup(on: true)

        setup.model.change { $0.wifiOnly = false }
        await setup.model.finished()
        #expect(setup.backup.settingsUsed.value.map(\.wifiOnly) == [false])

        setup.model.turnOff()
        #expect(setup.model.state == .off && !setup.settings.saved.value.isOn)
    }

    @Test func run_Reports_AreShownByCategoryAndEndingsNamed() async {
        let setup = Setup(on: true)
        setup.backup.report.value = [
            .planned([entry("a", .waiting), entry("b", .waiting), entry("c", .backedUp)]),
            .changed(id: "a", .failed(.photoUnavailable)), .changed(id: "b", .uploading), .progress(0.5),
            .progress(0.501),
        ]
        setup.backup.result.value = .success(.waitingForWiFi)

        setup.model.resume()
        await setup.model.finished()

        #expect(setup.model.state == .waitingForWiFi && setup.model.lastBackup == nil)
        #expect(setup.model.shown.map(\.id) == ["a"])
        setup.model.category = .waiting
        // Nothing is being sent once the run has ended.
        #expect(setup.model.shown.map(\.id) == ["b"])
    }

    @Test func run_NothingLeft_RemembersWhen() async {
        let setup = Setup(on: true)
        setup.backup.report.value = [.planned([entry("a", .backedUp)])]

        setup.model.appeared()
        await setup.model.finished()

        #expect(setup.model.lastBackup == Date(timeIntervalSince1970: 50))
        #expect(setup.settings.saved.value.lastBackup == setup.model.lastBackup)
    }

    @Test func run_SomethingFailed_IsNotACompleteBackup() async {
        let setup = Setup(on: true)
        setup.backup.report.value = [.planned([entry("a", .failed(.uploadDamaged))])]

        setup.model.resume()
        await setup.model.finished()

        #expect(setup.model.lastBackup == nil)
    }

    @Test func retryFailed_OnlyWhenOn_AsksForRefusedOnesToo() async {
        let off = Setup()
        off.model.retryFailed()
        #expect(off.backup.retriesUsed.value.isEmpty)

        let on = Setup(on: true)
        on.model.retryFailed()
        await on.model.finished()
        #expect(on.backup.retriesUsed.value == [true])
    }

    @Test(arguments: [SanctuaryError.serverStorageFull, .signInExpired])
    func run_Fails_StopsAndSaysWhy(error: SanctuaryError) async {
        let setup = Setup(on: true)
        setup.backup.result.value = .failure(error)

        setup.model.resume()
        await setup.model.finished()

        #expect(setup.model.state == .stopped)
        #expect(setup.signedOut.value == (error == .signInExpired))
        #expect((setup.model.message != nil) == (error != .signInExpired))
    }
}

private final class FakeFiles: BackupManager {
    let stored = Box<Result<[RemoteFile], SanctuaryError>>(.success([]))
    func files() async throws -> [RemoteFile] { try stored.value.get() }
    func upload(_ file: FileToUpload, progress: @escaping @Sendable (Double) -> Void) async throws -> RemoteFile {
        throw SanctuaryError.unreachable
    }
    func download(_ file: RemoteFile) async throws -> URL { throw SanctuaryError.unreachable }
    func isHeldBack() async -> Bool { false }
    func originals(ofItem id: String) async throws -> [FileToUpload] { [] }
    func existing(_ file: FileToUpload) async throws -> RemoteFile? { nil }
    func folders() async throws -> [String]? { nil }
    func discard(_ copy: URL) {}
}

private final class FakeRestores: PhotoRestoreManager {
    let result = Box<Result<RestoreResult, SanctuaryError>>(.success(RestoreResult(restored: 1)))
    let asked = Box<[BackedUpItem]>([])
    func restore(_ items: [BackedUpItem], report: @escaping @Sendable (Int) -> Void) async throws -> RestoreResult {
        asked.value = items
        report(items.count)
        return try result.value.get()
    }
}

private func photo(_ month: String?, at time: Double?) -> RemoteFile {
    RemoteFile(
        id: UUID(), name: "a.jpg", contentType: "image/jpeg", sizeBytes: 1, sha256: Data(), uploadedAt: Date(),
        takenAt: time.map(Date.init(timeIntervalSince1970:)), takenMonth: month)
}

@MainActor
struct PhotoLibraryModelTests {
    private let files = FakeFiles()
    private let restores = FakeRestores()
    private let signedOut = Box(false)
    private let backup = FakePhotoBackup()
    private let device = FakeDevice()
    private let photos = FakeLibrary()

    private func makeModel() -> PhotoLibraryModel {
        PhotoLibraryModel(
            files: files, restores: restores, backup: backup, device: device, photos: photos
        ) { [signedOut] in signedOut.value = true }
    }

    @Test func filter_EachChoice_ShowsOnlyThat() async {
        let still = photo("2026-12", at: 2)
        let clip = RemoteFile(
            id: UUID(), name: "a.mov", contentType: "video/quicktime", sizeBytes: 1, sha256: Data(),
            uploadedAt: Date(), takenMonth: "2026-11")
        files.stored.value = .success([still, clip])
        device.here.value = DevicePresence(onDevice: [still.id: "local"])
        photos.granted.value = .limited
        let model = makeModel()
        await model.load()

        #expect(model.shown.count == 2 && model.isLimited)
        model.filter = .photos
        #expect(model.shown.flatMap(\.items).map(\.id) == [still.id])
        model.filter = .videos
        #expect(model.shown.flatMap(\.items).map(\.id) == [clip.id])
        model.filter = .notOnPhone
        #expect(model.shown.flatMap(\.items).map(\.id) == [clip.id])
        #expect(model.missingFromPhone.map(\.id) == [clip.id])
        #expect(await model.thumbnail(of: model.months[0].items[0]) == Data("local".utf8))

        await model.restoreMissing()
        #expect(restores.asked.value.map(\.id) == [clip.id])
        await model.restore(model.months[0])
        #expect(restores.asked.value.map(\.id) == [still.id])
    }

    @Test func folder_Chosen_ShowsOnlyWhatIsInIt() async {
        let filed = { (folder: String?) in
            RemoteFile(
                id: UUID(), name: "a.jpg", contentType: "image/jpeg", sizeBytes: 1, sha256: Data(),
                uploadedAt: Date(), takenMonth: "2026-12", folder: folder)
        }
        let scan = filed("Family/Scans")
        files.stored.value = .success([scan, filed("2026/12"), filed(nil)])
        let model = makeModel()
        await model.load()
        #expect(model.folders == ["Family/Scans"] && model.shown.flatMap(\.items).count == 3)

        model.folder = "Family/Scans"
        #expect(model.shown.flatMap(\.items).map(\.id) == [scan.id])

        // Gone from the server, so there is nothing left to show it for.
        files.stored.value = .success([filed("2026/12")])
        await model.load()
        #expect(model.folder == nil && model.folders.isEmpty && model.shown.flatMap(\.items).count == 1)
    }

    @Test func removal_Agreed_RemovesAndSaysSo() async {
        files.stored.value = .success([photo("2026-12", at: 3)])
        var plan = RemovalPlan()
        plan.candidates = [.init(id: "local", changedAt: nil, checksums: [])]
        device.plan.value = .success(plan)
        let model = makeModel()
        await model.load()
        await model.planRemoval()
        #expect(device.planned.value.isEmpty)
        model.toggle(model.months[0])

        await model.planRemoval()
        #expect(model.removal == plan && model.message == nil && !model.isBusy)
        await model.remove(plan)

        #expect(model.removal == nil && model.selection.isEmpty && !model.isBusy)
        #expect(model.message?.hasPrefix("1 removed") == true)

        device.removes.value = .success(0)
        await model.remove(plan)
        #expect(model.message?.hasPrefix("Nothing was removed") == true)
        device.removes.value = .failure(.unreachable)
        await model.remove(plan)
        #expect(model.message == errorText(for: SanctuaryError.unreachable))
    }

    @Test func copiesNote_SaysHowManyWillGo() {
        func plan(_ groups: [UInt8]) -> RemovalPlan {
            var plan = RemovalPlan()
            plan.candidates = groups.enumerated().map { position, group in
                .init(
                    id: "\(position)", changedAt: nil,
                    checksums: [FileChecksum(sizeBytes: 1, sha256: Data([group]))])
            }
            return plan
        }
        #expect(PhotoLibraryModel.copiesNote(plan([1, 2])) == "")
        #expect(PhotoLibraryModel.copiesNote(plan([1, 1]))
            == "This photo is on your iPhone twice. Both copies will be removed.")
        #expect(PhotoLibraryModel.copiesNote(plan([1, 1, 1]))
            == "This photo is on your iPhone 3 times. All 3 copies will be removed.")
        #expect(PhotoLibraryModel.copiesNote(plan([1, 1, 2]))
            == "1 photo is on your iPhone more than once. Every copy will be removed.")
        #expect(PhotoLibraryModel.copiesNote(plan([1, 1, 2, 2]))
            == "2 photos are on your iPhone more than once. Every copy will be removed.")
    }

    @Test func planRemoval_NothingCanGo_SaysWhy() async {
        files.stored.value = .success([photo("2026-12", at: 3)])
        var plan = RemovalPlan()
        plan.edited = 1
        plan.notBackedUp = 2
        plan.unreadable = 3
        device.plan.value = .success(plan)
        let model = makeModel()
        await model.load()
        model.toggle(model.months[0])

        await model.planRemoval()
        #expect(model.removal == nil)
        #expect(model.message == "Nothing was removed. " + PhotoLibraryModel.kept(plan))
        #expect(PhotoLibraryModel.kept(RemovalPlan()) == "None of the selection was recognised on this iPhone.")

        device.plan.value = .failure(.unreachable)
        await model.planRemoval()
        #expect(model.message == errorText(for: SanctuaryError.unreachable))
    }

    @Test func load_GroupsByMonthNewestFirstAndUndatedLast() async {
        files.stored.value = .success(
            [photo("2026-11", at: 1), photo(nil, at: nil), photo("2026-12", at: 3), photo("2026-12", at: 2)])
        let model = makeModel()

        await model.load()

        #expect(model.months.map(\.id) == ["2026-12", "2026-11", ""])
        #expect(model.months[0].items.count == 2)
    }

    @Test func toggle_Month_SelectsAllThenNone() async {
        files.stored.value = .success([photo("2026-12", at: 3), photo("2026-12", at: 2)])
        let model = makeModel()
        await model.load()

        model.selection = [model.months[0].items[0].id]
        model.toggle(model.months[0])
        #expect(model.selection.count == 2)
        model.toggle(model.months[0])
        #expect(model.selection.isEmpty)
    }

    @Test(arguments: [
        (RestoreResult(restored: 1), "1 put back into Photos."),
        (RestoreResult(restored: 0, alreadyOnDevice: 2, failed: 3),
            "0 put back into Photos. 2 were already on this device. 3 could not be restored."),
        (RestoreResult(restored: 1, alreadyOnDevice: 1), "1 put back into Photos. 1 was already on this device."),
    ])
    func restoreSelection_Done_ClearsItAndSaysWhatHappened(result: RestoreResult, text: String) async {
        files.stored.value = .success([photo("2026-12", at: 3)])
        restores.result.value = .success(result)
        let model = makeModel()
        await model.load()
        model.toggle(model.months[0])

        await model.restoreSelection()

        #expect(model.message == text && model.selection.isEmpty && !model.isRestoring)
        #expect(restores.asked.value.count == 1)
    }

    @Test(arguments: [nil, SanctuaryError.unreachable])
    func delete_Item_RemovesItAndReloads(error: SanctuaryError?) async {
        files.stored.value = .success([photo("2026-12", at: 3)])
        backup.removeError.value = error
        let model = makeModel()
        await model.load()
        let item = model.months[0].items[0]
        files.stored.value = .success([])

        await model.delete(item)

        #expect(backup.removed.value == [item])
        #expect(model.months.isEmpty)
        #expect((model.message != nil) == (error != nil))
    }

    @Test func recentlyDeleted_EachAction_IsDoneAndTheListReadAgain() async {
        let item = BackedUpItem.grouping([photo("2026-12", at: 3)])[0]
        backup.binned.value = [item]
        let model = makeModel()

        await model.loadDeleted()
        #expect(model.deleted == [item])
        await model.recover(item)
        await model.erase(item)
        backup.binned.value = []
        await model.emptyDeleted()

        #expect(backup.binCalls.value == ["recover", "erase", "empty"])
        #expect(model.deleted.isEmpty && model.message == nil)
    }

    @Test func loadDeleted_Failing_SaysSo() async {
        backup.removeError.value = .unreachable
        let model = makeModel()

        await model.loadDeleted()

        #expect(model.message == errorText(for: SanctuaryError.unreachable))
    }

    @Test func restoreSelection_Nothing_DoesNothing() async {
        let model = makeModel()

        await model.restoreSelection()

        #expect(restores.asked.value.isEmpty && model.message == nil)
    }

    @Test(arguments: [SanctuaryError.photoAccessDenied, .signInExpired])
    func failures_AreShownOrSignOut(error: SanctuaryError) async {
        files.stored.value = .success([photo("2026-12", at: 3)])
        restores.result.value = .failure(error)
        let model = makeModel()
        await model.load()
        model.toggle(model.months[0])

        await model.restoreSelection()
        #expect(model.selection.count == 1)
        #expect(signedOut.value == (error == .signInExpired))

        files.stored.value = .failure(.unreachable)
        await model.load()
        #expect(model.message == errorText(for: SanctuaryError.unreachable))
    }
}
