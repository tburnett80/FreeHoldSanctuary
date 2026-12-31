import Foundation
import Testing

@testable import SanctuaryCore

@Suite struct AccountChangeTests {
    private let accounts = FakeAccounts()
    private let providers = FakeProviders()
    private let keys = FakeKeys()
    private let folder = TemporaryFolder()

    private var states: DiskSyncStateAccessor { DiskSyncStateAccessor(folder: folder.url) }

    private func signIn(to address: String) async throws {
        let addresses = DefaultServerAddressEngine(allowsLocalHTTP: false)
        let manager = DefaultAccountManager(
            accounts: accounts, servers: FakeServers(), providers: providers, page: FakePage(), addresses: addresses,
            authorization: DefaultAuthorizationEngine { TestSha256() },
            accessTokens: DefaultAccessTokenEngine(
                accounts: accounts, providers: providers, addresses: addresses, now: { Sample.now }),
            keys: keys, syncStates: states, setup: FakeSetup(),
            library: TestLibrary.store(), backupSettings: MemoryBackupSettings())
        _ = try await manager.signIn(to: address)
    }

    private func grant(user: String?) {
        providers.grant.value = .success(
            TokenGrant(accessToken: "a", refreshToken: "r", lifetimeSeconds: 300, userName: "Sam", identity: user))
    }

    /// As after a sign-in ran out: there is no sign-out in between.
    @Test func signIn_ToAnotherAccount_ForgetsWhatWasSyncedAndSettled() async throws {
        var state = SyncState()
        state.isOn = true
        state.cursor = 9
        for (address, user) in [("other.test", "ann"), ("freehold.test", "bob"), ("freehold.test", nil)] {
            grant(user: "ann")
            try await signIn(to: "freehold.test")
            try states.save(state, .contacts)
            try keys.save(.off, for: URL(string: "https://\(address)")!)

            grant(user: user)
            try await signIn(to: address)
            #expect(try states.load(.contacts) == SyncState())
            #expect(try keys.choice(for: URL(string: "https://\(address)")!) == nil)
        }
    }

    @Test func signIn_AgainToTheSameAccount_KeepsIt() async throws {
        grant(user: "ann")
        try await signIn(to: "freehold.test")
        var state = SyncState()
        state.isOn = true
        try states.save(state, .contacts)
        try keys.save(.off, for: Sample.server)

        try await signIn(to: "freehold.test")
        #expect(try states.load(.contacts) == state)
        #expect(try keys.choice(for: Sample.server) == .off)
    }
}

#if canImport(EventKit)
import EventKit

@Suite struct EventKitRuleTests {
    @Test func rules_GoThereAndBackUnchanged() {
        let secondTuesday = EKRecurrenceRule(
            recurrenceWith: .monthly, interval: 1, daysOfTheWeek: [EKRecurrenceDayOfWeek(.tuesday, weekNumber: 2)],
            daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil,
            end: EKRecurrenceEnd(occurrenceCount: 4))
        let lastWorkday = EKRecurrenceRule(
            recurrenceWith: .monthly, interval: 2,
            daysOfTheWeek: [.monday, .friday].map { EKRecurrenceDayOfWeek($0) }, daysOfTheMonth: [1, -1],
            monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: [-1],
            end: EKRecurrenceEnd(end: Sample.now))
        let yearly = EKRecurrenceRule(
            recurrenceWith: .yearly, interval: 1, daysOfTheWeek: nil, daysOfTheMonth: nil, monthsOfTheYear: [3, 9],
            weeksOfTheYear: [2], daysOfTheYear: [100], setPositions: nil, end: nil)

        for rule in [secondTuesday, lastWorkday, yearly] {
            let written = EventKitRules.repeats(rule)
            let back = EventKitRules.rule(written)
            #expect(EventKitRules.repeats(back) == written)
            #expect(back.daysOfTheWeek == rule.daysOfTheWeek && back.daysOfTheMonth == rule.daysOfTheMonth)
            #expect(back.monthsOfTheYear == rule.monthsOfTheYear && back.setPositions == rule.setPositions)
            #expect(back.weeksOfTheYear == rule.weeksOfTheYear && back.daysOfTheYear == rule.daysOfTheYear)
        }
        #expect(EventKitRules.repeats(secondTuesday).weekNumbers == [2])
    }
}
#endif
