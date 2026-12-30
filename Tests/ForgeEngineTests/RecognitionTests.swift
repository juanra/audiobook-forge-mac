import Foundation
import ImageIO
import Testing

@testable import ForgeEngine

/// Writes tags as programs do, and as they should not.
private struct TagWriter {
    var version: UInt8 = 4
    var flags: UInt8 = 0
    var body: [UInt8] = []

    static func big(_ number: Int) -> [UInt8] {
        (0..<4).map { UInt8(number >> (24 - 8 * $0) & 0xFF) }
    }
    static func safe(_ number: Int) -> [UInt8] {
        (0..<4).map { UInt8(number >> (21 - 7 * $0) & 0x7F) }
    }

    func frame(_ id: String, _ data: [UInt8], flags: UInt8 = 0, plain: Bool = false) -> [UInt8] {
        let size = version == 4 && !plain ? Self.safe(data.count) : Self.big(data.count)
        return Array(id.utf8) + size + [0, flags] + data
    }

    func chapter(
        _ id: String, _ start: Int, _ end: Int, _ title: String?
    ) -> [UInt8] {
        frame(
            "CHAP",
            Array(id.utf8) + [0] + Self.big(start) + Self.big(end)
                + [UInt8](repeating: 0xFF, count: 8)
                + (title.map { frame("TIT2", [3] + Array($0.utf8) + [0]) } ?? []))
    }

    var bytes: [UInt8] {
        Array("ID3".utf8) + [version, 0, flags] + Self.safe(body.count) + body
    }
}

private let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10] + Array("JFIF".utf8)

@Suite struct ID3TagTests {
    @Test(arguments: [3, 4] as [UInt8]) func readsChaptersTextAndCover(version: UInt8) throws {
        var tag = TagWriter(version: version)
        // Long enough for the two ways to write a size to differ.
        let long = String(repeating: "Long ", count: 60) + "end"
        tag.body =
            tag.frame("TIT2", [0] + Array("Minute Six".utf8))
            + tag.frame(
                "APIC", [0] + Array("image/jpeg\0".utf8) + [3] + Array("Album\0".utf8) + jpeg)
            + tag.frame("COMM", [0] + Array("engnote\0Hello".utf8))
            + tag.chapter("ch0", 0, 1500, "Opening") + tag.chapter("ch1", 1500, 9000, long)
            + tag.chapter("ch2", 9000, 9500, nil) + [UInt8](repeating: 0, count: 200)
        let read = try #require(ID3Tag(tag.bytes))
        #expect(read.text["TIT2"] == "Minute Six" && read.text["COMM"] == "Hello")
        #expect(read.cover?.data == Data(jpeg))
        #expect(read.chapters.map(\.title) == ["Opening", long, ""])
        #expect(read.chapters.map(\.start) == [0, 1.5, 9])
    }

    @Test func readsTheFourEncodings() throws {
        let text = "Diário é"
        let little = [0xFF, 0xFE] + [UInt8](text.data(using: .utf16LittleEndian)!)
        let big = [UInt8](text.data(using: .utf16BigEndian)!)
        let values: [[UInt8]] = [
            [0] + [UInt8](text.data(using: .isoLatin1)!), [1] + little + [0, 0],
            [1, 0xFE, 0xFF] + big, [2] + big + [0, 0], [3] + Array(text.utf8) + [0],
        ]
        for value in values {
            var tag = TagWriter()
            tag.body = tag.frame("TPE1", value)
            #expect(ID3Tag(tag.bytes)?.text["TPE1"] == text)
        }
        var tag = TagWriter()
        tag.body =
            tag.frame("TPE1", [9] + Array(text.utf8)) + tag.frame("TALB", [3, 0x41, 0, 0x42])
        #expect(ID3Tag(tag.bytes)?.text == ["TALB": "A"])
    }

    @Test func undoesUnsynchronisation() throws {
        let stored = jpeg.flatMap { $0 == 0xFF ? [$0, 0] : [$0] }
        let start = [UInt8(0)] + Array("image/jpeg\0".utf8) + [3, 0]
        var old = TagWriter(version: 3, flags: 0x80)
        // In 2.3 the sizes are those of before.
        old.body =
            Array("APIC".utf8) + TagWriter.big(start.count + jpeg.count) + [0, 0] + start + stored
        #expect(ID3Tag(old.bytes)?.cover?.data == Data(jpeg))
        var new = TagWriter()
        new.body = new.frame("APIC", start + stored, flags: 0x02)
        #expect(ID3Tag(new.bytes)?.cover?.data == Data(jpeg))
    }

    @Test func skipsExtendedHeadersAndWhatItCannotRead() throws {
        var old = TagWriter(version: 3, flags: 0x40)
        old.body = TagWriter.big(6) + [0, 0, 0, 0, 0, 0] + old.frame("TIT2", [0, 0x41])
        #expect(ID3Tag(old.bytes)?.text["TIT2"] == "A")
        var new = TagWriter(flags: 0x40)
        new.body =
            TagWriter.safe(6) + [1, 0] + new.frame("TPE1", [0, 0x42], flags: 0x08)
            + new.frame("TIT2", TagWriter.safe(2) + [0, 0x41], flags: 0x01)
        #expect(ID3Tag(new.bytes)?.text == ["TIT2": "A"])
        for size in [0, 5, 4000] {
            var bad = TagWriter(flags: 0x40)
            bad.body = TagWriter.safe(size) + bad.frame("TIT2", [0, 0x41])
            #expect(ID3Tag(bad.bytes) == nil)
        }
    }

    /// Some programs write the sizes of 2.4 as those of 2.3.
    @Test func readsPlainSizesInANewTag() throws {
        var tag = TagWriter()
        let text = [UInt8(0)] + [UInt8](repeating: 0x61, count: 299)
        tag.body = tag.frame("TIT2", text, plain: true) + tag.frame("TPE1", [0, 0x42])
        let read = try #require(ID3Tag(tag.bytes))
        #expect(read.text["TIT2"]?.count == 299 && read.text["TPE1"] == "B")
    }

    @Test func refusesTimesThatCannotBe() throws {
        var tag = TagWriter()
        tag.body =
            tag.chapter("a", 0, 1000, "Good") + tag.chapter("b", 5000, 2000, "Backwards")
            + tag.chapter("c", 0xFFFF_FFFF, 0xFFFF_FFFF, "Unsaid")
            + tag.frame("CHAP", Array("no end".utf8)) + tag.frame("CHAP", [0x61, 0, 1, 2, 3])
        #expect(ID3Tag(tag.bytes)?.chapters.map(\.title) == ["Good"])
    }

    @Test func survivesSizesThatLie() {
        for size in [0xFFFF_FFFF, 0x7F7F_7F7F, 1000, 11] {
            for version: UInt8 in [3, 4] {
                var tag = TagWriter(version: version)
                tag.body = Array("TIT2".utf8) + TagWriter.big(size) + [0, 0, 0, 0x41]
                #expect(ID3Tag(tag.bytes)?.text.isEmpty != false)
            }
        }
        #expect(ID3Tag([]) == nil && ID3Tag(Array("ID3".utf8)) == nil)
        #expect(ID3Tag(Array("ID3".utf8) + [2, 0, 0, 0, 0, 0, 0]) == nil)
        // Larger than any real one.
        #expect(ID3Tag(Array("ID3".utf8) + [4, 0, 0, 0x7F, 0x7F, 0x7F, 0x7F]) == nil)
    }

    @Test func readsABoundedNumberOfFrames() throws {
        var tag = TagWriter()
        let one = tag.chapter("c", 1, 2, nil)
        tag.body = Array(repeatElement(one, count: ID3Tag.maxFrames + 500).joined())
        #expect(try #require(ID3Tag(tag.bytes)).chapters.count == ID3Tag.maxFrames)
    }

    /// Whatever is wrong with it, it is read or refused, never a crash.
    @Test func survivesDamage() {
        var random = SystemRandomNumberGenerator()
        for version: UInt8 in [3, 4] {
            for flags: UInt8 in [0, 0x40, 0x80, 0xC0] {
                var tag = TagWriter(version: version, flags: flags)
                tag.body =
                    tag.frame("TIT2", [1, 0xFF, 0xFE, 0x41, 0]) + tag.chapter("ch", 0, 9, "One")
                    + tag.frame(
                        "APIC", [1] + Array("image/png\0".utf8) + [3, 0xFF, 0xFE, 0, 0] + jpeg)
                    + tag.frame("COMM", [2] + Array("eng".utf8) + [0, 0, 0, 0x41])
                let whole = tag.bytes
                for length in 0...whole.count { _ = ID3Tag(Array(whole.prefix(length))) }
                for _ in 0..<1500 {
                    var bytes = whole
                    for _ in 0..<Int.random(in: 1...4, using: &random) {
                        bytes[Int.random(in: 6..<bytes.count, using: &random)] =
                            [0, 1, 0x7F, 0x80, 0xFF, .random(in: 0...255)].randomElement()!
                    }
                    _ = ID3Tag(bytes)
                }
            }
        }
    }

    /// The whole way, from a real file.
    @Test func givesTheBookItsChapters() async throws {
        let fixture = try Fixture()
        try fixture.track("Ann_Lee_-_Two_Words.mp3", seconds: 6, ["-map_metadata", "-1"])
        let file = fixture.book.appending(path: "Ann_Lee_-_Two_Words.mp3")
        let audio = try Data(contentsOf: file)
        let size =
            audio.starts(with: Array("ID3".utf8))
            ? 10 + audio[6..<10].reduce(0) { $0 << 7 | Int($1) } : 0
        var tag = TagWriter()
        tag.body =
            tag.frame(
                "APIC", [0] + Array("image/jpeg\0".utf8) + [3] + Array("Album cover\0".utf8) + jpeg)
            + tag.chapter("0", 0, 2000, "Start") + tag.chapter("1", 2000, 4000, "Middle")
            + tag.chapter("2", 4000, 6000, "End") + tag.chapter("3", 900_000, 901_000, "Beyond")
        try (Data(tag.bytes) + audio.dropFirst(size)).write(to: file)
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        #expect(plan.source == .embedded)
        #expect(plan.chapters.map(\.title) == ["Start", "Middle", "End"])
        #expect(plan.cover?.data == Data(jpeg))
        #expect(plan.tags.title == "Two Words" && plan.tags.artist == "Ann Lee")
    }
}

@Suite struct BookNameTests {
    @Test func dividesOnlyItsOwnForm() {
        let name = BookName(underscored: "Kai-Fu_Lee,_Ann_B._Roe_-_AI_Native_7.0_(2nd_Ed)")
        #expect(name?.author == "Kai-Fu Lee, Ann B. Roe" && name?.title == "AI Native 7.0 (2nd Ed)")
        #expect(BookName(underscored: "A_-_B_-_C")?.title == "B - C")
        for other in ["Frank Herbert - Dune", "Some_Book", "_-_Title", "Author_-_", "A_-_B c", ""] {
            #expect(BookName(underscored: other) == nil)
        }
    }

    @Test func aTagWinsOverTheName() async throws {
        let fixture = try Fixture()
        try fixture.track("Ann_Lee_-_Wrong.mp3", ["-metadata", "title=Right: a Story"])
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        #expect(plan.tags.title == "Right: a Story" && plan.tags.album == "Right: a Story")
        #expect(plan.tags.artist == "Ann Lee" && plan.tags.albumArtist == "Ann Lee")
        #expect(plan.name?.used == [.album, .author])
    }

    @Test func aNumberIsNotTheTitleOfTheBook() async throws {
        let fixture = try Fixture()
        try fixture.track("Ann_Lee_-_Two_Words.mp3", ["-metadata", "title=Track 01"])
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        #expect(plan.tags.title == "Two Words" && plan.name?.used == [.title, .album, .author])
    }

    @Test func tellsNumbersFromNames() {
        for title in [
            "7", "001", "Chapter 7", "CHAPTER SEVEN", "Capítulo 12", "Part 2, Chapter 3",
            "track01", "Kapitel IV", "第3章", "Chapter Twenty-One",
        ] { #expect(GenericTitle.isNumber(title), "\(title)") }
        for title in ["Chapter 7: The Raid", "Dune", "Preface", "Chapter", "7 Rules", "", "Mix"] {
            #expect(!GenericTitle.isNumber(title), "\(title)")
        }
    }
}

@Suite struct CompletionTests {
    private func plan(
        _ titles: [String] = ["01", "02"], author: String? = "Ann Lee", seconds: Double = 100
    ) -> BookPlan {
        let files = titles.map { title in
            SourceFile(
                id: UUID(), url: URL(filePath: "/b/\(title).mp3"), title: nil,
                content: .readable(
                    AudioInfo(
                        codec: .lossy, duration: seconds, sampleRate: 44_100, channels: 1,
                        bitRate: 64_000)))
        }
        let chapters = zip(files, titles).map {
            PlannedChapter(file: $0.id, range: 0..<seconds, title: $1)
        }
        var tags = BookTags()
        tags.title = "Two Words"
        tags.album = "Two Words"
        tags.artist = author
        tags.albumArtist = author
        var plan = BookPlan(
            folder: URL(filePath: "/b"), files: files, chapters: chapters, tags: tags,
            options: [ChapterOption(source: .fileNames, chapters: chapters)])
        plan.name = BookName(author: author, title: "Two Words")
        plan.name?.used = author == nil ? [.title, .album] : [.title, .album, .author]
        return plan
    }

    private func book(
        _ id: String = "B000000001", title: String = "Two Words", authors: [String] = ["Ann Lee"],
        duration: Double? = 200
    ) -> BookMetadata {
        BookMetadata(
            id: id, title: title, subtitle: "A Story", authors: authors, narrators: ["Bob Roe"],
            publisher: "House", year: "2020", language: nil, duration: duration, edition: nil,
            series: [.init(name: "Words", position: "2")], genres: ["Essay"],
            description: "About it", coverURL: nil)
    }

    private func list(_ titles: [String] = ["The Raid", "The End"], total: Double = 200)
        -> ChapterList
    {
        ChapterList(
            chapters: titles.map { .init(title: $0, duration: total / Double(titles.count)) },
            isAccurate: true)
    }

    private func match(_ book: BookMetadata, _ list: ChapterList?, _ plan: BookPlan)
        -> MatchCandidate
    {
        var match = plan.compare(with: book)
        if let list { match.add(list, for: plan) }
        return match
    }

    @Test func theChaptersSayTheLength() {
        let plan = plan()
        // The catalogue says hours more than its own chapters.
        var found = plan.compare(with: book(duration: 9000))
        #expect(found.hasSameDuration == false)
        found.add(list(total: 200.5), for: plan)
        #expect(found.hasSameDuration == true && found.durationDifference == 0.5)
        #expect(plan.certainMatch(among: [found], asin: nil)?.id == "B000000001")
    }

    @Test func isOnlyCertainWithTitleAuthorAndLength() {
        let plan = plan()
        func isCertain(_ book: BookMetadata, _ list: ChapterList?, asin: String? = nil) -> Bool {
            plan.certainMatch(among: [match(book, list, plan)], asin: asin) != nil
        }
        #expect(isCertain(book(), list()))
        #expect(isCertain(book(), nil))
        #expect(isCertain(book(title: "TWO, wórds: another"), list()))
        #expect(!isCertain(book(title: "Two Words More"), list()))
        #expect(!isCertain(book(authors: ["Someone Else"]), list()))
        #expect(!isCertain(book(), list(total: 260)))
        #expect(!isCertain(book(duration: nil), nil))
        // The identifier is enough with the length, and not without it.
        #expect(isCertain(book(title: "Zwei Wörter", authors: []), list(), asin: "B000000001"))
        #expect(!isCertain(book(), list(total: 260), asin: "B000000001"))
    }

    @Test func twoAsCertainAreForTheUser() {
        let plan = plan()
        let first = match(book(), list(), plan)
        let second = match(book("B000000002"), list(), plan)
        #expect(plan.certainMatch(among: [first, second], asin: nil) == nil)
        #expect(plan.certainMatch(among: [first, second], asin: second.id)?.id == second.id)
        // The one that fits to the second is not as certain as one that is a little off.
        let near = match(book("B000000003"), list(total: 204), plan)
        #expect(plan.certainMatch(among: [near, first], asin: nil)?.id == first.id)
    }

    @Test func withoutAnAuthorTheChaptersHaveToFit() {
        let plan = plan(author: nil)
        #expect(plan.certainMatch(among: [match(book(), list(), plan)], asin: nil) != nil)
        #expect(plan.certainMatch(among: [match(book(), nil, plan)], asin: nil) == nil)
        #expect(plan.certainMatch(among: [match(book(), list(total: 204), plan)], asin: nil) == nil)
    }

    @Test func knowsTheAuthorsHoweverTheyAreWritten() {
        #expect(book(authors: ["Kevin F. Adler"]).hasAuthor("Kevin Adler, Donald W. Burnes"))
        #expect(book(authors: ["Víctor Fernández"]).hasAuthor("Pope Francis & Victor Fernandez"))
        #expect(book(authors: ["Corina Dunlap"]).hasAuthor("Corina Dunlap ND MS"))
        #expect(!book(authors: ["Lee"]).hasAuthor("Ann Lee"))
        #expect(!book(authors: ["Ann Lee"]).hasAuthor("Bob Lee"))
        #expect(!book(authors: []).hasAuthor("Ann Lee"))
    }

    @Test func fillsOnlyWhatIsMissing() {
        var original = plan()
        original.tags.genre = "Mine"
        original.tags.comment = "A note"
        original.tags.series = "Other"
        var edited = original
        edited.tags.year = "1999"
        edited.tags.album = "Edited"
        edited.complete(
            with: match(book(), list(), edited), cover: CoverArt(data: Data(jpeg)),
            original: original)
        #expect(edited.tags.title == "Two Words: A Story" && edited.tags.album == "Edited")
        #expect(edited.tags.year == "1999" && edited.tags.genre == "Mine")
        #expect(edited.tags.comment == "A note" && edited.tags.description == "About it")
        #expect(edited.tags.series == "Other" && edited.tags.seriesPosition == nil)
        #expect(edited.tags.composer == "Bob Roe" && edited.tags.asin == "B000000001")
        #expect(edited.cover != nil)
        #expect(
            edited.source == .internet && edited.chapters.map(\.title) == ["The Raid", "The End"])
        #expect(edited.options.map(\.source) == [.fileNames, .internet])

        edited.tags.publisher = "Changed later"
        var back = edited
        var left = edited.tags
        left.publisher = "House"
        back.restore(original, tags: left, coverSize: jpeg.count, chapters: true)
        #expect(back.tags.title == "Two Words" && back.tags.asin == nil && back.cover == nil)
        #expect(back.tags.publisher == "Changed later")
        #expect(back.source == .fileNames && back.chapters.map(\.title) == ["01", "02"])
    }

    @Test func takesOnlyALargerCover() throws {
        func image(_ side: Int) throws -> CoverArt {
            let context = try #require(
                CGContext(
                    data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let data = NSMutableData()
            let file = try #require(
                CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(file, try #require(context.makeImage()), nil)
            #expect(CGImageDestinationFinalize(file))
            return try #require(CoverArt(data: data as Data))
        }
        let (small, large) = (try image(64), try image(240))
        #expect(large.pixels?.width == 240)
        func completed(_ old: CoverArt?, with new: CoverArt, now: CoverArt?) -> BookPlan {
            var original = plan()
            original.setCover(old, from: .user)
            var result = original
            result.setCover(now, from: .user)
            result.complete(with: match(book(), list(), result), cover: new, original: original)
            return result
        }
        var better = completed(small, with: large, now: small)
        #expect(better.cover == large)
        #expect(completed(large, with: small, now: large).cover == large)
        // Chosen or removed by the user.
        #expect(completed(nil, with: large, now: small).cover == small)
        #expect(completed(small, with: large, now: nil).cover == nil)
        // One that cannot be measured is not replaced.
        let odd = CoverArt(data: Data(jpeg))
        #expect(completed(odd, with: large, now: odd).cover == odd)

        var original = plan()
        original.setCover(small, from: .user)
        better.restore(
            original, tags: better.tags, coverSize: large.data.count, chapters: true)
        #expect(better.cover == small)
    }

    @Test func aTitleFromTheTagsStays() {
        var original = plan()
        original.name?.used = [.album]
        var plan = original
        plan.complete(with: match(book(), nil, plan), cover: nil, original: original)
        #expect(plan.tags.title == "Two Words" && plan.source == .fileNames)
    }

    @Test func tellsTheNarratorFromTheAuthor() {
        var original = plan()
        original.tags.artist = "Bob Roe"
        original.tags.albumArtist = "Bob Roe"
        original.name?.used = [.title, .album]
        var plan = original
        let found = match(book(), nil, plan)
        #expect(plan.certainMatch(among: [found], asin: nil) != nil)
        plan.complete(with: found, cover: nil, original: original)
        #expect(plan.tags.artist == "Ann Lee" && plan.tags.albumArtist == "Ann Lee")
        #expect(plan.tags.composer == "Bob Roe")

        // Not when it is someone else.
        original.tags.artist = "The House"
        plan = original
        plan.complete(with: found, cover: nil, original: original)
        #expect(plan.tags.artist == "The House")
    }

    @Test func changesTheChaptersOnlyWhenTheySayLess() {
        func result(_ local: [String], _ list: ChapterList) -> ChapterSource {
            let original = plan(local)
            var plan = original
            plan.complete(with: match(book(), list, plan), cover: nil, original: original)
            return plan.source
        }
        let two = ["Chapter 1", "Chapter 2"]
        #expect(result(two, list()) == .internet)
        #expect(result(["Two Words 01", "Two Words 02"], list()) == .internet)
        #expect(result(["Opening Credits", "Chapter One"], list()) == .internet)
        #expect(result(["01 - The Raid", "02 - Home"], list()) == .fileNames)
        #expect(result(["The Raid", "Home"], list()) == .fileNames)
        // The catalogue only has numbers.
        #expect(result(two, list(["Opening Credits", "Chapter 1"])) == .fileNames)
        // Other cuts, on audio of another length.
        #expect(result(two, list(["A", "B", "C"], total: 200)) == .internet)
        #expect(result(two, list(["A", "B", "C"], total: 202)) == .fileNames)
    }

    @Test func chaptersTheUserChangedStay() {
        let original = plan()
        var plan = original
        plan.chapters[0].title = "Mine"
        plan.complete(with: match(book(), list(), plan), cover: nil, original: original)
        #expect(plan.source == .fileNames && plan.chapters[0].title == "Mine")
    }
}
