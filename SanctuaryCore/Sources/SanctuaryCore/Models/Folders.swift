import Foundation

/// How the server and the app write folders.
public enum Folders {
    /// The root, "My files". It is never part of a longer path.
    public static let top = "/"

    /// Such as "Family/Scans" from what was typed. The top when nothing was.
    public static func path(fromTyped text: String) -> String {
        let path = text.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.newlines))
        return path.isEmpty ? top : path
    }

    public static func title(of folder: String) -> String {
        folder == top ? "My files" : folder
    }

    // The Library is browsed as the web app browses it, where the top is "" and a path is "2026/12".

    /// The folders directly in one, worked out from the paths of the folders there are. Named ones come first, then
    /// years and months newest first, then what has no date.
    public static func children(of folder: String, among paths: some Sequence<String>) -> [String] {
        let prefix = folder.isEmpty ? "" : folder + "/"
        var names: Set<String> = []
        for path in paths where path.hasPrefix(prefix) && path.count > prefix.count {
            names.insert(String(path.dropFirst(prefix.count).prefix { $0 != "/" }))
        }
        let rank = { (name: String) in
            name == "Undated" ? 2 : [2, 4].contains(name.count) && name.allSatisfy(\.isNumber) ? 1 : 0
        }
        return names.sorted {
            let (first, second) = (rank($0), rank($1))
            if first != second { return first < second }
            return first == 1 ? $0 > $1 : $0.localizedCompare($1) == .orderedAscending
        }
        .map { prefix + $0 }
    }

    /// What a folder's tile says: its own name, and the month's name for the folder of a month.
    public static func name(of folder: String) -> String {
        let parts = folder.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0].count == 4, Int(parts[0]) != nil, parts[1].count == 2,
            let month = Int(parts[1]), (1...12).contains(month),
            let date = Calendar.current.date(from: DateComponents(year: 2000, month: month, day: 1))
        else { return parts.last ?? "Library" }
        return date.formatted(.dateTime.month(.wide))
    }

    /// The folders on the way to one, outermost first, and itself.
    public static func trail(to folder: String) -> [String] {
        let parts = folder.split(separator: "/")
        return parts.indices.map { parts[...$0].joined(separator: "/") }
    }

    /// Whether a path is a folder or somewhere in it.
    public static func isWithin(_ path: String, _ folder: String) -> Bool {
        folder.isEmpty || path == folder || path.hasPrefix(folder + "/")
    }

    /// Why a folder cannot be given this name, in the web app's words. Nil when it can. These are the server's rules.
    public static func nameProblem(_ name: String) -> String? {
        if name.isEmpty { return "Enter a name." }
        if let first = name.first, let last = name.last, ". ".contains(first) || ". ".contains(last) {
            return "A folder name cannot start or end with a dot or a space."
        }
        let refused: (Unicode.Scalar) -> Bool = {
            "<>:\"/\\|?*".unicodeScalars.contains($0) || $0.value < 32 || (127...159).contains($0.value)
        }
        if name.unicodeScalars.contains(where: refused) {
            return "A folder name cannot have < > : \" / \\ | ? * in it."
        }
        let stem = name.lowercased().prefix { $0 != "." }
        let isDevice = ["con", "prn", "aux", "nul"].contains(String(stem))
            || stem.count == 4 && (stem.hasPrefix("com") || stem.hasPrefix("lpt")) && stem.last?.isNumber == true
        if isDevice { return "\"\(name)\" cannot be used as a folder name." }
        if name.utf8.count > 200 { return "That name is too long." }
        return nil
    }

    /// Why a folder cannot be at this path.
    public static func pathProblem(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count > 10 || path.count > 500 { return "That folder is too deep or its path too long." }
        return parts.lazy.compactMap(nameProblem).first
    }

    /// The same name, however it is written, so that two that would clash on a disk are seen as one.
    public static func sameName(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    public static func join(_ folder: String, _ name: String) -> String {
        folder.isEmpty ? name : folder + "/" + name
    }

    public static func parent(of folder: String) -> String {
        folder.split(separator: "/").dropLast().joined(separator: "/")
    }

    public static func lastPart(of folder: String) -> String {
        folder.split(separator: "/").last.map(String.init) ?? ""
    }

    /// The folders of the years and months, which come and go with their photos.
    public static func isDateFolder(_ folder: String) -> Bool {
        folder.lowercased() == "undated"
            || folder.wholeMatch(of: #/\d{4}(/(0[1-9]|1[0-2]))?/#) != nil
    }

    /// Whether photo backup files things there: its folders are the years, and "Undated". They are shown in the
    /// Library, and every other folder beside it.
    public static func isBackup(_ folder: String) -> Bool {
        let first = folder.split(separator: "/").first.map(String.init) ?? ""
        return first.lowercased() == "undated" || first.wholeMatch(of: #/\d{4}/#) != nil
    }

    /// The folders that are always at the root. None is a folder on the server.
    public static let fixed = ["Contacts", "Calendar", "Library"]

    public static func browsed(_ folder: String) -> String {
        folder.split(separator: "/").joined(separator: "/")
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

/// A file and the name and folder it is to have.
public struct Relocation: Equatable, Sendable {
    public let file: RemoteFile
    public let name: String
    /// Empty at the top.
    public let folder: String

    public init(file: RemoteFile, name: String, folder: String) {
        self.file = file
        self.name = name
        self.folder = folder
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

    /// Why a file cannot be given this name, in the web app's words. Nil when it can.
    public static func problem(_ name: String) -> String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a name." }
        if name.count > 255 { return "That name is too long." }
        let refused = name.unicodeScalars.contains {
            $0 == "/" || $0 == "\\" || $0.value < 32 || (127...159).contains($0.value)
        }
        return refused ? "A name cannot have / or \\ in it." : nil
    }

    /// An item's files under a new name, as the web app renames them: the first one and those that share its name, such
    /// as a Live Photo's video, each keeping its own extension.
    public static func relocations(renaming item: BackedUpItem, to name: String) -> [Relocation] {
        guard let main = item.files.first, name != main.name else { return [] }
        return item.files.filter { $0.id == main.id || split($0.name).stem == split(main.name).stem }.map { file in
            Relocation(
                file: file, name: file.id == main.id ? name : split(name).stem + split(file.name).ending,
                folder: Folders.browsed(file.folder ?? item.folderPath))
        }
    }

    /// The ending includes its dot, and is empty when there is none.
    static func split(_ name: String) -> (stem: String, ending: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }
}
