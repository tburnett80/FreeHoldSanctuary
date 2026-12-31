import BackgroundTasks
import Foundation
import SanctuaryCore
import SanctuaryScreenModels

/// Builds the app's managers, engines and accessors from its configuration. The only place that names concrete types.
@MainActor
final class AppSetup {
    /// The photo picker creates its copies by itself, so it needs this without going through the setup.
    nonisolated static let localFiles: any LocalFileAccessor = DiskLocalFileAccessor(
        root: FileManager.default.temporaryDirectory.appending(path: "files", directoryHint: .isDirectory))

    let app: AppModel
    private let backup: any BackupManager
    private let photos: any PhotoLibraryAccessor = PhotoKitLibraryAccessor()
    private let photoBackup: any PhotoBackupManager
    private let restores: any PhotoRestoreManager
    private let device: any PhotoDeviceManager
    private let encryption: any EncryptionManager
    private let keyChanges: any KeyChangeManager
    private let syncs: [SyncKind: any SyncManager]
    private let library: any LibraryManager
    private let folders: any FolderManager
    private let usage: any UsageManager
    private let uploads: BackgroundUploads
    private var backupModel: PhotoBackupModel?
    private var encryptionModel: EncryptionModel?

    static let uploadSession = "io.github.tburnett80.FreeHoldSanctuary.uploads"
    static let refreshTask = "io.github.tburnett80.FreeHoldSanctuary.refresh"
    static let processingTask = "io.github.tburnett80.FreeHoldSanctuary.processing"

    init(configuration: AppConfiguration) {
        // Copies left from the last time are of no use: an upload or download starts again.
        Self.localFiles.removeAll()

        let http = HTTPClient()
        let uploads = BackgroundUploads(
            configuration: BackgroundUploads.configuration(identifier: Self.uploadSession),
            folder: URL.cachesDirectory.appending(path: "uploads-in-flight"))
        self.uploads = uploads
        let accounts = KeychainAccountAccessor(service: "FreeHoldSanctuary")
        accounts.forgetPreviousInstall()
        let providers = OpenIDProviderAccessor(http: http)
        let addresses = DefaultServerAddressEngine(allowsLocalHTTP: configuration.allowsLocalHTTP)
        let makeSha256: MakeSha256 = { CryptoKitSha256() }
        let accessTokens = DefaultAccessTokenEngine(
            accounts: accounts, providers: providers, addresses: addresses, now: { Date() })
        let keys = KeychainKeyAccessor(service: "FreeHoldSanctuary.keys")
        let crypto = CryptoKitPrimitives()
        let vaults = DefaultVaultEngine(
            accounts: accounts, keys: keys, crypto: crypto, files: Self.localFiles, makeSha256: makeSha256)

        let network = PathNetworkAccessor()
        let rule = DefaultNetworkRuleEngine(settings: UserDefaultsBackupSettingsAccessor(), network: network)

        let syncStates = DiskSyncStateAccessor(folder: URL.applicationSupportDirectory.appending(path: "sync"))
        let records = HTTPRemoteRecordAccessor(http: http)
        func sync(_ engine: any RecordEngine, _ store: any RecordStoreAccessor) -> any SyncManager {
            DefaultSyncManager(
                engine: engine, store: store, remote: records, states: syncStates, accessTokens: accessTokens,
                vaults: vaults, rule: rule, makeSha256: makeSha256, now: { Date() })
        }
        syncs = [
            .contacts: sync(ContactRecordEngine(), ContactsStoreAccessor()),
            .events: sync(EventRecordEngine(), CalendarStoreAccessor()),
        ]

        usage = DefaultUsageManager(accessTokens: accessTokens, remote: HTTPRemoteAccountAccessor(http: http))

        // The list an earlier version kept in one unencrypted file.
        try? FileManager.default.removeItem(at: URL.applicationSupportDirectory.appending(path: "backup/library"))
        let libraryStore = DiskLibraryStoreAccessor(
            folder: URL.applicationSupportDirectory.appending(path: "backup/months"), crypto: crypto,
            key: { try keys.listKey() })
        app = AppModel(
            accounts: DefaultAccountManager(
                accounts: accounts,
                servers: HTTPServerConnectionAccessor(http: http),
                providers: providers,
                page: WebSignInPageAccessor(),
                addresses: addresses,
                authorization: DefaultAuthorizationEngine(makeSha256: makeSha256),
                accessTokens: accessTokens,
                keys: keys,
                syncStates: syncStates,
                setup: UserDefaultsSetupAccessor(),
                library: libraryStore, backupSettings: UserDefaultsBackupSettingsAccessor()))
        let checksums = DefaultChecksumEngine(files: Self.localFiles, makeSha256: makeSha256)
        let remoteFiles = HTTPRemoteFileAccessor(http: HTTPClient(background: uploads))
        encryption = DefaultEncryptionManager(
            accessTokens: accessTokens, accountKeys: HTTPAccountKeyAccessor(http: http), remoteFiles: remoteFiles,
            accounts: accounts, keys: keys, crypto: crypto,
            backups: DefaultKeyBackupEngine(crypto: crypto))
        let libraryEngine = DefaultLibraryEngine(
            accessTokens: accessTokens, accounts: accounts, remoteFiles: remoteFiles, store: libraryStore,
            vaults: vaults)
        library = DefaultLibraryManager(library: libraryEngine)
        folders = DefaultFolderManager(
            accessTokens: accessTokens, remoteFiles: remoteFiles, accounts: HTTPRemoteAccountAccessor(http: http),
            vaults: vaults, library: libraryEngine)
        let cache = DiskChecksumCacheAccessor(
            file: URL.applicationSupportDirectory.appending(path: "backup/checksums"))
        let thumbnails = DiskThumbnailCacheAccessor(
            folder: URL.applicationSupportDirectory.appending(path: "backup/thumbnails"))
        let retries = DefaultRetryEngine()
        let uploadIds = DiskUploadIdAccessor(file: URL.applicationSupportDirectory.appending(path: "backup/uploads"))
        keyChanges = DefaultKeyChangeManager(
            accessTokens: accessTokens, accountKeys: HTTPAccountKeyAccessor(http: http),
            changes: HTTPKeyChangeAccessor(http: http), remoteFiles: remoteFiles, records: records, keys: keys,
            rekeying: DefaultRekeyEngine(crypto: crypto, files: Self.localFiles, makeSha256: makeSha256),
            uploadIds: uploadIds, accounts: accounts, crypto: crypto)
        let uploader = DefaultUploadEngine(remoteFiles: remoteFiles, localFiles: Self.localFiles)
        let sharer = DefaultThumbnailEngine(
            cache: thumbnails, photos: photos, remoteFiles: remoteFiles, makeSha256: makeSha256,
            vaults: vaults, documents: CoreGraphicsDocumentPictureAccessor())
        backup = DefaultBackupManager(
            accessTokens: accessTokens, checksums: checksums, remoteFiles: remoteFiles, localFiles: Self.localFiles,
            uploader: uploader, rule: rule,
            photos: photos, uploadIds: uploadIds, thumbnails: sharer, cache: cache, vaults: vaults,
            library: libraryEngine)
        photoBackup = DefaultPhotoBackupManager(
            accessTokens: accessTokens, checksums: checksums, remoteFiles: remoteFiles, localFiles: Self.localFiles,
            photos: photos, cache: cache,
            excluded: DiskChecksumCacheAccessor(
                file: URL.applicationSupportDirectory.appending(path: "backup/excluded")),
            refused: DiskChecksumCacheAccessor(
                file: URL.applicationSupportDirectory.appending(path: "backup/refused")),
            thumbnails: thumbnails, network: network, retries: retries,
            uploader: uploader,
            uploadIds: uploadIds, sharer: sharer, vaults: vaults, library: libraryEngine)
        restores = DefaultPhotoRestoreManager(
            accessTokens: accessTokens, checksums: checksums, remoteFiles: remoteFiles, localFiles: Self.localFiles,
            photos: photos, cache: cache, retries: retries, rule: rule, vaults: vaults)
        device = DefaultPhotoDeviceManager(
            accessTokens: accessTokens, checksums: checksums, remoteFiles: remoteFiles, localFiles: Self.localFiles,
            photos: photos, cache: cache, thumbnails: thumbnails, rule: rule, vaults: vaults, library: libraryEngine)
        app.willSignOut = { [weak self] in self?.backupModel?.stop() }
    }

    func makeUsageModel() -> UsageModel {
        UsageModel(manager: usage, onAccountChanged: accountChanged) { [app] in app.signInExpired() }
    }

    func makeSyncModel(_ kind: SyncKind) -> SyncModel {
        SyncModel(
            kind: kind, manager: syncs[kind]!, confirm: confirmSending, onAccountChanged: accountChanged
        ) { [app] in app.signInExpired() }
    }

    /// One for the app, so that everything that sends waits for the same check.
    func makeEncryptionModel() -> EncryptionModel {
        if let encryptionModel { return encryptionModel }
        let model = EncryptionModel(encryption: encryption, changes: keyChanges) { [app] in app.signInExpired() }
        encryptionModel = model
        return model
    }

    /// Asks the server again how the account stands, so that the screen says what is true now.
    private func accountChanged() {
        let model = makeEncryptionModel()
        Task { await model.load() }
    }

    private func confirmSending() async throws {
        try await makeEncryptionModel().confirm()
    }

    /// One for the app, so that a run iOS woke it for and the one on screen are the same run.
    func makeBackupModel() -> PhotoBackupModel {
        if let backupModel { return backupModel }
        let model = PhotoBackupModel(
            backup: photoBackup, photos: photos, settings: UserDefaultsBackupSettingsAccessor(),
            network: PathNetworkAccessor(), confirm: confirmSending, onAccountChanged: accountChanged
        ) { [app] in app.signInExpired() }
        backupModel = model
        return model
    }

    /// The next account starts with models of its own.
    func forgetAccountModels() {
        backupModel = nil
        encryptionModel = nil
    }

    /// Backs up what is new while the app is not in front.
    func backUpWhileAway() async {
        guard app.server != nil, !app.isSettingUp else { return }
        scheduleBackgroundBackup()
        let encryption = makeEncryptionModel()
        // Another device may have changed things since, so this is settled before anything is sent.
        await encryption.load()
        guard encryption.isReady, encryption.isChecked else { return }
        // The first reading of the whole list is long, and is left for when the app is in front.
        guard await library.hasWholeList() else { return }
        await makeBackupModel().runWhileAway()
    }

    /// Asks iOS to wake the app later. It picks the time, going by how the phone is used.
    func scheduleBackgroundBackup() {
        let refresh = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(refresh)
        // Longer runs, for a large number of new items.
        let processing = BGProcessingTaskRequest(identifier: Self.processingTask)
        processing.requiresNetworkConnectivity = true
        try? BGTaskScheduler.shared.submit(processing)
    }

    /// iOS has something to say about sends that went on without the app.
    func uploadsWokeTheApp() async {
        await uploads.eventsDelivered()
        await backUpWhileAway()
    }

    func makeLibraryModel() -> PhotoLibraryModel {
        PhotoLibraryModel(
            library: library, restores: restores, backup: photoBackup, device: device, photos: photos,
            folders: folders,
            onAccountChanged: accountChanged
        ) { [app] in app.signInExpired() }
    }

    func makeTransferModel() -> TransferModel {
        TransferModel(
            backup: backup, photos: photos, confirm: confirmSending, onAccountChanged: accountChanged
        ) { [app] in app.signInExpired() }
    }
}
