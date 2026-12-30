import Foundation

/// What the server is not told about an encrypted file. It is stored there encrypted, next to the file.
public struct FileDetails: Codable, Equatable, Sendable {
    public var name: String
    public var contentType: String
    /// With the offset of the place where it was taken, so it says which day that was there.
    public var takenAt: String?
    /// The folder the user chose. Nil files it by when it was taken.
    public var folder: String?
    /// Of the original, in hex.
    public var sha256: String
    public var sizeBytes: Int64
    /// The file this one is the edited version of.
    public var editOf: UUID?

    public init(
        name: String, contentType: String, takenAt: String? = nil, folder: String? = nil, sha256: String,
        sizeBytes: Int64, editOf: UUID? = nil
    ) {
        self.name = name
        self.contentType = contentType
        self.takenAt = takenAt
        self.folder = folder
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.editOf = editOf
    }
}

/// What a contact or event is sent as.
public struct SealedRecord: Equatable, Sendable {
    public let content: Data
    /// The public key it is encrypted for, and the code that shows who made it. Nil when not encrypted.
    public let key: String?
    public let code: String?
    /// Of the content, in hex, sent with a contact or event so the server can tell that it arrived whole.
    public let sha256: String?

    public init(content: Data, key: String? = nil, code: String? = nil, sha256: String? = nil) {
        self.sha256 = sha256
        self.content = content
        self.key = key
        self.code = code
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    /// Nil unless the text is an even number of hex digits.
    init?(hex: String) {
        let digits = hex.compactMap(\.hexDigitValue)
        guard digits.count == hex.count, digits.count % 2 == 0 else { return nil }
        self.init(stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
    }
}
