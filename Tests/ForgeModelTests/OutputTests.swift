import AVFoundation
import Foundation
import Synchronization
import Testing

@testable import ForgeEngine
@testable import ForgeModel

private let dune: BookTags = {
    var tags = BookTags()
    tags.title = "Dune: Deluxe Edition"
    tags.album = "Dune"
    tags.artist = "Frank Herbert"
    tags.composer = "Scott Brick"
    tags.series = "Dune Chronicles"
    tags.seriesPosition = "1"
    tags.year = "1965-08-01"
    return tags
}()

@Suite struct NamingTests {
    private func name(_ pattern: String, _ tags: BookTags = dune) -> String? {
        var naming = OutputNaming()
        naming.pattern = pattern
        return naming.name(for: tags)
    }

    @Test func fillsEveryPreset() {
        #expect(
            OutputNaming.presets.map { name($0) } == [
                "Dune", "Frank Herbert - Dune", "Dune (1965)", "Dune Chronicles 1 - Dune",
                "Frank Herbert - Dune Chronicles 1 - Dune", "Dune [Scott Brick]",
            ])
    }

    /// Every preset without every combination of values.
    @Test(arguments: OutputNaming.presets) func leavesNothingLoose(pattern: String) {
        let fields: [WritableKeyPath<BookTags, String?>] = [
            \.artist, \.composer, \.series, \.seriesPosition, \.year,
        ]
        for missing in 0..<(1 << fields.count) {
            var tags = dune
            for (bit, field) in fields.enumerated() where missing & (1 << bit) != 0 {
                tags[keyPath: field] = nil
            }
            let result = name(pattern, tags) ?? ""
            #expect(result.contains("Dune"))
            #expect(result.firstMatch(of: /^[\s\-.(\[]|[\s\-.(\[]$|  |- -|\(\s*\)|\[\s*\]/) == nil)
            #expect(!result.contains("{"))
        }
    }

    @Test(arguments: [
        ("{author} - {series} #{number} - {title}", "Frank Herbert - Dune"),
        ("{title} ({series} #{number})", "Dune"),
        ("{title} ({series}, {year})", "Dune (1965)"),
        ("{title} (read by {narrator})", "Dune (read by Scott Brick)"),
        ("{series} - {title}", "Dune"),
        ("{title}, {series}{year}", "Dune, 1965"),
        ("{number}. {title}", "Dune"),
        ("{title} - {series}", "Dune"),
        ("{title} - {series} -", "Dune"),
        ("{unknown} {title}", "{unknown} Dune"),
        ("{author}/{title}", "Dune"),
    ])
    func withoutASeries(pattern: String, expected: String) {
        var tags = dune
        tags.series = nil
        #expect(name(pattern, tags) == expected)
    }

    @Test func aPatternThatGivesNothingFallsBack() {
        var naming = OutputNaming()
        for pattern in ["", " - ", "{series}", "...", "Book", "Vol. {series}"] {
            naming.pattern = pattern
            var tags = dune
            tags.series = nil
            #expect(naming.name(for: tags) == nil)
            #expect(naming.path(for: tags, title: "My Folder") == ["My Folder.m4b"])
        }
    }

    @Test func leavesOutFoldersWithoutAName() {
        var naming = OutputNaming()
        naming.format = .m4a
        naming.subfolders = .authorSeriesTitle
        #expect(
            naming.path(for: dune, title: "")
                == ["Frank Herbert", "Dune Chronicles", "Dune", "Dune.m4a"])
        var tags = dune
        tags.series = " .. "
        #expect(naming.path(for: tags, title: "") == ["Frank Herbert", "Dune", "Dune.m4a"])
        tags.artist = nil
        #expect(naming.path(for: tags, title: "") == ["Dune", "Dune.m4a"])
    }

    @Test(arguments: [
        "../../etc/passwd", "/etc", "..", ".", "~/x/", "a/../b", "a\u{0}/b", "C:\\Windows",
        "\n\r\t",
        ".hidden", "end. . ", "\u{202E}b4m.exe", "a:b", " \u{2028}/ ",
    ])
    func aTagNeverMakesAFolder(value: String) {
        var naming = OutputNaming()
        naming.subfolders = .authorSeriesTitle
        naming.pattern = "{author} - {title} ({narrator})"
        var tags = BookTags()
        tags.title = value
        tags.album = value
        tags.artist = value
        tags.composer = value
        tags.series = value
        let path = naming.path(for: tags, title: "Folder")
        #expect((1...4).contains(path.count))
        let base = URL(filePath: "/destination", directoryHint: .isDirectory)
        let file = path.reduce(base) { $0.appending(path: $1) }.standardizedFileURL
        #expect(file.path.hasPrefix("/destination/"))
        #expect(file.pathComponents.count == path.count + 2)
        for part in path {
            #expect(!part.contains("/") && !part.contains(":") && !part.contains("\0"))
            #expect(!part.hasPrefix(".") && !part.hasSuffix(".") && !part.hasSuffix(" "))
            #expect(!part.unicodeScalars.contains { $0.properties.generalCategory == .control })
        }
    }

    @Test(arguments: ["a", "ñ", "語", "👩‍👩‍👧‍👦", "e\u{301}"]) func fitsInADisk(character: String) {
        var naming = OutputNaming()
        naming.subfolders = .authorSeriesTitle
        naming.pattern = "{author} - {title}"
        var tags = BookTags()
        let long = String(repeating: character, count: 400)
        tags.album = long
        tags.artist = long
        tags.series = long
        let path = naming.path(for: tags, title: "")
        #expect(path.count == 4)
        for part in path {
            #expect(part.utf8.count <= 255)
            #expect(part.dropLast(path.last == part ? 4 : 0).allSatisfy { String($0) == character })
        }
        #expect(path[3].hasSuffix(".m4b"))
    }

    /// Marks join the separator in one character, but the disk still sees its byte.
    @Test(arguments: [
        "/\u{301}etc", "\u{600}/etc", "..\u{600}/\u{301}..", "a/\u{200D}b", "\u{600}:\u{301}",
        "\u{600}\u{0}x", "\\\u{308}x", "a\r\nb", ".\u{301}hidden", "end.\u{600}. ", "\u{600}\n",
        "../\u{FE0F}../\u{20E3}x", "x\u{202E}\u{301}y", "*\u{301}?\u{301}",
    ])
    func aMarkDoesNotHideASeparator(value: String) {
        let long = String(repeating: "a", count: 238)
        for text in [value, long + value, String(repeating: value, count: 200)] {
            let name = OutputNaming.clean(text)
            for scalar in name.unicodeScalars {
                #expect(!"/:\\?*\"<>|\u{202E}".unicodeScalars.contains(scalar))
                #expect(scalar.properties.generalCategory != .control)
            }
            #expect(name.utf8.count <= 240 && name.unicodeScalars.first != ".")
            #expect(![".", " "].contains(name.unicodeScalars.last))
            #expect(![".", " "].contains(name.precomposedStringWithCanonicalMapping.last))
        }
        var naming = OutputNaming()
        naming.subfolders = .authorSeriesTitle
        naming.pattern = "{author}\u{600}/\u{301}{title}"
        var tags = BookTags()
        tags.title = value
        tags.artist = value
        tags.series = value
        #expect(naming.path(for: tags, title: "Folder").allSatisfy { !$0.utf8.contains(0x2F) })
    }

    @Test func aNameIsNeverEmpty() {
        #expect(OutputNaming().path(for: BookTags(), title: " ?. ") == ["Audiobook.m4b"])
        // One letter with more marks than fit.
        let marks = "a" + String(repeating: "\u{301}", count: 400)
        let name = OutputNaming.clean(marks)
        #expect(name.hasPrefix("a") || name.unicodeScalars.first == "a")
        #expect(name.utf8.count <= 240)
    }

    @Test func refusesAPathThatDoesNotLandWhereItSays() async throws {
        let base = URL(filePath: "/destination", directoryHint: .isDirectory)
        for path in [
            [], [""], ["."], ["a", ".."], ["a/b"], ["\u{600}/x"], ["/\u{301}x"], ["a\u{0}b"],
            ["..", "destination2", "x"], [String(repeating: "a", count: 256)],
        ] {
            #expect(await BookItem.place(path, in: base) == nil, "\(path)")
        }
        let good = ["\u{301}Autor", "e\u{301}, ½ #%2F?", "x.m4b"]
        #expect(
            await BookItem.place(good, in: base)?.path == "/destination/"
                + good.joined(separator: "/"))
        #expect(await BookItem.place(["x"], in: URL(string: "https://example.com/a")!) == nil)
    }

    @Test func seesTheSameNameUnderOtherSpellings() throws {
        #expect(DiskNames.key("ÉMILE") == DiskNames.key("e\u{301}mile"))
        #expect(DiskNames.key("Emile") != DiskNames.key("Émile"))
        let folder = FileManager.default.temporaryDirectory.appending(path: "forge-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(
            at: folder.appending(path: "Émile Zola"), withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "Émile Zola/Nana.m4b"))
        var disk = DiskNames()
        let found = [
            ["e\u{301}mile zola", "NANA.m4b"], ["Émile Zola", "Nana 2.m4b"], ["Zola", "Nana.m4b"],
        ].map { disk.containsSimilar($0, in: folder) }
        #expect(found == [true, false, false])
    }
}

@MainActor @Suite struct OutputTests {
    private func names(_ library: Library) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: library.output.path).sorted()
    }

    @Test func theDefaultsChangeNothing() throws {
        let library = try Library()
        for key in ["searchesNewBooks", "existingFile"] {
            library.defaults.removeObject(forKey: key)
        }
        let preferences = Preferences(library.defaults)
        #expect(preferences.naming == OutputNaming())
        #expect(preferences.naming.path(for: dune, title: "") == ["Dune.m4b"])
        #expect(preferences.placement == .folder && preferences.existingFile == .sameBook)
        #expect(preferences.filesAtOnce == nil && preferences.searchesNewBooks)
        #expect(preferences.takesOnlineChapters && preferences.cacheDays == 7)
        #expect(preferences.audibleCovers == .whenAdded && preferences.notifies)
        #expect(preferences.appleCovers == .onDemand && preferences.libroCovers == .onDemand)
        #expect(preferences.reading == ReadingOptions())
        #expect(ReadingOptions().chapters == .automatic)
    }

    @Test func keepsWhatWasChosen() throws {
        let library = try Library()
        let first = Preferences(library.defaults)
        first.namePattern = "{author}"
        first.subfolders = .author
        first.format = .m4a
        first.placement = .original
        first.existingFile = .keepBoth
        first.filesAtOnce = 3
        first.chapters = .none
        first.searchesNewBooks = true
        first.takesOnlineChapters = false
        first.audibleCovers = .never
        first.notifies = false
        first.appleCovers = .whenAdded
        first.cacheDays = 0
        let second = Preferences(library.defaults)
        #expect(second.naming == first.naming && second.namePattern == "{author}")
        #expect(second.placement == .original && second.existingFile == .keepBoth)
        #expect(second.filesAtOnce == 3 && second.chapters == .none && second.searchesNewBooks)
        #expect(!second.takesOnlineChapters && second.cacheDays == 0 && !second.notifies)
        #expect(second.audibleCovers == .never && second.appleCovers == .whenAdded)
        first.filesAtOnce = nil
        #expect(Preferences(library.defaults).filesAtOnce == nil)
        library.defaults.set(500, forKey: "filesAtOnce")
        library.defaults.set(-3, forKey: "cacheDays")
        #expect(Preferences(library.defaults).filesAtOnce == 16)
        #expect(Preferences(library.defaults).cacheDays == 7)
    }

    @Test func savesInFoldersAsM4A() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        queue.preferences.subfolders = .authorTitle
        queue.preferences.format = .m4a
        queue.preferences.namePattern = "{author} - {title}"
        let item = queue.items[0]
        item.setTag(\.artist, "Frank Herbert", nil)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        _ = item.setCover(png, nil)
        queue.setDestination(library.output)
        let shown = item.output
        #expect(try names(library).isEmpty)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(
            try names(library) == [
                "Frank Herbert", "Frank Herbert/Dune",
                "Frank Herbert/Dune/Frank Herbert - Dune.m4a",
            ])
        // Read back as any other file.
        let file = try #require(shown)
        let plan = try await BookAnalyzer.analyze(folder: file)
        #expect(plan.source == .embedded && plan.chapters.map(\.title) == ["1", "2"])
        #expect(plan.tags.artist == "Frank Herbert" && plan.cover?.data == png)
    }

    @Test func aFailureLeavesNoFolders() async throws {
        let library = try Library()
        try library.book("Dune")
        let plan = try await BookAnalyzer.analyze(folder: library.books.appending(path: "Dune"))
        // The name is too long for the disk, so only the last step fails.
        let output = library.output.appending(path: "A/B")
            .appending(path: String(repeating: "x", count: 300) + ".m4b")
        await #expect(throws: (any Error).self) {
            _ = try await BookConverter().convert(plan, to: output)
        }
        #expect(try names(library).isEmpty)

        let queue = try await library.queue(convert: { _, _ in throw CancellationError() })
        queue.preferences.subfolders = .authorTitle
        queue.items[0].setTag(\.artist, "Me", nil)
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(try names(library).isEmpty)
    }

    @Test func theLastStepRemovesOnlyTheFoldersItMade() async throws {
        let library = try Library()
        try library.book("Dune")
        let plan = try await BookAnalyzer.analyze(folder: library.books.appending(path: "Dune"))
        let author = library.output.appending(path: "Author")
        try FileManager.default.createDirectory(at: author, withIntermediateDirectories: true)
        let output = author.appending(path: "Dune/Dune.m4b")
        // Someone takes the place of the folder while it is being made.
        let task = Task {
            try await BookConverter().convert(plan, to: output) {
                if $0 == .stage(.verifying) {
                    try? Data([1]).write(to: author.appending(path: "Dune"))
                }
            }
        }
        await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(try names(library) == ["Author", "Author/Dune"])
        #expect(try Data(contentsOf: author.appending(path: "Dune")) == Data([1]))
    }

    @Test func aStartedBookKeepsItsPlace() async throws {
        let library = try Library()
        for name in ["A", "B"] { try library.book(name) }
        let jobs = Mutex<[URL]>([])
        let queue = try await library.queue { job, _ in
            jobs.withLock { $0.append(job.output) }
            try await Task.sleep(for: .milliseconds(150))
            return try await BookConverter().convert(job.plan, to: job.output)
        }
        queue.preferences.booksAtOnce = 1
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !jobs.withLock(\.isEmpty) }
        let shown = queue.items[0].output
        queue.preferences.format = .m4a
        queue.preferences.namePattern = "Book {title}"
        queue.setDestination(library.books)
        #expect(queue.items[0].output == shown)
        #expect(queue.items[0].outputName == "A.m4b")
        #expect(queue.items[1].outputName == "Book B.m4a")
        try await until { !queue.isConverting }
        #expect(try names(library) == ["A.m4b"])
        #expect(
            jobs.withLock { $0.map(\.lastPathComponent) } == ["A.m4b", "Book B.m4a"])
    }

    @Test func aHostileTagStaysInTheDestination() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        queue.preferences.subfolders = .authorSeriesTitle
        let item = queue.items[0]
        let value = "\u{600}/\u{301}..\u{600}/..\u{600}/\u{301}escaped"
        for field in [\BookTags.title, \.album, \.artist, \.series] {
            item.setTag(field, value, nil)
        }
        queue.setDestination(library.output)
        let shown = try #require(item.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(try names(library).count == 4)
        #expect(FileManager.default.fileExists(atPath: shown.path))
    }

    /// The second barrier, whatever the reason.
    @Test func refusesABookThatHasNoPlace() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue { _, _ in fatalError("It must not start") }
        queue.items[0].destination = URL(string: "https://example.com/a")
        #expect(queue.items[0].problems == [.unusableName("Dune.m4b")])
        queue.convertReady()
        #expect(!queue.isConverting && queue.items[0].group == .review)
    }

    /// A name can begin with a mark, which makes one character with the slash before it.
    @Test func followsAFolderWhoseFilesBeginWithAMark() {
        #expect("/a/b/\u{301}x/y".path(below: "/a/b") == "/\u{301}x/y")
        #expect("/a/\u{E9}/x".path(below: "/a/e\u{301}") == "/x")
        #expect("/a/b".path(below: "/a/b/") == "")
        #expect("/a/bc".path(below: "/a/b") == nil && "/a".path(below: "/a/b") == nil)
    }

    @Test func keepsBothWithANumber() async throws {
        let library = try Library()
        for name in ["Dune", "x", "y"] { try library.book(name) }
        try Data([7]).write(to: library.output.appending(path: "DUNE.m4b"))
        let queue = try await library.queue()
        queue.preferences.existingFile = .keepBoth
        queue.items[1].setTag(\.title, "dune", nil)
        queue.items[2].setTag(\.title, "Dune", nil)
        queue.setDestination(library.output)
        #expect(queue.items.map(\.outputName) == ["Dune 2.m4b", "dune 3.m4b", "Dune 4.m4b"])
        #expect(queue.convertible.count == 3)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(try names(library) == ["DUNE.m4b", "Dune 2.m4b", "Dune 4.m4b", "dune 3.m4b"])
        #expect(try Data(contentsOf: library.output.appending(path: "DUNE.m4b")) == Data([7]))
    }

    @Test func skipsWhatIsAlreadyThere() async throws {
        let library = try Library()
        for name in ["A", "B"] { try library.book(name) }
        try Data([7]).write(to: library.output.appending(path: "A.m4b"))
        let queue = try await library.queue()
        queue.preferences.existingFile = .skip
        queue.setDestination(library.output)
        #expect(queue.items.map(\.group) == [.skipped, .ready])
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(try Data(contentsOf: library.output.appending(path: "A.m4b")) == Data([7]))
        #expect(queue.items[0].group == .skipped)
        // It can still be replaced, one by one.
        queue.items[0].setReplacesExisting(true, nil)
        #expect(queue.items[0].group == .ready)
    }

    @Test func permissionEndsWhenTheSettingsChangeThePath() async throws {
        let library = try Library()
        try library.book("A")
        try Data([7]).write(to: library.output.appending(path: "A.m4b"))
        let queue = try await library.queue()
        queue.setDestination(library.output)
        let item = queue.items[0]
        item.setReplacesExisting(true, nil)
        #expect(item.group == .ready)
        queue.preferences.format = .m4a
        try await until { item.approvedOutput == nil }
        queue.preferences.format = .m4b
        queue.checkOutputs()
        #expect(item.problems == [.outputExists("A.m4b")])
    }

    @Test func savesNextToTheOriginalWhereItCan() async throws {
        let library = try Library()
        try library.book("A")
        let queue = try await library.queue()
        queue.preferences.placement = .original
        queue.checkOutputs()
        let item = queue.items[0]
        #expect(item.output?.path == library.books.canonical.appending(path: "A.m4b").path)
        // No question about a folder that is not needed.
        queue.convertReady()
        #expect(!queue.isChoosingDestination)
        try await until { !queue.isConverting }
        #expect(item.finished != nil)

        let locked = library.root.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try library.book("B")
        try FileManager.default.moveItem(
            at: library.books.appending(path: "B"), to: locked.appending(path: "B"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }
        await queue.add([locked.appending(path: "B")])
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(queue.items[1].output == nil)
        queue.setDestination(library.output)
        #expect(queue.items[1].output == library.output.appending(path: "B.m4b"))
        #expect(queue.items[1].folderBookmark == nil)
    }

    /// The access itself only exists in the sandbox, so what is checked is that it is kept.
    @Test func keepsAccessNextToTheOriginalAfterQuitting() async throws {
        let library = try Library()
        try library.book("A")
        let queue = try await library.relaunch()
        await queue.add([library.books])
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(queue.save())
        let item = try #require(try await library.relaunch().items.first)
        let folder = item.folderBookmark.flatMap(Bookmark.resolve)
        #expect(folder?.canonical.path == library.books.canonical.path)
    }

    @Test func encodesAsManyFilesAsChosen() async throws {
        let library = try Library()
        try library.book("A")
        let encodes = Mutex(0)
        let queue = try await library.queue { job, _ in
            encodes.withLock { $0 = job.encodes }
            throw CancellationError()
        }
        queue.setDestination(library.output)
        queue.preferences.filesAtOnce = 5
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(encodes.withLock(\.self) == 5)
        queue.preferences.filesAtOnce = nil
        queue.retryFailed()
        try await until { !queue.isConverting }
        let cores = ProcessInfo.processInfo.activeProcessorCount
        #expect(encodes.withLock(\.self) == max(1, min(8, cores / 2)))
    }

    /// Saved by the version before these settings.
    @Test func opensTheListOfThePreviousVersion() async throws {
        let library = try Library()
        let folder = library.store.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = "89ED6888-3407-4D50-8184-AE761AD3221E"
        try Data(previousVersion.utf8).write(to: folder.appending(path: "\(id).json"))
        let queue = try await library.relaunch()
        #expect(queue.notice == nil)
        let item = try #require(queue.items.first)
        #expect(item.outputName == "Mine.m4b" && item.quality == .mono64)
        #expect(item.plan?.tags.artist == "Me" && item.isMissing)
    }
}

/// Holds its first answer, and does not notice when it is cancelled.
private final class SlowSource: MetadataSource {
    let asked = Mutex<[String]>([])
    let isOpen = Mutex(false)

    private func ask(_ what: String) async {
        asked.withLock { $0.append(what) }
        while !isOpen.withLock(\.self) {
            await withCheckedContinuation { done in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.005) { done.resume() }
            }
        }
    }

    func search(_ query: MetadataQuery) async throws -> SearchResults {
        await ask("search")
        return try await FakeSource().search(query)
    }

    func book(id: String) async throws -> BookMetadata {
        await ask("book")
        return try await FakeSource().book(id: id)
    }

    func chapters(id: String) async throws -> ChapterList {
        await ask("chapters")
        return try await FakeSource().chapters(id: id)
    }

    func cover(of book: BookMetadata) async throws -> CoverArt? {
        await ask("cover")
        return try await FakeSource().cover(of: book)
    }
}

extension BookItem {
    var finished: Outcome? {
        if case .done(let outcome) = phase { outcome } else { nil }
    }
}

@MainActor @Suite struct NewBookTests {
    @Test func beginsWithThePreferredChapters() async throws {
        let library = try Library()
        try library.book("Dune", tracks: 3)
        let folder = library.books.appending(path: "Dune")
        try Data("1.m4a\n3.m4a\n".utf8).write(to: folder.appending(path: "list.m3u"))
        func plan(_ chapters: PreferredChapters) async throws -> BookPlan {
            try await BookAnalyzer.analyze(
                folder: folder, options: ReadingOptions(chapters: chapters))
        }
        #expect(try await plan(.automatic).source == .fileNames)
        #expect(try await plan(.fileNames).source == .fileNames)
        let listed = try await plan(.list)
        #expect(listed.option?.list?.issues == [.omitted(["2.m4a"])])
        #expect(listed.chapters.count == 3)
        let whole = try await plan(.none)
        #expect(whole.source == .whole && whole.chapters.count == 1 && whole.isConsistent)
        #expect(whole.chapters[0].title == "Dune" && whole.chapters[0].pieces.count == 3)
        #expect(whole.options.contains { $0.source == .fileNames })

        // One mark for the whole book, which players and the check accept.
        let output = library.output.appending(path: "Dune.m4b")
        let result = try await BookConverter().convert(whole, to: output)
        #expect(result.chapters == 1 && abs(result.duration - whole.duration) < 0.5)
        // A finished book keeps its chapters, whatever is preferred.
        let finished = try await library.finished("Emma")
        let kept = try await BookAnalyzer.analyze(
            folder: finished, options: ReadingOptions(chapters: .none))
        #expect(kept.source == .embedded && kept.chapters.count == 2)
    }

    @Test func oneChapterDoesNotHideWhatCannotBeRead() async throws {
        let library = try Library()
        try library.book("Dune", unreadable: true)
        library.defaults.set("none", forKey: "chapters")
        let queue = try await library.queue()
        let item = queue.items[0]
        #expect(item.plan?.source == .whole)
        #expect(item.problems == [.unreadable(["bad.mp3"])])
        item.excludeUnreadable(nil)
        #expect(item.problems.isEmpty && item.plan?.includedChapters.count == 1)
    }

    /// It was one switch for the cover, which did nothing without the search.
    @Test(arguments: [(true, true), (true, false), (false, true)])
    func keepsWhatTheOldCoverSwitchSaid(searches: Bool, covers: Bool) throws {
        let library = try Library()
        library.defaults.set(searches, forKey: "searchesNewBooks")
        library.defaults.set(covers, forKey: "takesOnlineCovers")
        let expected = searches && covers ? CoverFetch.whenAdded : .onDemand
        let preferences = Preferences(library.defaults)
        #expect(preferences.audibleCovers == expected)
        // From then on, one does not change the other.
        preferences.searchesNewBooks.toggle()
        #expect(Preferences(library.defaults).audibleCovers == expected)
    }

    @Test func searchesNewBooksOnlyWhenAsked() async throws {
        let library = try Library()
        try library.book("Dune")
        var asked = 0
        func queue() -> BookQueue {
            BookQueue(
                defaults: library.defaults,
                source: { _ in
                    asked += 1
                    return FakeSource()
                })
        }
        let quiet = queue()
        await quiet.add([library.books])
        try await until { quiet.items(in: .analysing).isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        #expect(asked == 0 && quiet.items[0].suggestion == nil)

        library.defaults.removeObject(forKey: "searchesNewBooks")
        library.defaults.set(false, forKey: "takesOnlineCovers")
        let eager = queue()
        await eager.add([library.books])
        let item = eager.items[0]
        try await until { item.completion != nil }
        #expect(item.plan?.tags.artist == "Frank Herbert" && item.plan?.cover == nil)
    }

    @Test func nothingIsAskedOnceTheSearchIsOff() async throws {
        let library = try Library()
        for name in ["A", "B", "C"] { try library.book(name) }
        library.defaults.set(true, forKey: "searchesNewBooks")
        let source = SlowSource()
        let queue = BookQueue(defaults: library.defaults, source: { _ in source })
        await queue.add([library.books])
        try await until {
            queue.items(in: .analysing).isEmpty && source.asked.withLock(\.count) == 1
        }
        queue.preferences.searchesNewBooks = false
        // Even a service that ignores the cancellation gets no more questions.
        source.isOpen.withLock { $0 = true }
        try await Task.sleep(for: .milliseconds(150))
        #expect(source.asked.withLock(\.count) == 1)
        #expect(queue.items.allSatisfy { $0.suggestion == nil && $0.notes.isEmpty })

        // It works again for the next ones, and not for those of before.
        queue.preferences.searchesNewBooks = true
        try library.book("D")
        await queue.add([library.books.appending(path: "D")])
        try await until { queue.items.last?.suggestion?.chapterState == .ready }
        #expect(queue.items.dropLast().allSatisfy { $0.suggestion == nil })
    }

    /// The user is looking at it, so it is not the automatic one any more.
    @Test func aSearchTheUserOpenedGoesOn() async throws {
        let library = try Library()
        try library.book("A")
        library.defaults.set(true, forKey: "searchesNewBooks")
        let source = SlowSource()
        let queue = BookQueue(defaults: library.defaults, source: { _ in source })
        await queue.add([library.books])
        try await until { source.asked.withLock(\.count) == 1 }
        let search = queue.search(for: queue.items[0])
        queue.preferences.searchesNewBooks = false
        source.isOpen.withLock { $0 = true }
        try await until { search.chapterState == .ready }
        #expect(search.state == .results)
    }

    @Test func keepsNoAnswersWhenAskedNotTo() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "forge-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let address = try #require(URL(string: "https://example.com"))
        let week = ResponseCache(folder: folder)
        week.store(Data([1]), for: address)
        #expect(week.data(for: address) != nil)
        let none = week.lasting(0)
        #expect(none.data(for: address) == nil)
        none.removeExpired()
        none.store(Data([1]), for: address)
        #expect(week.size == 0)
    }
}

private let previousVersion = #"""
    {
     "asOneBook": false,
     "customName": "Mine",
     "fingerprint": {
      "marks": {
       "/private/gone/books/Dune/1.m4a": {
        "modified": 1798423961,
        "size": 57528
       }
      }
     },
     "hasUnconvertedEdits": true,
     "id": "89ED6888-3407-4D50-8184-AE761AD3221E",
     "isOutdated": false,
     "original": {
      "chapters": [
       {
        "id": "87D29E1A-F07E-4031-9423-66F1E37CDF57",
        "isIncluded": true,
        "pieces": [
         {
          "file": "6A568061-2788-47D2-931C-189C505FB976",
          "range": [
           0,
           1
          ]
         }
        ],
        "title": "1"
       }
      ],
      "edited": [],
      "files": [
       {
        "content": {
         "readable": {
          "_0": {
           "bitRate": 1472,
           "channels": 1,
           "codec": {
            "aacLC": {}
           },
           "duration": 1,
           "sampleRate": 44100
          }
         }
        },
        "id": "6A568061-2788-47D2-931C-189C505FB976",
        "url": "file:///private/gone/books/Dune/1.m4a"
       }
      ],
      "folder": "file:///private/gone/books/Dune/",
      "ignoredFolders": [],
      "options": [
       {
        "chapters": [
         {
          "id": "87D29E1A-F07E-4031-9423-66F1E37CDF57",
          "isIncluded": true,
          "pieces": [
           {
            "file": "6A568061-2788-47D2-931C-189C505FB976",
            "range": [
             0,
             1
            ]
           }
          ],
          "title": "1"
         }
        ],
        "source": {
         "fileNames": {}
        }
       }
      ],
      "source": {
       "fileNames": {}
      },
      "tags": {
       "album": "Dune",
       "title": "Dune"
      },
      "unusableLists": []
     },
     "parts": [
      {
       "url": "file:///private/gone/books/Dune/"
      }
     ],
     "plan": {
      "chapters": [
       {
        "id": "87D29E1A-F07E-4031-9423-66F1E37CDF57",
        "isIncluded": true,
        "pieces": [
         {
          "file": "6A568061-2788-47D2-931C-189C505FB976",
          "range": [
           0,
           1
          ]
         }
        ],
        "title": "1"
       }
      ],
      "edited": [],
      "files": [
       {
        "content": {
         "readable": {
          "_0": {
           "bitRate": 1472,
           "channels": 1,
           "codec": {
            "aacLC": {}
           },
           "duration": 1,
           "sampleRate": 44100
          }
         }
        },
        "id": "6A568061-2788-47D2-931C-189C505FB976",
        "url": "file:///private/gone/books/Dune/1.m4a"
       }
      ],
      "folder": "file:///private/gone/books/Dune/",
      "ignoredFolders": [],
      "options": [
       {
        "chapters": [
         {
          "id": "87D29E1A-F07E-4031-9423-66F1E37CDF57",
          "isIncluded": true,
          "pieces": [
           {
            "file": "6A568061-2788-47D2-931C-189C505FB976",
            "range": [
             0,
             1
            ]
           }
          ],
          "title": "1"
         }
        ],
        "source": {
         "fileNames": {}
        }
       }
      ],
      "source": {
       "fileNames": {}
      },
      "tags": {
       "album": "Dune",
       "albumArtist": "Me",
       "artist": "Me",
       "title": "Dune"
      },
      "unusableLists": []
     },
     "position": 0,
     "quality": "mono64",
     "savesInPlace": false,
     "version": 1
    }
    """#
