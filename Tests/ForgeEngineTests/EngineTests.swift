import Foundation
import Synchronization
import Testing

@testable import ForgeEngine

@Suite struct AnalysisTests {
    @Test func ordersTracksNaturally() async throws {
        let fixture = try Fixture()
        for name in ["10.mp3", "2.mp3", "1.mp3"] { try fixture.track(name, seconds: 1.2) }
        try Data("notes".utf8).write(to: fixture.book.appending(path: "notes.txt"))
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        #expect(plan.chapters.map(\.title) == ["1", "2", "10"])
        #expect(BookFolder.naturallyPrecedes("Disc 2 Track 9", "disc 2 track 10"))
    }

    @Test func usesTrackTitlesOnlyWhenTheyTellTracksApart() {
        func titles(_ first: String?, _ second: String?) -> [String] {
            BookAnalyzer.defaultTitles([
                SourceFile.fake("/b/01.mp3", title: first),
                SourceFile.fake("/b/02.mp3", title: second),
            ])
        }
        #expect(titles("Prologue", "One") == ["Prologue", "One"])
        #expect(titles("My Book", "My Book") == ["01", "02"])
        #expect(titles("Prologue", nil) == ["01", "02"])
    }

    @Test(arguments: ["mp3", "m4a", "flac"])
    func readsTagsAndCover(format: String) async throws {
        let fixture = try Fixture()
        try fixture.image("art.jpg")
        let codec = ["mp3": "libmp3lame", "m4a": "aac", "flac": "flac"][format]!
        try fixture.track(
            "1.\(format)",
            ["-i", fixture.root.appending(path: "art.jpg").path, "-map", "0", "-map", "1"]
                + ["-c:v", "copy", "-disposition:v:0", "attached_pic", "-c:a", codec]
                + (format == "mp3" ? ["-id3v2_version", "3"] : [])
                + ["-metadata", "artist=Alice / Bob", "-metadata", "album=AC/DC: Años"]
                + ["-metadata", "composer=Narrator", "-metadata", "date=2020"])
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        #expect(plan.tags.artist == "Alice / Bob")
        #expect(plan.tags.title == "AC/DC: Años")
        #expect(plan.tags.composer == "Narrator")
        #expect(plan.tags.year == "2020")
        #expect(plan.cover?.format == .jpeg)
    }

    @Test func measuresHeaderlessVariableBitRate() async throws {
        let fixture = try Fixture()
        try fixture.track("1.mp3", seconds: 8, ["-q:a", "4", "-write_xing", "0"])
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        #expect(abs(try #require(plan.files[0].audio).duration - 8) < 0.1)
    }

    @Test func rejectsAFolderWithoutAudio() async throws {
        let fixture = try Fixture()
        await #expect(throws: ForgeError.self) {
            try await BookAnalyzer.analyze(folder: fixture.book)
        }
    }
}

/// Chapters must match the audio for players with and without edit list support.
func expectChaptersMatchAudio(_ fixture: Fixture, count: Int) async throws {
    let chapters = try await fixture.chapters()
    #expect(chapters.count == count)
    for ignoringEdits in [false, true] {
        let silences = try fixture.silenceStarts(ignoringEdits: ignoringEdits)
        #expect(silences.count == count)
        for (chapter, silence) in zip(chapters, silences) {
            // The encoder's padding is silent too, so silence starts a bit earlier.
            #expect(abs(chapter.start - silence) < 0.12)
        }
    }
}

@Suite struct ConversionTests {
    @Test func buildsABookFromHeaderlessVariableBitRate() async throws {
        let fixture = try Fixture()
        for i in 1...12 { try fixture.track("\(i).mp3", ["-q:a", "4", "-write_xing", "0"]) }
        let result = try await fixture.convert { $0.tags.artist = "Alice / Bob" }
        #expect(!result.keptOriginalAudio)
        try await expectChaptersMatchAudio(fixture, count: 12)
        #expect(try fixture.outputContents() == ["Book.m4b"])
        let tags = await SourceTags.read(fixture.output)
        #expect(tags.trackTitle == "Book")
        #expect(tags.tags.artist == "Alice / Bob")
    }

    @Test func joinsDifferentFormats() async throws {
        let fixture = try Fixture()
        try fixture.track("1.mp3", rate: 22_050)
        try fixture.track("2.flac", rate: 48_000, channels: 2)
        try fixture.track("3.m4a", rate: 44_100, channels: 6)
        try await fixture.convert()
        try await expectChaptersMatchAudio(fixture, count: 3)
        let plan = try await BookAnalyzer.analyze(
            folder: fixture.output.deletingLastPathComponent())
        let info = try #require(plan.files[0].audio)
        #expect(info.sampleRate == 48_000)
        #expect(info.channels == 2)
        #expect(plan.chapters.map(\.title) == ["1", "2", "3"])
    }

    @Test func keepsCompatibleAudioAsItIs() async throws {
        let fixture = try Fixture()
        for i in 1...3 { try fixture.track("\(i).m4a", ["-b:a", "64k"]) }
        let result = try await fixture.convert()
        #expect(result.keptOriginalAudio)
        try await expectChaptersMatchAudio(fixture, count: 3)
    }

    @Test func namesTheFilesThatKeepTheRestFromBeingCopied() async throws {
        let fixture = try Fixture()
        for i in 1...3 { try fixture.track("\(i).m4a", ["-b:a", "64k"]) }
        func others() async throws -> [String] {
            let plan = try await BookAnalyzer.analyze(folder: fixture.book)
            let names = BookConverter.filesNotLikeTheRest(plan).map(\.lastPathComponent)
            #expect(names.isEmpty == BookConverter.keepsAudio(plan, .original))
            return names
        }
        #expect(try await others() == [])
        try fixture.track("4.m4a", rate: 22_050)
        try fixture.track("5.mp3")
        #expect(try await others() == ["4.m4a", "5.mp3"])

        // A file that is left out does not count.
        var plan = try await BookAnalyzer.analyze(folder: fixture.book)
        for i in 3...4 { plan.chapters[i].isIncluded = false }
        #expect(BookConverter.filesNotLikeTheRest(plan) == [])

        // When most of it has to be encoded, no file is to blame.
        let mostlyMP3 = try Fixture()
        try mostlyMP3.track("1.m4a")
        for i in 2...4 { try mostlyMP3.track("\(i).mp3") }
        let other = try await BookAnalyzer.analyze(folder: mostlyMP3.book)
        #expect(BookConverter.filesNotLikeTheRest(other) == [])
    }

    @Test func makesASmallerBookOnlyWhenItSavesSpace() async throws {
        let fixture = try Fixture()
        try fixture.track("1.m4a", seconds: 20, channels: 2, ["-b:a", "192k"])
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        var converter = BookConverter()
        converter.quality = .stereo96
        let result = try await converter.convert(plan, to: fixture.output)
        #expect(!result.keptOriginalAudio)
        let small = try await BookAnalyzer.analyze(folder: fixture.output)
        #expect(try #require(small.files[0].audio).bitRate < 105_000)
        let again = fixture.root.appending(path: "out/Again.m4b")
        #expect(try await converter.convert(small, to: again).keptOriginalAudio)
        // Nor does a higher level encode it again.
        #expect(BookConverter.keepsAudio(small, .stereo256))
        #expect(!BookConverter.keepsAudio(small, .mono64))
    }

    @Test(arguments: [
        (ConversionQuality.mono64, 64_000, 1, 22_050.0), (.stereo96, 96_000, 2, 44_100),
        (.stereo128, 128_000, 2, 44_100), (.stereo192, 192_000, 2, 44_100),
        (.stereo256, 256_000, 2, 44_100),
    ])
    func encodesAtTheFixedLevels(
        quality: ConversionQuality, bitRate: Int, channels: Int, sampleRate: Double
    ) async throws {
        let fixture = try Fixture()
        try fixture.track("1.mp3", seconds: 10)
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        var converter = BookConverter()
        converter.quality = quality
        try await converter.convert(plan, to: fixture.output)
        let audio = try #require(
            try await BookAnalyzer.analyze(folder: fixture.output).files[0].audio)
        #expect(audio.channels == channels)
        #expect(audio.sampleRate == sampleRate)
        #expect(abs(audio.bitRate - bitRate) < bitRate / 8)
        // A mono source is heard on both sides, not only on the left.
        if channels == 2 {
            let log = try ffmpeg(
                [
                    "-i", fixture.output.path, "-af", "astats=measure_overall=none", "-f", "null",
                    "-",
                ],
                level: "info")
            let levels = log.matches(of: /RMS level dB: (-?[0-9.]+)/).compactMap { Double($0.1) }
            #expect(levels.count == 2 && abs(levels[0] - levels[1]) < 1 && levels[0] > -60)
        }
    }

    @Test func changesAFinishedBookWithoutTouchingItsAudioOrOtherTags() async throws {
        let fixture = try Fixture()
        try fixture.chapteredTrack("Book.m4b", [("One", 3), ("Two", 4)])
        let book = fixture.book.appending(path: "Book.m4b")
        let tagged = fixture.root.appending(path: "tagged.m4b")
        try ffmpeg(
            ["-i", book.path, "-map", "0:a", "-map_metadata", "0", "-c", "copy"]
                + ["-metadata", "copyright=(c) House", "-metadata", "grouping=Shelf 3"]
                + ["-metadata", "title=Old", tagged.path])
        _ = try FileManager.default.replaceItemAt(book, withItemAt: tagged)
        func audio(_ url: URL) throws -> String {
            let out = fixture.root.appending(path: "\(UUID()).md5")
            try ffmpeg(["-i", url.path, "-map", "0:a", "-c", "copy", "-f", "md5", out.path])
            return try String(contentsOf: out, encoding: .utf8)
        }
        let before = try audio(book)
        var plan = try await BookAnalyzer.analyze(folder: book)
        plan.tags.title = "New"
        plan.tags.album = "New"
        plan.chapters[1].title = "Second"
        let result = try await BookConverter().convert(plan, to: book, replacingExisting: true)
        #expect(result.keptOriginalAudio)
        #expect(try audio(book) == before)
        let after = try await BookAnalyzer.analyze(folder: book)
        #expect(after.tags.title == "New")
        #expect(after.chapters.map(\.title) == ["One", "Second"])
        let seen = try ffmpeg(["-i", book.path, "-f", "null", "-"], level: "info")
        #expect(seen.contains("(c) House"))
        #expect(seen.contains("Shelf 3"))
        #expect(!seen.contains(": Old"))
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: fixture.book.path) == ["Book.m4b"])
    }

    @Test func looksForTheCoversTheUserNames() async throws {
        let fixture = try Fixture()
        try fixture.track("1.mp3")
        try fixture.image("Front.png")
        try FileManager.default.moveItem(
            at: fixture.root.appending(path: "Front.png"),
            to: fixture.book.appending(path: "Front.png"))
        #expect(try await BookAnalyzer.analyze(folder: fixture.book).cover == nil)
        for name in ["front", "FRONT.PNG"] {
            let options = ReadingOptions(coverNames: ["cover", name])
            #expect(
                try await BookAnalyzer.analyze(folder: fixture.book, options: options).cover != nil)
        }
    }

    @Test func switchesBetweenFileTitlesAndNames() async throws {
        let fixture = try Fixture()
        try fixture.track("1.mp3", ["-metadata", "title=Prologue"])
        try fixture.track("2.mp3")
        var plan = try await BookAnalyzer.analyze(folder: fixture.book)
        #expect(plan.chapters.map(\.title) == ["1", "2"])
        #expect(plan.source == .fileNames)
        plan.use(.fileTitles)
        #expect(plan.chapters.map(\.title) == ["Prologue", "2"])
        plan.use(.fileNames)
        #expect(plan.chapters.map(\.title) == ["1", "2"])
    }

    @Test func followsAnEditedPlan() async throws {
        let fixture = try Fixture()
        for i in 1...3 { try fixture.track("\(i).mp3") }
        try fixture.image("art.png")
        let art = try Data(contentsOf: fixture.root.appending(path: "art.png"))
        try await fixture.convert { plan in
            plan.chapters.swapAt(0, 2)
            plan.chapters[1].isIncluded = false
            plan.chapters[0].title = "Início 日本"
            plan.setCover(CoverArt(data: art), from: .user)
        }
        #expect(try await fixture.chapters().map(\.title) == ["Início 日本", "1"])
        #expect(await SourceTags.read(fixture.output).cover?.data == art)
    }

    @Test func reportsProgressInOrder() async throws {
        let fixture = try Fixture()
        for i in 1...4 { try fixture.track("\(i).mp3") }
        let events = Mutex<[ConversionEvent]>([])
        try await fixture.convert(onEvent: { event in events.withLock { $0.append(event) } })
        let all = events.withLock { $0 }
        let values = all.compactMap { if case .progress(let value) = $0 { value } else { nil } }
        #expect(values == values.sorted())
        #expect(values.last == 1)
        #expect(all.count { if case .encoded = $0 { true } else { false } } == 4)
        let stages = all.compactMap { if case .stage(let stage) = $0 { stage } else { nil } }
        #expect(stages == [.encoding, .assembling, .verifying])
    }
}

@Suite struct FailureTests {
    /// Put a finished book at the output path and return its content.
    private func existingBook(_ fixture: Fixture) throws -> Data {
        let previous = Data("previous version".utf8)
        try FileManager.default.createDirectory(
            at: fixture.output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try previous.write(to: fixture.output)
        return previous
    }

    private func expectUntouched(_ fixture: Fixture, _ previous: Data) throws {
        #expect(try Data(contentsOf: fixture.output) == previous)
        #expect(try fixture.outputContents() == ["Book.m4b"])
    }

    @Test func namesUnreadableTracksAndLetsThemBeExcluded() async throws {
        let fixture = try Fixture()
        try fixture.track("1.mp3")
        try Data(repeating: 0, count: 5000).write(to: fixture.book.appending(path: "2.mp3"))
        let error = await #expect(throws: ForgeError.self) { try await fixture.convert() }
        #expect(error?.localizedDescription.contains("2.mp3") == true)
        #expect(!FileManager.default.fileExists(atPath: fixture.output.path))

        let result = try await fixture.convert { $0.chapters[1].isIncluded = false }
        #expect(result.chapters == 1)
    }

    /// The system opens FLAC with tiny blocks but cannot decode it.
    @Test func reportsAFileThatOpensButCannotBeDecoded() async throws {
        let fixture = try Fixture()
        try fixture.track("1.flac", ["-frame_size", "64"])
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        #expect(plan.files[0].audio == nil)
        await #expect(throws: ForgeError.self) { try await fixture.convert() }
    }

    @Test(arguments: ["mp3", "flac", "m4a"])
    func rejectsATrackThatIsCutShort(format: String) async throws {
        let fixture = try Fixture()
        // The index goes first in the M4A, so the cut file still opens.
        try fixture.track(
            "1.\(format)", seconds: 20, format == "m4a" ? ["-movflags", "+faststart"] : [])
        try fixture.track("2.\(format)")
        let url = fixture.book.appending(path: "1.\(format)")
        let whole = try Data(contentsOf: url)
        try whole.prefix(whole.count / 2).write(to: url)
        let previous = try existingBook(fixture)

        let error = await #expect(throws: (any Error).self) {
            try await fixture.convert(replacingExisting: true)
        }
        #expect(error?.localizedDescription.contains("1.\(format)") == true)
        try expectUntouched(fixture, previous)
    }

    @Test func cancellingStopsAndKeepsTheExistingBook() async throws {
        let fixture = try Fixture()
        for i in 1...6 { try fixture.track("\(i).mp3", seconds: 120) }
        let previous = try existingBook(fixture)
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)

        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let conversion = Task {
            try await BookConverter(maxConcurrentEncodes: 1).convert(
                plan, to: fixture.output, replacingExisting: true
            ) { if case .progress = $0 { signal.yield() } }
        }
        for await _ in started { break }
        conversion.cancel()
        await #expect(throws: CancellationError.self) { try await conversion.value }
        try expectUntouched(fixture, previous)
    }

    @Test func doesNotReplaceABookUnlessAsked() async throws {
        let fixture = try Fixture()
        try fixture.track("1.mp3")
        let previous = try existingBook(fixture)
        await #expect(throws: ForgeError.outputExists(fixture.output)) {
            try await fixture.convert()
        }
        try expectUntouched(fixture, previous)
        try await fixture.convert(replacingExisting: true)
        #expect(try Data(contentsOf: fixture.output) != previous)
    }
}
