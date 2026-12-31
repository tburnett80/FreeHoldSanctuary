import Foundation
import Testing

@testable import SanctuaryCore
@testable import SanctuaryScreenModels

private final class FakeSync: SyncManager, @unchecked Sendable {
    var on = false
    var error: SanctuaryError?
    var calls: [String] = []
    let near = SyncPreview.NearMatch(
        recordID: UUID(), localID: "a", local: .init(title: "A", detail: ""), server: .init(title: "A", detail: ""))
    let record = DeletedRecord(id: UUID(), summary: .init(title: "Gone", detail: ""), deletedAt: Date())

    private func check() throws {
        if let error { throw error }
    }
    func isOn() throws -> Bool { on }
    func turnOff() throws {
        try check()
        on = false
    }
    func preview() async throws -> SyncPreview {
        try check()
        var preview = SyncPreview()
        preview.nearMatches = [near]
        return preview
    }
    func turnOn(merging: [SyncPreview.NearMatch]) async throws -> SyncResult {
        try check()
        on = true
        calls.append("on \(merging.count)")
        return SyncResult()
    }
    func sync(allowingManyDeletes: Bool) async throws -> SyncResult {
        try check()
        calls.append("sync \(allowingManyDeletes)")
        return SyncResult()
    }
    func deleted() async throws -> [DeletedRecord] {
        try check()
        return [record]
    }
    let listed = ListedRecord(id: UUID(), summary: .init(title: "Anna", detail: "555"))
    func entries() async throws -> [ListedRecord] {
        try check()
        return [listed]
    }
    func restore(_ record: DeletedRecord) async throws {
        try check()
        calls.append("restore")
    }
}

@MainActor
@Suite struct SyncModelTests {
    private let manager = FakeSync()

    @Test func sync_ServerNotYetAsked_SendsNothing() async {
        let model = SyncModel(
            kind: .contacts, manager: manager, confirm: { throw SanctuaryError.unreachable }, onSignInExpired: {})
        await model.loadDeleted()
        await model.restore(model.deleted[0])
        await model.prepare()
        await model.turnOn()
        #expect(manager.calls.isEmpty && !model.isOn && model.message != nil)
    }

    private func model(expired: @escaping @MainActor () -> Void = {}) -> SyncModel {
        SyncModel(kind: .contacts, manager: manager, onSignInExpired: expired)
    }

    @Test func turningOn_AsksFirst_AndMergesOnlyWhatIsChosen() async {
        let model = model()
        await model.sync()
        await model.turnOn()
        #expect(manager.calls.isEmpty)

        await model.prepare()
        #expect(model.preview != nil && model.merging.isEmpty)
        model.cancel()
        #expect(model.preview == nil && !model.isOn)

        await model.prepare()
        model.merging = [manager.near.id]
        await model.turnOn()
        #expect(model.isOn && model.preview == nil && manager.calls == ["on 1"])

        await model.sync()
        await model.sync(allowingManyDeletes: true)
        #expect(manager.calls.suffix(2) == ["sync false", "sync true"])
        model.turnOff()
        #expect(!model.isOn && model.result == nil)
    }

    @Test func sync_AccountRefused_ShowsNoMessageAndAsksAgain() async {
        var asked = 0
        let model = SyncModel(
            kind: .contacts, manager: manager, confirm: { throw SanctuaryError.accountPending },
            onAccountChanged: { asked += 1 }, onSignInExpired: {})

        await model.loadDeleted()
        await model.prepare()
        await model.turnOn()

        #expect(model.message == nil && asked > 0)
    }

    @Test func entries_AreReadWithSyncOff_AndAProblemIsSaid() async {
        let model = model()

        await model.loadEntries()
        #expect(model.entries == [manager.listed] && model.entriesProblem == nil && !model.isOn)

        manager.error = .unreachable
        await model.loadEntries()
        #expect(model.entriesProblem != nil && model.entries == [manager.listed])
    }

    @Test func deleted_Restored_LeavesTheList() async {
        manager.on = true
        let model = model()
        await model.loadDeleted()
        #expect(model.deleted == [manager.record])
        await model.restore(manager.record)
        #expect(model.deleted.isEmpty && manager.calls == ["restore", "sync false"])
    }

    @Test func failures_AreShownOrSignOut() async {
        var expired = false
        let model = model { expired = true }
        manager.error = .recordsAccessDenied
        await model.prepare()
        #expect(model.message == errorText(for: SanctuaryError.recordsAccessDenied) && !expired)
        model.turnOff()
        #expect(model.message != nil)
        manager.error = .signInExpired
        await model.loadDeleted()
        #expect(expired)
    }
}
