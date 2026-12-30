import Foundation

/// Keeps the user's choices about backup.
public protocol BackupSettingsAccessor: Sendable {
    func load() -> BackupSettings
    func save(_ settings: BackupSettings)
}

public struct UserDefaultsBackupSettingsAccessor: BackupSettingsAccessor {
    private static let key = "backup"

    private let suite: String?

    public init(suite: String? = nil) {
        self.suite = suite
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func load() -> BackupSettings {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(BackupSettings.self, from: $0) }
            ?? BackupSettings()
    }

    public func save(_ settings: BackupSettings) {
        defaults.set(try? JSONEncoder().encode(settings), forKey: Self.key)
    }
}
