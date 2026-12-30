/// The user's "Wi-Fi only" choice, applied to whatever sends or fetches a photo or video.
public protocol NetworkRuleEngine: Sendable {
    /// Whether requests must be refused mobile data and personal hotspots.
    func isUnmeteredOnly() -> Bool
    /// Whether a transfer has to wait, because of that choice and the connection there is now.
    func isHeldBack() async -> Bool
}

public struct DefaultNetworkRuleEngine: NetworkRuleEngine {
    private let settings: any BackupSettingsAccessor
    private let network: any NetworkAccessor

    public init(settings: any BackupSettingsAccessor, network: any NetworkAccessor) {
        self.settings = settings
        self.network = network
    }

    public func isUnmeteredOnly() -> Bool { settings.load().wifiOnly }

    public func isHeldBack() async -> Bool {
        guard isUnmeteredOnly() else { return false }
        return await network.isExpensive()
    }
}
