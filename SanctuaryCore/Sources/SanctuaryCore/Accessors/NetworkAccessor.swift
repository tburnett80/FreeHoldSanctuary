/// The device's connection.
public protocol NetworkAccessor: Sendable {
    /// Whether "Wi-Fi only" has to hold back: on mobile data, on a personal hotspot, or with no connection.
    func isExpensive() async -> Bool
    /// The connection now, and again each time it changes.
    func updates() -> AsyncStream<Connection>
}

public enum Connection: Equatable, Sendable {
    case none
    /// Mobile data or a personal hotspot.
    case metered
    case unmetered
}
