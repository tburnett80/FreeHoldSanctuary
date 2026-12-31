import Foundation
import Observation
import SanctuaryCore

/// Settles encryption before anything is sent, and shows the key for backing up.
@MainActor
@Observable
public final class EncryptionModel {
    /// Nil until it is known.
    public private(set) var status: EncryptionStatus?
    /// A key that was made and is not in use until the user says they have saved it.
    public private(set) var newKey: NewKey?
    public private(set) var isWorking = false
    public private(set) var message: String?
    /// What the user pastes: a key, or a backup of one.
    public var typedKey = "" {
        didSet {
            if typedKey != oldValue, !typedKey.isEmpty { openedBackup = nil }
        }
    }
    /// A backup file the user opened, used rather than what is typed.
    public private(set) var openedBackup: Data?
    /// The password of the backup being read.
    public var typedPassword = ""

    /// The password to lock a new backup to, twice. Empty for none.
    public var password = "" {
        didSet { if password != oldValue { dropBackup() } }
    }
    public var passwordAgain = "" {
        didSet { if passwordAgain != oldValue { dropBackup() } }
    }
    /// The backup that was made, for saving.
    public private(set) var backup: String?
    /// The user gave the saved backup back, and it holds the key.
    public private(set) var isBackupChecked = false

    /// How a change to the account's encryption stands. Nil until the server has said.
    public private(set) var change: KeyChange?
    public private(set) var changeMessage: String?
    private var following: Task<Void, Never>?
    /// Counts the swaps the user cancelled, to tell apart what failed because of it.
    private var cancellations = 0

    /// What keeps the app from being used, while it is not known how encryption stands.
    public enum Hold: Equatable, Sendable {
        case waitingForApproval, declined, removed, unreachable, serverOutOfDate, keyMissingOnServer
        /// Anything else, in words.
        case problem(String)
    }

    /// Whether an undecided account can take up a key this user had before.
    public private(set) var hasKeptKey = false
    /// Why the app cannot be used, going by the last answer. Nil while nothing has answered yet.
    public private(set) var hold: Hold?

    /// Whether the server has confirmed how the account stands. Nothing is sent until it has.
    public private(set) var isChecked = false
    /// Why the last check did not get through.
    private var failure: SanctuaryError?
    private var checking: Task<Void, Never>?

    private let encryption: any EncryptionManager
    private let changes: any KeyChangeManager
    private let pause: Duration
    private let recheck: Duration
    private let onSignInExpired: @MainActor () -> Void

    public init(
        encryption: any EncryptionManager, changes: any KeyChangeManager, pause: Duration = .seconds(3),
        recheck: Duration = .seconds(10), onSignInExpired: @escaping @MainActor () -> Void
    ) {
        self.encryption = encryption
        self.changes = changes
        self.pause = pause
        self.recheck = recheck
        self.onSignInExpired = onSignInExpired
        // Someone who is set up gets the app at once. The server is asked meanwhile.
        switch encryption.remembered() {
        case .off: status = .off
        case .on(let publicKey): status = .on(publicKey: publicKey)
        case .undecided, .needsKey, nil: break
        }
    }

    /// Whether the rest of the app can be used.
    public var isReady: Bool {
        switch status {
        case .off, .on: true
        case .undecided, .needsKey, nil: false
        }
    }

    public var isEncrypted: Bool {
        if case .on = status { true } else { false }
    }

    public var canUseTypedKey: Bool {
        !isWorking && given != nil
    }

    /// Whether what was typed or opened needs a password.
    public var needsPassword: Bool {
        given.map(KeyBackup.isProtected) ?? false
    }

    public var passwordsDiffer: Bool { password != passwordAgain }

    private var given: Data? {
        if let openedBackup { return openedBackup }
        let text = typedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : Data(text.utf8)
    }

    public func open(backupFile: Data) {
        typedKey = ""
        openedBackup = backupFile
        message = nil
    }

    /// Starts the backup steps afresh.
    public func startBackup() {
        password = ""
        passwordAgain = ""
        clearGiven()
        dropBackup()
        message = nil
    }

    /// The key to back up: the new one, or the account's.
    private var keyToBackUp: String? {
        newKey?.identity ?? (isEncrypted ? (try? encryption.privateKey()) ?? nil : nil)
    }

    public func makeBackup() async {
        guard !passwordsDiffer, let identity = keyToBackUp else { return }
        await work {
            let password = self.password
            let backup = try await self.encryption.backup(of: identity, password: password)
            // Not when the password was changed meanwhile.
            if password == self.password { self.backup = backup }
        }
    }

    /// Reads the saved backup back, to see that it holds the key and that the password is known.
    public func checkBackup() async {
        guard let given, let identity = keyToBackUp else { return }
        await work {
            let found = try await self.encryption.key(inBackup: given, password: self.typedPassword)
            guard found == identity else { throw SanctuaryError.wrongKey }
            self.isBackupChecked = true
            self.clearGiven()
        }
    }

    private func dropBackup() {
        backup = nil
        isBackupChecked = false
    }

    private func clearGiven() {
        typedKey = ""
        typedPassword = ""
        openedBackup = nil
    }

    /// Asks the server how the account stands. Those who ask while it is being asked share the answer.
    public func load() async {
        if let checking { return await checking.value }
        let task = Task {
            await check()
            checking = nil
        }
        checking = task
        await task.value
    }

    /// Returns once the server has confirmed that sending is right, asking it when it has not yet.
    public func confirm() async throws {
        if !isChecked || checking != nil { await load() }
        guard isChecked else { throw failure ?? SanctuaryError.unreachable }
        guard isReady else { throw SanctuaryError.encryptionNotSetUp }
    }

    private func check() async {
        guard !isWorking else { return }
        isChecked = false
        failure = nil
        let wasReady = isReady
        await work {
            do {
                self.status = try await self.encryption.status()
                let kept = self.status == .undecided ? try self.encryption.keptKey() : nil
                self.hasKeptKey = kept != nil
                self.isChecked = true
                self.hold = nil
            } catch {
                self.failure = error as? SanctuaryError
                // Out of reach is nothing to report to someone who is set up.
                if wasReady, self.failure == .unreachable { return }
                if self.failure == .signInExpired { throw error }
                // An account that is no longer let in, or whose key the server has lost, gets the screen that says so.
                if isAboutTheAccount(error) { self.status = nil }
                // Said on that screen. With the app in use, a passing problem is not said at all.
                if self.status == nil { self.hold = Self.hold(for: error) }
                throw error
            }
        }
    }

    private static func hold(for error: any Error) -> Hold {
        switch error as? SanctuaryError {
        case .accountPending: .waitingForApproval
        case .accountDeclined: .declined
        case .accountRemoved: .removed
        case .unreachable: .unreachable
        case .serverOutOfDate: .serverOutOfDate
        case .encryptionKeyMissingOnServer: .keyMissingOnServer
        default: .problem(passingText(for: error) ?? "Something went wrong.")
        }
    }

    /// Asks again and again while something keeps the app from being used, so that it carries on by itself once that
    /// is put right. Returns when it is, or when the screen that asked for it stops.
    public func waitUntilLetIn() async {
        await load()
        while status == nil, !Task.isCancelled {
            do { try await Task.sleep(for: recheck) } catch { return }
            await load()
        }
    }

    public func turnOff() async {
        await work {
            try await self.encryption.turnOff()
            self.newKey = nil
            self.status = .off
        }
    }

    public func makeKey() async {
        startBackup()
        await work { self.newKey = try self.encryption.newKey() }
    }

    public func discardNewKey() {
        newKey = nil
        startBackup()
    }

    /// The backup was checked, or the user chose to go on without checking. On an account that is encrypted
    /// already, the new key takes the place of the old one.
    public func useNewKey() async {
        guard let newKey else { return }
        await work {
            if self.isEncrypted {
                try await self.changes.replaceKey(with: newKey.identity)
            } else {
                try await self.changes.encrypt(with: newKey.identity)
            }
            self.status = try await self.encryption.status()
            self.newKey = nil
        }
        await follow()
    }

    /// What a change to encryption is called on screen.
    public static func title(of state: KeyChangeProgress.State) -> String {
        switch state {
        case .converting, .signing: "Encrypting your backup"
        case .replacing: "Replacing your key"
        case .cancelling: "Going back to your old key"
        case .on, .off: "Items that need your attention"
        }
    }

    /// Whether a change is over and has left nothing to decide on.
    public static func isFinished(_ change: KeyChange) -> Bool {
        !change.progress.isUnderWay && change.progress.failed.isEmpty && change.unverified.isEmpty
            && change.others == nil
    }

    /// Does this device's part of an encryption change for as long as one is under way. It carries on when the
    /// screen that asked for it goes away.
    public func follow() async {
        if let following { return await following.value }
        guard isEncrypted, isChecked else { return }
        let task = Task {
            await run()
            following = nil
        }
        following = task
        await task.value
    }

    private func run() async {
        while true {
            let cancelled = cancellations
            do {
                // The work below can take long, so what it is working on is shown first, with what can be done.
                if let now = try await changes.progress(), now.isUnderWay, change?.progress.state != now.state {
                    change = KeyChange(progress: now)
                }
                change = try await changes.advance()
                changeMessage = nil
            } catch SanctuaryError.signInExpired {
                return onSignInExpired()
            } catch {
                // The server turns down the rest of a swap that was cancelled meanwhile.
                if cancelled != cancellations { continue }
                if isAboutTheAccount(error) { return await load() }
                changeMessage = errorText(for: error)
                return
            }
            guard let change, change.progress.isUnderWay, !change.needsSigningConsent else { return }
            // Nothing moves while the server is full or items are left that only the user can decide on.
            if change.progress.error != nil || !change.unverified.isEmpty { return }
            do { try await Task.sleep(for: pause) } catch { return }
        }
    }

    /// The user says they turned encryption on themselves, so what the server made may be signed.
    public func consentToSigning() async {
        await work { try await self.changes.consentToSigning() }
        await follow()
    }

    public func cancelReplacement() async {
        await work {
            try await self.changes.cancelReplacement()
            self.cancellations += 1
            self.status = try await self.encryption.status()
        }
        await follow()
    }

    public func erase(_ item: KeyChangeProgress.FailedItem) async {
        await work { try await self.changes.erase(item) }
        await follow()
    }

    /// The user chose the key still on this device, for an account the server has no key for.
    public func useKeptKey() async {
        guard status == .undecided else { return }
        await work {
            guard let identity = try self.encryption.keptKey() else { return }
            try await self.changes.encrypt(with: identity)
            self.status = try await self.encryption.status()
        }
    }

    /// A new account that brings its own key, or a new device for an encrypted one.
    public func useTypedKey() async {
        guard canUseTypedKey else { return }
        await work {
            guard let given = self.given else { return }
            let identity = try await self.encryption.key(inBackup: given, password: self.typedPassword)
            if self.status == .needsKey {
                self.status = try await self.encryption.importKey(identity)
            } else {
                try await self.changes.encrypt(with: identity)
                self.status = try await self.encryption.status()
            }
            self.clearGiven()
        }
    }

    public func removeKey() async {
        await work {
            try self.encryption.removeKey()
            self.startBackup()
            self.status = .needsKey
        }
    }

    private func work(_ action: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        message = nil
        defer { isWorking = false }
        do {
            try await action()
        } catch SanctuaryError.signInExpired {
            onSignInExpired()
        } catch {
            message = errorText(for: error)
        }
    }
}
