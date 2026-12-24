/// Keeps the signed-in account in secure storage.
public protocol AccountAccessor: Sendable {
    func load() throws -> Account?
    func save(_ account: Account) throws
    func delete() throws
}
