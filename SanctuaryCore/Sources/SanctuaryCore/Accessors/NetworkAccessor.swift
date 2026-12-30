/// The device's connection.
public protocol NetworkAccessor: Sendable {
    /// Whether sending may cost money, as over mobile data or a personal hotspot.
    func isExpensive() async -> Bool
    /// The connection now, and again each time it changes.
    func updates() -> AsyncStream<Connection>
}

public enum Connection: Equatable, Sendable {
    case none
    /// Sending may cost money.
    case metered
    case unmetered
}
