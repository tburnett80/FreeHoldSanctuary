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
    case folderNameTaken
    case folderIntoItself
    /// The file's details cannot be read with the key on this device, so they cannot be changed.
    case fileUnreadable
    /// The content changed on the way to the server, or while it was being read.
    case uploadDamaged
    /// An earlier try to send this file is still being received.
    case uploadInProgress
    /// The server has another part of the file than the one assumed. `offset` is how much it has.
    case uploadOffsetMismatch(offset: Int64)
    /// The downloaded content is not what was uploaded.
    case downloadDamaged
    case fileNotFound
    /// The list of files kept on the device no longer fits the server's, so it is read again.
    case listReset
    /// The server is from before something the app needs.
    case serverOutOfDate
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
    /// Whether to encrypt has not been settled, or the private key is not here.
    case encryptionNotSetUp
    /// Encrypted for this account, but not by someone holding its private key.
    case notFromThisKey
    /// The text is not an `age` private key.
    case invalidKey
    /// The private key is not the one of this account.
    case wrongKey
    /// The backup of the key is locked to a password.
    case passwordNeeded
    /// The password does not open the backup, or the backup is damaged.
    case wrongPassword
    /// The account has files or a key already, so encryption cannot be turned on.
    case encryptionNotPossible
    /// This device encrypts, and the server says the account has no key.
    case encryptionKeyMissingOnServer
    /// The content could not be decrypted: it is damaged, or made for another key.
    case decryptionFailed
    /// The app may not see all of the contacts or calendar.
    case recordsAccessDenied
    /// A contact or calendar entry could not be read or saved on this device.
    case recordUnavailable
    case recordTooLarge
    case syncNotSupported
    /// Another device turned encryption on, so nothing may be sent in the clear.
    case encryptionRequired
    /// An admin has not yet let this account use the server.
    case accountPending
    case accountDeclined
    case accountRemoved
    /// Files were stored while encryption was being turned on, and have no tag yet.
    case contentTagsMissing
    /// The server is still encrypting the account or moving it to another key.
    case keyChangeUnderWay
    /// The change to the key has finished or been cancelled since this device last looked.
    case keyChangeMovedOn
}
