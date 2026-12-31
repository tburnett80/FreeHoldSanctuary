import Foundation

/// What is kept the same on all of a user's devices.
public enum SyncKind: String, Codable, CaseIterable, Sendable {
    case contacts, events
}

/// How much of the contacts or calendar the user lets the app see.
public enum RecordAccess: Equatable, Sendable {
    case notAsked, denied, limited, full
}

/// A contact or calendar entry on this device. `content` is its `ContactCard` or `EventEntry` as JSON.
public struct LocalRecord: Equatable, Sendable {
    public let id: String
    public let content: Data

    /// The account on the device that holds it.
    public let source: String

    public init(id: String, content: Data, source: String = "") {
        self.id = id
        self.content = content
        self.source = source
    }
}

/// A record on the server. `content` is encrypted when the account is.
public struct SyncRecord: Equatable, Sendable {
    public let id: UUID
    public let version: Int64
    public let editedAt: Date
    public var content: Data
    public let deletedAt: Date?
    /// When the content was edited. A delete changes `editedAt` and not this.
    public var contentEditedAt: Date
    public var key: String?
    public var code: String?
    public var deleteCode: String?
    /// Of the content as the server stored it, in hex. Nil for an encrypted record, whose code says more.
    public var contentSha256: String?
    /// The server has the record and no longer its content.
    public var contentMissing: Bool

    public init(
        id: UUID, version: Int64, editedAt: Date, content: Data, deletedAt: Date? = nil, contentEditedAt: Date? = nil,
        key: String? = nil, code: String? = nil, deleteCode: String? = nil, contentSha256: String? = nil,
        contentMissing: Bool = false
    ) {
        self.contentMissing = contentMissing
        self.contentSha256 = contentSha256
        self.contentEditedAt = contentEditedAt ?? editedAt
        self.key = key
        self.code = code
        self.deleteCode = deleteCode
        self.id = id
        self.version = version
        self.editedAt = editedAt
        self.content = content
        self.deletedAt = deletedAt
    }
}

/// Which record on the server a local one is, and how both were when they last agreed.
public struct SyncLink: Codable, Equatable, Sendable {
    public var localID: String
    public var version: Int64
    /// Of the local content.
    public var hash: Data

    /// The account on the device that holds the record, when last seen.
    public var source: String?
    /// When the version this device has was edited. An older one from the server is refused.
    public var editedAt: Date?

    public init(localID: String, version: Int64, hash: Data, source: String? = nil) {
        self.source = source
        self.localID = localID
        self.version = version
        self.hash = hash
    }
}

public struct SyncState: Codable, Equatable, Sendable {
    public var isOn = false
    /// Where the next look at the server's changes starts.
    public var cursor: Int64 = 0
    /// Which list on the server the position and the links are about. The server changes it when it has lost changes.
    public var list: String?
    public var links: [UUID: SyncLink] = [:]

    public init() {}
}

/// What turning sync on would do, for the user to agree to.
public struct SyncPreview: Equatable, Sendable {
    /// A record on each side that may or may not be the same one.
    public struct NearMatch: Identifiable, Equatable, Sendable {
        public var id: UUID { recordID }
        public let recordID: UUID
        public let localID: String
        public let local: RecordSummary
        public let server: RecordSummary
    }

    public var toDevice = 0
    public var toServer = 0
    public var identical = 0
    public var nearMatches: [NearMatch] = []
    /// Records on the server that were not made with this account's key. They are left alone.
    public var refused = 0
}

/// A record in words, for showing.
public struct RecordSummary: Equatable, Sendable {
    public let title: String
    public let detail: String

    public init(title: String, detail: String) {
        self.title = title
        self.detail = detail
    }
}

public struct SyncResult: Equatable, Sendable {
    /// Changes made on this device.
    public var received = 0
    /// Changes made on the server.
    public var sent = 0
    public var failed = 0
    /// Of those, the ones that were not made with this account's key.
    public var refused = 0
    /// Deletes on this device that are so many that they are only passed on once the user says so.
    public var heldDeletes = 0

    public init() {}
}

/// A record in Recently deleted: one that was deleted, or a version that another device's change took the place of.
/// A contact or event on the server, as it is listed.
public struct ListedRecord: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let summary: RecordSummary

    public init(id: UUID, summary: RecordSummary) {
        self.id = id
        self.summary = summary
    }
}

public struct DeletedRecord: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let summary: RecordSummary
    public let deletedAt: Date
    /// The record this is an older version of. Nil for a deleted record.
    public var replacedRecord: UUID? = nil
}

/// A contact, in a form every platform can read. It holds everything an iPhone lets an app read, except notes, which
/// need a permission from Apple that the app does not have.
public struct ContactCard: Codable, Equatable, Sendable {
    public struct Labeled: Codable, Equatable, Hashable, Sendable {
        public var label: String
        public var value: String

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    public struct Address: Codable, Equatable, Hashable, Sendable {
        public var label = ""
        public var street = ""
        /// A district or neighbourhood.
        public var subLocality = ""
        public var city = ""
        /// A county or the like.
        public var subAdministrativeArea = ""
        public var state = ""
        public var postalCode = ""
        public var country = ""
        public var countryCode = ""

        public init() {}
    }

    public struct Day: Codable, Equatable, Hashable, Sendable {
        /// Nil when the year is not given.
        public var year: Int?
        public var month: Int
        public var day: Int
        /// Which calendar it counts in, such as "chinese". Nil for the Gregorian one.
        public var calendar: String?
        /// Set for a leap month of a calendar that has them.
        public var isLeapMonth: Bool?
        public var era: Int?

        public init(year: Int?, month: Int, day: Int) {
            self.year = year
            self.month = month
            self.day = day
        }
    }

    public struct Dated: Codable, Equatable, Sendable {
        public var label: String
        public var day: Day

        public init(label: String, day: Day) {
            self.label = label
            self.day = day
        }
    }

    /// A social network or messaging account.
    public struct Profile: Codable, Equatable, Sendable {
        public var label = ""
        public var service = ""
        public var username = ""
        public var userID = ""
        public var url = ""

        public init() {}
    }

    public var isOrganization = false
    public var namePrefix = ""
    public var givenName = ""
    public var middleName = ""
    public var familyName = ""
    public var previousFamilyName = ""
    public var nameSuffix = ""
    public var nickname = ""
    public var phoneticGivenName = ""
    public var phoneticMiddleName = ""
    public var phoneticFamilyName = ""
    public var organization = ""
    public var phoneticOrganization = ""
    public var department = ""
    public var jobTitle = ""
    public var phones: [Labeled] = []
    public var emails: [Labeled] = []
    public var urls: [Labeled] = []
    public var addresses: [Address] = []
    public var birthday: Day?
    public var otherBirthday: Day?
    /// Anniversaries and other dates.
    public var dates: [Dated] = []
    public var relations: [Labeled] = []
    public var socialProfiles: [Profile] = []
    public var messaging: [Profile] = []
    /// The names of the groups, or lists, it is in.
    public var groups: [String] = []
    /// Its picture, made smaller when it would not fit in a record.
    public var photo: Data?

    public init() {}
}

/// A calendar entry, in a form every platform can read.
public struct EventEntry: Codable, Equatable, Sendable {
    public struct Repeat: Codable, Equatable, Sendable {
        public enum Frequency: String, Codable, Sendable {
            case daily, weekly, monthly, yearly
        }

        public var frequency: Frequency
        public var interval: Int
        /// 1 is Sunday.
        public var weekdays: [Int]
        /// Which one of the month or year each weekday means, such as 2 for the second and -1 for the last. 0 is
        /// every one.
        public var weekNumbers: [Int] = []
        public var daysOfMonth: [Int] = []
        public var monthsOfYear: [Int] = []
        public var weeksOfYear: [Int] = []
        public var daysOfYear: [Int] = []
        /// Which of the days the rule gives in each period are kept.
        public var positions: [Int] = []
        public var until: Date?
        public var count: Int?

        public init(
            frequency: Frequency, interval: Int = 1, weekdays: [Int] = [], until: Date? = nil, count: Int? = nil
        ) {
            self.frequency = frequency
            self.interval = interval
            self.weekdays = weekdays
            self.until = until
            self.count = count
        }
    }

    /// A reminder before or at an event.
    public struct Alarm: Codable, Equatable, Sendable {
        /// Seconds from the start, negative for before it. Nil when the alarm has a date of its own.
        public var offset: Double?
        public var date: Date?
        /// Where it goes off, on arriving or on leaving.
        public var place: Place?
        public var onArriving: Bool?

        public init(offset: Double? = nil, date: Date? = nil) {
            self.offset = offset
            self.date = date
        }
    }

    /// A location with its spot on the map.
    public struct Place: Codable, Equatable, Sendable {
        public var title: String
        public var latitude: Double?
        public var longitude: Double?
        /// In metres.
        public var radius: Double?

        public init(title: String, latitude: Double? = nil, longitude: Double? = nil, radius: Double? = nil) {
            self.title = title
            self.latitude = latitude
            self.longitude = longitude
            self.radius = radius
        }
    }

    /// One date of a repeating event that was cancelled, or differs from the others.
    public struct Change: Codable, Equatable, Sendable {
        /// When the repeating event would have had it.
        public var date: Date
        public var isCancelled = false
        public var title: String?
        public var start: Date?
        public var end: Date?
        public var location: String?
        public var notes: String?
        public var alarms: [Alarm]?

        public init(date: Date, isCancelled: Bool = false) {
            self.date = date
            self.isCancelled = isCancelled
        }
    }

    public var title = ""
    public var start: Date
    public var end: Date
    public var isAllDay = false
    // What follows is left out of the record when there is nothing to say.
    /// The name of the calendar it is in, and that calendar's colour as six hex digits.
    public var calendar: String?
    public var color: String?
    public var alarms: [Alarm]?
    /// How it shows the time: 0 busy, 1 free, 2 tentative, 3 away.
    public var availability: Int?
    public var place: Place?
    public var changes: [Change]?
    /// The names of those invited. A restored event has them in its notes, and invites nobody.
    public var invited: [String]?
    public var timeZone: String?
    public var location = ""
    public var notes = ""
    public var url = ""
    public var repeats: Repeat?

    /// As it is kept on a device that it is restored to: the names of those invited are part of the notes.
    public var withoutInvitations: EventEntry {
        guard let invited, !invited.isEmpty else { return self }
        var event = self
        event.invited = nil
        let names = "Invited: " + invited.joined(separator: ", ")
        event.notes = notes.isEmpty ? names : notes + "\n\n" + names
        return event
    }

    public init(title: String, start: Date, end: Date) {
        self.title = title
        self.start = start
        self.end = end
    }
}

/// The one way records are written, so the same record is the same bytes.
public enum RecordCoding {
    public static func encode(_ record: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(record)
    }

    public static func decode<Record: Decodable>(_ type: Record.Type, from data: Data) throws -> Record {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}
