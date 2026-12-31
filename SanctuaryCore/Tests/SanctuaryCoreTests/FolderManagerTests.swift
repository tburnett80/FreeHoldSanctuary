import Foundation
import Testing

@testable import SanctuaryCore

private func file(_ name: String, folder: String?, month: String = "2026-12") -> RemoteFile {
    RemoteFile(
        id: UUID(), name: name, contentType: "image/jpeg", sizeBytes: 1, sha256: Data(name.utf8),
        uploadedAt: Sample.now, takenMonth: month, folder: folder)
}

private struct FakeUsage: RemoteAccountAccessor {
    var days: Int?
    func usage(on server: URL, accessToken: String) async throws -> AccountUsage? {
        days.map { AccountUsage(usedBytes: 0, limitBytes: nil, deletedRetentionDays: $0) }
    }
    func setRetention(days: Int, on server: URL, accessToken: String) async throws {}
}

@Suite struct FolderManagerTests {
    private let server = FakeServer()
    private let accounts = TestLibrary.account()
    private let root = TestLibrary.folder()
    private var files: DiskLocalFileAccessor { DiskLocalFileAccessor(root: root) }

    private func manager(_ vaults: any VaultEngine, days: Int? = 30) -> DefaultFolderManager {
        DefaultFolderManager(
            accessTokens: FakeTokens(), remoteFiles: server, accounts: FakeUsage(days: days), vaults: vaults,
            library: DefaultLibraryEngine(
                accessTokens: FakeTokens(), accounts: accounts, remoteFiles: server,
                store: TestLibrary.store(root), vaults: vaults, now: { Sample.now }))
    }

    private var plain: DefaultFolderManager { manager(PlainVaults(files: files)) }

    private func holds(_ held: [RemoteFile], folders: [String]) {
        server.stored.value = held.map { ($0, Data()) }
        server.folderList.value = folders
    }

    @Test func create_SavesThePath_UnlessTheNameIsTakenInAnyCase() async throws {
        holds([], folders: ["Family/Scans"])

        try await plain.create("Family/Letters")
        await #expect(throws: SanctuaryError.folderNameTaken) { try await plain.create("family") }

        #expect(server.savedFolders.value.map(\.path) == ["Family/Letters"])
    }

    @Test func keep_StoresOnlyNamedFoldersThatAreNotStored() async throws {
        server.storedFolderList.value = [StoredFolder(id: UUID(), path: "Kept")]

        try await plain.keep(["", "2026", "2026/12", "Undated", "kept", "New"])

        #expect(server.savedFolders.value.map(\.path) == ["New"])
    }

    @Test func move_RefilesEveryFileAndStoredFolder_KeepingTheParent() async throws {
        let id = UUID()
        holds(
            [file("a", folder: "A/Trips"), file("b", folder: "A/Trips/Old"), file("c", folder: "A/Tripsy")],
            folders: ["A/Trips", "A/Trips/Old", "A/Tripsy"])
        server.storedFolderList.value = [StoredFolder(id: id, path: "A/Trips")]
        let left = Shared<[Int]>([])

        try await plain.move("A/Trips", to: "Travel") { count in left.change { $0.append(count) } }

        #expect(server.refiled.value.compactMap(\.folder).sorted() == ["Travel", "Travel/Old"])
        #expect(left.value == [2, 1])
        #expect(server.savedFolders.value.map(\.path) == ["A", "Travel"])
        #expect(server.savedFolders.value.last?.id == id)
    }

    @Test func move_IntoItselfOrOntoATakenName_ChangesNothing() async throws {
        holds([file("a", folder: "A")], folders: ["A", "A/B", "C"])

        await #expect(throws: SanctuaryError.folderIntoItself) { try await plain.move("A", to: "A/B/A") { _ in } }
        await #expect(throws: SanctuaryError.folderNameTaken) { try await plain.move("A", to: "c") { _ in } }
        try await plain.move("A", to: "A") { _ in }

        #expect(server.refiled.value.isEmpty && server.savedFolders.value.isEmpty)
    }

    @Test func relocate_TakenName_NumbersItOrGivesBackWhatItReplaces() async throws {
        let moving = file("a.jpg", folder: "A"), there = file("A.jpg", folder: "B"), other = file("c.jpg", folder: "B")
        holds([moving, there, other], folders: ["A", "B"])
        let change = [Relocation(file: moving, name: "a.jpg", folder: "B")]

        #expect(try await plain.clashes(change) == 1)
        #expect(try await plain.relocate(change, keepingBoth: true) { _ in }.isEmpty)
        #expect(server.refiled.value.map(\.name) == ["a (1).jpg"])
        #expect(server.refiled.value.map(\.folder) == ["B"])
        // The folder it left stays.
        #expect(server.savedFolders.value.map(\.path) == ["A"])

        #expect(try await plain.relocate(change, keepingBoth: false) { _ in }.map(\.id) == [there.id])
        #expect(server.refiled.value.last?.name == nil)
    }

    @Test func fileNameProblem_RefusesWhatTheWebDoes() {
        #expect(FileNames.problem(" ") != nil && FileNames.problem("a\\b") != nil)
        #expect(FileNames.problem(String(repeating: "a", count: 256)) != nil && FileNames.problem("a b.txt") == nil)
    }

    @Test func forget_RemovesTheStoredFolderAndThoseBelow() async throws {
        let inside = UUID(), below = UUID()
        server.storedFolderList.value = [
            StoredFolder(id: inside, path: "A"), StoredFolder(id: below, path: "A/B"),
            StoredFolder(id: UUID(), path: "AB"),
        ]

        try await plain.forget("A")

        #expect(server.deletedFolders.value == [inside, below])
    }

    @Test func retentionDays_IsWhatTheServerSays() async {
        #expect(await plain.retentionDays() == 30)
        #expect(await manager(PlainVaults(files: files), days: nil).retentionDays() == nil)
    }

    @Test func encrypting_SealsFolderPathsAndDetails_KeepingWhenItWasTaken() async throws {
        let vaults = FixedVaults(files: files)
        let vault = try vaults.current()
        let manager = manager(vaults)

        try await manager.create("Trips")
        let saved = try #require(server.savedFolders.value.first)
        #expect(saved.path == nil)
        #expect(try vault.folderPath(#require(saved.sealed).content, key: saved.sealed?.key) == "Trips")

        var original = file("a.jpg", folder: "Trips")
        original.takenAtText = "2026-12-05T23:30:00-07:00"
        original.original = FileChecksum(sizeBytes: 9, sha256: Data(repeating: 1, count: 32))
        for (folder, expected) in [("Travel", "Travel"), ("", "/"), ("2026/12", nil as String?)] {
            let sealed = try vault.sealDetails(of: original, name: "a.jpg", folder: folder)
            let details = try vault.details(sealed.content, key: sealed.key)
            #expect(details.folder == expected)
            #expect(details.takenAt == "2026-12-05T23:30:00-07:00")
            #expect(details.sizeBytes == 9 && details.sha256 == original.original?.sha256.hex)
        }
        original.isUnreadable = true
        #expect(throws: SanctuaryError.fileUnreadable) {
            try vault.sealDetails(of: original, name: "a.jpg", folder: "")
        }
    }

    @Test(arguments: ["", " a", "a.", "a:b", "a/b", "con", "COM1.txt", String(repeating: "é", count: 101)])
    func nameProblem_RefusesWhatTheServerDoes(_ name: String) {
        #expect(Folders.nameProblem(name) != nil)
    }

    @Test func nameAndPathProblems_LetOrdinaryNamesThrough() {
        #expect(Folders.nameProblem("Été 2026") == nil && Folders.nameProblem("console") == nil)
        #expect(Folders.pathProblem("Family/Scans") == nil && Folders.pathProblem("Family//Scans") != nil)
        #expect(Folders.isDateFolder("2026/09") && Folders.isDateFolder("undated") && !Folders.isDateFolder("2026/13"))
    }
}
