import Foundation

/// How much of the photo library the user lets the app see.
public enum PhotoAccess: Equatable, Sendable {
    case notAsked, denied, limited, full
}

/// One file that makes up a photo or video. A Live Photo has two, and an edited one has its edited version beside
/// each original.
public struct PhotoResource: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case photo, video, pairedVideo
        case editedPhoto, editedVideo, editedPairedVideo

        /// The kind this is the edited version of. Nil for an original.
        public var original: Kind? {
            switch self {
            case .photo, .video, .pairedVideo: nil
            case .editedPhoto: .photo
            case .editedVideo: .video
            case .editedPairedVideo: .pairedVideo
            }
        }
    }

    public let kind: Kind
    public let name: String
    public let contentType: String

    public init(kind: Kind, name: String, contentType: String) {
        self.kind = kind
        self.name = name
        self.contentType = contentType
    }
}

/// A photo or video in the device's library.
public struct PhotoItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let takenAt: Date?
    public let changedAt: Date?
    public let resources: [PhotoResource]
    /// Whether the library holds more than what is in `resources`, such as a RAW file or the other shots of a burst.
    /// None of that is backed up.
    public let hasUnsavedParts: Bool
    /// Whether the item is shown edited. False for one never edited, or whose edit was undone.
    public let hasAdjustments: Bool

    public init(
        id: String, takenAt: Date?, changedAt: Date?, resources: [PhotoResource], hasUnsavedParts: Bool = false,
        hasAdjustments: Bool? = nil
    ) {
        self.hasAdjustments = hasAdjustments ?? resources.contains { $0.kind.original != nil }
        self.id = id
        self.takenAt = takenAt
        self.changedAt = changedAt
        self.resources = resources
        self.hasUnsavedParts = hasUnsavedParts
    }

    public var isVideo: Bool { resources.contains { $0.kind == .video } }

    /// Names a resource as it is now, so an item that changed is read again.
    func key(of resource: PhotoResource) -> String {
        "\(id)|\(changedAt?.timeIntervalSince1970 ?? 0)|\(resource.kind.rawValue)"
    }

    /// The item and kind a key was made for, at whatever time.
    static func parts(ofKey key: String) -> (id: String, kind: PhotoResource.Kind)? {
        let parts = key.split(separator: "|")
        guard parts.count == 3, let kind = PhotoResource.Kind(rawValue: String(parts[2])) else { return nil }
        return (String(parts[0]), kind)
    }
}

/// A downloaded file that is to be put into the photo library.
public struct RestoredResource: Equatable, Sendable {
    public let kind: PhotoResource.Kind
    public let url: URL
    public let name: String

    public init(kind: PhotoResource.Kind, url: URL, name: String) {
        self.kind = kind
        self.url = url
        self.name = name
    }
}

public struct BackupSettings: Codable, Equatable, Sendable {
    public var isOn: Bool
    public var wifiOnly: Bool
    public var includesVideos: Bool
    /// When everything was last on the server.
    public var lastBackup: Date?
    /// How the items stood when a run last counted them, to be shown until one does so again.
    public var lastTotals: BackupTotals?

    public init(isOn: Bool = false, wifiOnly: Bool = true, includesVideos: Bool = true) {
        self.isOn = isOn
        self.wifiOnly = wifiOnly
        self.includesVideos = includesVideos
    }
}

/// How many items a run found in each state. None counts as being sent, as this is kept for when nothing is.
public struct BackupTotals: Codable, Equatable, Sendable {
    public var backedUp: Int
    public var waiting: Int
    public var failed: Int
    /// When they were counted.
    public var at: Date

    public init(backedUp: Int, waiting: Int, failed: Int, at: Date) {
        self.backedUp = backedUp
        self.waiting = waiting
        self.failed = failed
        self.at = at
    }

    public var total: Int { backedUp + waiting + failed }
}

/// One photo or video, as far as backup is concerned.
public struct BackupEntry: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case waiting, uploading, backedUp
        case failed(SanctuaryError)
    }

    public let id: String
    public let name: String
    public let isVideo: Bool
    public let takenAt: Date?
    public var state: State

    public init(id: String, name: String, isVideo: Bool, takenAt: Date?, state: State) {
        self.id = id
        self.name = name
        self.isVideo = isVideo
        self.takenAt = takenAt
        self.state = state
    }
}

/// The parts of the list of entries that can be looked at by themselves.
public enum BackupCategory: CaseIterable, Sendable {
    case failed, waiting, uploading, backedUp

    public func includes(_ state: BackupEntry.State) -> Bool {
        switch (self, state) {
        case (.failed, .failed), (.waiting, .waiting), (.uploading, .uploading), (.backedUp, .backedUp): true
        default: false
        }
    }
}

/// What a backup run has to say, in the order it happens.
public enum BackupEvent: Equatable, Sendable {
    /// Everything that is to be on the server, once, before anything is sent.
    case planned([BackupEntry])
    case changed(id: String, BackupEntry.State)
    /// How much of the file being sent has gone.
    case progress(Double)
    /// Something temporary went wrong, and it is tried again after this many seconds.
    case waiting(seconds: Int)
}

/// Where a backup run stands, put together from its events. Counts are of photos and videos, not files.
public struct BackupStatus: Equatable, Sendable {
    public private(set) var entries: [BackupEntry] = []
    public private(set) var backedUp = 0
    /// Items that could not be backed up.
    public private(set) var failed = 0
    public private(set) var uploading = 0
    /// Why the last of the failed ones failed.
    public private(set) var lastFailure: SanctuaryError?
    /// The name of the item being sent.
    public private(set) var sending: String?
    public private(set) var fraction = 0.0
    public private(set) var retryingIn: Int?
    private var positions: [String: Int] = [:]

    public init() {}

    public var total: Int { entries.count }

    public func count(_ category: BackupCategory) -> Int {
        switch category {
        case .failed: failed
        case .uploading: uploading
        case .backedUp: backedUp
        case .waiting: total - failed - uploading - backedUp
        }
    }

    public mutating func apply(_ event: BackupEvent) {
        switch event {
        case .planned(let planned):
            self = BackupStatus()
            entries = planned
            for (position, entry) in planned.enumerated() {
                positions[entry.id] = position
                tally(entry.state, 1)
            }
        case .changed(let id, let state):
            guard let position = positions[id] else { return }
            tally(entries[position].state, -1)
            tally(state, 1)
            entries[position].state = state
            retryingIn = nil
            if case .failed(let reason) = state {
                lastFailure = reason
            }
            sending = state == .uploading ? entries[position].name : nil
            fraction = 0
        case .progress(let done):
            fraction = done
            retryingIn = nil
        case .waiting(let seconds):
            retryingIn = seconds
        }
    }

    /// Nothing is being sent any more.
    public mutating func stopped() {
        for entry in entries where entry.state == .uploading {
            apply(.changed(id: entry.id, .waiting))
        }
        sending = nil
        retryingIn = nil
    }

    private mutating func tally(_ state: BackupEntry.State, _ change: Int) {
        switch state {
        case .backedUp: backedUp += change
        case .uploading: uploading += change
        case .failed: failed += change
        case .waiting: break
        }
    }
}

/// Which items on the server are also on this device.
public struct DevicePresence: Equatable, Sendable {
    /// The library's ID of each item that is here, by the server item's ID.
    public var onDevice: [UUID: String]
    /// Originals on the device that have not been read yet, so it is not known whether the server has them.
    public var unchecked: Int
    /// False when the app may not look, so nothing is known about what is here.
    public var isKnown: Bool

    public init(onDevice: [UUID: String] = [:], unchecked: Int = 0, isKnown: Bool = true) {
        self.onDevice = onDevice
        self.unchecked = unchecked
        self.isKnown = isKnown
    }
}

/// What can safely be removed from this device, and what is left alone.
public struct RemovalPlan: Equatable, Sendable {
    public struct Candidate: Equatable, Sendable {
        public let id: String
        public let changedAt: Date?
        public let checksums: [FileChecksum]

        public init(id: String, changedAt: Date?, checksums: [FileChecksum]) {
            self.id = id
            self.changedAt = changedAt
            self.checksums = checksums
        }
    }

    public var candidates: [Candidate] = []
    /// For each photo or video that is on the device more than once, how often.
    public var copies: [Int] {
        Dictionary(grouping: candidates) { Set($0.checksums) }.values.map(\.count).filter { $0 > 1 }
    }
    /// Edited, or with other parts that are not backed up.
    public var edited = 0
    /// The server does not hold every part of them.
    public var notBackedUp = 0
    /// Could not be read, so could not be checked.
    public var unreadable = 0

    public init() {}
}

public enum BackupOutcome: Equatable, Sendable {
    case finished
    case waitingForWiFi
}

/// A photo or video on the server.
public struct BackedUpItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let files: [RemoteFile]

    /// Puts files that belong together into one item, newest first.
    public static func grouping(_ files: [RemoteFile]) -> [BackedUpItem] {
        let byID = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // An edited version belongs with its original.
        return Dictionary(grouping: files) { file in
            let main = file.editOf.flatMap { byID[$0] } ?? file
            return main.groupID ?? main.id
        }
            .map { id, files in
                // Originals before edited versions, and the photo of a Live Photo before its video.
                BackedUpItem(
                    id: id,
                    files: files.sorted {
                        ($0.editOf == nil ? 0 : 1, $0.isVideo ? 1 : 0) < ($1.editOf == nil ? 0 : 1, $1.isVideo ? 1 : 0)
                    })
            }
            // The ID only settles a tie, and is only then turned into text, which is slow for thousands.
            .sorted {
                let (first, second) = ($0.takenAt ?? .distantPast, $1.takenAt ?? .distantPast)
                return first != second ? first > second : $0.id.uuidString > $1.id.uuidString
            }
    }

    /// The files that are not the edited version of another one here. One whose original is gone counts as one.
    public var originals: [RemoteFile] {
        let ids = Set(files.map(\.id))
        return files.filter { file in file.editOf.map { !ids.contains($0) } ?? true }
    }

    /// The newest edited version of one of the files.
    public func edit(of file: RemoteFile) -> RemoteFile? {
        files.filter { $0.editOf == file.id }.max { $0.uploadedAt < $1.uploadedAt }
    }

    /// Which file the item's picture is of.
    public var shownVersion: String {
        files.first.map { (edit(of: $0) ?? $0).id.uuidString } ?? ""
    }

    public var takenAt: Date? { files.first?.takenAt }
    public var isOnlyVideo: Bool { files.allSatisfy(\.isVideo) }
    /// Whether Photos can take it.
    public var isMedia: Bool { originals.allSatisfy(\.isMedia) }
    /// The folder it is in, as the Library browses them: empty at the top.
    public var folderPath: String {
        guard let folder = files.first?.folder else {
            return month.map { $0.replacingOccurrences(of: "-", with: "/") } ?? "Undated"
        }
        return Folders.browsed(folder)
    }
    /// Such as "2026-12", where the photo was taken. Nil when that is not known.
    public var month: String? { files.first?.takenMonth }
    /// The first time any part of it is erased. Nil unless it is in Recently deleted.
    public var eraseAt: Date? { files.compactMap(\.eraseAt).min() }
}

public struct RestoreResult: Equatable, Sendable {
    public var restored = 0
    public var alreadyOnDevice = 0
    public var failed = 0
    /// Items that are not photos or videos, so Photos cannot take them.
    public var notMedia = 0

    public init(restored: Int = 0, alreadyOnDevice: Int = 0, failed: Int = 0, notMedia: Int = 0) {
        self.notMedia = notMedia
        self.restored = restored
        self.alreadyOnDevice = alreadyOnDevice
        self.failed = failed
    }
}
