import Foundation

/// Writes and reads the backup of a private key: a key file as `age-keygen` writes one, so that the `age` tool takes it
/// as it is, or that file locked to a password in `age`'s own way.
public protocol KeyBackupEngine: Sendable {
    /// The backup of a key, as text. With a password, it is of no use without it.
    func backup(identity: String, publicKey: String, password: String) throws -> String
    /// The private key in a backup that was pasted or opened. It may have lost its line breaks.
    func identity(in backup: Data, password: String) throws -> String
}

public enum KeyBackup {
    private static let begin = "-----BEGIN AGE ENCRYPTED FILE-----"
    private static let end = "-----END AGE ENCRYPTED FILE-----"

    /// Whether reading a backup takes a password.
    public static func isProtected(_ backup: Data) -> Bool {
        backup.starts(with: Data(AgeFormat.version.utf8)) || backup.range(of: Data(begin.utf8)) != nil
    }

    static func armor(_ data: Data) -> String {
        let text = data.base64EncodedString()
        var lines = [begin]
        var rest = Substring(text)
        while !rest.isEmpty {
            lines.append(String(rest.prefix(64)))
            rest = rest.dropFirst(64)
        }
        return (lines + [end]).joined(separator: "\n") + "\n"
    }

    /// The bytes of an armored file, or `backup` itself when it is not armored.
    static func binary(_ backup: Data) throws -> Data {
        guard let start = backup.range(of: Data(begin.utf8)) else { return backup }
        guard let stop = backup.range(of: Data(end.utf8), in: start.upperBound..<backup.endIndex),
            let text = String(data: backup[start.upperBound..<stop.lowerBound], encoding: .utf8),
            let data = Data(base64Encoded: String(text.filter { !$0.isWhitespace }))
        else { throw SanctuaryError.invalidKey }
        return data
    }
}

public struct DefaultKeyBackupEngine: KeyBackupEngine {
    /// `age` writes 18, which takes 256 MB. 17 takes half that, and still makes each guess costly.
    static let workFactor = 17
    /// The most this reads, so that a file cannot ask for more memory than a phone has.
    static let maxWorkFactor = 18

    private let crypto: any CryptoPrimitives
    private let workFactor: Int

    public init(crypto: any CryptoPrimitives, workFactor: Int? = nil) {
        self.crypto = crypto
        self.workFactor = workFactor ?? Self.workFactor
    }

    public func backup(identity: String, publicKey: String, password: String) throws -> String {
        let file = "# FreeHold private key. Anyone who has it can read your backup.\n# public key: \(publicKey)\n"
            + "\(identity)\n"
        guard !password.isEmpty else { return file }
        let salt = Data.random(count: 16)
        let fileKey = Data.random(count: 16)
        let wrapKey = Self.wrapKey(password, salt: salt, workFactor: workFactor, crypto)
        let wrapped = try crypto.seal(fileKey, key: wrapKey, nonce: Data(count: 12))
        var encryptor = AgeEncryptor(
            stanza: "-> scrypt \(AgeFormat.base64(salt)) \(workFactor)\n\(AgeFormat.base64(wrapped))\n",
            fileKey: fileKey, nonce: .random(count: 16), crypto: crypto)
        var sealed = Data()
        try encryptor.update(Data(file.utf8)) { sealed.append($0) }
        try encryptor.finish { sealed.append($0) }
        return KeyBackup.armor(sealed)
    }

    public func identity(in backup: Data, password: String) throws -> String {
        var file = backup
        if KeyBackup.isProtected(backup) {
            guard !password.isEmpty else { throw SanctuaryError.passwordNeeded }
            file = try open(KeyBackup.binary(backup), password: password)
        }
        guard let identity = String(data: file, encoding: .utf8).flatMap({ AgeIdentity($0) }) else {
            throw SanctuaryError.invalidKey
        }
        return identity.text
    }

    /// Opens a file locked to a password.
    func open(_ sealed: Data, password: String) throws -> Data {
        let crypto = crypto
        var decryptor = AgeDecryptor(crypto: crypto) { lines in
            // A password is only ever the one thing a file is locked to.
            let words = lines.count == 4 ? lines[1].split(separator: " ") : []
            guard words.count == 4, words[0] == "->", words[1] == "scrypt",
                let salt = AgeFormat.data(base64: words[2]), salt.count == 16,
                let workFactor = Int(words[3]), (1...Self.maxWorkFactor).contains(workFactor),
                String(workFactor) == words[3],
                let wrapped = AgeFormat.data(base64: lines[2]), wrapped.count == 32,
                let fileKey = try? crypto.open(
                    wrapped, key: Self.wrapKey(password, salt: salt, workFactor: workFactor, crypto),
                    nonce: Data(count: 12)),
                fileKey.count == 16
            else { return nil }
            return fileKey
        }
        var opened = Data()
        do {
            try decryptor.update(sealed) { opened.append($0) }
            try decryptor.finish { opened.append($0) }
        } catch SanctuaryError.decryptionFailed {
            throw SanctuaryError.wrongPassword
        }
        return opened
    }

    private static func wrapKey(
        _ password: String, salt: Data, workFactor: Int, _ crypto: any CryptoPrimitives
    ) -> Data {
        Scrypt.key(
            password: Data(password.utf8), salt: Data("age-encryption.org/v1/scrypt".utf8) + salt, n: 1 << workFactor,
            r: 8, p: 1, bytes: 32, crypto: crypto)
    }
}
