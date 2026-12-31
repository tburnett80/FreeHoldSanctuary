import Foundation
import Testing

@testable import SanctuaryCore
@testable import SanctuaryScreenModels

private final class FakeEncryption: EncryptionManager, @unchecked Sendable {
    var answer: Result<EncryptionStatus, SanctuaryError> = .success(.undecided)
    var used: [String] = []
    var before: EncryptionStatus?
    var asked = 0
    var kept: String?
    func keptKey() throws -> String? { kept }
    static let key = NewKey(identity: "AGE-SECRET-KEY-1NEW", publicKey: "age1new")

    func status() async throws -> EncryptionStatus {
        asked += 1
        await Task.yield()
        return try answer.get()
    }
    func remembered() -> EncryptionStatus? { before }
    func turnOff() async throws { _ = try answer.get() }
    func newKey() throws -> NewKey { Self.key }
    func importKey(_ identity: String) async throws -> EncryptionStatus {
        used.append("import \(identity)")
        _ = try answer.get()
        return .on(publicKey: "age1new")
    }
    func privateKey() throws -> String? { "AGE-SECRET-KEY-1NEW" }
    func backup(of identity: String, password: String) async throws -> String { "backup \(identity) \(password)" }
    /// A backup here is its text, and "locked <password> <key>" for one with a password.
    func key(inBackup backup: Data, password: String) async throws -> String {
        let words = String(decoding: backup, as: UTF8.self).split(separator: " ").map(String.init)
        guard words.first == "locked" else { return words.joined(separator: " ") }
        guard words[1] == password else { throw SanctuaryError.wrongPassword }
        return words[2]
    }
    func removeKey() throws { used.append("remove") }
}

private final class FakeChanges: KeyChangeManager, @unchecked Sendable {
    let encryption: FakeEncryption
    /// What `advance` answers, in turn. The last one stays.
    var steps: [Result<KeyChange?, SanctuaryError>] = [.success(nil)]
    var advanced = 0

    init(_ encryption: FakeEncryption) { self.encryption = encryption }

    func encrypt(with identity: String) async throws {
        encryption.used.append("on \(identity)")
        _ = try encryption.answer.get()
        encryption.answer = .success(.on(publicKey: "age1new"))
    }
    func advance() async throws -> KeyChange? {
        advanced += 1
        if let work = meanwhile {
            meanwhile = nil
            await work()
        }
        return try (steps.count > 1 ? steps.removeFirst() : steps[0]).get()
    }
    /// What `progress` answers, and what happens while `advance` is at work.
    var standing: KeyChangeProgress?
    var meanwhile: (() async -> Void)?
    func progress() async throws -> KeyChangeProgress? { standing }
    func consentToSigning() async throws { encryption.used.append("consent") }
    func replaceKey(with identity: String) async throws { encryption.used.append("replace \(identity)") }
    func cancelReplacement() async throws { encryption.used.append("cancel") }
    func erase(_ item: KeyChangeProgress.FailedItem) async throws { encryption.used.append("erase") }
}

private func change(_ state: KeyChangeProgress.State, consent: Bool = false) -> Result<KeyChange?, SanctuaryError> {
    .success(KeyChange(progress: KeyChangeProgress(state: state), needsSigningConsent: consent))
}

@MainActor
@Suite struct EncryptionModelTests {
    private let encryption = FakeEncryption()
    private let expired = Flag()

    @MainActor final class Flag { var isSet = false }

    private let changes: FakeChanges

    init() { changes = FakeChanges(encryption) }

    private var model: EncryptionModel {
        EncryptionModel(encryption: encryption, changes: changes, pause: .zero) { [expired] in expired.isSet = true }
    }

    @Test func setUpBefore_IsReadyAtOnce_ButNothingMayBeSent() async {
        encryption.before = .on(publicKey: "age1old")
        encryption.answer = .failure(.unreachable)
        let model = model
        #expect(model.isReady && !model.isChecked)

        await model.load()

        #expect(model.isReady && !model.isChecked && model.message == nil)
        await #expect(throws: SanctuaryError.unreachable) { try await model.confirm() }

        encryption.answer = .success(.on(publicKey: "age1old"))
        await #expect(throws: Never.self) { try await model.confirm() }
        #expect(model.isChecked)
    }

    @Test func confirm_AskedTogether_AsksTheServerOnce() async throws {
        encryption.before = .off
        encryption.answer = .success(.off)
        let model = model

        async let first: Void = model.confirm()
        async let second: Void = model.confirm()
        _ = try await (first, second)

        #expect(encryption.asked == 1)
    }

    @Test func confirm_KeyNeededSince_Refuses() async {
        encryption.before = .off
        encryption.answer = .success(.needsKey)
        let model = model

        await #expect(throws: SanctuaryError.encryptionNotSetUp) { try await model.confirm() }

        #expect(!model.isReady)
    }

    @Test func load_NoLongerLetIn_ShowsTheScreenThatSaysSo() async {
        encryption.before = .off
        encryption.answer = .failure(.accountRemoved)
        let model = model

        await model.load()

        #expect(!model.isReady && model.hold == .removed && model.message != nil)
    }

    @Test func swapCancelledWhileMoving_ShowsNoErrorAndCarriesOn() async {
        encryption.answer = .success(.on(publicKey: "age1old"))
        changes.standing = KeyChangeProgress(state: .replacing)
        changes.steps = [.failure(.keyChangeMovedOn), change(.on)]
        let model = model
        await model.load()
        var seen: KeyChangeProgress.State?
        changes.meanwhile = {
            // Shown before the moving is done, so it can be cancelled.
            seen = model.change?.progress.state
            Task { @MainActor in await model.cancelReplacement() }
            try? await Task.sleep(for: .milliseconds(100))
        }

        await model.follow()

        #expect(seen == .replacing && encryption.used.contains("cancel"))
        #expect(model.changeMessage == nil && model.change?.progress.state == .on)
    }

    @Test func newAccount_NewKey_IsOnlyUsedOnceSaved() async {
        let model = model
        await model.load()
        #expect(!model.isReady && model.backup == nil)

        await model.makeKey()
        #expect(model.newKey == FakeEncryption.key && encryption.used.isEmpty)
        model.discardNewKey()
        #expect(model.newKey == nil)
        await model.useNewKey()
        #expect(encryption.used.isEmpty)

        await model.makeKey()
        await model.useNewKey()
        #expect(encryption.used == ["on AGE-SECRET-KEY-1NEW"])
        #expect(model.isReady && model.isEncrypted && model.newKey == nil)
    }

    @Test func backup_IsOnlyCheckedByTheSameKeyAndItsPassword() async {
        let model = model
        await model.load()
        await model.makeKey()
        model.password = "secret"
        await model.makeBackup()
        #expect(model.passwordsDiffer && model.backup == nil)
        model.passwordAgain = "secret"
        await model.makeBackup()
        #expect(model.backup == "backup AGE-SECRET-KEY-1NEW secret")

        model.typedKey = "AGE-SECRET-KEY-1OTHER"
        await model.checkBackup()
        #expect(!model.isBackupChecked && model.message == errorText(for: SanctuaryError.wrongKey))

        model.open(backupFile: Data("locked secret AGE-SECRET-KEY-1NEW".utf8))
        model.typedPassword = "guess"
        await model.checkBackup()
        #expect(!model.isBackupChecked && model.message == errorText(for: SanctuaryError.wrongPassword))
        model.typedPassword = "secret"
        await model.checkBackup()
        #expect(model.isBackupChecked && model.openedBackup == nil && model.typedPassword.isEmpty)

        // Another password makes another backup, which has not been checked.
        model.password = "changed"
        #expect(model.backup == nil && !model.isBackupChecked)
    }

    @Test func keptKey_IsOfferedAndUsedOnlyWhenChosen() async {
        encryption.kept = "AGE-SECRET-KEY-1KEPT"
        let model = model

        await model.load()
        #expect(model.status == .undecided && model.hasKeptKey && encryption.used.isEmpty)

        await model.useKeptKey()
        #expect(encryption.used == ["on AGE-SECRET-KEY-1KEPT"] && model.status == .on(publicKey: "age1new"))
    }

    @Test func keptKey_NoneOnThisDevice_IsNotOffered() async {
        let model = model

        await model.load()
        await model.useKeptKey()

        #expect(!model.hasKeptKey && encryption.used.isEmpty)
    }

    @Test func change_IsFinishedOnlyWithNothingLeftToDecide() throws {
        #expect(EncryptionModel.isFinished(KeyChange(progress: KeyChangeProgress(state: .on))))
        #expect(!EncryptionModel.isFinished(KeyChange(progress: KeyChangeProgress(state: .signing))))
        let item = KeyChangeProgress.FailedItem(type: .file, id: UUID(), reason: "missing")
        #expect(!EncryptionModel.isFinished(KeyChange(progress: KeyChangeProgress(state: .on), unverified: [item])))
    }

    @Test func removeKey_AsksForItAgain() async {
        encryption.answer = .success(.on(publicKey: "age1new"))
        let model = model
        await model.load()
        await model.removeKey()
        #expect(model.status == .needsKey && !model.isReady && encryption.used == ["remove"])
    }

    @Test func typedKey_TurnsOnANewAccountAndImportsOnAnEncryptedOne() async {
        let first = model
        await first.load()
        await first.useTypedKey()
        first.typedKey = "mine"
        await first.useTypedKey()

        encryption.answer = .success(.needsKey)
        let second = model
        await second.load()
        encryption.answer = .success(.needsKey)
        second.typedKey = "theirs"
        await second.useTypedKey()

        #expect(encryption.used == ["on mine", "import theirs"])
        #expect(second.isReady && second.typedKey.isEmpty)
    }

    @Test func follow_GoesOnUntilTheChangeIsDone() async {
        encryption.answer = .success(.on(publicKey: "age1new"))
        changes.steps = [change(.converting), change(.signing), change(.on)]
        let model = model
        await model.load()
        await model.follow()
        #expect(changes.advanced == 3 && model.change?.progress.state == .on)
    }

    @Test func follow_AsksBeforeSigningWhatItDidNotStart() async {
        encryption.answer = .success(.on(publicKey: "age1new"))
        changes.steps = [change(.signing, consent: true), change(.on)]
        let model = model
        await model.load()
        await model.follow()
        #expect(changes.advanced == 1 && model.change?.needsSigningConsent == true && encryption.used.isEmpty)

        await model.consentToSigning()
        #expect(encryption.used == ["consent"] && model.change?.progress.state == .on)
    }

    @Test func follow_Fails_SaysWhyOrSignsOut() async {
        encryption.answer = .success(.on(publicKey: "age1new"))
        changes.steps = [.failure(.unreachable), .failure(.signInExpired)]
        let model = model
        await model.load()
        await model.follow()
        #expect(model.changeMessage == errorText(for: SanctuaryError.unreachable))
        await model.follow()
        #expect(expired.isSet)
    }

    @Test func newKey_OnAnEncryptedAccount_ReplacesTheOld_AndTheSwapCanBeCancelled() async {
        encryption.answer = .success(.on(publicKey: "age1new"))
        let model = model
        await model.load()
        await model.makeKey()
        await model.useNewKey()
        await model.cancelReplacement()
        await model.erase(.init(type: .file, id: UUID(), reason: "corrupt"))
        #expect(encryption.used == ["replace AGE-SECRET-KEY-1NEW", "cancel", "erase"])
    }

    @Test func turnOff_IsReadyWithoutEncryption() async {
        let model = model
        await model.load()
        await model.turnOff()
        #expect(model.isReady && !model.isEncrypted)
    }

    @Test(arguments: [
        (SanctuaryError.accountPending, EncryptionModel.Hold.waitingForApproval), (.accountDeclined, .declined),
        (.accountRemoved, .removed), (.unreachable, .unreachable), (.serverOutOfDate, .serverOutOfDate),
        (.encryptionKeyMissingOnServer, .keyMissingOnServer),
        (.serverFailed(status: 500), .problem("The server has a problem (500).")),
    ])
    func load_Fails_SaysWhy(error: SanctuaryError, hold: EncryptionModel.Hold) async {
        encryption.answer = .failure(error)
        let model = model
        await model.load()
        #expect(model.hold == hold && !model.isReady)

        encryption.answer = .success(.off)
        await model.load()
        #expect(model.hold == nil && model.message == nil && model.isReady)
    }

    @Test func load_SetUpBeforeAndKeyLostByServer_HoldsTheApp() async {
        encryption.before = .on(publicKey: "age1old")
        encryption.answer = .failure(.encryptionKeyMissingOnServer)
        let model = model

        await model.load()

        #expect(!model.isReady && model.hold == .keyMissingOnServer)
    }

    @Test func load_SetUpBeforeAndAPassingProblem_KeepsTheAppInUse() async {
        encryption.before = .off
        encryption.answer = .failure(.serverFailed(status: 503))
        let model = model

        await model.load()

        #expect(model.isReady && model.hold == nil)
    }

    @Test func waitUntilLetIn_ApprovedLater_CarriesOnByItself() async {
        encryption.answer = .failure(.accountPending)
        let model = EncryptionModel(
            encryption: encryption, changes: changes, pause: .zero, recheck: .milliseconds(5), onSignInExpired: {})
        let waiting = Task { await model.waitUntilLetIn() }
        while encryption.asked < 3 { await Task.yield() }
        #expect(model.hold == .waitingForApproval)

        encryption.answer = .success(.off)
        await waiting.value

        #expect(model.isReady && model.hold == nil && model.message == nil)
    }

    @Test(arguments: [
        KeyChangeProgress.State.converting, .signing, .replacing, .cancelling, .on, .off,
    ])
    func title_EveryState_HasOne(state: KeyChangeProgress.State) {
        #expect(!EncryptionModel.title(of: state).isEmpty)
    }

    @Test func load_SignInExpired_SignsOut() async {
        encryption.answer = .failure(.signInExpired)
        await model.load()
        #expect(expired.isSet)
    }
}
