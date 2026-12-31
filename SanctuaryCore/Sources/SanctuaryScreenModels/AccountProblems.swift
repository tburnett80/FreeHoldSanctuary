import SanctuaryCore

/// Whether this says how the account stands, rather than that one piece of work failed. Such a thing is never kept as
/// a message: the server is asked how things stand now, and the screen follows that answer.
func isAboutTheAccount(_ error: any Error) -> Bool {
    switch error as? SanctuaryError {
    case .accountPending, .accountDeclined, .accountRemoved: true
    case .encryptionRequired, .encryptionKeyMissingOnServer, .encryptionNotSetUp: true
    default: false
    }
}

/// Whether trying again later is likely to work, with nothing for the user to do.
func isPassing(_ error: any Error) -> Bool {
    guard let error = error as? SanctuaryError else { return false }
    return error == .listReset || DefaultRetryEngine.isTemporary(error)
}

/// What happened, without telling the user to try again, as the app does that itself.
func passingText(for error: any Error) -> String? {
    switch error as? SanctuaryError {
    case .serverFailed(let status): "The server has a problem (\(status))."
    case .listReset: "The server's list of files changed."
    default: errorText(for: error)
    }
}
