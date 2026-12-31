import Foundation

@testable import SanctuaryCore

/// A value that tests can share between threads.
final class Shared<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    func change(_ work: (inout Value) -> Void) { lock.withLock { work(&stored) } }
}

enum Sample {
    static let server = URL(string: "https://freehold.test")!
    static let authority = URL(string: "https://id.test/realms/freehold")!
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let connection = ServerConnection(server: server, authority: authority, clientID: "app")
    static let provider = IdentityProvider(
        issuer: "https://id.test/realms/freehold",
        authorizationEndpoint: URL(string: "https://id.test/auth")!,
        tokenEndpoint: URL(string: "https://id.test/token")!,
        revocationEndpoint: URL(string: "https://id.test/revoke")!,
        offersOfflineAccess: true)

    static func account(expiresIn seconds: Double = 600, refreshToken: String? = "refresh-1") -> Account {
        Account(
            connection: connection,
            tokens: Tokens(
                accessToken: "access-1", refreshToken: refreshToken, expiresAt: now.addingTimeInterval(seconds)))
    }

    static func remoteFile(_ content: Data = Data("hello".utf8), id: UUID = UUID(), name: String = "a.txt")
        -> RemoteFile
    {
        RemoteFile(
            id: id, name: name, contentType: "text/plain", sizeBytes: Int64(content.count),
            sha256: content.testSha256, uploadedAt: now)
    }
}

final class FakeAccounts: AccountAccessor {
    let account: Shared<Account?>
    let loadError = Shared<SanctuaryError?>(nil)

    init(_ account: Account? = nil) { self.account = Shared(account) }

    func load() throws -> Account? {
        if let error = loadError.value { throw error }
        return account.value
    }
    func save(_ account: Account) { self.account.value = account }
    func delete() { account.value = nil }
}

final class FakeProviders: IdentityProviderAccessor {
    let provider = Shared(Sample.provider)
    let grant = Shared<Result<TokenGrant, SanctuaryError>>(
        .success(TokenGrant(accessToken: "access-2", refreshToken: "refresh-2", lifetimeSeconds: 300)))
    let calls = Shared<[String]>([])
    let revokeError = Shared<SanctuaryError?>(nil)
    /// Runs while a refresh is under way.
    let duringRefresh = Shared<@Sendable () async -> Void>({})

    func provider(at authority: URL) async throws -> IdentityProvider { provider.value }

    func redeem(
        code: String, verifier: String, redirect: String, clientID: String, at provider: IdentityProvider
    ) async throws -> TokenGrant {
        calls.change { $0.append("redeem \(code) \(redirect) \(clientID)") }
        return try grant.value.get()
    }

    func refresh(token: String, clientID: String, at provider: IdentityProvider) async throws -> TokenGrant {
        calls.change { $0.append("refresh \(token)") }
        await duringRefresh.value()
        return try grant.value.get()
    }

    func revoke(token: String, clientID: String, at provider: IdentityProvider) async throws {
        calls.change { $0.append("revoke \(token)") }
        if let error = revokeError.value { throw error }
    }
}

struct FakeServers: ServerConnectionAccessor {
    var authority = Sample.authority
    func connection(to server: URL) async throws -> ServerConnection {
        ServerConnection(server: server, authority: authority, clientID: "app")
    }
}

/// Plays the user, who signs in and is sent back to the app.
struct FakePage: SignInPageAccessor {
    var answer: @Sendable (URL) throws -> URL = { page in
        let state = URLComponents(url: page, resolvingAgainstBaseURL: false)!.queryItems!
            .first { $0.name == "state" }!.value!
        return URL(string: "freehold://signin?code=the-code&state=\(state)")!
    }
    func signIn(at page: URL, callbackScheme: String) async throws -> URL { try answer(page) }
}

/// For the fakes that take no changes to names and folders.
extension RemoteFileAccessor {
    func saveFolder(id: UUID, path: String?, sealed: SealedRecord?, on server: URL, accessToken: String) async throws {}
    func setDetails(
        of id: UUID, name: String?, folder: String?, sealed: SealedRecord?, on server: URL, accessToken: String
    ) async throws {}
}

final class FakeRemoteFiles: RemoteFileAccessor {
    func delete(id: UUID, from server: URL, accessToken: String) async throws {}
    func listDeleted(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage {
        RemoteFilePage(files: [], next: nil)
    }
    func restore(id: UUID, on server: URL, accessToken: String) async throws {}
    func erase(id: UUID, from server: URL, accessToken: String) async throws {}
    func emptyDeleted(on server: URL, accessToken: String) async throws {}
    func folders(on server: URL, accessToken: String) async throws -> [String]? { nil }
    let storedFolderList = Shared<[StoredFolder]>([])
    let deletedFolders = Shared<[UUID]>([])
    func storedFolders(on server: URL, accessToken: String) async throws -> [StoredFolder] { storedFolderList.value }
    func deleteFolder(id: UUID, on server: URL, accessToken: String) async throws { deletedFolders.change { $0.append(id) } }
    func deleteThumbnail(of id: UUID, on server: URL, accessToken: String) async throws {  }
    func uploadThumbnail(
        _ picture: SealedRecord, sha256: Data, of id: UUID, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws {}
    func thumbnail(of id: UUID, on server: URL, accessToken: String, unmeteredOnly: Bool) async throws -> SealedRecord? { nil }

    let pages = Shared<[RemoteFilePage]>([])
    let asked = Shared<[UUID?]>([])
    let uploadAnswer = Shared<@Sendable (FileToUpload, FileChecksum) throws -> RemoteFile>({ file, checksum in
        RemoteFile(
            id: file.id, name: file.name, contentType: file.contentType, sizeBytes: checksum.sizeBytes,
            sha256: checksum.sha256, uploadedAt: Sample.now)
    })
    let content = Shared<Result<Data, SanctuaryError>>(.success(Data()))
    let downloadedUnmetered = Shared<[Bool]>([])

    func upload(
        _ file: FileToUpload, from offset: Int64, checksum: FileChecksum, to server: URL, accessToken: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteFile {
        try uploadAnswer.value(file, checksum)
    }

    func uploadOffset(of id: UUID, on server: URL, accessToken: String) async throws -> Int64 { 0 }

    let log = ChangeLog()
    /// What the list of changes holds.
    let held = Shared<[RemoteFile]>([])

    func changes(list: String?, after: Int64, on server: URL, accessToken: String) async throws -> FileChanges {
        try log.changes(
            live: held.value.filter { $0.eraseAt == nil }, deleted: held.value.filter { $0.eraseAt != nil },
            list: list, after: after)
    }

    func list(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage {
        asked.change { $0.append(after) }
        return pages.value[asked.value.count - 1]
    }

    func download(
        id: UUID, from server: URL, accessToken: String, to destination: URL, unmeteredOnly: Bool
    ) async throws {
        downloadedUnmetered.change { $0.append(unmeteredOnly) }
        try content.value.get().write(to: destination)
    }
}

final class FakeRule: NetworkRuleEngine {
    let unmetered = Shared(false)
    let held = Shared(false)
    func isUnmeteredOnly() -> Bool { unmetered.value }
    func isHeldBack() async -> Bool { held.value }
}

/// Draws what it is told to, whatever the file holds.
struct FakeDocuments: DocumentPictureAccessor {
    let drawn = Shared<Data?>(Data("first page".utf8))
    func firstPage(of url: URL) -> Data? { drawn.value }
}

struct NoThumbnails: ThumbnailEngine {
    func keepPicture(of file: RemoteFile, from original: FileToUpload) {}
    func share(_ file: RemoteFile, ofItem id: String?, to access: Access, unmeteredOnly: Bool) async -> Bool { true }
}

struct FakeAccess: AccessTokenEngine {
    func access() async throws -> Access { Access(server: Sample.server, accessToken: "access-1") }
    func tokens(from grant: TokenGrant, replacing old: Tokens?) -> Tokens {
        Tokens(accessToken: grant.accessToken, refreshToken: grant.refreshToken, expiresAt: Sample.now)
    }
}

/// A temporary folder that is removed with the test.
final class TemporaryFolder: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sanctuary-\(UUID().uuidString)")
    deinit { try? FileManager.default.removeItem(at: url) }

    var fileCount: Int {
        (FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.count) ?? 0
    }
}

/// Encryption as it is for an account that does not use it.
struct PlainVaults: VaultEngine {
    let files: any LocalFileAccessor

    func current() throws -> Vault {
        Vault(identity: nil, crypto: ToyCrypto(), files: files, makeSha256: { TestSha256() })
    }
}

struct FixedVaults: VaultEngine {
    let files: any LocalFileAccessor
    var identity = AgeIdentity(secret: Data(repeating: 7, count: 32))
    var crypto: any CryptoPrimitives = ToyCrypto()

    func current() throws -> Vault {
        Vault(identity: identity, crypto: crypto, files: files, makeSha256: { TestSha256() })
    }
}

/// Stands in for Apple's primitives, which Linux does not have. It protects nothing: it only behaves alike, so the
/// format and the app's use of it can be tested anywhere. The real ones are tested on a Mac.
struct ToyCrypto: CryptoPrimitives {
    func publicKey(of privateKey: Data) throws -> Data { Data(privateKey.map { $0 ^ 0x55 }) }

    func sharedSecret(of privateKey: Data, with publicKey: Data) throws -> Data {
        // Both sides arrive at the same: (a xor 55) xor b = a xor (b xor 55).
        Data(zip(privateKey, publicKey).map { $0 ^ $1 })
    }

    func deriveKey(from secret: Data, salt: Data, info: Data, bytes: Int) -> Data {
        var result = Data()
        var block: UInt8 = 0
        while result.count < bytes {
            result += (Data([block]) + Data([UInt8(secret.count & 255)]) + secret + salt + info).testSha256
            block += 1
        }
        return Data(result.prefix(bytes))
    }

    func authenticate(_ data: Data, key: Data) -> Data { (key + data).testSha256 }

    func seal(_ plaintext: Data, key: Data, nonce: Data) throws -> Data {
        let mask = [UInt8]((key + nonce).testSha256)
        let sealed = Data(plaintext.enumerated().map { $0.element ^ mask[$0.offset % 32] })
        return sealed + tag(sealed, key, nonce)
    }

    func open(_ sealed: Data, key: Data, nonce: Data) throws -> Data {
        let body = Data(sealed.dropLast(16))
        guard sealed.count >= 16, Data(sealed.suffix(16)) == tag(body, key, nonce) else {
            throw SanctuaryError.decryptionFailed
        }
        let mask = [UInt8]((key + nonce).testSha256)
        return Data(body.enumerated().map { $0.element ^ mask[$0.offset % 32] })
    }

    private func tag(_ data: Data, _ key: Data, _ nonce: Data) -> Data {
        Data((key + nonce + data).testSha256.prefix(16))
    }
}

final class FakeKeys: KeyAccessor {
    let choices = Shared<[URL: EncryptionChoice]>([:])
    let identities = Shared<[String: String]>([:])

    func choice(for server: URL) throws -> EncryptionChoice? { choices.value[server] }
    func save(_ choice: EncryptionChoice, for server: URL) throws { choices.change { $0[server] = choice } }
    func forget(_ server: URL) throws { choices.change { $0[server] = nil } }
    func identity(for publicKey: String) throws -> String? { identities.value[publicKey] }
    func save(identity: String, for publicKey: String) throws { identities.change { $0[publicKey] = identity } }
    func removeIdentity(for publicKey: String) throws { identities.change { $0[publicKey] = nil } }
    let userKeys = Shared<[String: String]>([:])
    func userKey(for server: URL, user: String) throws -> String? { userKeys.value["\(server)|\(user)"] }
    func saveUserKey(_ publicKey: String, for server: URL, user: String) throws {
        userKeys.change { $0["\(server)|\(user)"] = publicKey }
    }
    let previous = Shared<[URL: String]>([:])
    let started = Shared<[URL: String]>([:])
    func previousKey(for server: URL) throws -> String? { previous.value[server] }
    func savePreviousKey(_ publicKey: String?, for server: URL) throws { previous.change { $0[server] = publicKey } }
    func startedConversion(for server: URL) throws -> String? { started.value[server] }
    func saveStartedConversion(_ publicKey: String?, for server: URL) throws {
        started.change { $0[server] = publicKey }
    }
}

final class FakeSetup: SetupAccessor {
    let pending = Shared(false)
    func isPending() -> Bool { pending.value }
    func setPending(_ value: Bool) { pending.change { $0 = value } }
}

final class MemoryBackupSettings: BackupSettingsAccessor {
    let saved: Shared<BackupSettings>
    init(_ settings: BackupSettings = BackupSettings()) { saved = Shared(settings) }
    func load() -> BackupSettings { saved.value }
    func save(_ settings: BackupSettings) { saved.change { $0 = settings } }
}
