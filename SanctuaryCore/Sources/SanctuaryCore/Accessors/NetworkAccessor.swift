/// The device's connection.
public protocol NetworkAccessor: Sendable {
    /// Whether sending may cost money, as over mobile data or a personal hotspot.
    func isExpensive() async -> Bool
}
