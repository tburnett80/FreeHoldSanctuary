import Foundation
import Observation
import SanctuaryCore

/// The user's files, one upload and one download at a time.
@MainActor
@Observable
public final class FilesModel {
    public enum Upload: Equatable {
        case none
        case preparing
        case sending(FileToUpload, fraction: Double)
        /// Can be tried again with the same file.
        case failed(FileToUpload)
    }

    public struct Download: Identifiable, Equatable {
        public let file: RemoteFile
        public let copy: URL
        public var id: UUID { file.id }
    }

    public private(set) var files: [RemoteFile] = []
    public private(set) var isLoading = false
    public private(set) var upload = Upload.none
    public private(set) var downloading: UUID?
    /// The last download, checked and ready to share or save. Set to nil when the user is done with it.
    public var download: Download? {
        didSet {
            if let old = oldValue, old != download {
                backup.discard(old.copy)
            }
        }
    }
    public var message: String?

    private let backup: any BackupManager
    private let onSignInExpired: @MainActor () -> Void

    public init(backup: any BackupManager, onSignInExpired: @escaping @MainActor () -> Void) {
        self.backup = backup
        self.onSignInExpired = onSignInExpired
    }

    public var canUpload: Bool { upload == .none }
    /// True while the phone should stay awake.
    public var isSending: Bool {
        switch upload {
        case .preparing, .sending: true
        case .none, .failed: false
        }
    }

    public func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            files = try await backup.files()
        } catch {
            show(error)
        }
    }

    /// - Parameter pick: Makes the local copy to upload. Returns nil when the user picked nothing usable.
    public func uploadPicked(_ pick: () async throws -> FileToUpload?) async {
        guard canUpload else { return }
        upload = .preparing
        do {
            guard let file = try await pick() else {
                upload = .none
                message = errorText(for: SanctuaryError.deviceStorage)
                return
            }
            await send(file)
        } catch {
            upload = .none
            show(error)
        }
    }

    public func retryUpload() async {
        guard case .failed(let file) = upload else { return }
        await send(file)
    }

    public func discardUpload() {
        guard case .failed(let file) = upload else { return }
        backup.discard(file.url)
        upload = .none
    }

    public func download(_ file: RemoteFile) async {
        guard downloading == nil else { return }
        downloading = file.id
        defer { downloading = nil }
        do {
            download = Download(file: file, copy: try await backup.download(file))
        } catch {
            show(error)
        }
    }

    private func send(_ file: FileToUpload) async {
        upload = .sending(file, fraction: 0)
        do {
            let stored = try await backup.upload(file) { [weak self] fraction in
                Task { @MainActor in self?.sent(fraction, of: file) }
            }
            upload = .none
            files.removeAll { $0.id == stored.id }
            files.insert(stored, at: 0)
        } catch {
            upload = .failed(file)
            show(error)
        }
    }

    private func sent(_ fraction: Double, of file: FileToUpload) {
        // Reports can arrive late or out of order.
        if case .sending(file, let shown) = upload, fraction > shown {
            upload = .sending(file, fraction: fraction)
        }
    }

    private func show(_ error: any Error) {
        if error as? SanctuaryError == .signInExpired {
            onSignInExpired()
        } else if let text = errorText(for: error) {
            message = text
        }
    }
}
