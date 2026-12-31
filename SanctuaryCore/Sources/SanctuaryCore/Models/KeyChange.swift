import Foundation

/// How far the server is with encrypting the account, or with moving it to another key.
public struct KeyChangeProgress: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case off, converting, signing, on, replacing, cancelling
    }

    /// An item the server could not convert, or that did not check out.
    public struct FailedItem: Codable, Equatable, Hashable, Sendable {
        public enum ItemType: String, Codable, Sendable {
            case file, thumbnail, record, replaced, folder
        }

        public let type: ItemType
        public let id: UUID
        /// For records and replaced versions.
        public let kind: SyncKind?
        /// "missing" or "corrupt".
        public let reason: String

        public init(type: ItemType, id: UUID, kind: SyncKind? = nil, reason: String) {
            self.type = type
            self.id = id
            self.kind = kind
            self.reason = reason
        }
    }

    public var state: State
    public var previousKey: String?
    public var filesRemaining: Int
    public var thumbnailsRemaining: Int
    public var recordsRemaining: Int
    /// Names of stored folders. Zero from a server without them.
    public var foldersRemaining: Int
    public var error: String?
    public var failed: [FailedItem]

    public init(
        state: State, previousKey: String? = nil, filesRemaining: Int = 0, thumbnailsRemaining: Int = 0,
        recordsRemaining: Int = 0, foldersRemaining: Int = 0, error: String? = nil, failed: [FailedItem] = []
    ) {
        self.foldersRemaining = foldersRemaining
        self.state = state
        self.previousKey = previousKey
        self.filesRemaining = filesRemaining
        self.thumbnailsRemaining = thumbnailsRemaining
        self.recordsRemaining = recordsRemaining
        self.error = error
        self.failed = failed
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        state = try values.decode(State.self, forKey: .state)
        previousKey = try values.decodeIfPresent(String.self, forKey: .previousKey)
        filesRemaining = try values.decode(Int.self, forKey: .filesRemaining)
        thumbnailsRemaining = try values.decode(Int.self, forKey: .thumbnailsRemaining)
        recordsRemaining = try values.decode(Int.self, forKey: .recordsRemaining)
        foldersRemaining = try values.decodeIfPresent(Int.self, forKey: .foldersRemaining) ?? 0
        error = try values.decodeIfPresent(String.self, forKey: .error)
        failed = try values.decode([FailedItem].self, forKey: .failed)
    }

    public var isUnderWay: Bool { state != .off && state != .on }
    public var remaining: Int { filesRemaining + thumbnailsRemaining + recordsRemaining + foldersRemaining }
}

public struct FileContentTag: Codable, Equatable, Sendable {
    public let id: UUID
    public let contentTag: String

    public init(id: UUID, contentTag: String) {
        self.id = id
        self.contentTag = contentTag
    }
}

/// Something the server made while encrypting, which only a device with the key can put a code on.
public struct UnsignedPage: Codable, Equatable, Sendable {
    public struct Thumbnail: Codable, Equatable, Sendable {
        public let fileId: UUID
        public let payloadSha256: String
    }

    public struct Record: Codable, Equatable, Sendable {
        public let kind: SyncKind
        public let id: UUID
        public let editedAt: String
        public let contentEditedAt: String
        public let deleted: Bool
        public let payloadSha256: String
    }

    public struct Version: Codable, Equatable, Sendable {
        public let entryId: UUID
        public let kind: SyncKind
        public let id: UUID
        public let editedAt: String
        public let contentEditedAt: String?
        public let payloadSha256: String
    }

    public var thumbnails: [Thumbnail]
    public var records: [Record]
    public var replaced: [Version]
    public var next: String?

    public var isEmpty: Bool { thumbnails.isEmpty && records.isEmpty && replaced.isEmpty }
}

public struct CodeSet: Codable, Equatable, Sendable {
    public struct Thumbnail: Codable, Equatable, Sendable {
        public let fileId: UUID
        public let payloadSha256: String
        public let code: String
    }

    public struct Record: Codable, Equatable, Sendable {
        public let kind: SyncKind
        public let id: UUID
        public let payloadSha256: String
        public let code: String
        public let deleteCode: String?
    }

    public struct Version: Codable, Equatable, Sendable {
        public let entryId: UUID
        public let payloadSha256: String
        public let code: String
    }

    public var key: String
    public var thumbnails: [Thumbnail]
    public var records: [Record]
    public var replaced: [Version]
}

/// What is still locked to the key being replaced.
public struct ReplacementPage: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public let id: UUID
        public let sha256: String
        public let header: Data
        public let info: Data
        public let contentTag: String?
    }

    public struct Thumbnail: Codable, Equatable, Sendable {
        public let fileId: UUID
        public let header: Data
        public let payloadSha256: String
        public let code: String?
    }

    public struct Record: Codable, Equatable, Sendable {
        public let kind: SyncKind
        public let id: UUID
        public let editedAt: String
        public let contentEditedAt: String
        public let deleted: Bool
        public let header: Data
        public let payloadSha256: String
        public let code: String?
        public let deleteCode: String?
    }

    public struct Version: Codable, Equatable, Sendable {
        public let entryId: UUID
        public let kind: SyncKind
        public let id: UUID
        public let editedAt: String
        public let contentEditedAt: String
        public let header: Data
        public let payloadSha256: String
        public let code: String?
    }

    /// A stored folder's name: `info` is its whole encrypted file, and `sha256` that file's.
    public struct Folder: Codable, Equatable, Sendable {
        public let id: UUID
        public let info: Data
        public let sha256: String
    }

    public var files: [File]
    public var thumbnails: [Thumbnail]
    public var records: [Record]
    public var replaced: [Version]
    /// Nil from a server without stored folders.
    public var folders: [Folder]?
    public var next: String?
}

/// The same things, locked to the new key.
public struct ReplacementSet: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public let id: UUID
        public let sha256: String
        public let header: Data
        public let info: Data
        public let contentTag: String
    }

    public struct Thumbnail: Codable, Equatable, Sendable {
        public let fileId: UUID
        public let payloadSha256: String
        public let headerSha256: String
        public let header: Data
        public let code: String
    }

    public struct Record: Codable, Equatable, Sendable {
        public let kind: SyncKind
        public let id: UUID
        public let payloadSha256: String
        public let headerSha256: String
        public let header: Data
        public let code: String
        public let deleteCode: String?
    }

    public struct Version: Codable, Equatable, Sendable {
        public let entryId: UUID
        public let payloadSha256: String
        public let headerSha256: String
        public let header: Data
        public let code: String
    }

    public struct Folder: Codable, Equatable, Sendable {
        public let id: UUID
        /// Of the encrypted file this one replaces.
        public let sha256: String
        public let info: Data
    }

    public var key: String
    public var files: [File] = []
    public var thumbnails: [Thumbnail] = []
    public var records: [Record] = []
    public var replaced: [Version] = []
    public var folders: [Folder] = []

    public var count: Int { files.count + thumbnails.count + records.count + replaced.count + folders.count }
}

/// Items that are not locked to the account's key, which happens when a key swap is cancelled.
public struct OtherKeyItems: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public let id: UUID
        public let key: String
    }

    public struct Record: Codable, Equatable, Sendable {
        public let kind: SyncKind
        public let id: UUID
        public let key: String
    }

    public struct Version: Codable, Equatable, Sendable {
        public let entryId: UUID
        public let kind: SyncKind
        public let id: UUID
        public let key: String
    }

    public struct Folder: Codable, Equatable, Sendable {
        public let id: UUID
        public let key: String
    }

    public var files: [File]
    public var records: [Record]
    public var replaced: [Version]
    public var folders: [Folder]?

    public var isEmpty: Bool { files.isEmpty && records.isEmpty && replaced.isEmpty && folders?.isEmpty != false }
}
