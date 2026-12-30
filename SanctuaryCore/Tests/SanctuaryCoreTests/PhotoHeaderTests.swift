import Foundation
import Testing

@testable import SanctuaryCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct PhotoFileTests {
    @Test func grouping_FilesOfOneItem_AreOneItemNewestFirst() {
        let group = UUID()
        func file(_ type: String, at time: Double?, group: UUID? = nil, month: String? = nil) -> RemoteFile {
            RemoteFile(
                id: UUID(), name: "a", contentType: type, sizeBytes: 1, sha256: Data(), uploadedAt: Sample.now,
                takenAt: time.map(Date.init(timeIntervalSince1970:)), takenMonth: month, groupID: group)
        }

        let items = BackedUpItem.grouping([
            file("video/quicktime", at: 5, group: group, month: "1970-01"),
            file("image/jpeg", at: nil),
            file("image/heic", at: 5, group: group, month: "1970-01"),
        ])

        #expect(items.map(\.files.count) == [2, 1])
        #expect(items[0].files.map(\.isVideo) == [false, true])
        #expect(items.map(\.month) == ["1970-01", nil])
    }
}
