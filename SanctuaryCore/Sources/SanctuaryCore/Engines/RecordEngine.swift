import Foundation

/// How alike two records are.
public enum RecordMatch: Equatable, Sendable {
    case identical, near, different
}

/// What is particular to one kind of record.
public protocol RecordEngine: Sendable {
    var kind: SyncKind { get }
    func summary(_ content: Data) -> RecordSummary
    func match(_ local: Data, _ server: Data) -> RecordMatch
    /// One record out of two that the user says are the same. The server's wins where they differ.
    func merge(_ local: Data, _ server: Data) -> Data
}

public struct ContactRecordEngine: RecordEngine {
    public let kind = SyncKind.contacts

    public init() {}

    public func summary(_ content: Data) -> RecordSummary {
        guard let card = card(content) else { return RecordSummary(title: "Contact", detail: "") }
        let name = Self.name(card)
        let title = name.isEmpty ? card.organization : name
        return RecordSummary(
            title: title.isEmpty ? "No name" : title,
            detail: (card.phones + card.emails).map(\.value).joined(separator: ", "))
    }

    public func match(_ local: Data, _ server: Data) -> RecordMatch {
        guard let local = card(local), let server = card(server) else { return .different }
        if Self.normalized(local) == Self.normalized(server) {
            return .identical
        }
        let name = Self.name(local).lowercased()
        let sameName = !name.isEmpty && name == Self.name(server).lowercased()
        let phones = Set(local.phones.map { Self.digits($0.value) }.filter { $0.count >= 7 })
        let emails = Set(local.emails.map { $0.value.lowercased() })
        let shared = server.phones.contains { phones.contains(Self.digits($0.value)) }
            || server.emails.contains { emails.contains($0.value.lowercased()) }
        return sameName || shared ? .near : .different
    }

    public func merge(_ local: Data, _ server: Data) -> Data {
        guard let old = card(local), var card = card(server) else { return server }
        let texts: [WritableKeyPath<ContactCard, String>] = [
            \.namePrefix, \.givenName, \.middleName, \.familyName, \.previousFamilyName, \.nameSuffix, \.nickname,
            \.phoneticGivenName, \.phoneticMiddleName, \.phoneticFamilyName, \.organization, \.phoneticOrganization,
            \.department, \.jobTitle,
        ]
        for text in texts where card[keyPath: text].isEmpty {
            card[keyPath: text] = old[keyPath: text]
        }
        let phones = Set(card.phones.map { Self.digits($0.value) })
        card.phones += old.phones.filter { !phones.contains(Self.digits($0.value)) }
        let emails = Set(card.emails.map { $0.value.lowercased() })
        card.emails += old.emails.filter { !emails.contains($0.value.lowercased()) }
        card.urls += old.urls.filter { url in !card.urls.contains { $0.value == url.value } }
        card.addresses += old.addresses.filter { !card.addresses.contains($0) }
        card.birthday = card.birthday ?? old.birthday
        card.otherBirthday = card.otherBirthday ?? old.otherBirthday
        card.dates += old.dates.filter { !card.dates.contains($0) }
        card.relations += old.relations.filter { !card.relations.contains($0) }
        card.socialProfiles += old.socialProfiles.filter { !card.socialProfiles.contains($0) }
        card.messaging += old.messaging.filter { !card.messaging.contains($0) }
        card.groups += old.groups.filter { !card.groups.contains($0) }
        card.photo = card.photo ?? old.photo
        return (try? RecordCoding.encode(card)) ?? server
    }

    private func card(_ content: Data) -> ContactCard? {
        try? RecordCoding.decode(ContactCard.self, from: content)
    }

    private static func name(_ card: ContactCard) -> String {
        [card.givenName, card.middleName, card.familyName].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func digits(_ phone: String) -> String {
        String(phone.filter(\.isNumber).suffix(10))
    }

    /// Without the differences that mean nothing: the order of lists and the punctuation of phone numbers.
    private static func normalized(_ card: ContactCard) -> ContactCard {
        var card = card
        card.phones = card.phones.map { .init(label: $0.label, value: digits($0.value)) }.sorted { $0.value < $1.value }
        card.emails = card.emails.map { .init(label: $0.label, value: $0.value.lowercased()) }
            .sorted { $0.value < $1.value }
        card.urls.sort { $0.value < $1.value }
        card.addresses.sort { ($0.street, $0.city) < ($1.street, $1.city) }
        card.dates.sort { ($0.label, $0.day.month, $0.day.day) < ($1.label, $1.day.month, $1.day.day) }
        card.relations.sort { ($0.label, $0.value) < ($1.label, $1.value) }
        card.socialProfiles.sort { ($0.service, $0.username) < ($1.service, $1.username) }
        card.messaging.sort { ($0.service, $0.username) < ($1.service, $1.username) }
        card.groups.sort()
        return card
    }
}

public struct EventRecordEngine: RecordEngine {
    public let kind = SyncKind.events

    public init() {}

    public func summary(_ content: Data) -> RecordSummary {
        guard let event = event(content) else { return RecordSummary(title: "Event", detail: "") }
        return RecordSummary(
            title: event.title.isEmpty ? "No title" : event.title,
            detail: event.start.formatted(date: .abbreviated, time: event.isAllDay ? .omitted : .shortened))
    }

    public func match(_ local: Data, _ server: Data) -> RecordMatch {
        guard let local = event(local), let server = event(server) else { return .different }
        if local.withoutInvitations == server.withoutInvitations {
            return .identical
        }
        let sameTitle = local.title.lowercased() == server.title.lowercased()
        return sameTitle && local.start == server.start ? .near : .different
    }

    public func merge(_ local: Data, _ server: Data) -> Data {
        guard let old = event(local), var event = event(server) else { return server }
        if event.location.isEmpty { event.location = old.location }
        if event.notes.isEmpty { event.notes = old.notes }
        if event.url.isEmpty { event.url = old.url }
        event.repeats = event.repeats ?? old.repeats
        event.alarms = event.alarms ?? old.alarms
        event.place = event.place ?? old.place
        event.changes = event.changes ?? old.changes
        event.invited = event.invited ?? old.invited
        event.calendar = event.calendar ?? old.calendar
        event.color = event.color ?? old.color
        event.availability = event.availability ?? old.availability
        return (try? RecordCoding.encode(event)) ?? server
    }

    private func event(_ content: Data) -> EventEntry? {
        try? RecordCoding.decode(EventEntry.self, from: content)
    }
}
