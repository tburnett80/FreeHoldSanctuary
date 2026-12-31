import Foundation
import Testing

@testable import SanctuaryCore
@testable import SanctuaryScreenModels

private final class FakeUsage: UsageManager, @unchecked Sendable {
    var days = 30
    var error: SanctuaryError?

    func usage() async throws -> AccountUsage? {
        if let error { throw error }
        return AccountUsage(usedBytes: 1 << 20, limitBytes: 1 << 30, deletedRetentionDays: days)
    }
    func keepDeleted(days: Int) async throws {
        if let error { throw error }
        self.days = days
    }
}

@MainActor
@Suite struct UsageModelTests {
    private let manager = FakeUsage()

    @Test func usage_IsShownAndRetentionChanged() async {
        let model = UsageModel(manager: manager, onSignInExpired: {})
        #expect(model.usageText == nil && model.retentionChoices == [7, 30, 90, 365])
        manager.days = 45
        await model.load()
        #expect(model.usageText == "\(sizeText(1 << 20)) of \(sizeText(1 << 30))")
        #expect(model.retentionChoices == [7, 30, 45, 90, 365])
        await model.keepDeleted(days: 90)
        #expect(model.usage?.deletedRetentionDays == 90)
    }

    @Test func load_AccountRefused_ShowsNoMessageAndAsksAgain() async {
        var asked = 0
        let model = UsageModel(manager: manager, onAccountChanged: { asked += 1 }, onSignInExpired: {})
        manager.error = .accountDeclined

        await model.load()

        #expect(model.message == nil && asked == 1)
    }

    @Test func failures_AreShownOrSignOut() async {
        var expired = false
        let model = UsageModel(manager: manager) { expired = true }
        manager.error = .unreachable
        await model.load()
        #expect(model.message == errorText(for: SanctuaryError.unreachable) && !expired)
        manager.error = .signInExpired
        await model.keepDeleted(days: 7)
        #expect(expired)
    }
}
