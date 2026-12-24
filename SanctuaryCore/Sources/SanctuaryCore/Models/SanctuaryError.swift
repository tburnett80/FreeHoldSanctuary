/// Everything that can go wrong, in terms the app can act on. Accessors translate system errors into these.
public enum SanctuaryError: Error, Equatable, Sendable {
    case invalidServerAddress
    /// The address uses plain HTTP and this build does not allow that.
    case httpsRequired
    case unreachable
    case notAFreeHoldServer
    /// The server's sign-in provider gave no usable answer.
    case signInProviderInvalid
    case signInCancelled
    case signInFailed
    /// The user has to sign in again.
    case signInExpired
    case fileTooLarge(limitBytes: Int64?)
    case userLimitReached(limitBytes: Int64?)
    case serverStorageFull
    /// The content changed on the way to the server, or while it was being read.
    case uploadDamaged
    /// The downloaded content is not what was uploaded.
    case downloadDamaged
    case fileNotFound
    case serverFailed(status: Int)
    /// A file on this device could not be read or written.
    case deviceStorage
    /// The account could not be read from or saved to secure storage.
    case secureStorage
}
