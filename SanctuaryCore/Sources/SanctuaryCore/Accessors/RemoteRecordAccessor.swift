import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct RecordChanges: Equatable, Sendable {
    public let list: String
    public let records: [SyncRecord]
    public let next: Int64
    public let more: Bool

    public init(list: String, records: [SyncRecord], next: Int64, more: Bool) {
        self.list = list
        self.records = records
        self.next = next
        self.more = more
    }
}

/// A version of a record that another device's change took the place of. It is kept like a deleted one.
public struct ReplacedRecord: Equatable, Sendable {
    public let entryId: UUID
    /// The record it was, with the version's content. `version` is not known.
    public var record: SyncRecord
    public let replacedAt: Date

    public init(entryId: UUID, record: SyncRecord, replacedAt: Date) {
        self.entryId = entryId
        self.record = record
        self.replacedAt = replacedAt
    }
}

/// `unmeteredOnly` keeps a request off mobile data and personal hotspots.
public protocol RemoteRecordAccessor: Sendable {
    /// Throws `listReset` when the position is not one of the server's list, such as after it lost its data.
    func changes(
        _ kind: SyncKind, list: String?, after: Int64, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws -> RecordChanges
    /// The last to arrive wins. A version this one did not build on is kept as a replaced one.
    func put(
        _ kind: SyncKind, id: UUID, record: SealedRecord, editedAt: Date, baseVersion: Int64?, on server: URL,
        accessToken: String, unmeteredOnly: Bool
    ) async throws -> SyncRecord
    /// `code` and `key` are those of the delete, when the account is encrypted.
    func delete(
        _ kind: SyncKind, id: UUID, editedAt: Date, baseVersion: Int64?, key: String?, code: String?, on server: URL,
        accessToken: String, unmeteredOnly: Bool
    ) async throws -> SyncRecord
    func replaced(
        _ kind: SyncKind, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws -> [ReplacedRecord]
    /// Erases a deleted record for good.
    func eraseRecord(_ kind: SyncKind, id: UUID, on server: URL, accessToken: String) async throws
    func eraseReplaced(_ kind: SyncKind, entryId: UUID, on server: URL, accessToken: String) async throws
}

public struct HTTPRemoteRecordAccessor: RemoteRecordAccessor {
    private struct RecordBody: Decodable {
        let id: UUID
        let version: Int64
        let editedAt: String
        let content: Data?
        let deletedAt: String?
        let contentEditedAt: String?
        let key: String?
        let code: String?
        let deleteCode: String?
        let contentSha256: String?
        let contentMissing: Bool?
    }

    private struct ChangesBody: Decodable {
        let list: String?
        let records: [RecordBody]
        let next: Int64
        let more: Bool
    }

    private struct PutBody: Encodable {
        let content: Data
        let editedAt: String
        let baseVersion: Int64?
        let key: String?
        let code: String?
        let contentSha256: String?
    }

    private struct ReplacedBody: Decodable {
        let entryId: UUID
        let id: UUID
        let editedAt: String
        let replacedAt: String
        let content: Data?
        let key: String?
        let code: String?
        let contentSha256: String?
    }

    private struct ReplacedPageBody: Decodable {
        let records: [ReplacedBody]
        let next: String?
    }

    /// How often a record is sent when it keeps arriving damaged.
    private static let sends = 3

    private struct ProblemBody: Decodable {
        let code: String?
    }

    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    public func changes(
        _ kind: SyncKind, list: String?, after: Int64, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws -> RecordChanges {
        var query = [URLQueryItem(name: "after", value: "\(after)")]
        if let list {
            query.insert(URLQueryItem(name: "list", value: list), at: 0)
        }
        let address = Self.address(kind, server).appending(queryItems: query)
        let (data, status) = try await http.data(for: Self.request(address, accessToken, unmeteredOnly))
        guard status == 200 else { throw Self.error(status, data) }
        guard let body = try? JSONDecoder().decode(ChangesBody.self, from: data) else {
            throw SanctuaryError.notAFreeHoldServer
        }
        // A server from before it could say that it had lost changes.
        guard let current = body.list else { throw SanctuaryError.serverOutOfDate }
        return RecordChanges(list: current, records: try body.records.map(Self.record), next: body.next, more: body.more)
    }

    public func put(
        _ kind: SyncKind, id: UUID, record: SealedRecord, editedAt: Date, baseVersion: Int64?, on server: URL,
        accessToken: String, unmeteredOnly: Bool
    ) async throws -> SyncRecord {
        var request = Self.request(
            Self.address(kind, server).appending(path: id.uuidString), accessToken, unmeteredOnly)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            PutBody(
                content: record.content, editedAt: Self.text(editedAt), baseVersion: baseVersion, key: record.key,
                code: record.code, contentSha256: record.sha256))
        // Damaged on the way, and nothing was stored: the same is sent again.
        for _ in 1..<Self.sends {
            do {
                return try await write(request)
            } catch SanctuaryError.uploadDamaged {}
        }
        return try await write(request)
    }

    public func delete(
        _ kind: SyncKind, id: UUID, editedAt: Date, baseVersion: Int64?, key: String?, code: String?, on server: URL,
        accessToken: String, unmeteredOnly: Bool
    ) async throws -> SyncRecord {
        var query = [URLQueryItem(name: "editedAt", value: Self.text(editedAt))]
        if let baseVersion {
            query.append(URLQueryItem(name: "baseVersion", value: "\(baseVersion)"))
        }
        let address = Self.address(kind, server).appending(path: id.uuidString).appending(queryItems: query)
        var request = Self.request(address, accessToken, unmeteredOnly)
        request.httpMethod = "DELETE"
        if let key, let code {
            request.setValue(key, forHTTPHeaderField: "FreeHold-Key")
            request.setValue(code, forHTTPHeaderField: "FreeHold-Code")
        }
        return try await write(request)
    }

    public func replaced(
        _ kind: SyncKind, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws -> [ReplacedRecord] {
        var found: [ReplacedRecord] = []
        var after: String?
        repeat {
            var address = Self.address(kind, server).appending(path: "replaced")
            if let after {
                address.append(queryItems: [URLQueryItem(name: "after", value: after)])
            }
            let (data, status) = try await http.data(for: Self.request(address, accessToken, unmeteredOnly))
            guard status == 200 else { throw Self.error(status, data) }
            guard let page = try? JSONDecoder().decode(ReplacedPageBody.self, from: data) else {
                throw SanctuaryError.notAFreeHoldServer
            }
            for body in page.records {
                guard let edited = ServerDate.parse(body.editedAt), let replaced = ServerDate.parse(body.replacedAt)
                else { throw SanctuaryError.notAFreeHoldServer }
                let record = SyncRecord(
                    id: body.id, version: 0, editedAt: edited, content: body.content ?? Data(), key: body.key, code: body.code,
                    contentSha256: body.contentSha256)
                found.append(ReplacedRecord(entryId: body.entryId, record: record, replacedAt: replaced))
            }
            after = page.records.isEmpty || page.next == after ? nil : page.next
        } while after != nil
        return found
    }

    public func eraseRecord(_ kind: SyncKind, id: UUID, on server: URL, accessToken: String) async throws {
        try await erase(Self.address(kind, server).appending(path: "deleted/\(id.uuidString)"), accessToken)
    }

    public func eraseReplaced(_ kind: SyncKind, entryId: UUID, on server: URL, accessToken: String) async throws {
        try await erase(Self.address(kind, server).appending(path: "replaced/\(entryId.uuidString)"), accessToken)
    }

    private func erase(_ address: URL, _ accessToken: String) async throws {
        var request = Self.request(address, accessToken, false)
        request.httpMethod = "DELETE"
        let (data, status) = try await http.data(for: request)
        guard status == 204 || status == 404 else { throw Self.error(status, data) }
    }

    private func write(_ request: URLRequest) async throws -> SyncRecord {
        let (data, status) = try await http.data(for: request)
        guard status == 200, let body = try? JSONDecoder().decode(RecordBody.self, from: data) else {
            throw Self.error(status, data)
        }
        return try Self.record(body)
    }

    private static func address(_ kind: SyncKind, _ server: URL) -> URL {
        server.appending(path: "api/v1/sync/\(kind.rawValue)")
    }

    private static func request(_ address: URL, _ accessToken: String, _ unmeteredOnly: Bool) -> URLRequest {
        var request = URLRequest(url: address)
        #if canImport(Darwin)
        request.allowsExpensiveNetworkAccess = !unmeteredOnly
        // Expensive does not cover mobile data when iOS is told to use more of it on 5G.
        request.allowsCellularAccess = !unmeteredOnly
        #endif
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func text(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    private static func record(_ body: RecordBody) throws -> SyncRecord {
        guard let editedAt = ServerDate.parse(body.editedAt) else { throw SanctuaryError.notAFreeHoldServer }
        return SyncRecord(
            id: body.id, version: body.version, editedAt: editedAt, content: body.content ?? Data(),
            deletedAt: body.deletedAt.flatMap(ServerDate.parse),
            contentEditedAt: body.contentEditedAt.flatMap(ServerDate.parse), key: body.key, code: body.code,
            deleteCode: body.deleteCode, contentSha256: body.contentSha256,
            contentMissing: body.contentMissing ?? false)
    }

    private static func error(_ status: Int, _ data: Data) -> SanctuaryError {
        switch (status, (try? JSONDecoder().decode(ProblemBody.self, from: data))?.code) {
        case (_, "list_reset"): .listReset
        case (_, "approval_pending"): .accountPending
        case (_, "access_declined"): .accountDeclined
        case (_, "access_removed"): .accountRemoved
        case (401, _), (403, _): .signInExpired
        case (404, "record_not_found"): .fileNotFound
        case (400, "content_mismatch"): .uploadDamaged
        // A server from before sync.
        case (404, _): .syncNotSupported
        case (_, "user_limit_reached"): .userLimitReached(limitBytes: nil)
        case (_, "server_storage_full"): .serverStorageFull
        case (_, "encryption_required"): .encryptionRequired
        case (_, "wrong_key"): .wrongKey
        case (_, "encryption_in_progress"): .keyChangeUnderWay
        case (413, _): .recordTooLarge
        default: .serverFailed(status: status)
        }
    }
}
