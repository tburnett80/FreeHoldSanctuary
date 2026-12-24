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
        backup = DefaultBackupManager(
            accessTokens: accessTokens,
            checksums: DefaultChecksumEngine(files: Self.localFiles, makeSha256: makeSha256),
            remoteFiles: HTTPRemoteFileAccessor(http: http),
            localFiles: Self.localFiles)
    }

    func makeFilesModel() -> FilesModel {
        FilesModel(backup: backup) { [app] in app.signInExpired() }
    }
}
