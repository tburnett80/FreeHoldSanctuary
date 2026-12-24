import Foundation

/// Shows the provider's sign-in page to the user.
public protocol SignInPageAccessor: Sendable {
    /// Returns the address the provider sends the user back to.
    func signIn(at page: URL, callbackScheme: String) async throws -> URL
}
