import Foundation
import Network
import SanctuaryCore

/// Asks the system what kind of connection the device has now.
struct PathNetworkAccessor: NetworkAccessor {
    func isExpensive() async -> Bool {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        return await withCheckedContinuation { continuation in
            monitor.pathUpdateHandler = { [weak monitor] path in
                // Only the first answer is wanted. Updates arrive one at a time on this queue.
                monitor?.pathUpdateHandler = nil
                continuation.resume(returning: path.isExpensive)
            }
            monitor.start(queue: DispatchQueue(label: "network"))
        }
    }
}
