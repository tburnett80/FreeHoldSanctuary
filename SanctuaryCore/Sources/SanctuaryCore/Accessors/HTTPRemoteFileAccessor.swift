import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPRemoteFileAccessor: RemoteFileAccessor {
    private struct FileBody: Decodable {
        let id: UUID
        let name: String
        let contentType: String
        let sizeBytes: Int64
        let sha256: Data
        let uploadedAt: String
        let takenAt: String?
        let groupId: UUID?
        let eraseAt: String?
        let hasThumbnail: Bool?
        let folder: String?
    }

    private struct FoldersBody: Decodable {
        let folders: [String]
    }

    private struct PageBody: Decodable {
        let files: [FileBody]
        let next: UUID?
    }

    private struct ProblemBody: Decodable {
        let code: String?
        let limitBytes: Int64?
        let offsetBytes: Int64?
    }

    private static let offsetHeader = "Upload-Offset"

    private let http: HTTPClient

    private let timeZone: TimeZone

    /// - Parameter timeZone: Decides which day, and so which month, a photo is filed under.
    public init(http: HTTPClient, timeZone: TimeZone = .current) {
        self.http = http
        self.timeZone = timeZone
    }

    public func upload(
        _ file: FileToUpload, from offset: Int64, checksum: FileChecksum, to server: URL, accessToken: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteFile {
        var request = Self.request(Self.address(of: file.id, on: server), accessToken)
        request.httpMethod = "PUT"
        request.setValue(file.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(
            "sha-256=:\(checksum.sha256.base64EncodedString()):", forHTTPHeaderField: "Content-Digest")
        request.setValue(
            "attachment; filename*=UTF-8''\(PercentEncoding.encode(file.name))",
            forHTTPHeaderField: "Content-Disposition")
        if let takenAt = file.takenAt {
            let style = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone)
                .year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .colon)
            request.setValue(takenAt.formatted(style), forHTTPHeaderField: "FreeHold-Taken-At")
        }
        if let groupID = file.groupID {
            request.setValue(groupID.uuidString, forHTTPHeaderField: "FreeHold-Group")
        }
        if let folder = file.folder {
            request.setValue(PercentEncoding.encode(folder), forHTTPHeaderField: "FreeHold-Folder")
        }
        if offset > 0 {
            request.setValue(String(offset), forHTTPHeaderField: Self.offsetHeader)
        }
        #if canImport(Darwin)
        request.allowsExpensiveNetworkAccess = !file.unmeteredOnly
        #endif

        let (data, status) = try await http.upload(file.url, for: request, progress: progress)
        guard status == 200 || status == 201 else {
            throw Self.error(status, data)
        }
        return try Self.file(from: Self.decode(FileBody.self, data))
    }

    public func uploadOffset(of id: UUID, on server: URL, accessToken: String) async throws -> Int64 {
        var request = Self.request(Self.address(of: id, on: server).appending(path: "upload"), accessToken)
        request.httpMethod = "HEAD"
        let (status, offset) = try await http.head(for: request, reading: Self.offsetHeader)
        switch status {
        case 200, 204: return offset.flatMap { Int64($0) } ?? 0
        // A server from before uploads could be continued.
        case 404, 405: return 0
        default: throw Self.error(status, Data())
        }
    }

    public func list(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage {
        try await page(server.appending(path: "api/v1/files"), after: after, accessToken: accessToken)
    }

    public func folders(on server: URL, accessToken: String) async throws -> [String]? {
        let address = server.appending(path: "api/v1/files/folders")
        let (data, status) = try await http.data(for: Self.request(address, accessToken))
        switch status {
        case 200: return try Self.decode(FoldersBody.self, data).folders
        // A server from before folders.
        case 404, 405: return nil
        default: throw Self.error(status, data)
        }
    }

    public func uploadThumbnail(
        _ picture: Data, sha256: Data, of id: UUID, on server: URL, accessToken: String, unmeteredOnly: Bool
    ) async throws {
        var request = Self.request(Self.address(of: id, on: server).appending(path: "thumbnail"), accessToken)
        request.httpMethod = "PUT"
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.setValue("sha-256=:\(sha256.base64EncodedString()):", forHTTPHeaderField: "Content-Digest")
        request.httpBody = picture
        #if canImport(Darwin)
        request.allowsExpensiveNetworkAccess = !unmeteredOnly
        #endif
        let (data, status) = try await http.data(for: request)
        guard status == 204 else {
            throw Self.error(status, data)
        }
    }

    public func thumbnail(of id: UUID, on server: URL, accessToken: String, unmeteredOnly: Bool) async throws -> Data? {
        var request = Self.request(Self.address(of: id, on: server).appending(path: "thumbnail"), accessToken)
        #if canImport(Darwin)
        request.allowsExpensiveNetworkAccess = !unmeteredOnly
        #endif
        let (data, status) = try await http.data(for: request)
        switch status {
        case 200: return data
        case 404: return nil
        default: throw Self.error(status, data)
        }
    }

    public func listDeleted(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage {
        try await page(Self.deleted(on: server), after: after, accessToken: accessToken)
    }

    private func page(_ list: URL, after: UUID?, accessToken: String) async throws -> RemoteFilePage {
        var address = list
        if let after {
            address.append(queryItems: [URLQueryItem(name: "after", value: after.uuidString)])
        }
        let (data, status) = try await http.data(for: Self.request(address, accessToken))
        guard status == 200 else {
            throw Self.error(status, data)
        }
        let page = try Self.decode(PageBody.self, data)
        return RemoteFilePage(files: try page.files.map(Self.file), next: page.next)
    }

    public func download(
        id: UUID, from server: URL, accessToken: String, to destination: URL, unmeteredOnly: Bool
    ) async throws {
        var request = Self.request(Self.address(of: id, on: server), accessToken)
        request.allowsExpensiveNetworkAccess = !unmeteredOnly
        let status = try await http.download(for: request, to: destination)
        guard status == 200 else {
            throw Self.error(status, Data())
        }
    }

    public func delete(id: UUID, from server: URL, accessToken: String) async throws {
        try await send("DELETE", Self.address(of: id, on: server), accessToken, accepting: [204, 404])
    }

    public func restore(id: UUID, on server: URL, accessToken: String) async throws {
        let address = Self.address(of: id, on: server).appending(path: "restore")
        try await send("POST", address, accessToken, accepting: [204])
    }

    public func erase(id: UUID, from server: URL, accessToken: String) async throws {
        let address = Self.deleted(on: server).appending(path: id.uuidString)
        try await send("DELETE", address, accessToken, accepting: [204, 404])
    }

    public func emptyDeleted(on server: URL, accessToken: String) async throws {
        try await send("DELETE", Self.deleted(on: server), accessToken, accepting: [204])
    }

    private func send(_ method: String, _ address: URL, _ accessToken: String, accepting: Set<Int>) async throws {
        var request = Self.request(address, accessToken)
        request.httpMethod = method
        let (data, status) = try await http.data(for: request)
        guard accepting.contains(status) else {
            throw Self.error(status, data)
        }
    }

    private static func deleted(on server: URL) -> URL {
        server.appending(path: "api/v1/files/deleted")
    }

    private static func address(of id: UUID, on server: URL) -> URL {
        server.appending(path: "api/v1/files/\(id.uuidString)")
    }

    private static func request(_ address: URL, _ accessToken: String) -> URLRequest {
        var request = URLRequest(url: address)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func decode<Body: Decodable>(_ type: Body.Type, _ data: Data) throws -> Body {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw SanctuaryError.notAFreeHoldServer
        }
    }

    private static func file(from body: FileBody) throws -> RemoteFile {
        guard let uploadedAt = date(from: body.uploadedAt) else {
            throw SanctuaryError.notAFreeHoldServer
        }
        return RemoteFile(
            id: body.id, name: body.name, contentType: body.contentType, sizeBytes: body.sizeBytes,
            sha256: body.sha256, uploadedAt: uploadedAt, takenAt: body.takenAt.flatMap(date),
            // The text starts with the date where the photo was taken.
            takenMonth: body.takenAt.map { String($0.prefix(7)) }, groupID: body.groupId,
            eraseAt: body.eraseAt.flatMap(date), hasThumbnail: body.hasThumbnail, folder: body.folder)
    }

    /// The server sends up to seven decimals, which the system parser does not accept. Whole seconds are enough.
    private static func date(from text: String) -> Date? {
        let wholeSeconds = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return try? Date(wholeSeconds, strategy: .iso8601)
    }

    private static func error(_ status: Int, _ body: Data) -> SanctuaryError {
        let problem = try? JSONDecoder().decode(ProblemBody.self, from: body)
        return switch (status, problem?.code) {
        case (401, _), (403, _): .signInExpired
        case (404, _): .fileNotFound
        // A proxy in front of the server can also refuse a large file, without a code.
        case (413, _): .fileTooLarge(limitBytes: problem?.limitBytes)
        case (_, "user_limit_reached"): .userLimitReached(limitBytes: problem?.limitBytes)
        case (_, "server_storage_full"): .serverStorageFull
        case (_, "invalid_folder"): .invalidFolder
        case (_, "folder_unavailable"): .folderUnavailable
        // The same id with other content means that the local copy changed between two tries.
        case (_, "content_mismatch"), (_, "id_in_use"): .uploadDamaged
        case (_, "upload_in_progress"): .uploadInProgress
        case (_, "offset_mismatch"): .uploadOffsetMismatch(offset: problem?.offsetBytes ?? 0)
        default: .serverFailed(status: status)
        }
    }
}
