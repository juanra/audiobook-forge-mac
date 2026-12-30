import Foundation
import Testing

@testable import ForgeEngine

private func file(_ text: String) -> ChapterFile {
    ChapterFile(text, url: URL(filePath: "/b/chapters.txt"))
}

@Suite struct ChapterFileTests {
    @Test func readsTheThreeFormats() {
        let plain = file("Prologue\r\n\r\n  Chapter 1: The Beginning \n2001")
        #expect(plain.entries.map(\.title) == ["Prologue", "Chapter 1: The Beginning", "2001"])
        #expect(!plain.hasTimes)

        let timed = file("0:00:00 Prologue\n0:05:30 - One\n[01:15:45.5] Two\nnot a chapter")
        #expect(timed.entries.map(\.title) == ["Prologue", "One", "Two"])
        #expect(timed.entries.map(\.start) == [0, 330, 4545.5])
        #expect(timed.skipped == 1)
        #expect(file("00:00 A\n12:30 B").entries.map(\.start) == [0, 750])

        let numbered = file(
            "CHAPTER2=00:05:30.250\nCHAPTER2NAME=Two\nCHAPTER1=00:00:00.000\nCHAPTER1NAME=One\n"
                + "CHAPTER10=01:00:00.000")
        #expect(numbered.entries.map(\.title) == ["One", "Two", "Chapter 10"])
        #expect(numbered.entries.map(\.start) == [0, 330.25, 3600])
    }

    @Test(arguments: [
        "99999999999999999999:00:00", "1:99:00", "0:00:99", "1e999:00:00", "-1:00:00",
        "nan:00:00", "0:00:00.",
    ])
    func survivesAbsurdTimes(time: String) {
        for text in ["\(time) One", "0:00:00 Zero\n\(time) One", "CHAPTER1=\(time)"] {
            let list = file(text)
            for start in list.entries.compactMap(\.start) { #expect(start.isPlausibleLength) }
        }
        _ = file("CHAPTER99999999999999999999=00:00:00.000")
    }

    @Test func fitsNamesAndTimes() throws {
        var plan = fakePlan([.fake("/b/1.mp3", seconds: 100), .fake("/b/2.mp3", seconds: 100)])
        let same = plan.fit(file("0:00 One\n1:40 Two").entries)
        #expect(same.names?.map(\.title) == ["One", "Two"])
        #expect(same.times?.map(\.duration) == [100, 100])

        // Another number of chapters: only the times say where they go.
        let more = plan.fit(file("0:10 One\n1:00 Two\n2:30 Three").entries)
        #expect(more.names == nil)
        #expect(more.bookCount == 2)
        // The first takes what comes before it, and the second crosses the files.
        #expect(more.times?.map(\.duration) == [60, 90, 50])
        #expect(more.times?.map(\.pieces.count) == [1, 2, 1])

        #expect(plan.fit(file("One\nTwo\nThree").entries).names == nil)
        #expect(plan.fit(file("One\nTwo").entries).times == nil)
        #expect(plan.fit([]).names == nil && plan.fit([]).times == nil)
        let late = plan.fit(file("0:00 One\n0:00 Two\n9:00 Three").entries)
        #expect(late.times == nil && late.misplaced == 2)

        // Leaving one out is a way to make the numbers fit.
        plan.chapters[0].isIncluded = false
        #expect(plan.fit(file("Only").entries).names?.map(\.title) == ["1", "Only"])
    }

    @Test func isOneMoreSource() throws {
        var plan = fakePlan([.fake("/b/1.mp3"), .fake("/b/2.mp3")])
        let list = file("0:00 One\n1:40 Two")
        let fit = plan.fit(list.entries)
        plan.apply(try #require(fit.names), from: .names(list.url))
        plan.chapters[0].title = "Mine"
        plan.apply(try #require(fit.times), from: .times(list.url))
        #expect(plan.chapters.map(\.title) == ["One", "Two"])
        plan.use(.names(list.url))
        #expect(plan.chapters.map(\.title) == ["Mine", "Two"])
        plan.use(.fileNames)
        #expect(plan.chapters.map(\.title) == ["1", "2"])
    }

    @Test func pastedContentsLoseTheirPages() {
        let pasted = ChapterFile.pasted("Contents 1\nHome ..... 12\nThe Raid 40\nCatch 22 57")
        #expect(pasted?.map(\.title) == ["Contents", "Home", "The Raid", "Catch 22"])
        #expect(ChapterFile.pasted("Home\nCatch 22\nThe Raid")?.map(\.title)[1] == "Catch 22")
        #expect(ChapterFile.pasted(" \n ") == nil)
    }

    @Test func findsTheEPUBOfABook() async throws {
        func package(_ metadata: String) -> [String: String] {
            [
                "META-INF/container.xml":
                    "<container><rootfiles><rootfile full-path=\"a.opf\"/></rootfiles></container>",
                "a.opf": "<package xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><metadata>"
                    + metadata + "</metadata></package>",
            ]
        }
        let (fixture, first) = try epub(
            package(
                "<dc:title>The Long Road</dc:title><dc:title>A Guide</dc:title>"
                    + "<dc:creator>Doe, Jane;John Roe;</dc:creator>"))
        let (other, second) = try epub(
            package("<dc:title>The Long Road</dc:title><dc:creator>Someone Else</dc:creator>"))
        let folder = fixture.root.appending(path: "shelf/inside")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: first, to: folder.appending(path: "x.epub"))
        try FileManager.default.copyItem(at: second, to: folder.appending(path: "y.EPUB"))
        try Data("no".utf8).write(to: folder.appending(path: "broken.epub"))
        let shelf = await BookShelf.read(fixture.root.appending(path: "shelf"))
        func found(_ title: String?, _ author: String?) -> [String] {
            var tags = BookTags()
            (tags.title, tags.artist) = (title, author)
            return shelf.editions(of: tags).map(\.lastPathComponent)
        }
        #expect(found("The long road: a guide", "Jane Doe") == ["x.epub"])
        #expect(found("The Long Road", "John Roe") == ["x.epub"])
        #expect(found("The Long Road", nil) == ["x.epub", "y.EPUB"])
        #expect(found("The Long Road", "Nobody") == [] && found(nil, "Jane Doe") == [])
        #expect(found("The Road", "Jane Doe") == [] && shelf.only == nil)
        _ = other
    }

    private func epub(_ files: [String: String], stored: Bool = false) throws -> (Fixture, URL) {
        let fixture = try Fixture()
        let root = fixture.root.appending(path: "epub")
        for (name, text) in files {
            let url = root.appending(path: name)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let zip = Process()
        zip.executableURL = URL(filePath: "/usr/bin/zip")
        zip.currentDirectoryURL = root
        zip.arguments = ["-q", "-r"] + (stored ? ["-0"] : []) + ["../book.epub", "."]
        try zip.run()
        zip.waitUntilExit()
        return (fixture, fixture.root.appending(path: "book.epub"))
    }

    private static let container = """
        <?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="OEBPS/book.opf"/></rootfiles></container>
        """

    @Test(arguments: [true, false]) func readsTheContentsOfAnEPUB3(stored: Bool) throws {
        let (fixture, url) = try epub(
            [
                "META-INF/container.xml": Self.container,
                "OEBPS/book.opf": """
                <package xmlns="http://www.idpf.org/2007/opf"><manifest>
                <item href="text/the%20nav.xhtml" properties="scripted nav"/></manifest></package>
                """,
                "OEBPS/text/the nav.xhtml": """
                <!DOCTYPE html>
                <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
                <body><nav epub:type="landmarks"><ol><li><a href="#">Start</a></li></ol></nav>
                <nav epub:type="toc"><ol><li><a href="1">Prólogo &amp;&nbsp;más</a></li>
                <li><span>Part  One</span><ol><li><a href="2">El
                viaje</a></li></ol></li></ol></nav></body></html>
                """,
            ], stored: stored)
        defer { withExtendedLifetime(fixture) {} }
        let entries = try ChapterFile(contentsOf: url).entries
        #expect(entries.map(\.title) == ["Prólogo & más", "Part One", "El viaje"])
        #expect(entries.map(\.depth) == [0, 0, 1])
    }

    @Test func readsTheContentsOfAnEPUB2() throws {
        let (fixture, url) = try epub([
            "META-INF/container.xml": Self.container,
            "OEBPS/book.opf": """
            <package><manifest><item href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            </manifest></package>
            """,
            "OEBPS/toc.ncx": """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE ncx PUBLIC "-//NISO//DTD ncx 2005-1//EN"
              "http://www.daisy.org/z3986/2005/ncx-2005-1.dtd">
            <ncx><docTitle><text>Book</text></docTitle><navMap><navPoint><navLabel><text>One</text></navLabel>
            <navPoint><navLabel><text>One A</text></navLabel></navPoint></navPoint>
            <navPoint><navLabel><text>Two</text></navLabel></navPoint></navMap></ncx>
            """,
        ])
        defer { withExtendedLifetime(fixture) {} }
        #expect(try ChapterFile(contentsOf: url).entries.map(\.title) == ["One", "One A", "Two"])
    }

    private static let package = """
        <package><manifest><item href="nav.xhtml" properties="nav"/></manifest></package>
        """

    /// A book whose contents are `items`, with `head` before the root element.
    private func epub(head: String = "", items: String) throws -> (Fixture, URL) {
        try epub([
            "META-INF/container.xml": Self.container, "OEBPS/book.opf": Self.package,
            "OEBPS/nav.xhtml": """
            \(head)<html xmlns:epub="http://www.idpf.org/2007/ops"><body>
            <nav epub:type="toc"><ol>\(items)</ol></nav></body></html>
            """,
        ])
    }

    @Test(arguments: [
        "<!DOCTYPE html>\n",
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<!DOCTYPE html>\n",
        """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN"
            "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">

        """,
    ])
    func readsAnOrdinaryEPUB(head: String) throws {
        let (fixture, url) = try epub(
            head: head, items: "<li><a href=\"1\">Uno&nbsp;&mdash;&#160;dos</a></li>")
        #expect(try ChapterFile(contentsOf: url).entries.map(\.title) == ["Uno dos"])
        withExtendedLifetime(fixture) {}
    }

    /// Entities inside entities: 10 to the power of 9 copies. The names have a dash and the
    /// ampersands are written as numbers, so that nothing takes them for unknown ones.
    private static let bomb =
        "<!ENTITY e-0 \"boom boom\">"
        + (1...9).map { level in
            "<!ENTITY e-\(level) \""
                + String(repeating: "&#38;e-\(level - 1);", count: 10) + "\">"
        }.joined()

    @Test(arguments: [
        "<!DOCTYPE html [\(bomb)]>",
        "<!DOCTYPE html [<!ENTITY q \"]\">\(bomb)]>",
        "<!DOCTYPE html [<!ENTITY q ']>'>\(bomb)]>",
        "<!DOCTYPE html [<!-- ] -->\(bomb)]>",
        "<!DOCTYPE html SYSTEM \"a>b\" [\(bomb)]>",
        "<!DOCTYPE html SYSTEM \"a[b\" [\(bomb)]>",
        "<!DOCTYPE html><!DOCTYPE html [\(bomb)]>",
        "<!DOC<!DOCTYPE html>TYPE html [\(bomb)]>",
        "<!doctype html [\(bomb)]>",
    ])
    func neverExpandsEntities(head: String) throws {
        let (fixture, url) = try epub(head: head, items: "<li><a href=\"1\">x &e-9;</a></li>")
        expectQuickRefusal { (try? ChapterFile(contentsOf: url)) == nil }
        withExtendedLifetime(fixture) {}
    }

    /// In far less time and memory than expanding anything would take.
    private func expectQuickRefusal(_ isRefused: () -> Bool) {
        func peak() -> Int {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return usage.ru_maxrss
        }
        let before = peak()
        let time = ContinuousClock().measure {
            #expect(isRefused())
        }
        #expect(time < .seconds(3))
        // Other tests run at the same time, so this cannot be tighter.
        #expect(peak() - before < 400 << 20)
    }

    private static let utf8 = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
    private static let utf7 = "<?xml version=\"1.0\" encoding=\"UTF-7\"?>"
    /// A DOCTYPE whose angle brackets are letters until it is read as UTF-7.
    private static let hidden = "+ADw-!DOCTYPE html [\(bomb)]+AD4-"

    @Test(arguments: [
        "\(utf7)\(hidden)",
        "\(utf8)\(utf7)\(hidden)",
        "\(utf8)\n<?XML version=\"1.0\" encoding=\"UTF-7\"?>\(hidden)",
        "<!DOCTYPE html>\(utf7)\(hidden)",
        "\(utf8)<!DOCTYPE html>\(utf7)\(hidden)",
        "<!DOCTYPE html [\(utf7)]>\(hidden)",
    ])
    func trustsNoDeclaredEncoding(head: String) throws {
        let (fixture, url) = try epub(head: head, items: "<li><a href=\"1\">x &e-9;</a></li>")
        expectQuickRefusal { (try? ChapterFile(contentsOf: url)) == nil }
        withExtendedLifetime(fixture) {}
    }

    @Test(arguments: [
        "<!DOCTYPE html [<!ENTITY % x SYSTEM \"file:///etc/passwd\"> %x;]>",
        "<!DOCTYPE html [<!ATTLIST li b CDATA \"again and again\">]>",
    ])
    func refusesOtherDeclarations(head: String) throws {
        let (fixture, url) = try epub(head: head, items: "<li><a href=\"1\">One</a></li>")
        expectQuickRefusal { (try? ChapterFile(contentsOf: url)) == nil }
        withExtendedLifetime(fixture) {}
    }

    /// The parser does not tell about these, but it does not open them either.
    @Test func opensNothingOutsideTheEPUB() throws {
        let secret = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        try Data("secret".utf8).write(to: secret)
        defer { try? FileManager.default.removeItem(at: secret) }
        let page = """
            <!DOCTYPE html [<!ENTITY e-x SYSTEM "\(secret.absoluteString)">]>
            <html><nav type="toc"><ol><li><a>One &e-x;</a></li></ol></nav></html>
            """
        let titles = EPUB.entries(in: Data(page.utf8), isPage: true)?.map(\.title)
        #expect(titles == nil || titles == ["One"])
    }

    /// With and without a mark at the start that says which one it is.
    @Test(
        arguments: [
            ([], String.Encoding.utf16LittleEndian), ([], .utf16BigEndian),
            ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian),
            ([0xFF, 0xFE, 0, 0], .utf32LittleEndian), ([], .utf32BigEndian),
        ] as [([UInt8], String.Encoding)])
    func readsUTF16AndStillRefusesEntities(mark: [UInt8], encoding: String.Encoding) throws {
        func page(_ head: String, _ title: String) throws -> Data {
            let text = """
                <?xml version="1.0" encoding="UTF-16"?>\(head)
                <html><nav type="toc"><ol><li><a>\(title)</a></li></ol></nav></html>
                """
            return Data(mark) + (try #require(text.data(using: encoding)))
        }
        let isUTF16 = encoding != .utf32LittleEndian && encoding != .utf32BigEndian
        let good = EPUB.entries(in: try page("<!DOCTYPE html>", "Año&nbsp;1"), isPage: true)
        #expect(good?.map(\.title) == (isUTF16 ? ["Año 1"] : nil))
        let bad = try page("<!DOCTYPE html [\(Self.bomb)]>", "x &e-9;")
        expectQuickRefusal { EPUB.entries(in: bad, isPage: true) == nil }
    }

    @Test func refusesWhatUnpacksToMoreThanItSays() throws {
        let long = String(repeating: "<!-- padding padding padding -->", count: 60_000)
        let (fixture, url) = try epub(items: "<li><a href=\"1\">One</a></li>\(long)")
        #expect(try ChapterFile(contentsOf: url).entries.count == 1)
        let whole = try Data(contentsOf: url)
        // Its place in the directory at the end, where the sizes that count are.
        let name = try #require(whole.range(of: Data("OEBPS/nav.xhtml".utf8), options: .backwards))
        for size in [UInt32(1), 200, 1 << 20, 3 << 20, .max] {
            var changed = whole
            changed.replaceSubrange(
                name.lowerBound - 22..<name.lowerBound - 18,
                with: withUnsafeBytes(of: size.littleEndian) { Data($0) })
            try changed.write(to: url)
            #expect(throws: ListError.self) { try ChapterFile(contentsOf: url) }
        }
        withExtendedLifetime(fixture) {}
    }

    @Test func refusesAnEntryAboveTheLimit() throws {
        let long = String(repeating: "<!-- padding padding padding -->", count: 140_000)
        let (fixture, url) = try epub(items: "<li><a href=\"1\">One</a></li>\(long)")
        #expect(throws: ListError.self) { try ChapterFile(contentsOf: url) }
        withExtendedLifetime(fixture) {}
    }

    @Test func refusesEndlessContents() throws {
        let many = String(repeating: "<li><a href=\"1\">One</a></li>", count: 20_000)
        let deep = 50_000
        let nested =
            String(repeating: "<li><a>One</a><ol>", count: deep)
            + String(repeating: "</ol></li>", count: deep)
        for items in [many, nested] {
            let (fixture, url) = try epub(items: items)
            #expect(throws: ListError.self) { try ChapterFile(contentsOf: url) }
            withExtendedLifetime(fixture) {}
        }
    }

    @Test func survivesADamagedEPUB() throws {
        let (fixture, url) = try epub(["META-INF/container.xml": Self.container])
        #expect(throws: ListError.unreadable(url)) { try ChapterFile(contentsOf: url) }
        let whole = try Data(contentsOf: url)
        for length in stride(from: 0, to: whole.count, by: 7) {
            try whole.prefix(length).write(to: url)
            #expect(throws: ListError.self) { try ChapterFile(contentsOf: url) }
        }
        for index in stride(from: 0, to: whole.count, by: 3) {
            var damaged = whole
            damaged[index] = 0xFF
            try damaged.write(to: url)
            #expect(throws: ListError.self) { try ChapterFile(contentsOf: url) }
        }
        withExtendedLifetime(fixture) {}
    }
}

@Suite struct ASINTests {
    @Test func findsItInNames() {
        for name in [
            "Book Title [B00G3L6JMS]", "B00G3L6JMS - Book Title", "B00G3L6JMS_Book Title",
            "The Martian - B00G3L6JMS - Andy Weir", "(B00G3L6JMS)",
        ] { #expect(ASIN.find(in: name) == "B00G3L6JMS") }
        for name in ["No ASIN", "B12345", "BLACKBIRDS", "XB00G3L6JMS", "b00g3l6jms"] {
            #expect(ASIN.find(in: name) == nil)
        }
    }

    @Test(arguments: [
        ("Book Title [B00G3L6JMS]", "Book Title"), ("B00G3L6JMS - Book Title", "Book Title"),
        ("The Martian - B00G3L6JMS - Andy Weir", "The Martian - Andy Weir"),
        ("Dune (B00G3L6JMS) Part 1", "Dune Part 1"), ("B00G3L6JMS", "B00G3L6JMS"),
        ("- Odd -", "- Odd -"),
    ])
    func leavesTheTitle(name: String, title: String) { #expect(ASIN.remove(from: name) == title) }

    @Test func readsWhatIsTyped() {
        #expect(ASIN.read(" b00g3l6jms ")?.id == "B00G3L6JMS")
        #expect(ASIN.read("1524779261")?.id == "1524779261")
        let link = ASIN.read("https://www.audible.co.uk/pd/The-Martian/B082BHJMFF?ref=a_x_C5GH66")
        #expect(link?.id == "B082BHJMFF" && link?.region == .uk)
        #expect(ASIN.read("audible.es/pd/B082BHJMFF")?.region == .es)
        for text in [
            "The Martian", "Blackbirds", "https://example.com/audible.com/B082BHJMFF",
            "https://notaudible.com/pd/B082BHJMFF", "https://www.audible.com/pd/The-Martian",
        ] { #expect(ASIN.read(text) == nil, "\(text)") }
    }

    @Test func comesFromTheFolderAndStaysOutOfTheTitle() async throws {
        let fixture = try Fixture()
        let folder = fixture.root.appending(path: "Emma [B00G3L6JMS]", directoryHint: .isDirectory)
        try fixture.track("1.mp3")
        try FileManager.default.moveItem(at: fixture.book, to: folder)
        let plan = try await BookAnalyzer.analyze(folder: folder)
        #expect(plan.tags.asin == "B00G3L6JMS")
        #expect(plan.tags.title == "Emma" && plan.tags.album == "Emma")
    }
}

@Suite struct PlanStorageTests {
    private func plan() throws -> BookPlan {
        var plan = fakePlan([.fake("/b/1.mp3"), .fake("/b/2.mp3")])
        plan.offer([
            ListFile("#EXTINF:100,B\n2.mp3\n#EXTINF:100,A\n1.mp3", url: URL(filePath: "/b/l.m3u"))
        ])
        plan.chapters[0].title = "Mine"
        plan.use(.fileNames)
        plan.setCover(CoverArt(data: Data([0xFF, 0xD8, 0xFF, 1])), from: .user)
        return plan
    }

    @Test func comesBackAsItWas() throws {
        let plan = try plan()
        var back = try JSONDecoder().decode(BookPlan.self, from: JSONEncoder().encode(plan))
        #expect(back.isConsistent)
        #expect(back.chapters == plan.chapters && back.source == plan.source)
        #expect(back.tags == plan.tags && back.cover == plan.cover)
        back.use(.list(URL(filePath: "/b/l.m3u")))
        #expect(back.chapters.map(\.title) == ["Mine", "A"])
    }

    @Test func followsAFolderThatMoved() throws {
        let plan = try plan().moved(
            from: URL(filePath: "/b", directoryHint: .isDirectory),
            to: URL(filePath: "/other/c", directoryHint: .isDirectory))
        #expect(plan.files.map(\.url.path) == ["/other/c/1.mp3", "/other/c/2.mp3"])
        #expect(plan.hasEdits(in: .list(URL(filePath: "/other/c/l.m3u"))))
        #expect(plan.isConsistent)
    }

    @Test func noticesPartsThatDoNotAgree() throws {
        var plan = try plan()
        plan.chapters.append(plan.chapters[0])
        #expect(!plan.isConsistent)
        plan = try self.plan()
        plan.chapters[0].pieces[0].file = UUID()
        #expect(!plan.isConsistent)
        plan = try self.plan()
        plan.options = []
        #expect(!plan.isConsistent)
    }

    @Test func joinsFinishedBooks() async throws {
        let fixture = try Fixture()
        try fixture.chapteredTrack("Zeta.m4b", [("One", 3), ("Two", 4)])
        try fixture.track("Alfa.m4b", ["-metadata", "album=Alfa"])
        var parts: [BookPlan] = []
        for name in ["Zeta.m4b", "Alfa.m4b"] {
            parts.append(
                try await BookAnalyzer.analyze(folder: fixture.book.appending(path: name)))
        }
        parts[0].chapters[1].title = "Edited"
        let plan = BookPlan.joined(parts)
        #expect(plan.isConsistent)
        #expect(plan.source == .embedded && plan.hasChapterEdits)
        #expect(plan.chapters.map(\.title) == ["One", "Edited", "Alfa"])
        let result = try await BookConverter().convert(plan, to: fixture.output)
        #expect(result.keptOriginalAudio)
        let starts = try await fixture.chapters().map(\.start)
        for (start, silence) in zip(starts, try fixture.silenceStarts()) {
            #expect(abs(start - silence) < 0.1)
        }
        #expect(starts.count == 3)
    }
}
