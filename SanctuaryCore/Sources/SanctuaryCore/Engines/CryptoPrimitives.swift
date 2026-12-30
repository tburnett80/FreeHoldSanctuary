import Foundation

/// The primitives the `age` format is built from. All keys and secrets are raw bytes.
public protocol CryptoPrimitives: Sendable {
    /// The X25519 public key of a private key.
    func publicKey(of privateKey: Data) throws -> Data
    /// The X25519 shared secret. Throws for a public key that gives none.
    func sharedSecret(of privateKey: Data, with publicKey: Data) throws -> Data
    /// HKDF with SHA-256.
    func deriveKey(from secret: Data, salt: Data, info: Data, bytes: Int) -> Data
    /// HMAC with SHA-256.
    func authenticate(_ data: Data, key: Data) -> Data
    /// ChaCha20-Poly1305. Returns the ciphertext followed by its 16-byte tag.
    func seal(_ plaintext: Data, key: Data, nonce: Data) throws -> Data
    /// Opens what `seal` returned. Throws when it is not intact or the key is another one.
    func open(_ sealed: Data, key: Data, nonce: Data) throws -> Data
}

#if canImport(CryptoKit)
import CryptoKit

/// Apple's implementations. Linux has none built in, so what needs them is tested on a Mac.
public struct CryptoKitPrimitives: CryptoPrimitives {
    public init() {}

    public func publicKey(of privateKey: Data) throws -> Data {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey).publicKey.rawRepresentation
    }

    public func sharedSecret(of privateKey: Data, with publicKey: Data) throws -> Data {
        let secret = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
            .sharedSecretFromKeyAgreement(with: .init(rawRepresentation: publicKey))
        return secret.withUnsafeBytes { Data($0) }
    }

    public func deriveKey(from secret: Data, salt: Data, info: Data, bytes: Int) -> Data {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret), salt: salt, info: info, outputByteCount: bytes
        ).withUnsafeBytes { Data($0) }
    }

    public func authenticate(_ data: Data, key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    public func seal(_ plaintext: Data, key: Data, nonce: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plaintext, using: SymmetricKey(data: key), nonce: .init(data: nonce))
        var sealed = Data(capacity: box.ciphertext.count + box.tag.count)
        sealed.append(box.ciphertext)
        sealed.append(box.tag)
        return sealed
    }

    public func open(_ sealed: Data, key: Data, nonce: Data) throws -> Data {
        let box = try ChaChaPoly.SealedBox(
            nonce: .init(data: nonce), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        return try ChaChaPoly.open(box, using: SymmetricKey(data: key))
    }
}
#endif
