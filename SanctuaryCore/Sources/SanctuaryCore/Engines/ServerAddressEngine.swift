import Foundation

public protocol ServerAddressEngine: Sendable {
    /// Turns what the user typed into a server's address. HTTPS is assumed when they leave it out.
    func parse(_ text: String) throws -> URL
    /// Throws `httpsRequired` when sending a sign-in or files to this address would not be safe.
    func check(_ address: URL) throws
}

public struct DefaultServerAddressEngine: ServerAddressEngine {
    private let allowsLocalHTTP: Bool

    /// - Parameter allowsLocalHTTP: For development only. Accepts plain HTTP, and only to addresses on a local network.
    public init(allowsLocalHTTP: Bool) {
        self.allowsLocalHTTP = allowsLocalHTTP
    }

    public func parse(_ text: String) throws -> URL {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: typed.contains("://") ? typed : "https://\(typed)"),
            let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
            let host = parts.host, !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else {
            throw SanctuaryError.invalidServerAddress
        }
        parts.scheme = scheme
        while parts.path.hasSuffix("/") {
            parts.path.removeLast()
        }
        guard let address = parts.url else {
            throw SanctuaryError.invalidServerAddress
        }
        try check(address)
        return address
    }

    public func check(_ address: URL) throws {
        switch address.scheme?.lowercased() {
        case "https": return
        case "http" where allowsLocalHTTP && Self.isLocal(address.host() ?? ""): return
        default: throw SanctuaryError.httpsRequired
        }
    }

    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        if numbers.count == 4, let first = numbers[0], let second = numbers[1], numbers[2] != nil, numbers[3] != nil {
            return first == 10 || first == 127
                || (first == 172 && (16...31).contains(second))
                || (first == 192 && second == 168)
        }
        // A name without dots only means something on the local network.
        return host.hasSuffix(".local") || (!host.isEmpty && !host.contains(".") && !host.contains(":"))
    }
}
