import Foundation

/// Tries work again after temporary problems, waiting longer each time. Anything else is thrown at once.
public protocol RetryEngine: Sendable {
    /// `onWait` hears how many seconds pass before the next try.
    func perform<Value: Sendable>(
        onWait: @Sendable (Int) -> Void, _ work: () async throws -> Value
    ) async throws -> Value
}

public struct DefaultRetryEngine: RetryEngine {
    /// The waits before the second, third and fourth try.
    static let delays = [2, 8, 30]

    private let sleep: @Sendable (Duration) async throws -> Void

    public init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    public func perform<Value: Sendable>(
        onWait: @Sendable (Int) -> Void, _ work: () async throws -> Value
    ) async throws -> Value {
        for seconds in Self.delays {
            do {
                return try await work()
            } catch let error as SanctuaryError where Self.isTemporary(error) {
                onWait(seconds)
                try await sleep(.seconds(seconds))
            }
        }
        return try await work()
    }

    public static func isTemporary(_ error: SanctuaryError) -> Bool {
        switch error {
        case .unreachable, .uploadDamaged, .downloadDamaged, .photoUnavailable: true
        case .uploadInProgress, .uploadOffsetMismatch: true
        case .serverFailed(let status): status >= 500 || status == 408 || status == 429
        default: false
        }
    }
}
