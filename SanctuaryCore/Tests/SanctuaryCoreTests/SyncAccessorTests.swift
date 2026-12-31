import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let record = #"{"id":"11111111-2222-3333-4444-555555555555","version":7,"#
    + #""editedAt":"2026-12-30T10:00:00.1234567+00:00","content":"aGk=","deletedAt":null}"#
private let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

@Suite struct HTTPRemoteRecordAccessorTests {
    private func accessor(_ status: Int, _ body: String, seen: Shared<String> = Shared(""))
        -> (HTTPRemoteRecordAccessor, URL)
    {
        let (http, server) = StubProtocol.client { request in
            seen.value = "\(request.httpMethod ?? "") \(request.url!.path()) \(request.url!.query() ?? "")"
            return (status, body)
        }
        return (HTTPRemoteRecordAccessor(http: http), server)
    }

    @Test func changes_Page_IsRead() async throws {
        let seen = Shared("")
        let (accessor, server) = accessor(200, #"{"list":"l1","records":[\#(record)],"next":7,"more":true}"#, seen: seen)
        let page = try await accessor.changes(.contacts, list: "l1", after: 3, on: server, accessToken: "t", unmeteredOnly: true)
        #expect(seen.value == "GET /base/api/v1/sync/contacts list=l1&after=3")
        #expect(page.list == "l1" && page.next == 7 && page.more)
        #expect(page.records.map(\.id) == [id] && page.records[0].content == Data("hi".utf8))
        #expect(page.records[0].deletedAt == nil)
    }

    @Test func putAndDelete_Stored_GiveTheRecord() async throws {
        let seen = Shared("")
        let (accessor, server) = accessor(200, record, seen: seen)
        let stored = try await accessor.put(
            .events, id: id, record: SealedRecord(content: Data("hi".utf8), key: "age1k", code: "c"),
            editedAt: Sample.now, baseVersion: nil, on: server, accessToken: "t", unmeteredOnly: true)
        #expect(seen.value.hasPrefix("PUT /base/api/v1/sync/events/\(id.uuidString)"))
        #expect(stored.version == 7 && stored.contentEditedAt == stored.editedAt)

        _ = try await accessor.delete(
            .events, id: id, editedAt: Sample.now, baseVersion: 7, key: "age1k", code: "c", on: server,
            accessToken: "t", unmeteredOnly: true)
        #expect(seen.value.hasPrefix("DELETE ") && seen.value.contains("baseVersion=7"))
        #expect(seen.value.contains("editedAt="))
    }

    @Test(arguments: [2, 9])
    func put_ArrivingDamaged_IsSentAgainAFewTimes(damaged: Int) async throws {
        let sends = Shared(0)
        let (http, server) = StubProtocol.client { _ in
            sends.change { $0 += 1 }
            return sends.value <= damaged ? (400, #"{"code":"content_mismatch"}"#) : (200, record)
        }
        let accessor = HTTPRemoteRecordAccessor(http: http)
        let put = {
            try await accessor.put(
                .events, id: id, record: SealedRecord(content: Data("hi".utf8), sha256: "ab"), editedAt: Sample.now,
                baseVersion: nil, on: server, accessToken: "t", unmeteredOnly: true)
        }
        if damaged < 3 {
            #expect(try await put().version == 7 && sends.value == 3)
        } else {
            await #expect(throws: SanctuaryError.uploadDamaged) { try await put() }
            #expect(sends.value == 3)
        }
    }

    @Test func replaced_IsReadWithItsKeyAndCode() async throws {
        let body = #"{"records":[{"entryId":"99999999-2222-3333-4444-555555555555","#
            + #""id":"11111111-2222-3333-4444-555555555555","editedAt":"2026-12-30T10:00:00+00:00","#
            + #""replacedAt":"2026-12-30T11:00:00+00:00","content":"aGk=","key":"age1k","code":"c"}],"next":null}"#
        let seen = Shared("")
        let (accessor, server) = accessor(200, body, seen: seen)
        let found = try await accessor.replaced(.contacts, on: server, accessToken: "t", unmeteredOnly: false)
        #expect(seen.value.hasPrefix("GET /base/api/v1/sync/contacts/replaced"))
        #expect(found.map(\.record.id) == [id] && found[0].record.code == "c")
    }

    @Test(arguments: [204, 404])
    func erasing_GoneOrNot_IsDone(status: Int) async throws {
        let seen = Shared("")
        let (accessor, server) = accessor(status, "", seen: seen)
        try await accessor.eraseRecord(.contacts, id: id, on: server, accessToken: "t")
        #expect(seen.value.hasPrefix("DELETE /base/api/v1/sync/contacts/deleted/"))
        try await accessor.eraseReplaced(.events, entryId: id, on: server, accessToken: "t")
        #expect(seen.value.hasPrefix("DELETE /base/api/v1/sync/events/replaced/"))
    }

    @Test(arguments: [
        (401, "{}", SanctuaryError.signInExpired), (403, #"{"code":"approval_pending"}"#, .accountPending),
        (403, #"{"code":"access_declined"}"#, .accountDeclined),
        (403, #"{"code":"access_removed"}"#, .accountRemoved),
        (404, #"{"code":"record_not_found"}"#, .fileNotFound), (404, "", .syncNotSupported),
        (507, #"{"code":"user_limit_reached"}"#, .userLimitReached(limitBytes: nil)), (413, "{}", .recordTooLarge),
        (500, "", .serverFailed(status: 500)), (409, #"{"code":"list_reset"}"#, .listReset),
    ])
    func refusals_AreNamed(status: Int, body: String, error: SanctuaryError) async {
        let (accessor, server) = accessor(status, body)
        await #expect(throws: error) {
            _ = try await accessor.changes(.contacts, list: nil, after: 0, on: server, accessToken: "t", unmeteredOnly: true)
        }
        await #expect(throws: error) {
            _ = try await accessor.delete(
                .contacts, id: id, editedAt: Sample.now, baseVersion: nil, key: nil, code: nil, on: server,
                accessToken: "t", unmeteredOnly: true)
        }
    }

    @Test func changes_FromAServerWithoutLists_SaysItIsOutOfDate() async {
        let (accessor, server) = accessor(200, #"{"records":[],"next":0,"more":false}"#)
        await #expect(throws: SanctuaryError.serverOutOfDate) {
            _ = try await accessor.changes(.contacts, list: nil, after: 0, on: server, accessToken: "t", unmeteredOnly: true)
        }
    }

    @Test func changes_Nonsense_IsNotAFreeHoldServer() async {
        let (accessor, server) = accessor(200, "<html>")
        await #expect(throws: SanctuaryError.notAFreeHoldServer) {
            _ = try await accessor.changes(.contacts, list: nil, after: 0, on: server, accessToken: "t", unmeteredOnly: true)
        }
    }

    @Test func changes_ContentTheServerHasLost_IsMarked() async throws {
        let id = UUID()
        let body = #"{"list":"l","records":[{"id":"\#(id.uuidString)","version":1,"#
            + #""editedAt":"2026-12-30T10:00:00+00:00","content":null,"contentMissing":true}],"next":1,"more":false}"#
        let (accessor, server) = accessor(200, body)

        let page = try await accessor.changes(
            .contacts, list: nil, after: 0, on: server, accessToken: "a", unmeteredOnly: false)

        #expect(page.records.first?.contentMissing == true && page.records.first?.content == Data())
    }
}

@Suite struct HTTPAccountKeyAccessorTests {
    private func accessor(_ status: Int, _ body: String) -> (HTTPAccountKeyAccessor, URL) {
        let (http, server) = StubProtocol.client { _ in (status, body) }
        return (HTTPAccountKeyAccessor(http: http), server)
    }

    @Test(arguments: [
        (200, #"{"publicKey":"age1x"}"#, ServerKey.key("age1x")), (404, #"{"code":"no_key"}"#, .none),
        (404, "", .unsupported), (405, "", .unsupported),
    ])
    func publicKey_Answers_AreTold(status: Int, body: String, expected: ServerKey) async throws {
        let (accessor, server) = accessor(status, body)
        #expect(try await accessor.publicKey(on: server, accessToken: "t") == expected)
    }

    @Test(arguments: [
        (401, "{}", SanctuaryError.signInExpired), (403, #"{"code":"approval_pending"}"#, .accountPending),
        (403, #"{"code":"access_declined"}"#, .accountDeclined),
        (403, #"{"code":"access_removed"}"#, .accountRemoved),
        (409, #"{"code":"key_exists"}"#, .encryptionNotPossible),
        (409, #"{"code":"account_has_files"}"#, .encryptionNotPossible), (500, "", .serverFailed(status: 500)),
    ])
    func refusals_AreNamed(status: Int, body: String, error: SanctuaryError) async {
        let (accessor, server) = accessor(status, body)
        await #expect(throws: error) { try await accessor.setPublicKey("age1x", on: server, accessToken: "t") }
        await #expect(throws: error) { _ = try await accessor.publicKey(on: server, accessToken: "t") }
    }

    @Test func setPublicKey_Stored_AndNonsense() async throws {
        let (stored, server) = accessor(204, "")
        try await stored.setPublicKey("age1x", on: server, accessToken: "t")
        let (nonsense, other) = accessor(200, "<html>")
        await #expect(throws: SanctuaryError.notAFreeHoldServer) {
            _ = try await nonsense.publicKey(on: other, accessToken: "t")
        }
    }
}

@Suite struct HTTPRemoteAccountAccessorTests {
    private func accessor(_ status: Int, _ body: String) -> (HTTPRemoteAccountAccessor, URL) {
        let (http, server) = StubProtocol.client { _ in (status, body) }
        return (HTTPRemoteAccountAccessor(http: http), server)
    }

    @Test func usage_IsReadThroughTheManager() async throws {
        let body = #"{"status":"active","usedBytes":5,"limitBytes":null,"deletedRetentionDays":30}"#
        let (accessor, server) = accessor(200, body)
        #expect(try await accessor.usage(on: server, accessToken: "t")
            == AccountUsage(usedBytes: 5, limitBytes: nil, deletedRetentionDays: 30))
        let manager = DefaultUsageManager(accessTokens: FakeAccess(), remote: FixedAccount())
        #expect(try await manager.usage() == nil)
        try await manager.keepDeleted(days: 7)
    }

    @Test(arguments: [(401, SanctuaryError.signInExpired), (500, .serverFailed(status: 500))])
    func refusals_AreNamed(status: Int, error: SanctuaryError) async {
        let (accessor, server) = accessor(status, "")
        await #expect(throws: error) { _ = try await accessor.usage(on: server, accessToken: "t") }
        await #expect(throws: error) { try await accessor.setRetention(days: 7, on: server, accessToken: "t") }
    }

    @Test func oldServerStoredAndNonsense() async throws {
        let (old, server) = accessor(404, "")
        #expect(try await old.usage(on: server, accessToken: "t") == nil)
        let (stored, other) = accessor(204, "")
        try await stored.setRetention(days: 7, on: other, accessToken: "t")
        let (nonsense, third) = accessor(200, "<html>")
        await #expect(throws: SanctuaryError.notAFreeHoldServer) {
            _ = try await nonsense.usage(on: third, accessToken: "t")
        }
    }
}

private struct FixedAccount: RemoteAccountAccessor {
    func usage(on server: URL, accessToken: String) async throws -> AccountUsage? { nil }
    func setRetention(days: Int, on server: URL, accessToken: String) async throws {}
}

@Suite struct HTTPKeyChangeAccessorTests {
    private func accessor(_ status: Int, _ body: String, seen: Shared<[String]> = Shared([]))
        -> (HTTPKeyChangeAccessor, URL)
    {
        let (http, server) = StubProtocol.client { request in
            seen.change { $0.append("\(request.httpMethod ?? "") \(request.url!.path())") }
            return (status, body)
        }
        return (HTTPKeyChangeAccessor(http: http), server)
    }

    @Test func progress_IsReadFromTheAccount() async throws {
        let body = #"{"usedBytes":1,"encryption":{"state":"converting","previousKey":null,"filesRemaining":2,"#
            + #""thumbnailsRemaining":1,"recordsRemaining":0,"error":null,"#
            + #""failed":[{"type":"file","id":"11111111-2222-3333-4444-555555555555","kind":null,"reason":"missing"}]}}"#
        let (accessor, server) = accessor(200, body)
        let progress = try #require(try await accessor.progress(on: server, accessToken: "t"))
        #expect(progress.state == .converting && progress.remaining == 3 && progress.isUnderWay)
        #expect(progress.failed.map(\.id) == [id])
    }

    @Test func requests_GoWhereTheServerExpectsThem() async throws {
        let seen = Shared<[String]>([])
        let (changes, server) = accessor(204, "", seen: seen)
        try await changes.setContentTags([], publicKey: "age1k", on: server, accessToken: "t")
        try await changes.sendCodes(
            CodeSet(key: "age1k", thumbnails: [], records: [], replaced: []), on: server, accessToken: "t")
        try await changes.replaceKey(with: "age1k", on: server, accessToken: "t")
        try await changes.sendReplacement(ReplacementSet(key: "age1k"), on: server, accessToken: "t")
        try await changes.cancelReplacement(on: server, accessToken: "t")
        #expect(seen.value == [
            "PUT /base/api/v1/files/content-tags", "PUT /base/api/v1/account/encryption/codes",
            "POST /base/api/v1/account/key/replacement", "PUT /base/api/v1/account/key/replacement/items",
            "DELETE /base/api/v1/account/key/replacement",
        ])
    }

    @Test func pages_AreRead() async throws {
        let empty = #"{"thumbnails":[],"records":[],"replaced":[],"files":[],"next":null}"#
        let (changes, server) = accessor(200, empty)
        #expect(try await changes.unsigned(after: "x", on: server, accessToken: "t").isEmpty)
        #expect(try await changes.replacementItems(after: nil, on: server, accessToken: "t").files.isEmpty)
        #expect(try await changes.otherKeyItems(on: server, accessToken: "t").isEmpty)
    }

    @Test(arguments: [
        (409, "content_tags_missing", SanctuaryError.contentTagsMissing),
        (409, "key_exists", .encryptionNotPossible), (409, "replacement_in_progress", .keyChangeUnderWay),
        (409, "not_signing", .keyChangeMovedOn), (403, "approval_pending", .accountPending),
        (401, "", .signInExpired), (500, "", .serverFailed(status: 500)),
    ])
    func refusals_AreNamed(status: Int, code: String, error: SanctuaryError) async {
        let (changes, server) = accessor(status, #"{"code":"\#(code)"}"#)
        await #expect(throws: error) { try await changes.replaceKey(with: "k", on: server, accessToken: "t") }
        await #expect(throws: error) { _ = try await changes.progress(on: server, accessToken: "t") }
    }
}
