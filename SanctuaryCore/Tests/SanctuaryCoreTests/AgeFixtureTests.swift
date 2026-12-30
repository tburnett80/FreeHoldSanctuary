import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(CryptoKit)
/// Files made by the app's own code, kept in the repository so that the server and the `age` tool can be checked
/// against them. See `Tests/Fixtures/age/README.md`.
@Suite(.serialized) struct AgeFixtureTests {
    private static let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/age")
    private static let sizes = [0, 1, 65_535, 65_536, 65_537, 131_072]

    private static func content(_ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
    }

    private func identity() throws -> AgeIdentity {
        let text = try String(contentsOf: Self.folder.appending(path: "test-key.txt"), encoding: .utf8)
        return try #require(AgeIdentity(text))
    }

    @Test(arguments: sizes) func fixture_Opens_AndIsWhatTheAppMakesNow(size: Int) throws {
        let writes = ProcessInfo.processInfo.environment["WRITE_FIXTURES"] != nil
        let keyFile = Self.folder.appending(path: "test-key.txt")
        if writes, !FileManager.default.fileExists(atPath: keyFile.path) {
            let new = AgeIdentity.random()
            let text = try DefaultKeyBackupEngine(crypto: CryptoKitPrimitives()).backup(
                identity: new.text, publicKey: new.recipient(CryptoKitPrimitives()).text, password: "")
            try Data(("# A throwaway key for test files only. It protects nothing.\n" + text).utf8).write(to: keyFile)
        }
        let identity = try identity()
        let store = TemporaryFolder()
        let files = DiskLocalFileAccessor(root: store.url)
        let vault = Vault(
            identity: identity, crypto: CryptoKitPrimitives(), files: files, makeSha256: { TestSha256() })
        let original = try files.newFile()
        try Self.content(size).write(to: original)
        var hash = TestSha256()
        hash.update(Self.content(size))
        let sealed = try vault.seal(
            FileToUpload(id: UUID(), url: original, name: "a", contentType: "application/octet-stream"),
            checksum: FileChecksum(sizeBytes: Int64(size), sha256: hash.digest()))

        if writes {
            try Data(contentsOf: sealed.file.url).write(to: Self.folder.appending(path: "\(size).age"))
        }
        #expect(try Data(contentsOf: sealed.file.url) == Data(contentsOf: Self.folder.appending(path: "\(size).age")))
    }
}
#endif
