import Foundation

public protocol SyncStateAccessor: Sendable {
    func load(_ kind: SyncKind) throws -> SyncState
    func save(_ state: SyncState, _ kind: SyncKind) throws
    /// Forgets everything, as on signing out.
    func removeAll() throws
}

public struct DiskSyncStateAccessor: SyncStateAccessor {
    private let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public func load(_ kind: SyncKind) throws -> SyncState {
        let file = file(kind)
        guard FileManager.default.fileExists(atPath: file.path) else { return SyncState() }
        do {
            return try JSONDecoder().decode(SyncState.self, from: Data(contentsOf: file))
        } catch {
            throw SanctuaryError.deviceStorage
        }
    }

    public func save(_ state: SyncState, _ kind: SyncKind) throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: file(kind), options: .atomic)
        } catch {
            throw SanctuaryError.deviceStorage
        }
    }

    public func removeAll() throws {
        for kind in SyncKind.allCases where FileManager.default.fileExists(atPath: file(kind).path) {
            do {
                try FileManager.default.removeItem(at: file(kind))
            } catch {
                throw SanctuaryError.deviceStorage
            }
        }
    }

    private func file(_ kind: SyncKind) -> URL {
        folder.appending(path: kind.rawValue)
    }
}
