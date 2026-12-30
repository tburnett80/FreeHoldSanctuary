import Foundation
import Testing

@testable import SanctuaryCore

@Suite struct NetworkRuleEngineTests {
    @Test(arguments: [(true, true, true), (true, false, false), (false, true, false)])
    func isHeldBack_OnlyWithWiFiOnlyAndACostlyConnection(wifiOnly: Bool, costly: Bool, held: Bool) async {
        let network = FakeNetwork()
        network.expensive.value = costly
        let suite = "sanctuary-tests-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let settings = UserDefaultsBackupSettingsAccessor(suite: suite)
        settings.save(BackupSettings(wifiOnly: wifiOnly))
        let rule = DefaultNetworkRuleEngine(settings: settings, network: network)

        #expect(rule.isUnmeteredOnly() == wifiOnly)
        #expect(await rule.isHeldBack() == held)
    }
}
