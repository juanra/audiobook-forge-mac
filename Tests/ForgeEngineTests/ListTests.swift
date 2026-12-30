import Foundation
import Testing

@testable import ForgeEngine

extension SourceFile {
    static func fake(_ path: String, title: String? = nil, seconds: Double = 100) -> SourceFile {
        SourceFile(
            id: UUID(), url: URL(filePath: path), title: title,
            content: .readable(
                AudioInfo(
                    codec: .aacLC, duration: seconds, sampleRate: 44_100, channels: 1,
                    bitRate: 64_000)))
    }
}

func list(_ text: String, _ path: String = "/b/list.m3u") -> ListFile {
    ListFile(text, url: URL(filePath: path))
}

func fakePlan(_ files: [SourceFile], author: String? = nil) -> BookPlan {
    var tags = BookTags()
    tags.artist = author
    let chapters = files.map {
        PlannedChapter(
            file: $0.id, range: 0..<($0.audio?.duration ?? 0),
            title: $0.url.deletingPathExtension().lastPathComponent)
    }
    return BookPlan(
        folder: URL(filePath: "/b", directoryHint: .isDirectory), files: files,
        chapters: chapters, tags: tags, cover: nil, ignoredFolders: [],
        options: [ChapterOption(source: .fileNames, chapters: chapters, list: nil)],
        source: .fileNames)
}

@Suite struct ListFileTests {
    @Test func readsAPlaylistWithItsOddities() {
        let list = list(
            "#EXTM3U\r\n#PLAYLIST:The Book\r\n#EXTINF:12,One, or two\r\n01.mp3\r\n\r\n"
                + "#extinf:-1 logo=\"a,b\" x=\"c\",Three\r\n  02.mp3  \r\n# note\r\n"
                + "#EXTINF:0\r\n03.mp3")
        #expect(list.album == "The Book")
        #expect(
            list.entries == [
                .init(path: "01.mp3", title: "One, or two", duration: 12),
                .init(path: "02.mp3", title: "Three"), .init(path: "03.mp3"),
            ])
        #expect(ListFileTests.paths("#EXTM3U\r01.mp3\r02.mp3") == ["01.mp3", "02.mp3"])
    }

    private static func paths(_ text: String) -> [String] { list(text).entries.map(\.path) }

    @Test func recognisesTheEncoding() throws {
        let text = "Capítulo ñ.mp3"
        #expect(ListFile.text(Data(text.utf8)) == text)
        #expect(ListFile.text(Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)) == text)
        #expect(ListFile.text(try #require(text.data(using: .windowsCP1252))) == text)
        #expect(ListFile.text(try #require(text.data(using: .utf16))) == text)
        let bigEndian = try #require(text.data(using: .utf16BigEndian))
        #expect(ListFile.text(Data([0xFE, 0xFF]) + bigEndian) == text)
    }

    @Test func readsACueSheet() {
        let cue = list(
            """
            REM GENRE "Fiction"
            REM DATE 2019-04
            PERFORMER "Ann "The Pen" Author"
            TITLE "Book"
            FILE "Book part.wav" WAVE
              TRACK 01 AUDIO
                TITLE "One"
                PERFORMER "Reader"
                INDEX 01 00:00:00
              TRACK 02 AUDIO
                INDEX 00 01:59:00
                INDEX 01 120:01:45
                TITLE "Late title"
              TRACK 03 MODE1/2352
                INDEX 01 121:00:00
              TRACK 04 AUDIO
                TITLE "Lost"
            """, "/b/x.cue")
        #expect(cue.performer == "Ann \"The Pen\" Author")
        #expect(cue.album == "Book")
        #expect(cue.genre == "Fiction")
        #expect(cue.year == "2019")
        #expect(cue.entries.map(\.title) == ["One", "Late title"])
        #expect(cue.entries.map(\.start) == [0, 7201.6])
        #expect(cue.misplaced == 1)
    }

    /// Exact Audio Copy puts the pause at the end of the previous file.
    @Test func followsAnIndexIntoTheNextFile() {
        let cue = list(
            """
            FILE 01 One.mp3 MP3
            TRACK 01 AUDIO
            INDEX 01 00:00:00
            TRACK 02 AUDIO
            INDEX 00 03:00:00
            FILE 02 Two.mp3 MP3
            INDEX 01 00:00:00
            """, "/b/x.cue")
        #expect(cue.entries.map(\.path) == ["01 One.mp3", "02 Two.mp3"])
    }

    @Test func refusesWhatIsNotAList() throws {
        let fixture = try Fixture()
        let url = fixture.root.appending(path: "x.cue")
        #expect(throws: ListError.unreadable(url)) { try ListFile(contentsOf: url) }
        try Data("REM nothing".utf8).write(to: url)
        #expect(throws: ListError.unreadable(url)) { try ListFile(contentsOf: url) }
        try Data(count: 5 << 20).write(to: url)
        #expect(throws: ListError.unreadable(url)) { try ListFile(contentsOf: url) }
    }
}

@Suite struct EntryFinderTests {
    private let finder = EntryFinder(
        files: ["/lib/b/CD1/01.mp3", "/lib/b/CD2/01.mp3", "/lib/b/CD2/Café 100%.mp3"]
            .map { URL(filePath: $0) },
        folder: URL(filePath: "/lib/b"), list: URL(filePath: "/lib/b/lists/x.m3u"),
        ignoresExtension: false)

    @Test(arguments: [
        ("../CD1/01.mp3", 0), ("CD2/01.mp3", 1), ("CD2\\01.mp3", 1), (".\\cd2\\01.MP3", 1),
        ("/lib/b/CD1/01.mp3", 0), ("D:\\Audio\\b\\CD2\\01.mp3", 1), ("Cafe\u{301} 100%.mp3", 2),
        ("file:///old/place/CD2/Caf%C3%A9%20100%25.mp3", 2), ("Caf%C3%A9 100%25.mp3", 2),
    ])
    func finds(entry: String, index: Int) {
        #expect(finder.find(entry) == .file(index))
    }

    @Test(arguments: [
        "../../secret.mp3", "..\\..\\CD1\\01.mp3", "../../../../../../../etc/passwd",
        "/etc/passwd", "C:\\Windows\\x.mp3", "https://example.com/01.mp3", "smb://nas/CD2/01.mp3",
        "%2e%2e/%2e%2e/%2e%2e/secret.mp3",
    ])
    func neverLeavesTheFolder(entry: String) {
        if case .file = finder.find(entry) { Issue.record("It found \(entry)") }
    }

    @Test func tellsOutsideFromMissing() {
        #expect(finder.find("../../secret.mp3") == .outside)
        #expect(finder.find("..\\..\\secret.mp3") == .outside)
        #expect(finder.find("/etc/passwd") == .outside)
        #expect(finder.find("https://example.com/01.mp3") == .outside)
        #expect(finder.find("03.mp3") == .missing)
        #expect(finder.find("/lib/b/CD1/03.mp3") == .missing)
        // Two files have this name.
        #expect(finder.find("01.mp3") == .missing)
    }
}

@Suite struct ListFitTests {
    private let files = ["/b/a.mp3", "/b/b.mp3", "/b/c.mp3"].map { SourceFile.fake($0) }

    private func offer(_ lists: ListFile..., files: [SourceFile]? = nil) -> BookPlan {
        var plan = fakePlan(files ?? self.files)
        plan.offer(lists)
        return plan
    }

    private func issues(_ plan: BookPlan) -> [ListIssue] { plan.options.last?.list?.issues ?? [] }

    @Test func usesTheOnlyOneThatFits() {
        var plan = offer(
            list(
                "#PLAYLIST:Name\n#EXTINF:101,C\nc.mp3\n#EXTINF:99,A\na.mp3\n#EXTINF:-1,B\nb.mp3"))
        #expect(plan.automaticSource == .list(URL(filePath: "/b/list.m3u")))
        #expect(plan.source == plan.automaticSource)
        #expect(plan.chapters.map(\.title) == ["C", "A", "B"])
        #expect(plan.tags.album == "Name")
        plan.use(.fileNames)
        #expect(plan.chapters.map(\.title) == ["a", "b", "c"])
    }

    @Test func doesNotSayItUsesOneThatChangesNothing() {
        let plan = offer(list("a.mp3\nb.mp3\nc.mp3"))
        #expect(plan.source == .fileNames)
        #expect(plan.options.count == 2)
    }

    @Test(arguments: [
        ("c.mp3\na.mp3", ListIssue.omitted(["b.mp3"])),
        ("c.mp3\na.mp3\nb.mp3\nx/d.mp3", .missing(["d.mp3"])),
        ("c.mp3\na.mp3\nb.mp3\n../../d.mp3", .outside(["d.mp3"])),
        ("c.mp3\na.mp3\nb.mp3\nc.mp3", .repeated(["c.mp3"])),
        ("#EXTINF:110,x\nc.mp3\na.mp3\nb.mp3", .differentLengths(files: 1, largest: 10)),
    ])
    func neverUsesAPoorFitByItself(text: String, expected: ListIssue) {
        let plan = offer(list(text))
        #expect(issues(plan) == [expected])
        #expect(plan.source == .fileNames)
        #expect(plan.automaticSource == nil)
    }

    @Test func putsWhatIsMissingInTheListAtTheEnd() {
        var plan = offer(list("c.mp3\na.mp3"))
        plan.use(plan.options[1].source)
        #expect(plan.includedChapters.map(\.title) == ["c", "a", "b"])
    }

    @Test func leavesTheChoiceWhenTwoFit() {
        let plan = offer(
            list("c.mp3\na.mp3\nb.mp3", "/b/1.m3u"), list("b.mp3\na.mp3\nc.mp3", "/b/2.m3u"))
        #expect(plan.source == .fileNames)
        #expect(plan.options.count == 3)
    }

    @Test func countsTheSameListTwiceAsOne() {
        let text = "c.mp3\na.mp3\nb.mp3"
        let plan = offer(list(text, "/b/x.m3u"), list(text, "/b/x.m3u8"))
        #expect(plan.automaticSource == .list(URL(filePath: "/b/x.m3u8")))
        #expect(plan.options.count == 2)
    }

    @Test func joinsTheListsOfEachDisc() {
        let files = ["/b/CD1/1.mp3", "/b/CD1/2.mp3", "/b/CD2/1.mp3"].map { SourceFile.fake($0) }
        let plan = offer(
            list("#EXTINF:100,Three\n1.mp3", "/b/CD2/x.m3u"),
            list("#EXTINF:100,One\n1.mp3\n#EXTINF:100,Two\n2.mp3", "/b/CD1/x.m3u"), files: files)
        #expect(plan.chapters.map(\.title) == ["One", "Two", "Three"])
        #expect(plan.options.last?.list?.urls.count == 2)
        #expect(plan.automaticSource != nil)
    }

    @Test func keepsNamesWhenTheTitlesRepeat() {
        let plan = offer(
            list("#EXTINF:-1,Book\nc.mp3\n#EXTINF:-1,Book\na.mp3\n#EXTINF:-1,Book\nb.mp3"))
        #expect(plan.chapters.map(\.title) == ["c", "a", "b"])
        #expect(plan.options.last?.list?.hasTitles == false)
    }

    @Test func removesTheAuthorFromTheTitles() {
        var plan = fakePlan(Array(files.prefix(2)), author: "Ann")
        plan.offer([list("#EXTINF:-1,Ann - One - part\na.mp3\n#EXTINF:-1,Ann - Two\nb.mp3")])
        #expect(plan.chapters.map(\.title) == ["One - part", "Two"])
    }

    private let cue = """
        TITLE "Album"
        FILE "a.wav" WAVE
        TRACK 01 AUDIO
        TITLE "One"
        INDEX 01 00:02:00
        TRACK 02 AUDIO
        TITLE "Two"
        INDEX 01 00:40:00
        """

    @Test func dividesALongFile() {
        let plan = offer(list(cue, "/b/a.cue"), files: [files[0]])
        #expect(plan.chapters.map(\.title) == ["One", "Two"])
        // What comes before the first mark is not lost.
        #expect(plan.chapters.map(\.pieces[0].range) == [0..<40, 40..<100])
    }

    @Test func offersACueSheetForARenamedFile() {
        let plan = offer(list(cue, "/b/a.cue"), files: [.fake("/b/z.mp3")])
        #expect(issues(plan) == [.otherName("a.wav")])
        #expect(plan.source == .fileNames)
    }

    @Test func leavesOutMarksThatCannotBe() {
        let bad = cue + "\nTRACK 03 AUDIO\nINDEX 01 00:30:00\nTRACK 04 AUDIO\nINDEX 01 09:00:00"
        let plan = offer(list(bad, "/b/a.cue"), files: [files[0]])
        #expect(issues(plan) == [.misplaced(2)])
        #expect(plan.options.last?.chapters.count == 2)
    }

    @Test func refusesAListForAnotherBook() {
        var plan = fakePlan(files)
        let other = list("x.mp3\ny.mp3")
        #expect(throws: ListError.nothingInCommon(other.url)) { try plan.add(other) }
        #expect(plan.options.count == 1)
    }

    @Test func readsTheListsOfAFolder() async throws {
        let fixture = try Fixture()
        for name in ["1.mp3", "2.mp3"] { try fixture.track(name) }
        try Data("#EXTINF:3,Second\r\n2.mp3\r\n#EXTINF:3,First\r\n1.mp3\r\n".utf8)
            .write(to: fixture.book.appending(path: "book.m3u"))
        try Data("nothing".utf8).write(to: fixture.book.appending(path: "bad.cue"))
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        #expect(plan.chapters.map(\.title) == ["Second", "First"])
        #expect(plan.unusableLists.map(\.lastPathComponent) == ["bad.cue"])
    }

    @Test func convertsWhatACueSheetSays() async throws {
        let fixture = try Fixture()
        try fixture.track("Long.m4a", seconds: 9)
        try Data(
            """
            FILE "Long.wav" WAVE
            TRACK 01 AUDIO
            TITLE "Uno"
            INDEX 01 00:00:00
            TRACK 02 AUDIO
            TITLE "Dos"
            INDEX 01 00:04:00
            """.utf8
        ).write(to: fixture.book.appending(path: "Long.cue"))
        let result = try await fixture.convert { _ in }
        #expect(result.keptOriginalAudio)
        let chapters = try await fixture.chapters()
        #expect(chapters.map(\.title) == ["Uno", "Dos"])
        #expect(abs(chapters[1].start - 4) < 0.05)
    }
}
