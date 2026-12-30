import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(Darwin)
/// With an ordinary configuration, as a background one needs an app to report to.
@Suite struct BackgroundUploadsTests {
    private let folder = TemporaryFolder()

    private func client(_ status: Int?, _ body: String) throws -> (HTTPClient, URLRequest, URL) {
        let host = "u\(UUID().uuidString.lowercased()).test"
        StubProtocol.answers.change { $0[host] = { _ in status.map { ($0, body) } } }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let uploads = BackgroundUploads(configuration: configuration, folder: folder.url.appending(path: "held"))
        var request = URLRequest(url: URL(string: "https://\(host)/file")!)
        request.httpMethod = "PUT"
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let file = folder.url.appending(path: "copy")
        try Data("content".utf8).write(to: file)
        return (HTTPClient(background: uploads), request, file)
    }

    @Test func upload_Answered_GivesTheBodyAndKeepsNothing() async throws {
        let (http, request, file) = try client(201, "stored")
        let (body, status) = try await http.upload(file, for: request) { _ in }
        #expect(status == 201 && body == Data("stored".utf8))
        #expect(folder.fileCount == 1)
    }

    @Test func upload_ConnectionLost_IsUnreachable() async throws {
        let (http, request, file) = try client(nil, "")
        await #expect(throws: SanctuaryError.unreachable) { _ = try await http.upload(file, for: request) { _ in } }
        #expect(folder.fileCount == 1)
    }

    @Test func upload_FileThatIsGone_IsADeviceProblem() async throws {
        let (http, request, _) = try client(201, "")
        await #expect(throws: SanctuaryError.deviceStorage) {
            _ = try await http.upload(folder.url.appending(path: "gone"), for: request) { _ in }
        }
    }
}
#endif
