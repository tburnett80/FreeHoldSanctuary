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
    /// The server does not accept the name of the chosen folder.
    case invalidFolder
    /// Something on the server is in the way of the chosen folder.
    case folderUnavailable
    /// The content changed on the way to the server, or while it was being read.
    case uploadDamaged
    /// An earlier try to send this file is still being received.
    case uploadInProgress
    /// The server has another part of the file than the one assumed. `offset` is how much it has.
    case uploadOffsetMismatch(offset: Int64)
    /// The downloaded content is not what was uploaded.
    case downloadDamaged
    case fileNotFound
    /// "Wi-Fi only" is on, and the connection there is now may cost money.
    case wifiRequired
    case serverFailed(status: Int)
    /// A file on this device could not be read or written.
    case deviceStorage
    /// The app may not see or change the photo library.
    case photoAccessDenied
    /// A photo or video could not be read from or added to the library, for example when iCloud cannot be reached.
    case photoUnavailable
    /// The account could not be read from or saved to secure storage.
    case secureStorage
}
