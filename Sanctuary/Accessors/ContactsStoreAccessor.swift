import Contacts
import Foundation
import ImageIO
import SanctuaryCore
import UniformTypeIdentifiers

/// The iPhone's contacts. Notes are left out: reading them needs a permission from Apple that the app does not have.
struct ContactsStoreAccessor: RecordStoreAccessor, @unchecked Sendable {
    private let store = CNContactStore()

    private static var keys: [any CNKeyDescriptor] {
        [
            CNContactNamePrefixKey, CNContactGivenNameKey, CNContactMiddleNameKey, CNContactFamilyNameKey,
            CNContactNameSuffixKey, CNContactNicknameKey, CNContactOrganizationNameKey, CNContactDepartmentNameKey,
            CNContactJobTitleKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactUrlAddressesKey,
            CNContactPostalAddressesKey, CNContactBirthdayKey, CNContactImageDataKey, CNContactTypeKey,
            CNContactPreviousFamilyNameKey, CNContactPhoneticGivenNameKey, CNContactPhoneticMiddleNameKey,
            CNContactPhoneticFamilyNameKey, CNContactPhoneticOrganizationNameKey,
            CNContactNonGregorianBirthdayKey, CNContactDatesKey, CNContactRelationsKey,
            CNContactSocialProfilesKey, CNContactInstantMessageAddressesKey,
        ].map { $0 as CNKeyDescriptor }
    }

    func access() -> RecordAccess {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: .full
        case .limited: .limited
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    func requestAccess() async -> RecordAccess {
        if access() == .notAsked {
            _ = try? await store.requestAccess(for: .contacts)
        }
        return access()
    }

    func records() async throws -> [LocalRecord] {
        // Off the main thread: there may be thousands.
        try await Task.detached {
            var records: [LocalRecord] = []
            // One account at a time, so each record says which holds it.
            for source in try containers() {
                let groups = memberships(in: source)
                let request = CNContactFetchRequest(keysToFetch: Self.keys)
                // Each account's own contact, not the merged one, so an edit goes to one place.
                request.unifyResults = false
                request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: source)
                do {
                    try store.enumerateContacts(with: request) { contact, _ in
                        let names = groups[contact.identifier] ?? []
                        if let record = try? Self.record(contact, source: source, groups: names) {
                            records.append(record)
                        }
                    }
                } catch {
                    throw SanctuaryError.recordUnavailable
                }
            }
            return records
        }.value
    }

    func record(_ id: String) async -> LocalRecord? {
        try? stored(id)
    }

    func sources() async -> Set<String> {
        Set((try? containers()) ?? [])
    }

    private func containers() throws -> [String] {
        do {
            return try store.containers(matching: nil).map(\.identifier)
        } catch {
            throw SanctuaryError.recordUnavailable
        }
    }

    private func stored(_ id: String) throws -> LocalRecord {
        let source = container(of: id)
        return try Self.record(try contact(id), source: source, groups: memberships(in: source)[id] ?? [])
    }

    private func container(of id: String) -> String {
        let found = try? store.containers(matching: CNContainer.predicateForContainerOfContact(withIdentifier: id))
        return found?.first?.identifier ?? ""
    }

    private func groups(in container: String) -> [CNGroup] {
        (try? store.groups(matching: CNGroup.predicateForGroupsInContainer(withIdentifier: container))) ?? []
    }

    /// The names of the groups each contact of an account is in.
    private func memberships(in container: String) -> [String: [String]] {
        var names: [String: [String]] = [:]
        for group in groups(in: container) {
            let request = CNContactFetchRequest(keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor])
            request.unifyResults = false
            request.predicate = CNContact.predicateForContactsInGroup(withIdentifier: group.identifier)
            try? store.enumerateContacts(with: request) { contact, _ in
                names[contact.identifier, default: []].append(group.name)
            }
        }
        return names.mapValues { $0.sorted() }
    }

    /// Puts the contact in the groups named and takes it out of others. Groups not there yet are made. Some accounts
    /// have no groups, so what cannot be done there is left.
    private func setGroups(_ names: [String], of contact: CNContact) {
        let container = container(of: contact.identifier)
        let held = memberships(in: container)[contact.identifier] ?? []
        for name in Set(names).subtracting(held) {
            var group = groups(in: container).first { $0.name == name }
            if group == nil {
                let new = CNMutableGroup()
                new.name = name
                let request = CNSaveRequest()
                request.add(new, toContainerWithIdentifier: container)
                if (try? save(request)) != nil {
                    group = new
                }
            }
            if let group {
                let request = CNSaveRequest()
                request.addMember(contact, to: group)
                try? save(request)
            }
        }
        for group in groups(in: container) where held.contains(group.name) && !names.contains(group.name) {
            let request = CNSaveRequest()
            request.removeMember(contact, from: group)
            try? save(request)
        }
    }

    func add(_ content: Data) async throws -> LocalRecord {
        let card = try Self.card(content)
        let contact = CNMutableContact()
        Self.fill(contact, from: card)
        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: nil)
        try save(request)
        setGroups(card.groups, of: contact)
        return try stored(contact.identifier)
    }

    func update(_ id: String, to content: Data) async throws -> LocalRecord {
        let card = try Self.card(content)
        guard let contact = try contact(id).mutableCopy() as? CNMutableContact else {
            throw SanctuaryError.recordUnavailable
        }
        Self.fill(contact, from: card)
        let request = CNSaveRequest()
        request.update(contact)
        try save(request)
        setGroups(card.groups, of: contact)
        return try stored(id)
    }

    func remove(_ id: String) async throws {
        guard let contact = try contact(id).mutableCopy() as? CNMutableContact else {
            throw SanctuaryError.recordUnavailable
        }
        let request = CNSaveRequest()
        request.delete(contact)
        try save(request)
    }

    private func contact(_ id: String) throws -> CNContact {
        let request = CNContactFetchRequest(keysToFetch: Self.keys)
        request.unifyResults = false
        request.predicate = CNContact.predicateForContacts(withIdentifiers: [id])
        var found: CNContact?
        do {
            try store.enumerateContacts(with: request) { contact, _ in found = contact }
        } catch {
            throw SanctuaryError.recordUnavailable
        }
        guard let found else { throw SanctuaryError.recordUnavailable }
        return found
    }

    private func save(_ request: CNSaveRequest) throws {
        do {
            try store.execute(request)
        } catch {
            throw SanctuaryError.recordUnavailable
        }
    }

    private static func card(_ content: Data) throws -> ContactCard {
        guard let card = try? RecordCoding.decode(ContactCard.self, from: content) else {
            throw SanctuaryError.recordUnavailable
        }
        return card
    }

    private static func record(_ contact: CNContact, source: String, groups: [String]) throws -> LocalRecord {
        var card = ContactCard()
        card.isOrganization = contact.contactType == .organization
        card.namePrefix = contact.namePrefix
        card.givenName = contact.givenName
        card.middleName = contact.middleName
        card.familyName = contact.familyName
        card.previousFamilyName = contact.previousFamilyName
        card.nameSuffix = contact.nameSuffix
        card.nickname = contact.nickname
        card.phoneticGivenName = contact.phoneticGivenName
        card.phoneticMiddleName = contact.phoneticMiddleName
        card.phoneticFamilyName = contact.phoneticFamilyName
        card.organization = contact.organizationName
        card.phoneticOrganization = contact.phoneticOrganizationName
        card.department = contact.departmentName
        card.jobTitle = contact.jobTitle
        card.phones = contact.phoneNumbers.map { .init(label: $0.label ?? "", value: $0.value.stringValue) }
        card.emails = contact.emailAddresses.map { .init(label: $0.label ?? "", value: $0.value as String) }
        card.urls = contact.urlAddresses.map { .init(label: $0.label ?? "", value: $0.value as String) }
        card.addresses = contact.postalAddresses.map { labeled in
            var address = ContactCard.Address()
            address.label = labeled.label ?? ""
            address.street = labeled.value.street
            address.subLocality = labeled.value.subLocality
            address.city = labeled.value.city
            address.subAdministrativeArea = labeled.value.subAdministrativeArea
            address.state = labeled.value.state
            address.postalCode = labeled.value.postalCode
            address.country = labeled.value.country
            address.countryCode = labeled.value.isoCountryCode
            return address
        }
        card.birthday = contact.birthday.flatMap(day)
        card.otherBirthday = contact.nonGregorianBirthday.flatMap(day)
        card.dates = contact.dates.compactMap { labeled in
            day(labeled.value as DateComponents).map { .init(label: labeled.label ?? "", day: $0) }
        }
        card.relations = contact.contactRelations.map { .init(label: $0.label ?? "", value: $0.value.name) }
        card.socialProfiles = contact.socialProfiles.map { labeled in
            var profile = ContactCard.Profile()
            profile.label = labeled.label ?? ""
            profile.service = labeled.value.service
            profile.username = labeled.value.username
            profile.userID = labeled.value.userIdentifier
            profile.url = labeled.value.urlString
            return profile
        }
        card.messaging = contact.instantMessageAddresses.map { labeled in
            var profile = ContactCard.Profile()
            profile.label = labeled.label ?? ""
            profile.service = labeled.value.service
            profile.username = labeled.value.username
            return profile
        }
        card.groups = groups
        card.photo = contact.imageData.map(fitting)
        return LocalRecord(id: contact.identifier, content: try RecordCoding.encode(card), source: source)
    }

    private static func day(_ components: DateComponents) -> ContactCard.Day? {
        guard let month = components.month, let dayOfMonth = components.day else { return nil }
        var day = ContactCard.Day(year: components.year, month: month, day: dayOfMonth)
        if let identifier = components.calendar?.identifier, identifier != .gregorian {
            day.calendar = calendars.first { $0.value == identifier }?.key
            day.isLeapMonth = components.isLeapMonth
            day.era = components.era
        }
        return day
    }

    private static func components(_ day: ContactCard.Day) -> DateComponents {
        var components = DateComponents(era: day.era, year: day.year, month: day.month, day: day.day)
        if let identifier = day.calendar.flatMap({ calendars[$0] }) {
            components.calendar = Calendar(identifier: identifier)
            components.isLeapMonth = day.isLeapMonth
        }
        return components
    }

    private static let calendars: [String: Calendar.Identifier] = [
        "chinese": .chinese, "hebrew": .hebrew, "islamic": .islamic, "islamicCivil": .islamicCivil,
        "islamicTabular": .islamicTabular, "islamicUmmAlQura": .islamicUmmAlQura,
    ]

    /// Room for a picture in a record, which may hold 10 MB with everything else, once written out as text.
    private static let photoBytes = 7_000_000

    /// The picture itself when it fits in a record, and otherwise a smaller copy of it.
    private static func fitting(_ photo: Data) -> Data {
        guard photo.count > photoBytes, let source = CGImageSourceCreateWithData(photo as CFData, nil) else {
            return photo
        }
        for size in [4096, 3072, 2048, 1024] {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size,
            ]
            let smaller = NSMutableData()
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                let destination = CGImageDestinationCreateWithData(
                    smaller, UTType.jpeg.identifier as CFString, 1, nil)
            else { break }
            CGImageDestinationAddImage(
                destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            if CGImageDestinationFinalize(destination), smaller.length <= photoBytes {
                return smaller as Data
            }
        }
        return photo
    }

    private static func fill(_ contact: CNMutableContact, from card: ContactCard) {
        contact.contactType = card.isOrganization ? .organization : .person
        contact.namePrefix = card.namePrefix
        contact.givenName = card.givenName
        contact.middleName = card.middleName
        contact.familyName = card.familyName
        contact.previousFamilyName = card.previousFamilyName
        contact.nameSuffix = card.nameSuffix
        contact.nickname = card.nickname
        contact.phoneticGivenName = card.phoneticGivenName
        contact.phoneticMiddleName = card.phoneticMiddleName
        contact.phoneticFamilyName = card.phoneticFamilyName
        contact.organizationName = card.organization
        contact.phoneticOrganizationName = card.phoneticOrganization
        contact.departmentName = card.department
        contact.jobTitle = card.jobTitle
        contact.phoneNumbers = card.phones.map {
            CNLabeledValue(label: $0.label, value: CNPhoneNumber(stringValue: $0.value))
        }
        contact.emailAddresses = card.emails.map { CNLabeledValue(label: $0.label, value: $0.value as NSString) }
        contact.urlAddresses = card.urls.map { CNLabeledValue(label: $0.label, value: $0.value as NSString) }
        contact.postalAddresses = card.addresses.map { address in
            let value = CNMutablePostalAddress()
            value.street = address.street
            value.subLocality = address.subLocality
            value.city = address.city
            value.subAdministrativeArea = address.subAdministrativeArea
            value.state = address.state
            value.postalCode = address.postalCode
            value.country = address.country
            value.isoCountryCode = address.countryCode
            return CNLabeledValue(label: address.label, value: value)
        }
        contact.birthday = card.birthday.map(components)
        contact.nonGregorianBirthday = card.otherBirthday.map(components)
        contact.dates = card.dates.map {
            CNLabeledValue(label: $0.label, value: components($0.day) as NSDateComponents)
        }
        contact.contactRelations = card.relations.map {
            CNLabeledValue(label: $0.label, value: CNContactRelation(name: $0.value))
        }
        contact.socialProfiles = card.socialProfiles.map {
            CNLabeledValue(
                label: $0.label,
                value: CNSocialProfile(
                    urlString: $0.url, username: $0.username, userIdentifier: $0.userID, service: $0.service))
        }
        contact.instantMessageAddresses = card.messaging.map {
            CNLabeledValue(label: $0.label, value: CNInstantMessageAddress(username: $0.username, service: $0.service))
        }
        // Only when it differs, so that a full picture here is not replaced by the smaller copy of itself.
        if contact.imageData.map(fitting) != card.photo {
            contact.imageData = card.photo
        }
    }
}
