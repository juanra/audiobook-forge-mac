import Foundation
import Testing

@testable import ForgeEngine

@Suite struct EmbeddedChapterTests {
    @Test func keepsTheChaptersOfAFinishedBook() async throws {
        let fixture = try Fixture()
        try fixture.chapteredTrack("Book.m4b", [("Uno", 3), ("Dos é", 4), ("Tres", 5)])
        let result = try await fixture.convert()
        #expect(result.keptOriginalAudio)
        #expect(try await fixture.chapters().map(\.title) == ["Uno", "Dos é", "Tres"])
        try await expectChaptersMatchAudio(fixture, count: 3)
    }

    /// Joined as they are, and encoded because their sample rates differ.
    @Test(arguments: [44_100, 22_050])
    func offsetsTheChaptersOfEachPart(secondRate: Int) async throws {
        let fixture = try Fixture()
        try fixture.chapteredTrack("Book Part 1.m4b", [("A", 3.3), ("B", 4.1)])
        try fixture.chapteredTrack("Book Part 2.m4b", [("C", 3.7), ("D", 3)], rate: secondRate)
        let result = try await fixture.convert()
        #expect(result.keptOriginalAudio == (secondRate == 44_100))
        #expect(try await fixture.chapters().map(\.title) == ["A", "B", "C", "D"])
        try await expectChaptersMatchAudio(fixture, count: 4)
    }

    @Test func mixesFilesWithAndWithoutChapters() async throws {
        let fixture = try Fixture()
        try fixture.track("1 Intro.m4a")
        try fixture.chapteredTrack("2 Body.m4a", [("One", 3), ("Two", 3)])
        try await fixture.convert()
        #expect(try await fixture.chapters().map(\.title) == ["1 Intro", "One", "Two"])
        try await expectChaptersMatchAudio(fixture, count: 3)
    }

    /// Older M4B files only have Nero's list, which AVFoundation does not offer.
    @Test func readsNeroChapters() async throws {
        let fixture = try Fixture()
        try fixture.chapteredTrack("Book.m4b", [("Uno é", 3), ("Dos", 3)])
        let url = fixture.book.appending(path: "Book.m4b")
        var data = try Data(contentsOf: url)
        let reference = try #require(data.range(of: Data("tref".utf8)))
        data.replaceSubrange(reference, with: Data("free".utf8))
        try data.write(to: url)
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        #expect(plan.chapters.map(\.title) == ["Uno é", "Dos"])
        #expect(abs(plan.chapters[1].pieces[0].range.lowerBound - 3) < 0.01)
    }

    @Test func survivesADamagedNeroList() {
        #expect(EmbeddedChapter.parseNero([]).isEmpty)
        #expect(EmbeddedChapter.parseNero([1, 0, 0, 0, 0, 0, 0, 0, 9, 0, 0]).isEmpty)
        let cut: [UInt8] = [1, 0, 0, 0, 0, 0, 0, 0, 1] + Array(repeating: 0, count: 8) + [200, 65]
        #expect(EmbeddedChapter.parseNero(cut).isEmpty)
    }

    /// The lengths tell the chapters apart: the marks only match if the audio moved too.
    @Test(arguments: [1, 6])
    func movesAndExcludesTheAudioOfChapters(channels: Int) async throws {
        let fixture = try Fixture()
        try fixture.chapteredTrack(
            "Book.m4a", [("A", 3), ("B", 4), ("C", 5), ("D", 6)], channels: channels)
        let result = try await fixture.convert { plan in
            plan.chapters[1].isIncluded = false
            plan.chapters.swapAt(0, 3)
        }
        #expect(result.keptOriginalAudio == (channels == 1))
        #expect(try await fixture.chapters().map(\.title) == ["D", "C", "A"])
        #expect(abs(result.duration - 14) < 0.3)
        try await expectChaptersMatchAudio(fixture, count: 3)
    }

    @Test func joinsAChapterWithTheNext() async throws {
        let fixture = try Fixture()
        try fixture.chapteredTrack("Book.m4b", [("A", 3), ("B", 3), ("C", 3)])
        let result = try await fixture.convert { plan in
            let end = plan.chapters[1].pieces[0].range.upperBound
            let start = plan.chapters[0].pieces[0].range.lowerBound
            plan.chapters[0].pieces[0].range = start..<end
            plan.chapters.remove(at: 1)
        }
        #expect(abs(result.duration - 9) < 0.1)
        let starts = try await fixture.chapters().map(\.start)
        #expect(starts.count == 2 && abs(starts[1] - 6) < 0.05)
    }

    @Test func rejectsAChapterOutsideItsFile() async throws {
        let fixture = try Fixture()
        try fixture.track("1.mp3")
        await #expect(throws: ForgeError.invalidChapter(title: "1")) {
            try await fixture.convert { $0.chapters[0].pieces[0].range = 0..<60 }
        }
    }
}

@Suite struct BookFolderTests {
    private func names(_ fixture: Fixture, asOneBook: Bool = false) throws -> [String] {
        try BookFolder(fixture.book, asOneBook: asOneBook).audio.map {
            $0.pathComponents.suffix(2).joined(separator: "/")
        }
    }

    @Test(arguments: [
        ["CD 1", "CD 2"], ["Disc 01", "disk 2"], ["01", "02", "03"],
        ["Title - Disc 01", "Title - Disc 02"], ["Pt. 1", "Part 2"],
    ])
    func joinsCompleteDiscSets(folders: [String]) throws {
        let fixture = try Fixture()
        for folder in folders { try fixture.touch("\(folder)/2.mp3", "\(folder)/10.mp3") }
        try fixture.touch("Scans/back.jpg")
        let found = try names(fixture)
        #expect(found == folders.flatMap { ["\($0)/2.mp3", "\($0)/10.mp3"] })
    }

    @Test(arguments: [
        ["CD 1", "CD 3"], ["Series 1", "Series 2"], ["Book One", "Book Two"], ["01", "CD 2"],
        ["Book X CD 1", "Book Y CD 2"], ["Abcd 1", "Abcd 2"], ["Some Title"],
    ])
    func keepsUnrelatedFoldersApart(folders: [String]) throws {
        let fixture = try Fixture()
        for folder in folders { try fixture.touch("\(folder)/1.mp3") }
        #expect {
            try names(fixture)
        } throws: {
            if case ForgeError.notOneBook(_, let parts) = $0 {
                parts.count == folders.count
            } else {
                false
            }
        }
        #expect(try names(fixture, asOneBook: true).count == folders.count)
    }

    @Test(arguments: ["MP3", "flac", "CD 1", "Audio"])
    func looksInsideAGenericFolder(name: String) throws {
        let fixture = try Fixture()
        try fixture.touch("\(name)/1.mp3", "Scans/a.jpg")
        #expect(try names(fixture) == ["\(name)/1.mp3"])
    }

    @Test func reportsAnEmptyDisc() throws {
        let fixture = try Fixture()
        try fixture.touch("CD 1/1.mp3", "CD 2/readme.txt")
        #expect(throws: ForgeError.self) { try names(fixture) }
    }

    @Test func reportsSubfoldersItLeavesOut() throws {
        let fixture = try Fixture()
        try fixture.touch("1.mp3", "Bonus/1.mp3", "Scans/a.jpg")
        let found = try BookFolder(fixture.book)
        #expect(found.audio.count == 1)
        #expect(found.ignoredFolders.map(\.lastPathComponent) == ["Bonus"])
    }

    @Test(arguments: [
        (["Book Part 1.m4b", "Book Part 2.m4b"], true), (["Book CD1.m4b", "Book CD2.m4b"], true),
        (["Book 01.m4b", "Book 02.m4b"], true), (["Emma.m4b", "Persuasion.m4b"], false),
        (["Book 1.m4b", "Book 3.m4b"], false), (["Book.m4b", "1.mp3", "2.mp3"], false),
    ])
    func joinsM4BFilesOnlyWhenTheyAreParts(files: [String], areOneBook: Bool) throws {
        let fixture = try Fixture()
        for file in files { try fixture.touch(file) }
        #expect(((try? names(fixture)) != nil) == areOneBook)
    }

    @Test func buildsABookFromDiscs() async throws {
        let fixture = try Fixture()
        for disc in 1...2 {
            try fixture.touch("CD \(disc)/x.txt")
            for track in 1...2 {
                try fixture.track(
                    "CD \(disc)/0\(track).mp3", ["-metadata", "album=Title (Disc \(disc))"])
            }
        }
        try await fixture.convert {
            #expect($0.tags.album == "Book")
        }
        #expect(
            try await fixture.chapters().map(\.title)
                == ["CD 1 - 01", "CD 1 - 02", "CD 2 - 01", "CD 2 - 02"])
        try await expectChaptersMatchAudio(fixture, count: 4)
    }

    @Test func findsTheBooksOfALibrary() throws {
        let fixture = try Fixture()
        try fixture.touch(
            "Author/Book One/1.mp3", "Author/Book Two/MP3/1.mp3", "Author/Saga/Third/CD 1/1.mp3",
            "Author/Saga/Third/CD 2/1.mp3", "Loose/Emma.m4b", "Loose/Persuasion.m4b",
            "Gap/CD 1/1.mp3", "Gap/CD 3/1.mp3", "Extra/1.mp3", "Extra/Bonus/1.mp3", "Empty/a.txt")
        let root = fixture.book.standardizedFileURL.path()
        let found = try BookFolder.books(in: fixture.book).map {
            $0.standardizedFileURL.path().replacing(root, with: "").removingPercentEncoding!
                .trimmingCharacters(in: ["/"])
        }
        #expect(
            found == [
                "Author/Book One", "Author/Book Two", "Author/Saga/Third", "Extra", "Extra/Bonus",
                "Gap", "Loose/Emma.m4b", "Loose/Persuasion.m4b",
            ])
        let book = fixture.book.appending(path: "Author/Book One")
        #expect(try BookFolder.books(in: book).count == 1)
    }

    @Test func readsASingleFile() async throws {
        let fixture = try Fixture()
        try fixture.track("My Book.mp3")
        let plan = try await BookAnalyzer.analyze(
            folder: fixture.book.appending(path: "My Book.mp3"))
        #expect(plan.files.count == 1)
        #expect(plan.tags.title == "My Book")
    }
}
