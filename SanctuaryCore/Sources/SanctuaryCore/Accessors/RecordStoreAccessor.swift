import Foundation

/// The contacts or the calendar on this device.
public protocol RecordStoreAccessor: Sendable {
    func access() -> RecordAccess
    func requestAccess() async -> RecordAccess
    func records() async throws -> [LocalRecord]
    /// One record, also when `records` leaves it out, as it does an event long past. Nil when it is gone.
    func record(_ id: String) async -> LocalRecord?
    /// The accounts on the device that hold records.
    func sources() async -> Set<String>
    /// Returns the new record as the device keeps it.
    func add(_ content: Data) async throws -> LocalRecord
    func update(_ id: String, to content: Data) async throws -> LocalRecord
    func remove(_ id: String) async throws
}
