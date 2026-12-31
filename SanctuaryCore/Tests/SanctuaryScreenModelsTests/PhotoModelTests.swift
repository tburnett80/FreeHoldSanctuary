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

private final class FakeFolders: FolderManager {
    /// What was asked for, in order.
    let asked = Box<[String]>([])
    let paths = Box<[String]>([])
    let inside = Box<[RemoteFile]>([])
    let error = Box<SanctuaryError?>(nil)
    let days = Box<Int?>(30)

    private func ask(_ what: String) throws {
        asked.value.append(what)
        if let error = error.value { throw error }
    }
    func all() async throws -> [String] {
        try ask("all")
        return paths.value
    }
    func files(under folder: String) async throws -> [RemoteFile] {
        try ask("files \(folder)")
        return inside.value
    }
    func create(_ path: String) async throws { try ask("create \(path)") }
    func keep(_ folders: [String]) async throws { try ask("keep \(folders.joined(separator: ","))") }
    func move(_ from: String, to: String, left: @escaping @Sendable (Int) -> Void) async throws {
        try ask("move \(from) > \(to)")
        left(1)
    }
    func forget(_ folder: String) async throws { try ask("forget \(folder)") }
    func retentionDays() async -> Int? { days.value }
    let taken = Box(0)
    let relocations = Box<[Relocation]>([])
    let replaced = Box<[RemoteFile]>([])
    func clashes(_ changes: [Relocation]) async throws -> Int {
        try ask("clashes")
        return taken.value
    }
    func relocate(
        _ changes: [Relocation], keepingBoth: Bool, left: @escaping @Sendable (Int) -> Void
    ) async throws -> [RemoteFile] {
        try ask(keepingBoth ? "relocate keeping both" : "relocate replacing")
        relocations.value = changes
        return replaced.value
    }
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
    let onScreen = Box<Set<String>>([])
    func show(months: Set<String>) { onScreen.value = months }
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

    init(
        on: Bool = false, retryAfter: Duration = .seconds(3600),
        confirm: @escaping @MainActor () async throws -> Void = {},
        onAccountChanged: @escaping @MainActor () -> Void = {}, kept: BackupTotals? = nil
    ) {
        var saved = BackupSettings(isOn: on)
        saved.lastTotals = kept
        settings = FakeSettings(saved)
        model = PhotoBackupModel(
            backup: backup, photos: photos, settings: settings, network: connection, retryAfter: retryAfter,
            now: { Date(timeIntervalSince1970: 50) }, confirm: confirm, onAccountChanged: onAccountChanged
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
    @Test(arguments: [Connection.metered, Connection.none])
    func run_NotOnWiFiAndUnreachable_WaitsForWiFi(connection: Connection) async {
        let setup = Setup(on: true) { throw SanctuaryError.unreachable }
        let watching = Task { await setup.model.watchConnection() }
        defer { watching.cancel() }
        setup.connection.stream.continuation.yield(connection)
        #expect(await soon { setup.model.isHeldBack })
        setup.model.appeared()
        await setup.model.finished()
        #expect(setup.model.state == .waitingForWiFi && !setup.model.isUnreachable)
    }

    @Test func run_ServerNotYetAsked_DoesNotStart() async {
        // Would end as up to date if it ran.
        let setup = Setup(on: true) { throw SanctuaryError.unreachable }
        setup.backup.result.value = .success(.finished)
        setup.model.appeared()
        await setup.model.finished()
        #expect(setup.model.state == .stopped && setup.model.isUnreachable && setup.model.lastBackup == nil)
    }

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
        // Said on the screen, never as an alert: nobody has to have asked for the run.
        #expect(setup.model.message == nil && (setup.model.problem != nil) == (error != .signInExpired))
    }
}

/// A list kept and updated as the real one is, worked out from whole lists of files.
private final class FakeList: LibraryManager {
    let stored = Box<Result<[RemoteFile], SanctuaryError>>(.success([]))
    let saved_ = Box<[RemoteFile]?>(nil)
    private let held = Box<[RemoteFile]?>(nil)
    private let revision = Box(0)
    /// Months read, in order.
    let read = Box<[String]>([])
    /// The folders the server says it has, and those kept from the last time it said.
    let serverFolders = Box<[String]>([])
    let keptFolders = Box<[String]>([])
    func savedFolders() async -> [String] { keptFolders.value }
    func updateFolders() async throws -> [String] {
        _ = try stored.value.get()
        keptFolders.value = serverFolders.value
        return keptFolders.value
    }
    /// Sent before the update answers.
    let partway = Box<[RemoteFile]?>(nil)

    private func index(_ files: [RemoteFile], complete: Bool) -> LibraryIndex {
        var index = LibraryIndex(server: URL(string: "https://freehold.test")!)
        index.isComplete = complete
        index.asOf = Date(timeIntervalSince1970: 100)
        revision.value += 1
        for (month, files) in Dictionary(grouping: files, by: { $0.takenMonth ?? "" }) {
            let items = BackedUpItem.grouping(files)
            index.months[month] = MonthSummary(
                items: items.count, paths: Set(items.map(\.folderPath)), files: files.count, revision: revision.value)
        }
        return index
    }

    func saved() async -> LibraryIndex? {
        guard let files = saved_.value else { return nil }
        held.value = files
        return index(files, complete: true)
    }

    func update(report: @escaping @Sendable (LibraryProgress) -> Void) async throws -> LibraryIndex {
        if let files = partway.value {
            held.value = files
            report(LibraryProgress(index: index(files, complete: false), expected: 9))
        }
        let files = try stored.value.get()
        held.value = files
        return index(files, complete: true)
    }

    func items(inMonth month: String) async throws -> [BackedUpItem] {
        read.value.append(month)
        return BackedUpItem.grouping((held.value ?? []).filter { ($0.takenMonth ?? "") == month })
    }

    func allItems() async throws -> [BackedUpItem] { BackedUpItem.grouping(held.value ?? []) }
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

private func named(_ name: String, group: UUID? = nil, video: Bool = false) -> RemoteFile {
    RemoteFile(
        id: UUID(), name: name, contentType: video ? "video/quicktime" : "image/heic", sizeBytes: 1, sha256: Data(),
        uploadedAt: Date(), takenMonth: "2026-12", groupID: group)
}

private func photo(_ month: String?, at time: Double?) -> RemoteFile {
    RemoteFile(
        id: UUID(), name: "a.jpg", contentType: "image/jpeg", sizeBytes: 1, sha256: Data(), uploadedAt: Date(),
        takenAt: time.map(Date.init(timeIntervalSince1970:)), takenMonth: month)
}

@MainActor
@Suite struct AccountAnswerTests {
    @Test(arguments: [
        SanctuaryError.accountPending, .accountDeclined, .accountRemoved, .encryptionRequired,
        .encryptionKeyMissingOnServer, .encryptionNotSetUp,
    ])
    func backup_AccountRefused_KeepsNoMessageAndAsksAgain(error: SanctuaryError) async {
        let asked = Box(0)
        let setup = Setup(on: true, onAccountChanged: { asked.value += 1 })
        setup.backup.result.value = .failure(error)

        setup.model.appeared()
        await setup.model.finished()

        #expect(asked.value == 1 && setup.model.message == nil && setup.model.state == .stopped)
    }

    @Test(arguments: [SanctuaryError.serverFailed(status: 503), .serverFailed(status: 429), .listReset])
    func backup_PassingProblem_IsSaidOnTheScreenAndTriedAgain(error: SanctuaryError) async {
        let setup = Setup(on: true, retryAfter: .milliseconds(5))
        setup.backup.result.value = .failure(error)

        setup.model.appeared()
        await setup.model.finished()
        #expect(setup.model.message == nil && setup.model.passingProblem == passingText(for: error))

        setup.backup.result.value = .success(.finished)
        #expect(await soon { setup.model.state == .upToDate })
        #expect(setup.model.passingProblem == nil)
    }

    @Test func backup_NextRun_DropsTheOldProblem() async {
        let setup = Setup(on: true)
        setup.backup.result.value = .failure(.serverStorageFull)
        setup.model.appeared()
        await setup.model.finished()
        #expect(setup.model.problem != nil)

        setup.backup.result.value = .success(.finished)
        setup.model.resume()

        #expect(setup.model.problem == nil)
    }

    @Test func library_AccountRefused_ShowsNoMessageAndAsksAgain() async {
        let files = FakeList()
        files.stored.value = .failure(.accountPending)
        let asked = Box(0)
        let backup = FakePhotoBackup()
        backup.removeError.value = .accountRemoved
        let model = PhotoLibraryModel(
            library: files, restores: FakeRestores(), backup: backup, device: FakeDevice(), photos: FakeLibrary(),
            folders: FakeFolders(),
            onAccountChanged: { asked.value += 1 }, onSignInExpired: {})

        await model.load()
        await model.loadDeleted()

        #expect(asked.value == 2 && model.message == nil && model.problem == nil)
    }
}

@MainActor
struct PhotoLibraryModelTests {
    private let files = FakeList()
    private let restores = FakeRestores()
    private let signedOut = Box(false)
    private let backup = FakePhotoBackup()
    private let device = FakeDevice()
    private let photos = FakeLibrary()
    private let changes = FakeFolders()

    private func makeModel() -> PhotoLibraryModel {
        PhotoLibraryModel(
            library: files, restores: restores, backup: backup, device: device, photos: photos,
            folders: changes
        ) { [signedOut] in signedOut.value = true }
    }

    /// A model showing the month the tests put things in.
    private func openModel(_ folder: String = "2026/12") async -> PhotoLibraryModel {
        let model = makeModel()
        await model.load()
        await model.open(folder)
        return model
    }

    @Test func rename_FreeName_IsDoneAtOnce_AndTheExtensionOfALivePhotoVideoKept() async {
        let group = UUID()
        let item = BackedUpItem.grouping([
            named("IMG.heic", group: group), named("IMG.mov", group: group, video: true),
        ])[0]
        let model = makeModel()

        await model.rename(item, to: "Cat.heic")

        #expect(changes.asked.value == ["clashes", "relocate keeping both"])
        #expect(changes.relocations.value.map(\.name) == ["Cat.heic", "Cat.mov"])
        await model.rename(item, to: "a/b")
        #expect(model.message == "A name cannot have / or \\ in it.")
    }

    @Test func move_TakenName_AsksFirst_AndReplaceDeletesTheOtherAfterwards() async {
        let item = BackedUpItem.grouping([named("a.jpg")])[0]
        changes.taken.value = 1
        changes.replaced.value = [named("a.jpg")]
        let model = makeModel()

        await model.move([item], into: "Trips")
        #expect(model.nameQuestion?.message == "1 name already used there.")
        #expect(changes.asked.value == ["clashes"])
        model.cancelNameQuestion()
        await model.replace()
        #expect(changes.asked.value == ["clashes"])

        await model.move([item], into: "Trips")
        await model.replace()
        #expect(changes.asked.value.last == "relocate replacing" && backup.removed.value.count == 1)
        #expect(model.nameQuestion == nil)

        await model.move([item], into: "Trips")
        await model.keepBoth()
        #expect(changes.asked.value.last == "relocate keeping both")
    }

    @Test func move_ToWhereItIs_DoesNothing() async {
        let model = makeModel()

        await model.move(BackedUpItem.grouping([named("a.jpg")]), into: "2026/12")

        #expect(changes.asked.value.isEmpty)
    }

    @Test func deleteSeveral_KeepsTheirFoldersAndDeletesEach() async {
        let model = makeModel()

        await model.delete(BackedUpItem.grouping([named("a.jpg"), named("b.jpg")]))

        #expect(changes.asked.value == ["keep 2026/12"] && backup.removed.value.count == 2)
    }

    @Test func selecting_EndsOnOpeningAFolderAndClearsTheSelection() async {
        files.stored.value = .success([photo("2026-12", at: 1)])
        let model = await openModel()

        model.selectAll()
        #expect(model.isSelecting && model.selectedItems.count == 1)
        await model.open("")

        #expect(!model.isSelecting && model.selection.isEmpty)
    }

    @Test func makeFolder_WithTheNameOfAFixedFolder_OrBesideTheYears_IsRefused() async {
        let model = makeModel()

        await model.makeFolder(named: "contacts")
        #expect(model.message != nil && changes.asked.value.isEmpty)

        await model.openLibrary()
        await model.makeFolder(named: "Trips")
        #expect(changes.asked.value.isEmpty)
    }

    @Test func makeFolder_CreatesItInTheOneShown() async {
        let model = await openModel()

        await model.makeFolder(named: "Scans")

        #expect(changes.asked.value == ["create 2026/12/Scans"])
        #expect(model.folderWork == nil && model.message == nil)
    }

    @Test func folderNames_ThatTheServerRefuses_AreNotSent() async {
        let model = makeModel()

        await model.makeFolder(named: "a/b")
        #expect(model.message == "A folder name cannot have < > : \" / \\ | ? * in it.")
        await model.renameFolder("Trips", to: ".x")
        #expect(model.message == "A folder name cannot start or end with a dot or a space.")
        await model.moveFolder("Trips", into: Array(repeating: "a", count: 10).joined(separator: "/"))
        #expect(model.message == "That folder is too deep or its path too long.")
        #expect(changes.asked.value.isEmpty)
    }

    @Test func renameAndMove_GoToTheNewPath_AndNothingWhenItIsTheSame() async {
        let model = makeModel()

        await model.renameFolder("A/Trips", to: "Trips")
        await model.moveFolder("A/Trips", into: "A")
        #expect(changes.asked.value.isEmpty)

        await model.renameFolder("A/Trips", to: "Travel")
        await model.moveFolder("A/Trips", into: "")
        #expect(changes.asked.value == ["move A/Trips > A/Travel", "move A/Trips > Trips"])
    }

    @Test func renameFolder_NameTaken_SaysSo() async {
        changes.error.value = .folderNameTaken
        let model = makeModel()

        await model.renameFolder("Trips", to: "Empty")

        #expect(model.message == "A folder with that name is already there." && model.folderWork == nil)
    }

    @Test func destinations_LeaveOutTheFolderAndWhatIsInIt() async {
        changes.paths.value = ["A", "A/B", "A/B/C", "D"]
        let model = makeModel()

        #expect(await model.destinations(for: "A/B") == ["", "A", "D"])
        changes.error.value = .unreachable
        #expect(await model.destinations(for: "A/B") == nil && model.message != nil)
    }

    @Test func deletion_SaysWhatIsInTheFolder() async {
        let model = makeModel()

        #expect(await model.deletion(of: "Trips")?.message == "It is empty.")
        changes.inside.value = [photo("2026-12", at: 1)]
        #expect(await model.deletion(of: "Trips")?.message.hasPrefix(
            "It has 1 file in it. They go to Recently deleted, where you can recover them for 30 days.") == true)
        changes.days.value = nil
        changes.inside.value.append(photo("2026-12", at: 2))
        #expect(await model.deletion(of: "Trips")?.message.contains(
            "2 files in it. They go to Recently deleted, where you can recover them until the server erases them.")
            == true)
    }

    @Test func deleteFolder_DeletesItemByItemThenForgetsTheFolder() async {
        changes.inside.value = [photo("2026-12", at: 1), photo("2026-12", at: 2)]
        let model = makeModel()

        await model.deleteFolder("A/Trips")

        #expect(changes.asked.value == ["keep A", "files A/Trips", "forget A/Trips"])
        #expect(backup.removed.value.count == 2)
    }

    @Test func deleteFolder_AFileThatCannotBeDeleted_KeepsTheFolder() async {
        changes.inside.value = [photo("2026-12", at: 1)]
        backup.removeError.value = .unreachable
        let model = makeModel()

        await model.deleteFolder("Trips")

        #expect(!changes.asked.value.contains("forget Trips") && model.message != nil)
    }

    @Test func load_ServerOutOfReach_ShowsTheSavedListWithItsDateAndNoAlert() async {
        files.saved_.value = [photo("2026-12", at: 1)]
        files.stored.value = .failure(.unreachable)
        let model = makeModel()

        await model.load()

        await model.openLibrary()
        #expect(model.folders == ["2026"] && !model.isCurrent && model.message == nil)
        #expect(model.asOf == Date(timeIntervalSince1970: 100))

        files.stored.value = .success([])
        await model.load()
        #expect(model.isCurrent && model.folders.isEmpty && !model.hasItems)
    }

    @Test func load_ServerOutOfReachAndNothingSaved_IsNotCurrent() async {
        files.stored.value = .failure(.unreachable)
        let model = makeModel()

        await model.load()

        #expect(!model.isCurrent && model.folders.isEmpty && model.message == nil)
    }

    @Test func openLibrary_ShowsOnlyYearsAndReadsNoMonth() async {
        files.stored.value = .success([photo("2026-12", at: 3), photo("2026-11", at: 2), photo("2025-12", at: 1)])
        let model = makeModel()

        await model.load()
        // Nothing of the backup is at the root.
        #expect(model.isAtRoot && model.folders.isEmpty && model.items.isEmpty)
        await model.openLibrary()

        #expect(model.isInLibrary && model.folders == ["2026", "2025"] && model.items.isEmpty)
        #expect(files.read.value.isEmpty && !model.isOpening && !model.canRestoreFolder)
        #expect(model.uploadFolder == "/")
    }

    @Test func open_YearThenMonth_ReadsOnlyThatMonth() async {
        files.stored.value = .success([photo("2026-12", at: 3), photo("2026-11", at: 2), photo("2025-12", at: 1)])
        let model = await openModel("2026")
        #expect(model.folders == ["2026/12", "2026/11"] && model.items.isEmpty && files.read.value.isEmpty)

        await model.open("2026/11")

        #expect(model.items.count == 1 && model.folders.isEmpty && model.uploadFolder == "2026/11")
        #expect(files.read.value == ["2026-11"] && device.onScreen.value == ["2026-11"])
    }

    @Test func load_FoldersOfTheUsersOwn_ComeFirstAndUndatedLast() async {
        let filed = { (folder: String?, month: String?) in
            RemoteFile(
                id: UUID(), name: "a.jpg", contentType: "image/jpeg", sizeBytes: 1, sha256: Data(),
                uploadedAt: Date(), takenMonth: month, folder: folder)
        }
        let atTop = filed("/", "2026-12")
        let scan = filed("Family/Scans", "2026-12")
        let older = filed("Family/Scans", "2025-01")
        files.stored.value = .success([atTop, scan, older, filed(nil, nil), filed("2026/12", "2026-12")])
        files.serverFolders.value = ["Empty", "Family/Scans"]
        let model = await openModel("")

        #expect(model.folders == ["Empty", "Family"] && model.items.map(\.id) == [atTop.id] && !model.isInLibrary)
        await model.openLibrary()
        #expect(model.folders == ["2026", "Undated"] && model.items.isEmpty)
        await model.open("Family")
        #expect(model.folders == ["Family/Scans"] && model.items.isEmpty && model.canRestoreFolder)
        // Both months that have something in it.
        await model.open("Family/Scans")
        #expect(model.items.map(\.id) == [scan.id, older.id])
        await model.open("Empty")
        #expect(model.items.isEmpty && model.folders.isEmpty && !model.isOpening && !model.canRestoreFolder)
    }

    @Test func load_ServerOutOfReach_ShowsTheEmptyFoldersKept() async {
        files.saved_.value = [photo("2026-12", at: 1)]
        files.keptFolders.value = ["Empty"]
        files.stored.value = .failure(.unreachable)
        let model = makeModel()

        await model.load()

        #expect(model.folders == ["Empty"])
        await model.openLibrary()
        #expect(model.folders == ["2026"])
    }

    @Test func load_OpenFolderGoneFromTheServer_StaysAndIsEmpty() async {
        files.stored.value = .success([photo("2026-12", at: 3)])
        let model = await openModel()

        files.stored.value = .success([])
        await model.load()

        #expect(model.folder == "2026/12" && model.items.isEmpty && model.folders.isEmpty)
    }

    @Test func open_AnotherFolder_DropsTheSelection() async {
        files.stored.value = .success([photo("2026-12", at: 3)])
        let model = await openModel()
        model.selectAll()
        #expect(model.selection.count == 1)

        await model.open("2026")

        #expect(model.selection.isEmpty)
    }

    @Test func load_FirstReading_ShowsFoldersAsTheyArrive() async {
        files.partway.value = [photo("2026-12", at: 3)]
        files.stored.value = .failure(.unreachable)
        let model = makeModel()

        await model.load()
        await model.openLibrary()

        #expect(model.folders == ["2026"] && model.reading == nil && !model.isCurrent)
    }

    @Test func restoreFolder_TakesWhatIsInItAndBelowOfTheKindShown() async {
        let still = photo("2026-12", at: 3)
        let older = photo("2026-11", at: 2)
        let clip = RemoteFile(
            id: UUID(), name: "a.mov", contentType: "video/quicktime", sizeBytes: 1, sha256: Data(),
            uploadedAt: Date(), takenMonth: "2026-11")
        files.stored.value = .success([still, older, clip, photo("2025-12", at: 1)])
        let model = await openModel("2026")

        await model.restoreFolder()
        #expect(Set(restores.asked.value.map(\.id)) == [still.id, older.id, clip.id])

        await model.show(.videos)
        await model.restoreFolder()
        #expect(restores.asked.value.map(\.id) == [clip.id])

        restores.asked.value = []
        await model.open("")
        await model.restoreFolder()
        #expect(restores.asked.value.isEmpty)
    }

    @Test func filter_PhotosAndVideos_ApplyInTheFolderShown() async {
        let still = photo("2026-12", at: 2)
        let clip = RemoteFile(
            id: UUID(), name: "a.mov", contentType: "video/quicktime", sizeBytes: 1, sha256: Data(),
            uploadedAt: Date(), takenMonth: "2026-12")
        files.stored.value = .success([still, clip])
        let model = await openModel()

        await model.show(.photos)
        #expect(model.items.map(\.id) == [still.id])
        await model.show(.videos)
        #expect(model.items.map(\.id) == [clip.id])
        await model.show(.all)
        #expect(model.items.count == 2)
    }

    @Test func filter_NotOnPhone_IsOneListForTheWholeLibrary() async {
        let here = photo("2026-12", at: 3)
        let gone = photo("2026-11", at: 2)
        let older = photo("2025-12", at: 1)
        files.stored.value = .success([here, gone, older])
        device.here.value = DevicePresence(onDevice: [here.id: "local"])
        photos.granted.value = .limited
        let model = await openModel()
        #expect(await model.thumbnail(of: model.items[0]) == Data("local".utf8))
        model.selectAll()

        await model.show(.notOnPhone)

        #expect(model.items.map(\.id) == [gone.id, older.id] && model.folders.isEmpty)
        #expect(model.missingCount == 2 && model.isLimited && model.selection.isEmpty && !model.canRestoreFolder)
        await model.restoreMissing()
        #expect(restores.asked.value.map(\.id) == [gone.id, older.id])

        // Back where it was.
        await model.show(.all)
        #expect(model.folder == "2026/12" && model.items.map(\.id) == [here.id])
    }

    @Test func removal_Agreed_RemovesAndSaysSo() async {
        files.stored.value = .success([photo("2026-12", at: 3)])
        var plan = RemovalPlan()
        plan.candidates = [.init(id: "local", changedAt: nil, checksums: [])]
        device.plan.value = .success(plan)
        let model = await openModel()
        await model.planRemoval()
        #expect(device.planned.value.isEmpty)
        model.selectAll()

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
        let model = await openModel()
        model.selectAll()

        await model.planRemoval()
        #expect(model.removal == nil)
        #expect(model.message == "Nothing was removed. " + PhotoLibraryModel.kept(plan))
        #expect(PhotoLibraryModel.kept(RemovalPlan()) == "None of the selection was recognised on this iPhone.")

        device.plan.value = .failure(.unreachable)
        await model.planRemoval()
        #expect(model.message == errorText(for: SanctuaryError.unreachable))
    }

    @Test func selectAll_SelectsWhatIsShown() async {
        files.stored.value = .success([photo("2026-12", at: 3), photo("2026-12", at: 2), photo("2026-11", at: 1)])
        let model = await openModel()

        model.selectAll()

        #expect(model.selection == Set(model.items.map(\.id)) && model.selection.count == 2)
        #expect(model.items.map(\.takenAt) == [3, 2].map(Date.init(timeIntervalSince1970:)))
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
        let model = await openModel()
        model.selectAll()

        await model.restoreSelection()

        #expect(model.message == text && model.selection.isEmpty && !model.isRestoring)
        #expect(restores.asked.value.count == 1)
    }

    @Test(arguments: [nil, SanctuaryError.unreachable])
    func delete_Item_RemovesItAndReloads(error: SanctuaryError?) async {
        files.stored.value = .success([photo("2026-12", at: 3)])
        backup.removeError.value = error
        let model = await openModel()
        let item = model.items[0]
        files.stored.value = .success([])

        await model.delete(item)

        #expect(backup.removed.value == [item])
        #expect(model.items.isEmpty)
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
        let model = await openModel()
        model.selectAll()

        await model.restoreSelection()
        #expect(model.selection.count == 1)
        #expect(signedOut.value == (error == .signInExpired))

        files.stored.value = .failure(.serverFailed(status: 500))
        await model.load()
        #expect(model.problem == "The server has a problem (500)." && !model.isCurrent)

        files.stored.value = .success([])
        await model.load()
        #expect(model.problem == nil)
    }
}

@MainActor
@Suite struct BackupTotalsTests {
    private let kept = BackupTotals(backedUp: 4, waiting: 2, failed: 1, at: Date(timeIntervalSince1970: 10))

    @Test func totals_ServerNotReachedSinceStarting_AreTheKeptOnes() async {
        let setup = Setup(on: true, kept: kept)
        setup.backup.result.value = .failure(.unreachable)

        setup.model.resume()
        await setup.model.finished()

        #expect(!setup.model.isCounted && setup.model.totals == kept)
        #expect(BackupCategory.allCases.map(setup.model.count) == [1, 2, 0, 4])
        #expect(setup.settings.load().lastTotals == kept)
    }

    @Test func totals_NeverCounted_AreNotKnown() {
        let setup = Setup()

        #expect(setup.model.totals == nil)
        #expect(BackupCategory.allCases.allSatisfy { setup.model.count($0) == nil })
    }

    @Test func totals_Counted_ReplaceTheKeptOnesAndAreKept() async {
        let setup = Setup(on: true, kept: kept)
        setup.backup.report.value = [
            .planned([entry("a", .backedUp), entry("b", .waiting)]), .changed(id: "b", .uploading),
        ]
        setup.backup.result.value = .success(.finished)

        setup.model.resume()
        await setup.model.finished()

        let counted = BackupTotals(backedUp: 1, waiting: 1, failed: 0, at: Date(timeIntervalSince1970: 50))
        #expect(setup.model.isCounted && setup.model.totals == counted)
        #expect(setup.settings.load().lastTotals == counted)
    }

    @Test func count_ConnectionLostWhileSending_ShowsNothingAsUploading() async {
        let setup = Setup(on: true)
        setup.backup.report.value = [.planned([entry("a", .waiting)]), .changed(id: "a", .uploading), .waiting(seconds: 5)]
        setup.backup.hangs.value = true
        setup.model.category = .uploading
        setup.model.resume()
        #expect(await soon { setup.model.status.retryingIn != nil })

        #expect(setup.model.count(.uploading) == 0 && setup.model.count(.waiting) == 1)
        #expect(setup.model.shown.isEmpty)
        setup.model.category = .waiting
        #expect(setup.model.shown.map(\.id) == ["a"])
        setup.model.pause()
    }

    @Test func stop_Running_EndsItAndDoesNotStartAgain() {
        let setup = Setup(on: true)
        setup.backup.hangs.value = true
        setup.model.resume()

        setup.model.stop()
        setup.model.appeared()

        #expect(setup.model.state == .paused)
    }
}
