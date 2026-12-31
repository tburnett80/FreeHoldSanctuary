import Foundation
import Observation
import SanctuaryCore

/// Decides which screen is shown: signing in, or the user's files.
@MainActor
@Observable
public final class AppModel {
    /// The server the user is signed in to.
    public private(set) var server: URL?
    public private(set) var isWorking = false
    public private(set) var message: String?
    public var serverAddress = ""
    /// Whether the first-run setup is being gone through.
    public private(set) var isSettingUp = false
    /// Set when a sign-in ran out: signing in again is not setup.
    public private(set) var isSigningInAgain = false

    private let accounts: any AccountManager
    /// Called while the account is still there, to end what is being done for it.
    public var willSignOut: @MainActor () -> Void = {}

    public init(accounts: any AccountManager) {
        self.accounts = accounts
        do {
            server = try accounts.currentServer()
            isSettingUp = accounts.isSettingUp()
        } catch {
            message = errorText(for: error)
        }
    }

    /// Who is signed in, when known. Only for showing.
    public func userName() -> String? {
        (try? accounts.currentUser()) ?? nil
    }

    public var canSignIn: Bool {
        !isWorking && !serverAddress.trimmingCharacters(in: .whitespaces).isEmpty
    }

    public func signIn() async {
        guard canSignIn else { return }
        isWorking = true
        message = nil
        defer { isWorking = false }
        do {
            let signedIn = try await accounts.signIn(to: serverAddress)
            isSettingUp = accounts.isSettingUp()
            isSigningInAgain = false
            server = signedIn
        } catch {
            message = errorText(for: error)
        }
    }

    public func signOut() async {
        guard let old = server else { return }
        willSignOut()
        do {
            try await accounts.signOut()
            isSettingUp = false
            isSigningInAgain = false
            show(signInTo: old, because: nil)
        } catch {
            message = errorText(for: error)
        }
    }

    public func finishSetup() {
        accounts.finishSetup()
        isSettingUp = false
    }

    /// Goes back to signing in, with the address already filled in.
    public func signInExpired() {
        guard let old = server else { return }
        isSigningInAgain = true
        show(signInTo: old, because: errorText(for: SanctuaryError.signInExpired))
    }

    private func show(signInTo old: URL, because reason: String?) {
        serverAddress = old.absoluteString
        server = nil
        message = reason
    }
}
