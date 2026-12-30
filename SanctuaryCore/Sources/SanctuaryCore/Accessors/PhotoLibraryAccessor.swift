import Foundation

/// The photos and videos on this device.
public protocol PhotoLibraryAccessor: Sendable {
    func access() -> PhotoAccess
    /// Asks the user, if they were never asked.
    func requestAccess() async -> PhotoAccess
    /// Every photo and video the app may see.
    func items() async throws -> [PhotoItem]
    /// Only these items, so far as they are still there.
    func items(ids: [String]) async throws -> [PhotoItem]
    /// Writes an original to a file, downloading it from iCloud when it is not on the device.
    func export(_ resource: PhotoResource, ofItem id: String, to destination: URL) async throws
    /// Adds one photo or video, made of the given files.
    /// Returns the ID of the item made, when the library gives one.
    func add(_ resources: [RestoredResource], takenAt: Date?) async throws -> String?
    /// A small picture of an item, or nil when there is none to be had without downloading the original.
    func thumbnail(ofItem id: String) async -> Data?
    /// Removes items from the library. The system asks the user first, and a refusal is a `CancellationError`.
    func remove(ids: [String]) async throws
}
