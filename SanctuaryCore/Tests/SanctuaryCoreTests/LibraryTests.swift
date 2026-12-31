import Foundation
import Testing

@testable import SanctuaryCore

private func file(
    _ name: String, month: String? = "2026-12", id: UUID = UUID(), group: UUID? = nil, folder: String? = nil,
    video: Bool = false, editOf: UUID? = nil
) -> RemoteFile {
    var file = RemoteFile(
        id: id, name: name, contentType: video ? "video/quicktime" : "image/jpeg", sizeBytes: 1,
        sha256: Data(name.utf8), uploadedAt: Sample.now, takenMonth: month, groupID: group, folder: folder)
    file.editOf = editOf
    return file
}

@Suite struct LibraryEngineTests {
    private let server = FakeServer()
    private let accounts = TestLibrary.account()
    private let folder = TestLibrary.folder()

    private func engine() -> DefaultLibraryEngine {
        DefaultLibraryEngine(
            accessTokens: FakeTokens(), accounts: accounts, remoteFiles: server, store: TestLibrary.store(folder),
            vaults: PlainVaults(files: DiskLocalFileAccessor(root: folder)), now: { Sample.now })
    }

    private func holds(_ files: [RemoteFile]) {
        server.stored.value = files.map { ($0, Data()) }
    }

    @Test func updateFolders_AreKeptForWhenTheServerIsOutOfReach() async throws {
        holds([file("a")])
        server.folderList.value = ["/", "Empty", "2026/12"]
        let library = engine()
        #expect(await library.savedFolders().isEmpty)
        try await library.update()

        #expect(try await library.updateFolders() == ["2026/12", "Empty"])
        #expect(await engine().savedFolders() == ["2026/12", "Empty"])

        // A server from before folders.
        server.folderList.value = nil
        #expect(try await library.updateFolders().isEmpty)
    }

    @Test func updateFolders_Encrypting_ReadsTheStoredNamesItCan() async throws {
        let files = DiskLocalFileAccessor(root: folder)
        let library = DefaultLibraryEngine(
            accessTokens: FakeTokens(), accounts: accounts, remoteFiles: server, store: TestLibrary.store(folder),
            vaults: FixedVaults(files: files), now: { Sample.now })
        server.storedFolderList.value = [StoredFolder(id: UUID(), key: "age1other", info: Data("x".utf8))]
        try await library.update()

        #expect(try await library.updateFolders().isEmpty)
    }

    private func names(_ engine: DefaultLibraryEngine, _ month: String) async throws -> [String] {
        try await engine.files(inMonth: month).map(\.name).sorted()
    }

    @Test func update_FirstTime_KeepsEachMonthAndCountsItsItems() async throws {
        let group = UUID()
        holds([
            file("still", group: group), file("moving", group: group, video: true),
            file("clip", month: "2026-11", folder: "Family", video: true), file("undated", month: nil),
        ])
        let library = engine()

        #expect(await library.saved() == nil)
        let index = try await library.update()

        #expect(index.isComplete && index.asOf == Sample.now && index.files == 4)
        #expect(index.months["2026-12"]?.items == 1)
        #expect(index.months["2026-11"]?.paths == ["Family"])
        #expect(index.months[""]?.items == 1)
        #expect(await engine().saved() == index)
        #expect(try await names(library, "2026-12") == ["moving", "still"])
        let short = try await library.shortFiles()
        #expect(short.count == 4 && short.allSatisfy { $0.name.isEmpty })
    }

    @Test func update_Again_AppliesOnlyWhatChanged() async throws {
        let first = file("a"), second = file("b", month: "2026-11"), third = file("c", month: "2026-10")
        holds([first, second, third])
        let before = try await engine().update()

        var moved = second
        moved.takenMonth = "2026-12"
        server.bin.value = [(third, Data())]
        holds([moved, file("d")])
        let after = try await engine().update()

        #expect(server.log.asked.last?.after == before.after)
        #expect(Set(after.months.keys) == ["2026-12", "2026-10"])
        #expect(after.months["2026-12"]?.items == 2 && after.months["2026-10"]?.items == 0)
        #expect(after.months["2026-12"]!.revision != before.months["2026-12"]!.revision)
        #expect(try await names(engine(), "2026-12") == ["b", "d"])
        // Deleted files are kept, so that they are not sent again.
        #expect(try await engine().shortFiles().count { $0.deletedAt != nil } == 1)

        let unchanged = try await engine().update()
        #expect(unchanged.after == after.after && unchanged.months == after.months)
    }

    @Test func update_CutShort_CarriesOnFromWhatWasWritten() async throws {
        holds((0..<30).map { file("\($0)") })
        server.log.pageSize = 2
        server.log.failures = [14: .unreachable]
        await #expect(throws: SanctuaryError.unreachable) { try await engine().update() }
        let kept = try #require(await engine().saved())
        #expect(!kept.isComplete && kept.files == 22)

        let seen = Shared<[Int]>([])
        let index = try await engine().update { step in seen.change { $0.append(step.index.files) } }

        #expect(server.log.asked[14].after == kept.after)
        #expect(index.isComplete && index.files == 30 && seen.value.last == 30)
    }

    @Test func update_ListRebuilt_ReadsItAgainFromTheStart() async throws {
        holds([file("a")])
        try await engine().update()

        server.log.rebuild()
        holds([file("b")])
        let index = try await engine().update()

        #expect(index.list == "list-1+" && index.files == 1)
        #expect(try await names(engine(), "2026-12") == ["b"])
    }

    @Test func update_CountsThatStillDoNotAddUp_Fails() async throws {
        holds([file("a")])
        server.log.miscount = 1
        await #expect(throws: SanctuaryError.listReset) { try await engine().update() }
        #expect(server.log.asked.count == 2)
    }

    @Test func update_DamagedOnTheDevice_ReadsItAgain() async throws {
        holds([file("a")])
        try await engine().update()
        try Data("nonsense".utf8).write(to: folder.appending(path: "index"))

        #expect(await engine().saved() == nil)
        #expect(try await engine().update().files == 1)

        try Data("x".utf8).write(to: folder.appending(path: "short-2026-12"))
        holds([file("b")])
        #expect(try await engine().update().files == 1)
    }

    @Test func kept_OnTheDevice_CannotBeReadWithoutTheKey() async throws {
        holds([file("a-telling-name")])
        try await engine().update()

        let kept = try Data(contentsOf: folder.appending(path: "full-2026-12"))

        #expect(!String(decoding: kept, as: UTF8.self).contains("a-telling-name"))
    }

    @Test func add_StoredFile_IsKnownBeforeTheNextUpdate() async throws {
        try await engine().add(file("early"))
        #expect(await engine().saved() == nil)
        holds([file("a")])
        try await engine().update()

        let stored = file("b")
        try await engine().add(stored)
        #expect(try await names(engine(), "2026-12") == ["a", "b"])

        holds(server.stored.value.map(\.file) + [stored])
        #expect(try await engine().update().files == 2)
    }

    @Test func saved_SignedInElsewhere_IsNotShownAndIsReadAgain() async throws {
        holds([file("a")])
        try await engine().update()
        accounts.account.value = Account(
            connection: ServerConnection(
                server: URL(string: "https://other.test")!, authority: Sample.authority, clientID: "app"),
            tokens: Tokens(accessToken: "x", refreshToken: nil, expiresAt: .distantFuture))

        #expect(await engine().saved() == nil)
    }

    @Test func update_TwoAtOnce_AsksOnce() async throws {
        holds([file("a")])
        let library = engine()

        async let one = library.update()
        async let two = library.update()
        let both = try await [one, two]

        #expect(both[0] == both[1])
        #expect(server.log.asked.count <= 2)
    }

    @Test func manager_GroupsAMonthAndEverything() async throws {
        let group = UUID(), deleted = file("gone")
        holds([file("still", group: group), file("moving", group: group, video: true)])
        server.bin.value = [(deleted, Data())]
        let manager = DefaultLibraryManager(library: engine())

        #expect(await !manager.hasWholeList())
        _ = try await manager.update { _ in }

        #expect(await manager.hasWholeList())
        #expect(try await manager.items(inMonth: "2026-12").map(\.files.count) == [2])
        #expect(try await manager.allItems().map(\.files.count) == [2])
    }
}

@Suite struct ThumbnailCapTests {
    private let limit = ThumbnailLimit(count: 10, bytes: 1000)

    private func month(_ id: String, _ count: Int, shown: Double?, bytes: Int64? = nil) -> CachedMonth {
        CachedMonth(
            month: id, count: count, bytes: bytes ?? Int64(count) * 10,
            shownAt: shown.map(Date.init(timeIntervalSince1970:)))
    }

    private func clearing(_ months: [CachedMonth], onScreen: Set<String> = []) -> ThumbnailClearing {
        ThumbnailCapEngine().clearing(months, onScreen: onScreen, limit: limit)
    }

    @Test func clearing_WithinTheLimit_TakesNothing() {
        #expect(clearing([month("a", 10, shown: 1)]) == ThumbnailClearing())
    }

    @Test func clearing_Over_TakesWholeMonthsOldestFirstDownToHalf() {
        let months = [month("new", 3, shown: 3), month("old", 4, shown: 1), month("never", 2, shown: nil),
            month("middle", 2, shown: 2)]

        #expect(clearing(months).remove == ["never", "old"])
        #expect(clearing(months, onScreen: ["old"]).remove == ["never", "middle", "new"])
        // Size alone is enough.
        #expect(clearing([month("a", 1, shown: 1, bytes: 900), month("b", 1, shown: 2, bytes: 200)]).remove == ["a"])
    }

    @Test func clearing_AMonthTooLargeOnItsOwn_KeepsPartOfItOnceOffScreen() {
        let months = [month("huge", 14, shown: 1)]

        #expect(clearing(months, onScreen: ["huge"]) == ThumbnailClearing())
        #expect(clearing(months).shrink == ["huge": ThumbnailLimit(count: 5, bytes: 500)])
    }

    @Test func cache_OverTheLimit_ClearsAndRemembersAcrossStarts() throws {
        let folder = TestLibrary.folder()
        let clock = Shared(0.0)
        func cache() -> DiskThumbnailCacheAccessor {
            DiskThumbnailCacheAccessor(
                folder: folder, limit: ThumbnailLimit(count: 4, bytes: 1000),
                now: { clock.change { $0 += 1 }; return Date(timeIntervalSince1970: clock.value) })
        }
        func key(_ name: String) -> FileChecksum { FileChecksum(sizeBytes: 0, sha256: Data(name.utf8)) }
        // One kept by an earlier version, straight in the folder.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("o".utf8).write(to: folder.appending(path: "6f6c64"))

        let first = cache()
        #expect(first.load(key("old")) == Data("o".utf8))
        first.save(Data("1".utf8), for: key("a"), month: "2026-11")
        first.save(Data("2".utf8), for: key("b"), month: "2026-11")
        first.save(Data("3".utf8), for: key("c"), month: "2026-12")
        first.show(["2026-12"])
        first.save(Data("4".utf8), for: key("d"), month: "2026-12")

        let again = cache()
        #expect(again.load(key("old")) == nil && again.load(key("a")) == nil)
        #expect(again.load(key("c")) != nil && again.load(key("d")) != nil)

        // Too large on its own, once no longer on screen: the most recently shown stay.
        again.show(["2026-12"])
        again.save(Data("5".utf8), for: key("e"), month: "2026-12")
        again.save(Data("6".utf8), for: key("f"), month: "2026-12")
        again.save(Data("6".utf8), for: key("f"), month: "2026-12")
        again.save(Data("7".utf8), for: key("g"), month: "2026-12")
        #expect(again.load(key("c")) != nil)
        again.show([])
        #expect(["c", "d", "e", "f", "g"].count { again.load(key($0)) != nil } == 2)
    }
}

@Suite struct ListOfChangesAccessorTests {
    private func changes(list: String?, _ answer: @escaping StubProtocol.Answer) async throws -> FileChanges {
        let (http, server) = StubProtocol.client(answer)
        return try await HTTPRemoteFileAccessor(http: http).changes(
            list: list, after: 7, on: server, accessToken: "a")
    }

    @Test func changes_Answer_HasFilesAndErasedOnes() async throws {
        let query = Shared<String?>(nil)
        let page = try await changes(list: "abc") { request in
            query.value = request.url?.query()
            return (200, """
                {"list":"abc","next":9,"more":true,"liveCount":3,"files":[
                {"id":"0B9B7C4E-3F0B-4B52-9D7B-0C6F1D2E3A4B","name":"a.jpg","contentType":"image/jpeg",
                "sizeBytes":1,"sha256":"YQ==","uploadedAt":"2026-12-30T10:00:00+00:00",
                "deletedAt":"2026-12-30T11:00:00+00:00","eraseAt":"2027-01-29T11:00:00+00:00"},
                {"id":"1B9B7C4E-3F0B-4B52-9D7B-0C6F1D2E3A4B","erased":true}]}
                """)
        }

        #expect(query.value == "list=abc&after=7&limit=500")
        #expect(page.list == "abc" && page.next == 9 && page.more && page.liveCount == 3)
        guard case .file(let file) = page.changes[0], case .erased(let erased) = page.changes[1] else {
            Issue.record("unexpected changes")
            return
        }
        #expect(file.name == "a.jpg" && file.deletedAt != nil && file.eraseAt != nil)
        #expect(erased.uuidString.hasPrefix("1B9B"))
    }

    @Test(arguments: [
        (409, #"{"code":"list_reset"}"#, SanctuaryError.listReset), (404, "", SanctuaryError.serverOutOfDate),
        (500, "", SanctuaryError.serverFailed(status: 500)), (200, "nonsense", SanctuaryError.notAFreeHoldServer),
    ])
    func changes_Refused_SaysWhy(status: Int, body: String, expected: SanctuaryError) async {
        await #expect(throws: expected) { try await changes(list: nil) { _ in (status, body) } }
    }
}
