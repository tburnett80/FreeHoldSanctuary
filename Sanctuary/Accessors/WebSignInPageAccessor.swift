import AuthenticationServices
import SanctuaryCore
import UIKit
import os

/// Shows the sign-in page in the system's own browser sheet, so the app never sees the password.
@MainActor
final class WebSignInPageAccessor: NSObject, SignInPageAccessor {
    /// Kept while the sheet is open. The system closes it otherwise.
    private var session: ASWebAuthenticationSession?

    func signIn(at page: URL, callbackScheme: String) async throws -> URL {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let answer = OneAnswer(continuation)
            let session = ASWebAuthenticationSession(url: page, callback: .customScheme(callbackScheme)) {
                @Sendable callback, error in
                if let callback {
                    answer.give(.success(callback))
                } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    answer.give(.failure(SanctuaryError.signInCancelled))
                } else {
                    answer.give(.failure(SanctuaryError.signInFailed))
                }
            }
            session.presentationContextProvider = self
            // Leaves no sign-in behind in the browser, so signing out really signs out.
            session.prefersEphemeralWebBrowserSession = true
            self.session = session
            if !session.start() {
                answer.give(.failure(SanctuaryError.signInFailed))
            }
        }
    }
}

extension WebSignInPageAccessor: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            preconditionFailure("Signing in starts from a button, so there is always a window.")
        }
        return scene.keyWindow ?? ASPresentationAnchor(windowScene: scene)
    }
}

/// A session that cannot start may still report an error, and a continuation must be resumed exactly once.
private final class OneAnswer: Sendable {
    private let continuation: OSAllocatedUnfairLock<CheckedContinuation<URL, any Error>?>

    init(_ continuation: CheckedContinuation<URL, any Error>) {
        self.continuation = OSAllocatedUnfairLock(initialState: continuation)
    }

    func give(_ result: Result<URL, any Error>) {
        let waiting = continuation.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }
        waiting?.resume(with: result)
    }
}
