import Foundation
import Testing

@testable import SanctuaryCore

/// `ToyCrypto`, with a real HMAC-SHA-256, which scrypt's published results are made with.
private struct HmacCrypto: CryptoPrimitives {
    private let toy = ToyCrypto()
    func publicKey(of privateKey: Data) throws -> Data { try toy.publicKey(of: privateKey) }
    func sharedSecret(of privateKey: Data, with publicKey: Data) throws -> Data {
        try toy.sharedSecret(of: privateKey, with: publicKey)
    }
    func deriveKey(from secret: Data, salt: Data, info: Data, bytes: Int) -> Data {
        toy.deriveKey(from: secret, salt: salt, info: info, bytes: bytes)
    }
    func authenticate(_ data: Data, key: Data) -> Data {
        var block = [UInt8](key.count > 64 ? key.testSha256 : key)
        block += [UInt8](repeating: 0, count: 64 - block.count)
        let inner = (Data(block.map { $0 ^ 0x36 }) + data).testSha256
        return (Data(block.map { $0 ^ 0x5c }) + inner).testSha256
    }
    func seal(_ plaintext: Data, key: Data, nonce: Data) throws -> Data {
        try toy.seal(plaintext, key: key, nonce: nonce)
    }
    func open(_ sealed: Data, key: Data, nonce: Data) throws -> Data { try toy.open(sealed, key: key, nonce: nonce) }
}

private func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

@Suite struct ScryptTests {
    // RFC 7914, section 12.
    @Test func key_PublishedExamples_Match() {
        let first = Scrypt.key(password: Data(), salt: Data(), n: 16, r: 1, p: 1, bytes: 64, crypto: HmacCrypto())
        let second = Scrypt.key(
            password: Data("password".utf8), salt: Data("NaCl".utf8), n: 1024, r: 8, p: 16, bytes: 64,
            crypto: HmacCrypto())
        #expect(hex(first) == "77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442"
            + "fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906")
        #expect(hex(second) == "fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b373162"
            + "2eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640")
    }
}

@Suite struct KeyBackupEngineTests {
    private let engine = DefaultKeyBackupEngine(crypto: HmacCrypto(), workFactor: 4)
    private let key = AgeIdentity(secret: Data((1...32).map { $0 })).text

    private func read(_ backup: String, _ password: String = "") throws -> String {
        try engine.identity(in: Data(backup.utf8), password: password)
    }

    @Test func backup_WithoutAPassword_IsAKeyFile() throws {
        let backup = try engine.backup(identity: key, publicKey: "age1me", password: "")
        #expect(backup == "# FreeHold private key. Anyone who has it can read your backup.\n# public key: age1me\n"
            + "\(key)\n")
        #expect(!KeyBackup.isProtected(Data(backup.utf8)))
        #expect(try read(backup) == key)
        #expect(try read(backup.replacingOccurrences(of: "\n", with: "")) == key)
    }

    @Test func backup_WithAPassword_OpensOnlyWithIt_AlsoWithoutItsLineBreaks() throws {
        let backup = try engine.backup(identity: key, publicKey: "age1me", password: "correct horse")

        #expect(backup.hasPrefix("-----BEGIN AGE ENCRYPTED FILE-----\n") && !backup.contains(key))
        #expect(KeyBackup.isProtected(Data(backup.utf8)))
        #expect(try read(backup, "correct horse") == key)
        #expect(try read(backup.replacingOccurrences(of: "\n", with: ""), "correct horse") == key)
        // As `age -p` writes it without armor.
        #expect(try engine.identity(in: KeyBackup.binary(Data(backup.utf8)), password: "correct horse") == key)
        #expect(throws: SanctuaryError.passwordNeeded) { try read(backup) }
        #expect(throws: SanctuaryError.wrongPassword) { try read(backup, "correct house") }
    }

    @Test func identity_NotABackup_Fails() throws {
        #expect(throws: SanctuaryError.invalidKey) { try read("hello") }
        #expect(throws: SanctuaryError.invalidKey) { try read("-----BEGIN AGE ENCRYPTED FILE-----\nYWdl", "x") }
        #expect(throws: SanctuaryError.wrongPassword) {
            try read(KeyBackup.armor(Data("age-encryption.org/v1\nrubbish".utf8)), "x")
        }
    }

    @Test(arguments: [" 19\n", " 04\n", " 0\n", " 40\n"])
    func identity_WorkFactorOutOfBounds_IsNotTried(factor: String) throws {
        let backup = try engine.backup(identity: key, publicKey: "age1me", password: "pw")
        var sealed = try KeyBackup.binary(Data(backup.utf8))
        let found = try #require(sealed.range(of: Data(" 4\n".utf8)))
        sealed.replaceSubrange(found, with: Data(factor.utf8))

        #expect(throws: SanctuaryError.wrongPassword) { try engine.identity(in: sealed, password: "pw") }
    }
}
