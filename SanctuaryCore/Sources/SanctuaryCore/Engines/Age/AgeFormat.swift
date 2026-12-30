import Foundation

/// The `age` encryption format (age-encryption.org/v1) with X25519 recipients, so the files open with any `age` tool.
/// Both directions take their input in pieces and give their output in pieces, so a file is never held whole.
public enum AgeFormat {
    static let chunkBytes = 64 * 1024
    static let tagBytes = 16
    static let nonceBytes = 16
    static let maxHeaderBytes = 64 * 1024
    static let version = "age-encryption.org/v1"
    static let wrapInfo = Data("age-encryption.org/v1/X25519".utf8)

    /// The random values of one encrypted file. They are only ever set for content that is the same each time.
    public struct Secrets: Sendable {
        let fileKey: Data
        let ephemeralKey: Data
        let nonce: Data

        public init(fileKey: Data, ephemeralKey: Data, nonce: Data) {
            self.fileKey = fileKey
            self.ephemeralKey = ephemeralKey
            self.nonce = nonce
        }

        public static func random() -> Secrets {
            Secrets(fileKey: .random(count: 16), ephemeralKey: .random(count: 32), nonce: .random(count: 16))
        }
    }

    static func base64(_ data: Data) -> String {
        String(data.base64EncodedString().prefix { $0 != "=" })
    }

    static func data(base64 text: Substring) -> Data? {
        guard !text.contains("="), text.count % 4 != 1 else { return nil }
        let decoded = Data(base64Encoded: String(text) + String(repeating: "=", count: (4 - text.count % 4) % 4))
        // Only the one way of writing those bytes is taken, so no header can be altered and still be read.
        guard let decoded, base64(decoded) == String(text) else { return nil }
        return decoded
    }

    /// 11 bytes of big-endian chunk number, then whether it is the last chunk.
    static func chunkNonce(_ number: UInt64, isLast: Bool) -> Data {
        var nonce = Data(count: 12)
        for byte in 0..<8 {
            nonce[10 - byte] = UInt8(truncatingIfNeeded: number >> UInt64(8 * byte))
        }
        nonce[11] = isLast ? 1 : 0
        return nonce
    }

    /// Whether a header's lines, from the version to the closing "---", are written as the format says. Each
    /// recipient is a line "-> name arguments" and then its body in base64, 64 characters to a line and the last one
    /// shorter.
    static func isWellFormed(_ lines: [Substring]) -> Bool {
        guard lines.count >= 2, lines.last == "---" else { return false }
        var index = 1
        while index < lines.count - 1 {
            let words = lines[index].split(separator: " ", omittingEmptySubsequences: false)
            guard words.count >= 2, words[0] == "->",
                words.dropFirst().allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (33...126).contains($0) } })
            else { return false }
            index += 1
            var ended = false
            while !ended {
                // An empty body still has its line.
                guard index < lines.count - 1, lines[index].utf8.count <= 64, data(base64: lines[index]) != nil
                else { return false }
                ended = lines[index].utf8.count < 64
                index += 1
            }
        }
        // There has to be someone it is for.
        return lines.count > 2
    }

    static func headerKey(_ fileKey: Data, _ crypto: any CryptoPrimitives) -> Data {
        crypto.deriveKey(from: fileKey, salt: Data(), info: Data("header".utf8), bytes: 32)
    }

    static func payloadKey(_ fileKey: Data, nonce: Data, _ crypto: any CryptoPrimitives) -> Data {
        crypto.deriveKey(from: fileKey, salt: nonce, info: Data("payload".utf8), bytes: 32)
    }
}

/// Encrypts one file: `update` for each piece of it, then `finish`.
public struct AgeEncryptor {
    private let crypto: any CryptoPrimitives
    fileprivate let start: Data
    private let key: Data
    private var startSent = false
    private var waiting = Data()
    private var number: UInt64 = 0

    public init(
        recipient: AgeRecipient, crypto: any CryptoPrimitives, secrets: AgeFormat.Secrets = .random()
    ) throws {
        let share = try crypto.publicKey(of: secrets.ephemeralKey)
        let wrapKey = crypto.deriveKey(
            from: try crypto.sharedSecret(of: secrets.ephemeralKey, with: recipient.key),
            salt: share + recipient.key, info: AgeFormat.wrapInfo, bytes: 32)
        let wrapped = try crypto.seal(secrets.fileKey, key: wrapKey, nonce: Data(count: 12))
        self.init(
            stanza: "-> X25519 \(AgeFormat.base64(share))\n\(AgeFormat.base64(wrapped))\n", fileKey: secrets.fileKey,
            nonce: secrets.nonce, crypto: crypto)
    }

    /// `stanza` is the header's lines that lock the file key to whoever the file is for.
    init(stanza: String, fileKey: Data, nonce: Data, crypto: any CryptoPrimitives) {
        self.crypto = crypto
        var header = "\(AgeFormat.version)\n\(stanza)---"
        let mac = crypto.authenticate(Data(header.utf8), key: AgeFormat.headerKey(fileKey, crypto))
        header += " \(AgeFormat.base64(mac))\n"
        start = Data(header.utf8) + nonce
        key = AgeFormat.payloadKey(fileKey, nonce: nonce, crypto)
    }

    public mutating func update(_ data: Data, emit: (Data) throws -> Void) throws {
        try sendStart(emit)
        waiting.append(data)
        var used = 0
        // A full chunk is only sent once more follows, because the last one is marked.
        while waiting.count - used > AgeFormat.chunkBytes {
            try send(piece(used, AgeFormat.chunkBytes), isLast: false, emit)
            used += AgeFormat.chunkBytes
        }
        if used > 0 {
            waiting = piece(used, waiting.count - used)
        }
    }

    public mutating func finish(emit: (Data) throws -> Void) throws {
        try sendStart(emit)
        try send(waiting, isLast: true, emit)
        waiting = Data()
    }

    private func piece(_ offset: Int, _ count: Int) -> Data {
        let from = waiting.startIndex + offset
        return Data(waiting[from..<from + count])
    }

    private mutating func sendStart(_ emit: (Data) throws -> Void) throws {
        guard !startSent else { return }
        startSent = true
        try emit(start)
    }

    private mutating func send(_ chunk: Data, isLast: Bool, _ emit: (Data) throws -> Void) throws {
        try emit(try crypto.seal(chunk, key: key, nonce: AgeFormat.chunkNonce(number, isLast: isLast)))
        number += 1
    }
}

/// Decrypts one file: `update` for each piece of it, then `finish`, which fails when it was cut short. What `update`
/// gives out is authentic, but only after `finish` is it known to be all of it.
public struct AgeDecryptor {
    /// Finds the file key in a header's lines, when the file is for the holder.
    private let unlock: @Sendable ([Substring]) -> Data?
    private let crypto: any CryptoPrimitives
    private var waiting = Data()
    private var key: Data?
    private var number: UInt64 = 0

    public init(identity: AgeIdentity, crypto: any CryptoPrimitives) {
        self.init(crypto: crypto) { Self.fileKey(in: $0, for: identity, crypto) }
    }

    init(crypto: any CryptoPrimitives, unlock: @escaping @Sendable ([Substring]) -> Data?) {
        self.unlock = unlock
        self.crypto = crypto
    }

    public mutating func update(_ data: Data, emit: (Data) throws -> Void) throws {
        waiting.append(data)
        if key == nil, !(try readHeader()) {
            return
        }
        let sealedBytes = AgeFormat.chunkBytes + AgeFormat.tagBytes
        var used = 0
        while waiting.count - used > sealedBytes {
            let from = waiting.startIndex + used
            try emit(try openChunk(Data(waiting[from..<from + sealedBytes]), isLast: false))
            used += sealedBytes
        }
        if used > 0 {
            waiting = Data(waiting[(waiting.startIndex + used)...])
        }
    }

    public mutating func finish(emit: (Data) throws -> Void) throws {
        guard key != nil, waiting.count >= AgeFormat.tagBytes else { throw SanctuaryError.decryptionFailed }
        let last = try openChunk(waiting, isLast: true)
        // Only an empty file may end in an empty chunk.
        guard !last.isEmpty || number == 1 else { throw SanctuaryError.decryptionFailed }
        waiting = Data()
        try emit(last)
    }

    private mutating func openChunk(_ sealed: Data, isLast: Bool) throws -> Data {
        do {
            let chunk = try crypto.open(sealed, key: key!, nonce: AgeFormat.chunkNonce(number, isLast: isLast))
            number += 1
            return chunk
        } catch {
            throw SanctuaryError.decryptionFailed
        }
    }

    /// Returns false while the header has not arrived in full.
    private mutating func readHeader() throws -> Bool {
        let macStart = Data("\n--- ".utf8)
        guard let mark = waiting.range(of: macStart),
            let end = waiting[mark.upperBound...].firstIndex(of: 0x0a),
            waiting.endIndex - end - 1 >= AgeFormat.nonceBytes
        else {
            guard waiting.count <= AgeFormat.maxHeaderBytes else { throw SanctuaryError.decryptionFailed }
            return false
        }
        guard let header = String(data: waiting[waiting.startIndex..<mark.upperBound - 1], encoding: .utf8),
            let macText = String(data: waiting[mark.upperBound..<end], encoding: .utf8),
            let mac = AgeFormat.data(base64: macText[...]),
            let fileKey = fileKey(from: header),
            crypto.authenticate(Data(header.utf8), key: AgeFormat.headerKey(fileKey, crypto)) == mac
        else { throw SanctuaryError.decryptionFailed }

        let nonceStart = end + 1
        let nonce = Data(waiting[nonceStart..<nonceStart + AgeFormat.nonceBytes])
        waiting = Data(waiting[(nonceStart + AgeFormat.nonceBytes)...])
        key = AgeFormat.payloadKey(fileKey, nonce: nonce, crypto)
        return true
    }

    private func fileKey(from header: String) -> Data? {
        let lines = header.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first == Substring(AgeFormat.version), AgeFormat.isWellFormed(lines) else { return nil }
        return unlock(lines)
    }

    private static func fileKey(
        in lines: [Substring], for identity: AgeIdentity, _ crypto: any CryptoPrimitives
    ) -> Data? {
        guard let own = try? identity.recipient(crypto).key else { return nil }
        for (position, line) in lines.enumerated() {
            let words = line.split(separator: " ")
            guard words.count == 3, words[0] == "->", words[1] == "X25519", position + 1 < lines.count,
                let share = AgeFormat.data(base64: words[2]), share.count == 32,
                let wrapped = AgeFormat.data(base64: lines[position + 1]), wrapped.count == 32,
                let shared = try? crypto.sharedSecret(of: identity.secret, with: share)
            else { continue }
            let wrapKey = crypto.deriveKey(from: shared, salt: share + own, info: AgeFormat.wrapInfo, bytes: 32)
            if let fileKey = try? crypto.open(wrapped, key: wrapKey, nonce: Data(count: 12)), fileKey.count == 16 {
                return fileKey
            }
        }
        return nil
    }
}

extension AgeFormat {
    /// An encrypted file's header, through the line end after "--- mac", and everything after it.
    public static func split(_ file: Data) -> (header: Data, payload: Data)? {
        guard let mark = file.range(of: Data("\n--- ".utf8)),
            let end = file[mark.upperBound...].firstIndex(of: 0x0a)
        else { return nil }
        return (Data(file[file.startIndex...end]), Data(file[(end + 1)...]))
    }

    /// Locks a file's key to another recipient, leaving the content after the header as it is. Fails unless the
    /// header is `old`'s own and whole.
    public static func rekey(
        header: Data, from old: AgeIdentity, to new: AgeRecipient, crypto: any CryptoPrimitives
    ) throws -> Data {
        guard let fileKey = AgeDecryptor.fileKey(ofHeader: header, for: old, crypto) else {
            throw SanctuaryError.decryptionFailed
        }
        // The nonce belongs to the content, so only what comes before it is taken.
        let start = try AgeEncryptor(
            recipient: new, crypto: crypto,
            secrets: Secrets(fileKey: fileKey, ephemeralKey: .random(count: 32), nonce: Data(count: nonceBytes))
        ).start
        return Data(start.dropLast(nonceBytes))
    }
}

extension AgeDecryptor {
    /// The file key in a header, when the header is for `identity` and nothing in it was changed.
    static func fileKey(ofHeader header: Data, for identity: AgeIdentity, _ crypto: any CryptoPrimitives) -> Data? {
        guard let text = String(data: header, encoding: .utf8), text.hasSuffix("\n"),
            let mark = text.range(of: "\n--- ", options: .backwards)
        else { return nil }
        let signed = String(text[..<mark.lowerBound]) + "\n---"
        let lines = signed.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first == Substring(AgeFormat.version), AgeFormat.isWellFormed(lines),
            let fileKey = fileKey(in: lines, for: identity, crypto),
            let mac = AgeFormat.data(base64: text[mark.upperBound...].dropLast()),
            crypto.authenticate(Data(signed.utf8), key: AgeFormat.headerKey(fileKey, crypto)) == mac
        else { return nil }
        return fileKey
    }
}
