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

    init(configuration: AppConfiguration) {
        // Copies left from the last time are of no use: an upload or download starts again.
        Self.localFiles.removeAll()

        let http = HTTPClient()
        let accounts = KeychainAccountAccessor(service: "FreeHoldSanctuary")
        accounts.forgetPreviousInstall()
        let providers = OpenIDProviderAccessor(http: http)
        let addresses = DefaultServerAddressEngine(allowsLocalHTTP: configuration.allowsLocalHTTP)
        let makeSha256: MakeSha256 = { CryptoKitSha256() }
        let accessTokens = DefaultAccessTokenEngine(
            accounts: accounts, providers: providers, addresses: addresses, now: { Date() })

        app = AppModel(
            accounts: DefaultAccountManager(
                accounts: accounts,
                servers: HTTPServerConnectionAccessor(http: http),
                providers: providers,
                page: WebSignInPageAccessor(),
                addresses: addresses,
                authorization: DefaultAuthorizationEngine(makeSha256: makeSha256),
                accessTokens: accessTokens))
        let checksums = DefaultChecksumEngine(files: Self.localFiles, makeSha256: makeSha256)
        let remoteFiles = HTTPRemoteFileAccessor(http: http)
        let cache = DiskChecksumCacheAccessor(
            file: URL.applicationSupportDirectory.appending(path: "backup/checksums"))
        let thumbnails = DiskThumbnailCacheAccessor(
            folder: URL.applicationSupportDirectory.appending(path: "backup/thumbnails"))
        let retries = DefaultRetryEngine()
        let network = PathNetworkAccessor()
        let uploadIds = DiskUploadIdAccessor(file: URL.applicationSupportDirectory.appending(path: "backup/uploads"))
        let rule = DefaultNetworkRuleEngine(settings: UserDefaultsBackupSettingsAccessor(), network: network)
        let uploader = DefaultUploadEngine(remoteFiles: remoteFiles, localFiles: Self.localFiles)
        let sharer = DefaultThumbnailEngine(
            cache: thumbnails, photos: photos, remoteFiles: remoteFiles, makeSha256: makeSha256)
        backup = DefaultBackupManager(
            accessTokens: accessTokens, checksums: checksums, remoteFiles: remoteFiles, localFiles: Self.localFiles,
            uploader: uploader, rule: rule,
            photos: photos, uploadIds: uploadIds, thumbnails: sharer, cache: cache)
        photoBackup = DefaultPhotoBackupManager(
            accessTokens: accessTokens, checksums: checksums, remoteFiles: remoteFiles, localFiles: Self.localFiles,
            photos: photos, cache: cache,
            excluded: DiskChecksumCacheAccessor(
                file: URL.applicationSupportDirectory.appending(path: "backup/excluded")),
            refused: DiskChecksumCacheAccessor(
                file: URL.applicationSupportDirectory.appending(path: "backup/refused")),
            thumbnails: thumbnails, network: network, retries: retries,
            uploader: uploader,
            uploadIds: uploadIds, sharer: sharer)
        restores = DefaultPhotoRestoreManager(
            accessTokens: accessTokens, checksums: checksums, remoteFiles: remoteFiles, localFiles: Self.localFiles,
            photos: photos, cache: cache, retries: retries, rule: rule)
        device = DefaultPhotoDeviceManager(
            accessTokens: accessTokens, checksums: checksums, remoteFiles: remoteFiles, localFiles: Self.localFiles,
            photos: photos, cache: cache, thumbnails: thumbnails, rule: rule)
    }

    func makeBackupModel() -> PhotoBackupModel {
        PhotoBackupModel(backup: photoBackup, photos: photos, settings: UserDefaultsBackupSettingsAccessor()) {
            [app] in app.signInExpired()
        }
    }

    func makeLibraryModel() -> PhotoLibraryModel {
        PhotoLibraryModel(
            files: backup, restores: restores, backup: photoBackup, device: device, photos: photos
        ) { [app] in app.signInExpired() }
    }

    func makeTransferModel() -> TransferModel {
        TransferModel(backup: backup, photos: photos) { [app] in app.signInExpired() }
    }
}
