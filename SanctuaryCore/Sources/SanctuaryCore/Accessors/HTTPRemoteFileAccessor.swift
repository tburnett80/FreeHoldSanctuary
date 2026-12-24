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
    }

    private struct PageBody: Decodable {
        let files: [FileBody]
        let next: UUID?
    }

    private struct ProblemBody: Decodable {
        let code: String?
        let limitBytes: Int64?
    }

    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    public func upload(
        _ file: FileToUpload, checksum: FileChecksum, to server: URL, accessToken: String,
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

        let (data, status) = try await http.upload(file.url, for: request, progress: progress)
        guard status == 200 || status == 201 else {
            throw Self.error(status, data)
        }
        return try Self.file(from: Self.decode(FileBody.self, data))
    }

    public func list(after: UUID?, on server: URL, accessToken: String) async throws -> RemoteFilePage {
        var address = server.appending(path: "api/v1/files")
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

    public func download(id: UUID, from server: URL, accessToken: String, to destination: URL) async throws {
        let status = try await http.download(
            for: Self.request(Self.address(of: id, on: server), accessToken), to: destination)
        guard status == 200 else {
            throw Self.error(status, Data())
        }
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
            sha256: body.sha256, uploadedAt: uploadedAt)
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
        // The same id with other content means that the local copy changed between two tries.
        case (_, "content_mismatch"), (_, "id_in_use"): .uploadDamaged
        default: .serverFailed(status: status)
        }
    }
}
