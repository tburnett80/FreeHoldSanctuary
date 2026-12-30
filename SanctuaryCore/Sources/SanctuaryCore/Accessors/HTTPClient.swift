import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends requests for the HTTP accessors and turns network errors into `SanctuaryError`.
public struct HTTPClient: Sendable {
    private let session: URLSession

    /// Keeps nothing on disk: no cache, cookies or stored credentials.
    public init(configuration: URLSessionConfiguration = .ephemeral) {
        session = URLSession(configuration: configuration)
    }

    #if canImport(Darwin)
    private var background: BackgroundUploads?

    /// Files are sent through `background`, so they keep going after the app is left.
    public init(background: BackgroundUploads) {
        self.init()
        self.background = background
    }
    #endif

    func data(for request: URLRequest) async throws -> (Data, Int) {
        try await send {
            let (body, response) = try await session.data(for: request)
            return (body, try status(of: response))
        }
    }

    /// The body, the status, and those of the named headers that the answer has.
    func data(for request: URLRequest, reading names: [String]) async throws -> (Data, Int, [String: String]) {
        try await send {
            let (body, response) = try await session.data(for: request)
            let answer = response as? HTTPURLResponse
            let headers = names.compactMap { name in answer?.value(forHTTPHeaderField: name).map { (name, $0) } }
            return (body, try status(of: response), Dictionary(headers, uniquingKeysWith: { first, _ in first }))
        }
    }

    /// The status, and one header of an answer without a body.
    func head(for request: URLRequest, reading header: String) async throws -> (Int, String?) {
        try await send {
            let (_, response) = try await session.data(for: request)
            return (try status(of: response), (response as? HTTPURLResponse)?.value(forHTTPHeaderField: header))
        }
    }

    func upload(
        _ file: URL, for request: URLRequest, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (Data, Int) {
        try await send {
            #if canImport(Darwin)
            if let background {
                let (body, response) = try await background.send(file, for: request, progress: progress)
                return (body, try status(of: response))
            }
            #endif
            let (body, response) = try await session.upload(
                for: request, fromFile: file, delegate: UploadProgress(report: progress))
            return (body, try status(of: response))
        }
    }

    /// Writes the body to `destination` when the status is 200.
    func download(for request: URLRequest, to destination: URL) async throws -> Int {
        let (file, code) = try await send {
            let (file, response) = try await session.download(for: request)
            return (file, try status(of: response))
        }
        defer { try? FileManager.default.removeItem(at: file) }
        if code == 200 {
            do {
                try FileManager.default.moveItem(at: file, to: destination)
            } catch {
                throw SanctuaryError.deviceStorage
            }
        }
        return code
    }

    private func send<Result>(_ work: () async throws -> Result) async throws -> Result {
        do {
            return try await work()
        } catch let error as SanctuaryError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw SanctuaryError.unreachable
        }
    }

    private func status(of response: URLResponse) throws -> Int {
        guard let response = response as? HTTPURLResponse else {
            throw SanctuaryError.unreachable
        }
        return response.statusCode
    }
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate {
    private let report: @Sendable (Double) -> Void

    init(report: @escaping @Sendable (Double) -> Void) {
        self.report = report
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        if totalBytesExpectedToSend > 0 {
            report(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
        }
    }
}
