import Foundation

/// How many small pictures the device keeps.
public struct ThumbnailLimit: Equatable, Sendable {
    public let count: Int
    public let bytes: Int64

    public init(count: Int, bytes: Int64) {
        self.count = count
        self.bytes = bytes
    }

    public static let standard = ThumbnailLimit(count: 10_000, bytes: 500 * 1024 * 1024)
}

/// The pictures kept for one month.
public struct CachedMonth: Equatable, Sendable {
    public let month: String
    public let count: Int
    public let bytes: Int64
    /// When the Library last showed it. Nil when it never has.
    public let shownAt: Date?

    public init(month: String, count: Int, bytes: Int64, shownAt: Date?) {
        self.month = month
        self.count = count
        self.bytes = bytes
        self.shownAt = shownAt
    }
}

public struct ThumbnailClearing: Equatable, Sendable {
    /// Months whose pictures all go.
    public var remove: [String] = []
    /// Months too large to keep, which keep their most recently shown up to this.
    public var shrink: [String: ThumbnailLimit] = [:]
}

/// Which pictures to let go of once there are too many: whole months, the one opened longest ago first.
public struct ThumbnailCapEngine: Sendable {
    public init() {}

    /// Nothing until the limit is passed, and then down to half of it. Months on screen are left alone.
    public func clearing(_ months: [CachedMonth], onScreen: Set<String>, limit: ThumbnailLimit) -> ThumbnailClearing {
        var count = months.reduce(0) { $0 + $1.count }
        var bytes = months.reduce(Int64(0)) { $0 + $1.bytes }
        var clearing = ThumbnailClearing()
        guard count > limit.count || bytes > limit.bytes else { return clearing }
        let half = ThumbnailLimit(count: limit.count / 2, bytes: limit.bytes / 2)
        let oldestFirst = months.filter { !onScreen.contains($0.month) }
            .sorted { ($0.shownAt ?? .distantPast, $0.month) < ($1.shownAt ?? .distantPast, $1.month) }
        for month in oldestFirst where count > half.count || bytes > half.bytes {
            // One that would not fit even alone keeps a part, rather than being fetched again in full.
            if month.shownAt != nil, month.count > limit.count || month.bytes > limit.bytes {
                clearing.shrink[month.month] = half
                count -= month.count - min(month.count, half.count)
                bytes -= month.bytes - min(month.bytes, half.bytes)
            } else {
                clearing.remove.append(month.month)
                count -= month.count
                bytes -= month.bytes
            }
        }
        return clearing
    }
}
