import Foundation
import Testing

@testable import ForgeEngine
@testable import ForgeModel

/// Finished books that are updated, moved and renamed, and the templates of the user.
@MainActor @Suite struct MovingTests {
    private let files = FileManager.default

    private func names(_ folder: URL) throws -> [String] {
        try files.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func convert(_ queue: BookQueue) async throws {
        queue.convertReady()
        try await until { !queue.isConverting }
    }

    /// Settled once whatever is already there has been read.
    private func finished(
        _ library: Library, _ name: String, author: String, narrator: String, to url: URL,
        tracks: Int = 2
    ) async throws {
        try library.book(name, tracks: tracks)
        let folder = library.books.appending(path: name)
        var plan = try await BookAnalyzer.analyze(folder: folder)
        plan.tags.title = name
        plan.tags.album = name
        plan.tags.artist = author
        plan.tags.composer = narrator.isEmpty ? nil : narrator
        _ = try await BookConverter().convert(plan, to: url)
        try files.removeItem(at: folder)
    }

    // MARK: Moving

    @Test func movesAnUpdatedBookToTheFolderWithItsName() async throws {
        let library = try Library()
        let url = try await library.finished("Dune")
        let queue = try await library.queue()
        queue.preferences.namePattern = "{author} - {title}"
        queue.preferences.subfolders = .author
        queue.setDestination(library.output)
        let item = queue.items[0]
        library.group { item.setTag(\.artist, "Herbert", library.undo) }
        #expect(item.outputName == "Herbert - Dune.m4b")
        try await convert(queue)

        let moved = library.output.appending(path: "Herbert/Herbert - Dune.m4b")
        #expect(item.finishedOutputForTests?.path == moved.path && item.wasUpdated)
        #expect(!files.fileExists(atPath: url.path))
        // It was the only book in the folder that was added, which is not its own.
        #expect(files.fileExists(atPath: library.books.path))
        #expect(try await BookAnalyzer.analyze(folder: moved).tags.artist == "Herbert")

        // It goes on from the new file, in this session and in the next one.
        #expect(item.source.path == moved.path)
        queue.reopen(item, library.undo)
        try await until { queue.items(in: .analysing).isEmpty }
        queue.checkOutputs()
        #expect(item.problems.isEmpty && !item.outputExists && !item.isMissing)
        try await convert(queue)
        #expect(try names(library.output.appending(path: "Herbert")) == ["Herbert - Dune.m4b"])
    }

    @Test func asksForTheFolderBeforeMoving() async throws {
        let library = try Library()
        let url = try await library.finished("Dune")
        let queue = try await library.queue()
        queue.convertReady()
        #expect(queue.isChoosingDestination && !queue.isConverting)
        #expect(files.fileExists(atPath: url.path))
    }

    @Test func renamesNextToTheOriginalWithoutMoreFolders() async throws {
        let library = try Library()
        _ = try await library.finished("Dune")
        let queue = try await library.queue()
        queue.preferences.placement = .original
        queue.preferences.subfolders = .authorTitle
        let item = queue.items[0]
        item.setTag(\.artist, "Herbert", nil)
        item.rename("Mine", nil)
        queue.checkOutputs()
        try await convert(queue)
        #expect(try names(library.books) == ["Mine.m4b"])
    }

    @Test func changesOnlyTheCaseOfAName() async throws {
        let library = try Library()
        _ = try await library.finished("Dune")
        let queue = try await library.queue()
        queue.preferences.placement = .original
        queue.items[0].rename("DUNE", nil)
        queue.checkOutputs()
        #expect(queue.items[0].problems.isEmpty)
        try await convert(queue)
        #expect(try names(library.books) == ["DUNE.m4b"])
    }

    @Test func leavesTheOriginalWhenItFails() async throws {
        let library = try Library()
        let url = try await library.finished("Dune")
        let queue = try await library.queue { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        queue.setDestination(library.output)
        try await convert(queue)
        #expect(files.fileExists(atPath: url.path))
        #expect(try names(library.output).isEmpty)
    }

    @Test func keepsAnOriginalThatChangedMeanwhile() async throws {
        let library = try Library()
        let url = try await library.finished("Dune")
        let queue = try await library.queue { job, _ in
            let result = try await BookConverter().convert(job.plan, to: job.output)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: 90)], ofItemAtPath: url.path)
            return result
        }
        queue.setDestination(library.output)
        let item = queue.items[0]
        try await convert(queue)
        #expect(files.fileExists(atPath: url.path))
        #expect(try names(library.output) == ["Dune.m4b"])
        guard case .done(let outcome) = item.phase else {
            Issue.record("Not finished")
            return
        }
        #expect(outcome.leftOriginal == true && !item.wasUpdated)
        #expect(item.finishedFile?.path == url.canonical.path)
    }

    @Test(arguments: [true, false]) func removesOnlyTheEmptyFolderOfTheBook(hasMore: Bool)
        async throws
    {
        let library = try Library()
        let url = try await library.finished("Dune")
        let folder = library.books.appending(path: "Dune", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.moveItem(at: url, to: folder.appending(path: "Dune.m4b"))
        if hasMore { try Data("x".utf8).write(to: folder.appending(path: "notes.txt")) }
        let queue = try await library.queue()
        await queue.add([folder])
        try await until { queue.items(in: .analysing).isEmpty }
        queue.setDestination(library.output)
        try await convert(queue)
        #expect(try names(library.output) == ["Dune.m4b"])
        #expect(files.fileExists(atPath: folder.path) == hasMore)
        #expect(files.fileExists(atPath: library.books.path))
    }

    // MARK: What is already there

    @Test(arguments: ["Brick", "Vance", ""]) func replacesOnlyTheSameBook(narrator: String)
        async throws
    {
        let library = try Library()
        library.defaults.removeObject(forKey: "existingFile")
        let there = library.output.appending(path: "Dune.m4b")
        try await finished(library, "Dune", author: "Herbert", narrator: "Brick", to: there)
        let before = try files.attributesOfItem(atPath: there.path)[.systemFileNumber] as? Int
        try await finished(
            library, "Dune", author: "herbert", narrator: narrator,
            to: library.books.appending(path: "New.m4b"))
        let queue = try await library.queue()
        queue.setDestination(library.output)
        #expect(queue.items[0].problems.isEmpty)
        try await convert(queue)
        let after = try files.attributesOfItem(atPath: there.path)[.systemFileNumber] as? Int
        if narrator == "Brick" {
            #expect(try names(library.output) == ["Dune.m4b"])
            #expect(before != after)
        } else {
            #expect(try names(library.output) == ["Dune 2.m4b", "Dune.m4b"])
            #expect(before == after)
        }
    }

    @Test func tellsBooksApart() throws {
        func book(_ asin: String?, narrator: String? = "Brick", _ length: Double = 1000)
            -> BookIdentity
        {
            var tags = BookTags()
            tags.asin = asin
            (tags.title, tags.artist, tags.composer) = ("Dune", "Frank  Herbert", narrator)
            return BookIdentity(tags, duration: length)
        }
        #expect(book("A").isSameBook(as: book("a", narrator: nil, 1010)))
        #expect(!book("A").isSameBook(as: book("B")))
        // Half of a book never replaces the whole one.
        #expect(!book("A").isSameBook(as: book("A", 500)))
        #expect(book(nil).isSameBook(as: book("A")))
        #expect(!book(nil, narrator: nil).isSameBook(as: book(nil, narrator: nil)))
        #expect(!book(nil, 0).isSameBook(as: book(nil, 0)))
    }

    @Test func neverReplacesTheFileOfAnotherBookOfTheList() async throws {
        let library = try Library()
        library.defaults.set("replace", forKey: "existingFile")
        _ = try await library.finished("Alfa")
        _ = try await library.finished("Zeta")
        let queue = try await library.queue()
        queue.preferences.placement = .original
        queue.items[0].rename("Zeta", nil)
        queue.items[1].rename("Other", nil)
        queue.checkOutputs()
        #expect(queue.items[0].problems == [.outputExists("Zeta.m4b")])
    }

    // MARK: Finished ones

    @Test func renamesAFinishedFileAndGoesBack() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        queue.setDestination(library.output)
        try await convert(queue)
        let item = queue.items[0]
        try Data("x".utf8).write(to: library.output.appending(path: "Taken.m4b"))
        queue.renameFinished(item, "Taken", library.undo)
        #expect(queue.notice == .nameTaken("Taken.m4b"))
        library.group { queue.renameFinished(item, "a/b", library.undo) }
        #expect(try names(library.output) == ["Taken.m4b", "a-b.m4b"])
        #expect(item.finishedOutputForTests?.lastPathComponent == "a-b.m4b")
        library.undo.undo()
        #expect(try names(library.output) == ["Dune.m4b", "Taken.m4b"])
    }

    // MARK: Templates

    @Test func keepsThePatternThatWasThereAsATemplate() throws {
        let library = try Library()
        library.defaults.set("{title} by {author}", forKey: "namePattern")
        let first = Preferences(library.defaults)
        #expect(first.templates.map(\.pattern) == ["{title} by {author}"])
        #expect(first.namePattern == "{title} by {author}")
        library.defaults.set("{title}", forKey: "namePattern")
        #expect(Preferences(library.defaults).templates.isEmpty)
    }

    @Test func savesChangesAndRemovesTemplates() throws {
        let library = try Library()
        let preferences = Preferences(library.defaults)
        var mine = NameTemplate(name: "Mine", pattern: "{title}, {year}")
        #expect(preferences.save(mine))
        #expect(!preferences.save(NameTemplate(name: "Again", pattern: mine.pattern)))
        #expect(!preferences.save(NameTemplate(name: "None", pattern: "book")))
        #expect(!preferences.save(NameTemplate(name: "Preset", pattern: "{title}")))
        preferences.namePattern = mine.pattern
        mine.pattern = "{year} {title}"
        #expect(preferences.save(mine))
        #expect(preferences.namePattern == mine.pattern)
        #expect(Preferences(library.defaults).templates == [mine])
        preferences.remove(mine)
        #expect(preferences.namePattern == "{title}")
        #expect(Preferences(library.defaults).templates.isEmpty)
    }

    @Test func aTemplateCanUseEveryDetailAndMakeFolders() throws {
        var tags = BookTags()
        (tags.title, tags.album, tags.artist) = ("Dune: A Novel", "Dune", "AC/DC")
        (tags.genre, tags.publisher) = ("Sci-Fi; Classics", "Ace")
        (tags.asin, tags.isbn, tags.year) = ("B01", "978", "1965-08-01")
        var naming = OutputNaming()
        naming.subfolders = .author
        func path(_ pattern: String) -> [String] {
            naming.pattern = pattern
            return naming.path(for: tags, title: "")
        }
        #expect(path("{title} [{asin}]") == ["AC-DC", "Dune [B01].m4b"])
        #expect(
            path("Books/{genre}/{author}/{fulltitle} ({publisher}, {year}) {isbn}")
                == ["Books", "Sci-Fi", "AC-DC", "Dune- A Novel (Ace, 1965) 978.m4b"])
        // A folder without its value is left out, and none leads outside.
        #expect(path("{author}/{series}/{title}") == ["AC-DC", "Dune.m4b"])
        #expect(path("/../{author}//{title}") == ["AC-DC", "Dune.m4b"])
        #expect(!OutputNaming.hasToken("{author}/Book") && OutputNaming.hasToken("a/{asin}"))
        #expect(OutputNaming.unknownToken("{title} {gender}") == "{gender}")
        #expect(OutputNaming.unknownToken("{title}") == nil)
    }

    @Test func aBookCanHaveItsOwnTemplate() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        let item = queue.items[0]
        item.setTag(\.artist, "Herbert", nil)
        item.rename("Typed", nil)
        library.group { item.setNamePattern("{author} - {title}", library.undo) }
        #expect(item.outputName == "Herbert - Dune.m4b")
        let restored = BookItem(item.saved(position: 0))
        #expect(restored.outputName == "Herbert - Dune.m4b")
        library.undo.undo()
        #expect(item.outputName == "Typed.m4b")
    }
}

extension BookItem {
    fileprivate var finishedOutputForTests: URL? {
        if case .done(let outcome) = phase { outcome.output } else { nil }
    }
}
