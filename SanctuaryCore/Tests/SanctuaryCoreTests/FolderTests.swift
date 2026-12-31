import Foundation
import Testing

@testable import SanctuaryCore

@Suite struct FileNameTests {
    @Test(arguments: [
        ("", ["IMG_1.HEIC", "IMG_1.MOV"]), ("  ", ["IMG_1.HEIC", "IMG_1.MOV"]),
        ("Beach", ["Beach.HEIC", "Beach.MOV"]), ("Beach.heic", ["Beach.HEIC", "Beach.MOV"]),
        ("my.trip", ["my.trip.HEIC", "my.trip.MOV"]),
    ])
    func renamed_KeepsEachExtension(typed: String, expected: [String]) {
        #expect(FileNames.renamed(["IMG_1.HEIC", "IMG_1.MOV"], to: typed) == expected)
    }

    @Test func numbered_TakesTheFirstNumberFreeForAll() {
        #expect(FileNames.numbered(["report.pdf"], avoiding: ["report.pdf"]) == ["report (1).pdf"])
        #expect(FileNames.numbered(["report.pdf"], avoiding: ["Report (1).PDF"]) == ["report (2).pdf"])
        #expect(FileNames.numbered(["a.heic", "a.mov"], avoiding: ["a (1).mov"]) == ["a (2).heic", "a (2).mov"])
        #expect(FileNames.numbered([".env", "notes"], avoiding: []) == [".env (1)", "notes (1)"])
    }

    @Test(arguments: [("", "/"), (" / ", "/"), (" Family/Scans/ ", "Family/Scans")])
    func path_FromTyped(typed: String, path: String) {
        #expect(Folders.path(fromTyped: typed) == path)
    }

    @Test func title_Top_IsNotShownAsAFolderName() {
        #expect(Folders.title(of: "/") == "My files" && Folders.title(of: "Family") == "Family")
    }

    @Test func children_NamedFirstThenDatesNewestFirstAndUndatedLast() {
        let paths = ["Undated", "2025/01", "2026/12", "2026/02", "beach", "Family/Scans", "Family", ""]
        #expect(Folders.children(of: "", among: paths) == ["beach", "Family", "2026", "2025", "Undated"])
        #expect(Folders.children(of: "2026", among: paths) == ["2026/12", "2026/02"])
        #expect(Folders.children(of: "Family", among: paths) == ["Family/Scans"])
        #expect(Folders.children(of: "Fam", among: paths).isEmpty)
    }

    @Test func name_MonthFolder_IsTheMonthsNameAndOthersTheirOwn() {
        let december = Calendar.current.date(from: DateComponents(year: 2000, month: 12, day: 1))!
        #expect(Folders.name(of: "2026/12") == december.formatted(.dateTime.month(.wide)))
        for (path, name) in [("2026", "2026"), ("2026/13", "13"), ("Family/12", "12"), ("Family/Scans", "Scans")] {
            #expect(Folders.name(of: path) == name)
        }
    }

    @Test func trailAndWithin_FollowThePath() {
        #expect(Folders.trail(to: "Family/Scans") == ["Family", "Family/Scans"] && Folders.trail(to: "").isEmpty)
        #expect(Folders.isWithin("2026/12", "2026") && Folders.isWithin("2026", "2026") && Folders.isWithin("a", ""))
        #expect(!Folders.isWithin("20261", "2026"))
        #expect(Folders.browsed("/") == "" && Folders.browsed("Family") == "Family")
    }
}

@Suite struct FolderCompatibilityTests {
    @Test func progress_FromAServerWithoutStoredFolders_HasNoneLeft() throws {
        let body = #"{"state":"replacing","filesRemaining":1,"thumbnailsRemaining":0,"recordsRemaining":0,"failed":[]}"#
        let progress = try JSONDecoder().decode(KeyChangeProgress.self, from: Data(body.utf8))
        #expect(progress.foldersRemaining == 0 && progress.remaining == 1)
        let others = #"{"files":[],"records":[],"replaced":[],"folders":[{"id":"\#(UUID())","key":"age1k"}]}"#
        #expect(try !JSONDecoder().decode(OtherKeyItems.self, from: Data(others.utf8)).isEmpty)
    }
}
