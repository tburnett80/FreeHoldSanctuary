import Foundation

#if canImport(Darwin)
/// Sends files through a URL session that iOS keeps going after the app is left or closed. Such a session only
/// reports to its delegate, so this turns those reports back into one answer for each send.
public final class BackgroundUploads: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Waiting {
        var body = Data()
        let progress: @Sendable (Double) -> Void
        let answer: CheckedContinuation<(Data, URLResponse), any Error>
    }

    /// The files being sent are held here, away from the temporary copies that are cleared at each launch.
    private let folder: URL
    private let lock = NSLock()
    private var waiting: [Int: Waiting] = [:]
    private var finished: [CheckedContinuation<Void, Never>] = []
    private var session: URLSession!

    public init(configuration: URLSessionConfiguration, folder: URL) {
        self.folder = folder
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        dropOld()
    }

    /// The configuration that keeps sending while the app is not running.
    public static func configuration(identifier: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        // Long enough to get through a night away from Wi-Fi. What arrived is kept, so nothing is lost after that.
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return configuration
    }

    func send(
        _ file: URL, for request: URLRequest, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (Data, URLResponse) {
        let held = folder.appending(path: UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Another name for the same content, so it takes no room and outlives the caller's copy.
            try FileManager.default.linkItem(at: file, to: held)
        } catch {
            throw SanctuaryError.deviceStorage
        }
        let task = session.uploadTask(with: request, fromFile: held)
        task.taskDescription = held.lastPathComponent
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { answer in
                lock.withLock { waiting[task.taskIdentifier] = Waiting(progress: progress, answer: answer) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Waits until iOS has delivered what happened while the app was away.
    public func eventsDelivered() async {
        await withCheckedContinuation { continuation in
            lock.withLock { finished.append(continuation) }
        }
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        let progress = lock.withLock { waiting[task.taskIdentifier]?.progress }
        progress?(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { waiting[dataTask.taskIdentifier]?.body.append(data) }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let held = task.taskDescription {
            try? FileManager.default.removeItem(at: folder.appending(path: held))
        }
        // No one waits for a send that an earlier run of the app started. The next backup sees what arrived.
        guard let done = lock.withLock({ waiting.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let error {
            done.answer.resume(throwing: error)
        } else if let response = task.response {
            done.answer.resume(returning: (done.body, response))
        } else {
            done.answer.resume(throwing: URLError(.badServerResponse))
        }
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let resumed = lock.withLock {
            defer { finished = [] }
            return finished
        }
        resumed.forEach { $0.resume() }
    }

    /// A file held for longer than a send may take belongs to one that will not report any more.
    private func dropOld() {
        let limit = Date(timeIntervalSinceNow: -2 * 24 * 60 * 60)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.attributeModificationDateKey])) ?? []
        for file in files {
            let linked = try? file.resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate
            if let linked, linked < limit {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
#endif
