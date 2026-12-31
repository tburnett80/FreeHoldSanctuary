import Foundation

/// How the server and the app write folders.
public enum Folders {
    /// The top of the Library. It is never part of a longer path.
    public static let top = "/"

    /// Such as "Family/Scans" from what was typed. The top when nothing was.
    public static func path(fromTyped text: String) -> String {
        let path = text.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.newlines))
        return path.isEmpty ? top : path
    }

    public static func title(of folder: String) -> String {
        folder == top ? "Top of Library" : folder
    }
}

/// A folder the server keeps by itself, so that it stays while empty.
public struct StoredFolder: Codable, Equatable, Sendable {
    public let id: UUID
    /// Nil when the account is encrypted.
    public let path: String?
    /// The public key `info` is encrypted for, and the encrypted path.
    public let key: String?
    public let info: Data?

    public init(id: UUID, path: String? = nil, key: String? = nil, info: Data? = nil) {
        self.id = id
        self.path = path
        self.key = key
        self.info = info
    }
}

/// What `StoredFolder.info` holds.
struct FolderDetails: Codable, Equatable {
    let path: String
}

/// Files already in a folder under the names of ones about to be sent there.
public struct NameClash: Equatable, Sendable {
    /// What "Replace" moves to Recently deleted: every file of each item that has one of the names.
    public let replaced: [RemoteFile]
    /// The names to send under to keep both, in the order they were asked about.
    public let keepBoth: [String]

    public init(replaced: [RemoteFile], keepBoth: [String]) {
        self.replaced = replaced
        self.keepBoth = keepBoth
    }
}

/// Names of files that are picked and sent by hand.
public enum FileNames {
    /// The files of one item under another name, each keeping its own extension. Unchanged when nothing was typed.
    public static func renamed(_ names: [String], to typed: String) -> [String] {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let first = names.first, typed != first else { return names }
        // An extension typed again is not added twice.
        let ending = split(first).ending
        let stem =
            !ending.isEmpty && typed.lowercased().hasSuffix(ending.lowercased()) && typed.count > ending.count
            ? String(typed.dropLast(ending.count)) : typed
        return names.map { stem + split($0).ending }
    }

    /// The names numbered like "report (1).pdf", with the lowest number that leaves them all free.
    /// - Parameter taken: Names in the folder, in any case.
    public static func numbered(_ names: [String], avoiding taken: [String]) -> [String] {
        let used = Set(taken.map { $0.lowercased() })
        var number = 1
        while true {
            let tried = names.map { name in
                let parts = split(name)
                return "\(parts.stem) (\(number))\(parts.ending)"
            }
            if tried.allSatisfy({ !used.contains($0.lowercased()) }) {
                return tried
            }
            number += 1
        }
    }

    /// The ending includes its dot, and is empty when there is none.
    static func split(_ name: String) -> (stem: String, ending: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }
}
