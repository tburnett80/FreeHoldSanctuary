import Foundation

/// An `age` X25519 private key, "AGE-SECRET-KEY-1...". Whoever has it can read everything encrypted for it.
public struct AgeIdentity: Equatable, Sendable {
    let secret: Data

    private static let prefix = "age-secret-key-"
    /// Of the prefix, the separator, 32 bytes and the checksum.
    private static let textLength = 74

    init(secret: Data) {
        self.secret = secret
    }

    /// Reads a key, alone or in a key file as `age-keygen` writes them. A pasted file may have lost its line breaks,
    /// as a single-line field drops them, so the key is found wherever it is in the text.
    public init?(_ text: String) {
        var rest = Substring(text)
        while let found = rest.range(of: Self.prefix + "1", options: .caseInsensitive) {
            let word = String(rest[found.lowerBound...].prefix(Self.textLength))
            if let secret = Bech32.decode(word, prefix: Self.prefix), secret.count == 32 {
                self.secret = secret
                return
            }
            rest = rest[found.upperBound...]
        }
        return nil
    }

    public var text: String { Bech32.encode(secret, prefix: Self.prefix).uppercased() }

    public static func random() -> AgeIdentity {
        AgeIdentity(secret: Data.random(count: 32))
    }

    public func recipient(_ crypto: any CryptoPrimitives) throws -> AgeRecipient {
        AgeRecipient(key: try crypto.publicKey(of: secret))
    }
}

/// An `age` X25519 public key, "age1...".
public struct AgeRecipient: Equatable, Sendable {
    let key: Data

    init(key: Data) {
        self.key = key
    }

    public init?(_ text: String) {
        guard let key = Bech32.decode(text, prefix: "age"), key.count == 32 else { return nil }
        self.key = key
    }

    public var text: String { Bech32.encode(key, prefix: "age") }
}

extension Data {
    /// From the system's secure random generator.
    static func random(count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}
