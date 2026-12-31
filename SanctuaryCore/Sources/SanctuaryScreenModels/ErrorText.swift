import Foundation
import SanctuaryCore

/// What to tell the user. Nil when there is nothing to say, such as when they cancelled.
public func errorText(for error: any Error) -> String? {
    if error is CancellationError {
        return nil
    }
    guard let error = error as? SanctuaryError else {
        return "Something went wrong. Try again."
    }
    return switch error {
    case .signInCancelled:
        nil
    case .invalidServerAddress:
        "That is not a valid server address. It looks like freehold.example.com."
    case .httpsRequired:
        "This server or its sign-in page does not use HTTPS, so your data would not be protected on the way."
    case .unreachable:
        "Could not reach the server. Check the address and your connection, then try again."
    case .notAFreeHoldServer:
        "That address did not answer like a FreeHold server."
    case .signInProviderInvalid:
        "The server's sign-in provider is not set up correctly. Ask whoever runs the server."
    case .signInFailed:
        "Signing in did not work. Try again."
    case .signInExpired:
        "You need to sign in again."
    case .fileTooLarge(let limit):
        "This file is larger than the server accepts" + (limit.map { " (\(sizeText($0)))." } ?? ".")
    case .userLimitReached(let limit):
        "This file does not fit in your storage" + (limit.map { " (\(sizeText($0)))." } ?? ".")
    case .serverStorageFull:
        "The server's storage is full. Ask whoever runs the server."
    case .invalidFolder:
        "The server cannot use that folder name. Do not start or end a name with a dot or a space, and do not use "
            + "< > : \" \\ | ? or *."
    case .folderUnavailable:
        "The server cannot use that folder, because a file has its name or it leads somewhere else. Choose another."
    case .folderNameTaken:
        "A folder with that name is already there."
    case .folderIntoItself:
        "A folder cannot go into itself."
    case .fileUnreadable:
        "A file cannot be opened with your key, so it cannot be renamed or moved."
    case .uploadDamaged:
        "The server did not receive the file correctly. Nothing was lost. Try again."
    case .uploadInProgress:
        "The server is still receiving this file. Try again shortly."
    case .uploadOffsetMismatch:
        "The upload could not be continued. Try again."
    case .downloadDamaged:
        "The downloaded file is not identical to the one you uploaded, so it was not kept."
    case .fileNotFound:
        "The server no longer has this file."
    case .serverFailed(let status):
        "The server has a problem (\(status)). Try again later."
    case .serverOutOfDate:
        "The server needs to be updated to work with this version of the app."
    case .listReset:
        "The server's list of files changed. Try again."
    case .deviceStorage:
        "The file could not be read or saved on this device. Check that there is enough free space."
    case .photoAccessDenied:
        "FreeHold is not allowed to use your photos. You can change that in Settings."
    case .photoUnavailable:
        "A photo or video could not be read or saved. If it is in iCloud, check your connection."
    case .wifiRequired:
        "Wi-Fi only is on, so photos and videos are not sent or fetched over mobile data or a hotspot. Connect to "
            + "Wi-Fi, or turn it off in Settings."
    case .secureStorage:
        "Your sign-in could not be read or saved on this device. Unlock it and try again."
    case .encryptionNotSetUp:
        "Encryption has not been settled on this device, so nothing was sent. Sign out and sign in again."
    case .invalidKey:
        "That is not an age private key. It starts with AGE-SECRET-KEY-1."
    case .passwordNeeded:
        "This backup is protected by a password. Enter it."
    case .wrongPassword:
        "That password does not open the backup."
    case .wrongKey:
        "That key belongs to another account. Use the one you saved for this account."
    case .encryptionNotPossible:
        "Encryption cannot be turned on for this account, because it already has files, contacts, events or "
            + "another key."
    case .encryptionKeyMissingOnServer:
        "This iPhone encrypts your backup, but the server no longer has your public key. Nothing was sent. Ask "
            + "whoever runs the server."
    case .decryptionFailed:
        "The file could not be decrypted, so it was not kept."
    case .notFromThisKey:
        "This was not made with your key, so it was not used."
    case .recordsAccessDenied:
        "FreeHold needs full access to sync, or it could not tell what was deleted. You can change that in Settings."
    case .recordUnavailable:
        "A contact or event could not be read or saved on this iPhone."
    case .recordTooLarge:
        "A contact or event is too large to sync."
    case .syncNotSupported:
        "This server cannot sync contacts or calendars yet. Ask whoever runs it to update it."
    case .encryptionRequired:
        "Encryption was turned on for this account. Close FreeHold and open it again to add your key."
    case .contentTagsMissing:
        "Files were added while encryption was being turned on. Try again."
    case .keyChangeUnderWay:
        "The server is still working through your encryption change. Try again when it has finished."
    case .keyChangeMovedOn:
        "The encryption change has moved on. Open this screen again."
    case .accountPending:
        "Your account is waiting for an admin of this server to approve it."
    case .accountDeclined:
        "An admin of this server has declined your account."
    case .accountRemoved:
        "An admin of this server has removed your account."
    }
}

public func sizeText(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .memory))
}
