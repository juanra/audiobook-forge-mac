import Foundation
import Testing

@testable import ForgeEngine

/// Files and services can say any number. None of them may stop the app.
@Suite struct DamageTests {
    static let numbers = [
        "inf", "-inf", "nan", "infinity", "-1", "-99999999999999999999",
        String(repeating: "9", count: 20), String(repeating: "9", count: 400), "3600001",
    ]

    @Test(arguments: numbers) func playlistLengths(number: String) {
        let list = list("#EXTINF:\(number),One\na.mp3")
        #expect(list.entries == [.init(path: "a.mp3", title: "One")])
    }

    @Test(arguments: numbers) func cueTimes(number: String) {
        for time in ["\(number):00:00", "00:\(number):00", "00:00:\(number)"] {
            let cue = list(
                "FILE \"a.mp3\" MP3\nTRACK \(number) AUDIO\nINDEX 01 \(time)", "/b/x.cue")
            #expect(cue.entries.isEmpty)
            #expect(cue.misplaced == 1)
        }
    }

    @Test func neroTimes() {
        let mark: [UInt8] = Array(repeating: 0xFF, count: 8) + [1, 65]
        let marks = EmbeddedChapter.parseNero([1, 0, 0, 0, 0, 0, 0, 0, 1] + mark)
        #expect(marks.count == 1 && marks[0].start.isFinite)
        #expect(marks.allSatisfy { !$0.start.isPlausibleLength })
    }

    @Test(arguments: ["1e300", "-1e300", "-1", "3600000001"])
    func catalogueLengths(number: String) async throws {
        let answer = """
            {"isAccurate":true,"brandIntroDurationMs":\(number),"brandOutroDurationMs":\(number),
            "chapters":[{"title":"One","lengthMs":1234}]}
            """
        let service = FakeService(["/books/B000000001/chapters": [(200, answer)]])
        let list = try await service.source.chapters(id: "B000000001")
        #expect(list.intro == 0 && list.outro == 0)

        let bad = answer.replacing("1234", with: number)
        let other = FakeService(["/books/B000000001/chapters": [(200, bad)]])
        await #expect(throws: MetadataError.unexpectedResponse) {
            try await other.source.chapters(id: "B000000001")
        }
        let book = FakeService([
            "/books/B000000001": [
                (200, #"{"asin":"B000000001","title":"x","runtimeLengthMin":\#(number)}"#)
            ]
        ])
        let duration = try await book.source.book(id: "B000000001").duration
        #expect(duration == nil)
    }

    /// They are part of the first and the last chapter.
    @Test func catalogueIntrosLongerThanTheirChapter() async throws {
        func list(_ intro: Int, _ outro: Int) async throws -> ChapterList {
            let answer = """
                {"isAccurate":true,"brandIntroDurationMs":\(intro),"brandOutroDurationMs":\(outro),
                "chapters":[{"title":"One","lengthMs":5000},{"title":"Two","lengthMs":3000}]}
                """
            let service = FakeService(["/books/B000000001/chapters": [(200, answer)]])
            return try await service.source.chapters(id: "B000000001")
        }
        let good = try await list(5000, 3000)
        #expect(good.intro == 5 && good.outro == 3)
        let bad = try await list(5001, 3001)
        #expect(bad.intro == 0 && bad.outro == 0 && bad.chapters.count == 2)
    }

    @Test func discNumbersInNames() {
        let folders = ["CD 1", "CD " + String(repeating: "9", count: 40)]
        #expect(!BookFolder.isCompleteDiscSet(folders.map { URL(filePath: "/b/\($0)") }))
    }

    @Test(arguments: [.infinity, -.infinity, .nan, 1e300, -1e300, 5])
    func lengthsForDisplay(value: Double) {
        #expect(abs(Duration.safeSeconds(value).components.seconds) <= 1_000_000_000)
    }

    /// Every table of an MP4 with its numbers replaced by the largest ones.
    @Test(arguments: ["stsz", "stts", "stco", "stsc", "mdhd", "mvhd", "chpl", "esds", "elst"])
    func damagedTables(box: String) async throws {
        let fixture = try Fixture()
        try fixture.chapteredTrack("Book.m4b", [("A", 2), ("B", 2)])
        let url = fixture.book.appending(path: "Book.m4b")
        let good = try Data(contentsOf: url)
        for skipped in [4, 8, 12, 16] {
            var data = good
            var from = data.startIndex
            while let found = data.range(of: Data(box.utf8), in: from..<data.endIndex) {
                let start = found.upperBound + skipped
                data.replaceSubrange(start..<start + 8, with: Data(repeating: 0xFF, count: 8))
                from = start
            }
            try data.write(to: url)
            // It may be read or refused, but it has to end.
            guard let plan = try? await BookAnalyzer.analyze(folder: fixture.book) else { continue }
            #expect(plan.files.allSatisfy { ($0.audio?.duration ?? 0).isPlausibleLength })
            try? FileManager.default.removeItem(at: fixture.output)
            _ = try? await BookConverter().convert(plan, to: fixture.output)
        }
    }

    @Test func longLinesAndLists() throws {
        let start = ContinuousClock.now
        let long = String(repeating: " ", count: 900_000)
        #expect(list("#EXTINF:1,\(long)y\n\(long)x.mp3\n/a.mp3").entries.map(\.path) == ["/a.mp3"])
        #expect(list("FILE \(long)x WAVE", "/b/x.cue").entries.isEmpty)

        // As many entries as are allowed, against a book with as many files.
        let count = ListFile.maximumEntries / 2
        let files = (0..<count).map { SourceFile.fake("/b/CD\($0 % 9)/\($0).mp3") }
        let names = (0..<count).map { "D:\\x\\\($0).mp3\n..\\..\\y\($0).mp3" }
        var plan = fakePlan(files)
        plan.offer([list(names.joined(separator: "\n"))])
        #expect(plan.options.count == 2)
        #expect(ContinuousClock.now - start < .seconds(20))

        let fixture = try Fixture()
        let url = fixture.root.appending(path: "x.m3u")
        try Data(String(repeating: "a.mp3\n", count: 10_001).utf8).write(to: url)
        #expect(throws: ListError.unreadable(url)) { try ListFile(contentsOf: url) }
    }
}
