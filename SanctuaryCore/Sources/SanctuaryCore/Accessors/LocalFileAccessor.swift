import Foundation

/// The app's temporary copies of files on this device.
public protocol LocalFileAccessor: Sendable {
    /// Reads a file in pieces, so a large video never has to fit in memory.
    func read(_ url: URL, consume: (Data) throws -> Void) throws
    /// Writes a new file in pieces, as `body` hands them over.
    func write(_ destination: URL, _ body: (_ write: (Data) throws -> Void) throws -> Void) throws
    /// Writes what comes after the first `offset` bytes of a file to a new one, in pieces.
    func copy(_ url: URL, from offset: Int64, to destination: URL) throws
    /// An unused place for a new temporary file.
    func newFile() throws -> URL
    /// Gives a temporary file its real name, so it can be shared or saved. The name may come from anywhere.
    func rename(_ url: URL, to name: String) throws -> URL
    /// Removes a temporary file. Does nothing for a file outside the app's temporary folder.
    func remove(_ url: URL)
    /// Removes every temporary copy, such as those left behind when the app was closed.
    func removeAll()
}
