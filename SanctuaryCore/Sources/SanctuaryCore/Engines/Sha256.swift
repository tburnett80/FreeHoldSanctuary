import Foundation

public protocol Sha256Hasher {
    mutating func update(_ data: Data)
    func digest() -> Data
}

public typealias MakeSha256 = @Sendable () -> any Sha256Hasher

#if canImport(CryptoKit)
import CryptoKit

/// Apple's implementation. Linux has none built in, so the tests there bring their own.
public struct CryptoKitSha256: Sha256Hasher {
    private var hash = SHA256()

    public init() {}

    public mutating func update(_ data: Data) {
        hash.update(data: data)
    }

    public func digest() -> Data {
        Data(hash.finalize())
    }
}
#endif
