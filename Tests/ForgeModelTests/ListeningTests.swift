import AVFoundation
import Foundation
import Synchronization
import Testing

@testable import ForgeEngine
@testable import ForgeModel

/// Says one thing for each chapter, in the order they are asked for.
private final class FakeReader: SpeechReading {
    let texts: [String]
    let answers: [String: SpeechAvailability]
    /// Fails the first time.
    let failsOnce: Bool
    private let state = Mutex((asked: [Range<Double>](), downloaded: [String](), downloads: 0))
    var asked: [Range<Double>] { state.withLock { $0.asked } }
    var downloaded: [String] { state.withLock { $0.downloaded } }

    init(_ texts: [String], _ answers: [String: SpeechAvailability] = ["en_US": .ready],
        failsOnce: Bool = false
    ) {
        self.failsOnce = failsOnce
        self.texts = texts
        self.answers = answers
    }

    func languages() async -> [Locale] { answers.keys.sorted().map(Locale.init(identifier:)) }

    func language(for locale: Locale) async -> Locale? {
        await languages().first { $0.language.languageCode == locale.language.languageCode }
    }

    func availability(of language: Locale) async -> SpeechAvailability {
        downloaded.contains(language.identifier)
            ? .ready : answers[language.identifier] ?? .unavailable
    }

    func download(_ language: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        progress(0.5)
        let isFirst = state.withLock {
            $0.downloads += 1
            return $0.downloads == 1
        }
        if failsOnce, isFirst { throw CocoaError(.fileNoSuchFile) }
        state.withLock { $0.downloaded.append(language.identifier) }
    }

    func words(
        in range: Range<Double>, of plan: BookPlan, language: Locale
    ) async throws -> [HeardWord] {
        let index = state.withLock {
            $0.asked.append(range)
            return $0.asked.count - 1
        }
        guard index < texts.count else {
            throw ForgeError.audio("listen", file: plan.folder, status: 1)
        }
        // Two seconds of pause at the end of each sentence.
        var time = 0.0
        return texts[index].split(separator: " ").map { word in
            defer { time += word.hasSuffix(".") ? 2.3 : 0.3 }
            return HeardWord(text: " " + word, start: time, end: time + 0.3)
        }
    }
}

@MainActor @Suite struct ListeningTests {
    private let names = [
        "Chapter one. The raid. It was", "Chapter two. Home. She", "Something without an end",
    ]

    private func item(_ library: Library) async throws -> BookItem {
        try library.book("Dune", tracks: 3)
        let item = try await library.queue().items[0]
        // Enough to tell the language.
        item.setTag(
            \.description,
            "The story of a young man who has to find his own way on a dangerous planet, and of "
                + "the people who live there and want him to lead them.", nil)
        return item
    }

    @Test func offersWhatItHearsAndChangesNothing() async throws {
        let library = try Library()
        let item = try await item(library)
        let reader = FakeReader(names)
        let book = ChapterListening(item: item, reader: reader)
        let session = ListeningSession([book])
        #expect(!session.hasNames)
        session.start(quietly: false)
        try await until { book.state == .ready }
        #expect(session.hasNames && !book.hasCorrections)
        #expect(book.language?.identifier == "en_US")
        #expect(book.rows.map(\.current) == ["1", "2", "3"])
        #expect(book.rows.prefix(2).map(\.heard) == ["Chapter 1: The raid", "Chapter 2: Home"])
        #expect(book.rows.map(\.isUsed) == [true, true, false] && !book.rows[2].isCertain)
        #expect(reader.asked.map { $0.lowerBound.rounded() } == [0, 1, 2])
        #expect(item.plan?.source == .fileNames && item.plan?.chapters[0].title == "1")

        book.rows[1].heard = "  Home again "
        #expect(session.chosenCount == 2 && book.hasCorrections)
        library.undo.beginUndoGrouping()
        session.apply(library.undo)
        library.undo.endUndoGrouping()
        #expect(item.plan?.chapters.map(\.title) == ["Chapter 1: The raid", "Home again", "3"])
        #expect(item.plan?.source == .heard && item.hasUnconvertedEdits)
        library.undo.undo()
        #expect(item.plan?.chapters.map(\.title) == ["1", "2", "3"] && !library.undo.canUndo)
        #expect(item.plan?.source == .fileNames)
    }

    @Test func undoesSeveralBooksAtOnce() async throws {
        let library = try Library()
        for name in ["Dune", "Emma"] { try library.book(name) }
        let items = try await library.queue().items
        let books = items.map { ChapterListening(item: $0, reader: FakeReader(names)) }
        let session = ListeningSession(books)
        var ends = 0
        session.onEnd = { ends += 1 }
        session.start(quietly: true)
        // Their details say nothing about the language.
        try await until { books.allSatisfy { $0.state == .needsLanguage } }
        try await until { ends == 1 }
        for book in books { book.use(Locale(identifier: "en_US")) }
        try await until { books.allSatisfy { $0.state == .ready } }
        // Once when it needed the languages, and again at the end.
        try await until { ends > 1 }
        #expect(session.chosenCount == 4)
        session.apply(library.undo)
        #expect(items.allSatisfy { $0.plan?.source == .heard })
        library.undo.undo()
        #expect(items.allSatisfy { $0.plan?.source == .fileNames } && !library.undo.canUndo)
    }

    @Test func namesThatSaySomethingStay() async throws {
        let library = try Library()
        let item = try await item(library)
        for (index, name) in ["The Raid", "Chapter 2", "Home"].enumerated() {
            item.renameChapter(try #require(item.plan).chapters[index].id, name, nil)
        }
        let book = ChapterListening(item: item, reader: FakeReader(names))
        await book.run()
        #expect(book.rows.map(\.isCertain) == [true, true, false])
        #expect(book.rows.map(\.isUsed) == [false, true, false])
    }

    private func contents(_ library: Library, _ name: String, _ text: String) throws -> URL {
        let url = library.books.deletingLastPathComponent().appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func writesTheNamesAsInTheContents() async throws {
        let library = try Library()
        let item = try await item(library)
        let list = try contents(library, "a.txt", "Cover\nCHAPTER 1: The Raids\nChapter 2: Homes")
        let book = ChapterListening(item: item, reader: FakeReader(names)) { _ in [list] }
        await book.run()
        #expect(book.contents.count == 1 && book.usedContents == book.contents[0].id)
        #expect(book.rows.map(\.heard).prefix(2) == ["Chapter 1: The Raids", "Chapter 2: Homes"])
        #expect(book.rows.map(\.isUsed) == [true, true, false] && !book.hasDoubts)
        #expect(book.rows[0].transcript == "Chapter 1: The raid" && book.rows[2].transcript == nil)

        // What was corrected stays when the source changes.
        book.rows[1].heard = "Mine"
        book.use(nil)
        #expect(book.rows.map(\.heard).prefix(2) == ["Chapter 1: The raid", "Mine"])

        #expect(await !book.paste("Nothing\nof this") && book.contents.count == 1)
        #expect(await book.paste("Chapter 1: The Raid!") && book.rows[0].heard == "Chapter 1: The Raid!")
        #expect(book.rows[1].heard == "Mine")
        ListeningSession([book]).apply(nil)
        #expect(item.plan?.chapters.map(\.title) == ["Chapter 1: The Raid!", "Mine", "3"])

        // Names heard before can be improved.
        let again = ChapterListening(item: item, reader: FakeReader(names)) { _ in [list] }
        await again.run()
        #expect(again.rows.map(\.isUsed) == [true, true, false])
    }

    @Test func creditsBeforeTheFirstChapter() async throws {
        let library = try Library()
        let item = try await item(library)
        let list = try contents(library, "a.txt", "Chapter 1: The Raid")
        let texts = ["Some Audio presents Dune. Read", "Chapter one. The raid. It was", "Read by Jane"]
        item.renameChapter(try #require(item.plan).chapters[2].id, "End Credits", nil)
        for lists in [[], [list]] {
            let book = ChapterListening(item: item, reader: FakeReader(texts)) { _ in lists }
            await book.run()
            #expect(
                book.rows.map(\.heard)
                    == ["Opening Credits", "Chapter 1: The \(lists.isEmpty ? "r" : "R")aid", "Closing Credits"])
            #expect(book.rows.map(\.isCertain) == [true, true, true])
            // The last one already says what it is.
            #expect(book.rows.map(\.isUsed) == [true, true, false])
        }
    }

    @Test func asksWhichEditionWhenTheyDiffer() async throws {
        let library = try Library()
        let item = try await item(library)
        let one = try contents(library, "a.txt", "Chapter 1: The Raid\nChapter 2: Home")
        let same = try contents(library, "b.txt", "Title\nChapter 1: The Raid\nChapter 2: Home")
        let other = try contents(library, "c.txt", "Chapter 1: The Raids\nChapter 2: Home")
        let equal = ChapterListening(item: item, reader: FakeReader(names)) { _ in [one, same] }
        await equal.run()
        #expect(!equal.hasDoubts && equal.usedContents == equal.contents[0].id)
        let book = ChapterListening(item: item, reader: FakeReader(names)) { _ in [one, other] }
        await book.run()
        #expect(book.hasDoubts && book.usedContents == nil && book.rows[0].transcript == nil)
        book.use(book.contents[1].id)
        #expect(!book.hasDoubts && book.rows[0].heard == "Chapter 1: The Raids")
    }

    @Test func remembersTheEPUBFolder() async throws {
        let library = try Library()
        let item = try await item(library)
        let folder = EPUBFolder(defaults: library.defaults)
        #expect(await folder.editions(of: item).isEmpty && folder.name == nil && !folder.isMissing)
        let url = library.books.deletingLastPathComponent().appending(path: "EPUBs")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #expect(folder.choose(url) && folder.name == "EPUBs")
        let again = EPUBFolder(defaults: library.defaults)
        #expect(await again.editions(of: item).isEmpty && again.name == "EPUBs" && !again.isMissing)
        try FileManager.default.removeItem(at: url)
        again.refresh()
        #expect(await again.editions(of: item).isEmpty && again.isMissing)
        again.turnOff()
        #expect(EPUBFolder(defaults: library.defaults).name == nil)
    }

    @Test func findsBooksByWhatIsTyped() async throws {
        let library = try Library()
        try library.book("Dune")
        try library.book("Emma")
        let queue = try await library.queue()
        let dune = try #require(queue.items.first { $0.title == "Dune" })
        dune.setTag(\.artist, "Fránk Herbert", nil)
        func found(_ text: String) -> [String] {
            queue.filter = text
            return BookItem.Group.allCases.flatMap(queue.found).map(\.title)
        }
        #expect(found(" ").count == 2 && found("frank dun") == ["Dune"])
        #expect(found("EMM") == ["Emma"] && found("frank emma").isEmpty)
    }

    @Test func downloadsOnlyWhenAsked() async throws {
        let library = try Library()
        let item = try await item(library)
        let reader = FakeReader(names, ["en_US": .needsDownload, "ja_JP": .unavailable])
        let book = ChapterListening(item: item, reader: reader)
        await book.run()
        #expect(book.state == .needsDownload && reader.downloaded.isEmpty && reader.asked.isEmpty)
        book.download()
        try await until { book.state == .ready }
        #expect(reader.downloaded == ["en_US"])

        book.use(Locale(identifier: "ja_JP"))
        try await until { book.state == .unavailable }
        #expect(book.rows.isEmpty)
    }

    @Test func triesAgainAfterAFailure() async throws {
        let library = try Library()
        let item = try await item(library)
        let reader = FakeReader(names, ["en_US": .needsDownload], failsOnce: true)
        let book = ChapterListening(item: item, reader: reader)
        await book.run()
        book.download()
        try await until { if case .notDownloaded = book.state { true } else { false } }
        book.tryAgain()
        try await until { book.state == .ready }

        let broken = FakeReader([])
        let other = ChapterListening(item: item, reader: broken)
        await other.run()
        let asked = broken.asked.count
        other.tryAgain()
        try await until { broken.asked.count > asked }
    }

    @Test func tellsWhenItCannot() async throws {
        let library = try Library()
        let item = try await item(library)
        let none = ChapterListening(item: item, reader: FakeReader([], [:]))
        await none.run()
        #expect(none.state == .unavailable)

        let broken = ChapterListening(item: item, reader: FakeReader([]))
        await broken.run()
        guard case .failed = broken.state else {
            Issue.record("It should have failed")
            return
        }
        // One that cannot be read does not stop the others.
        let partial = ChapterListening(item: item, reader: FakeReader(Array(names.prefix(2))))
        await partial.run()
        #expect(partial.state == .ready && partial.rows[2].heard.isEmpty && !partial.rows[2].isUsed)
    }

    @Test func stopsAtOnce() async throws {
        let library = try Library()
        let item = try await item(library)
        let book = ChapterListening(item: item, reader: FakeReader(names))
        let session = ListeningSession([book])
        var ends = 0
        session.onEnd = { ends += 1 }
        session.start(quietly: false)
        session.stop()
        try await Task.sleep(for: .milliseconds(50))
        #expect(book.state != .ready && book.rows.isEmpty && ends == 0)
    }

    // MARK: Chapters of books that were already in the list

    /// Six chapters of 20 s in one file, with a pause of 2.5 s before each.
    private func longBook(_ library: Library, _ name: String) throws {
        let folder = library.books.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = try AVAudioFile(
            forWriting: folder.appending(path: "Book.m4a"),
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22_050.0,
                AVNumberOfChannelsKey: 1,
            ])
        let count = AVAudioFrameCount(120 * 22_050)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count)!
        buffer.frameLength = count
        for frame in 0..<Int(count) {
            let time = Double(frame) / 22_050
            let isQuiet = time > 20 && time.truncatingRemainder(dividingBy: 20) < 2.5
            buffer.floatChannelData![0][frame] = isQuiet ? 0 : 0.2 * Float(sin(time * 1400))
        }
        try file.write(from: buffer)
        file.close()
    }

    @Test func dividesTheBooksCompletedBeforeOnce() async throws {
        let library = try Library()
        try longBook(library, "Frank_Herbert_-_Dune")
        var book = try await FakeSource().book(id: "A")
        book.duration = 120
        let found = book
        func source(_ isAccurate: Bool) -> FakeSource {
            let list = ChapterList(
                chapters: (1...6).map { .init(title: "Chapter \($0)", duration: 20.4) },
                isAccurate: isAccurate)
            return FakeSource(books: [found], lists: ["A": list])
        }
        func queue(_ source: FakeSource, isOn: Bool = true) async throws -> BookQueue {
            library.defaults.set(isOn, forKey: "searchesNewBooks")
            let queue = BookQueue(
                defaults: library.defaults, store: library.store, source: { _ in source })
            queue.undo = library.undo
            library.undo.groupsByEvent = true
            await queue.restore()
            return queue
        }
        func settled(_ queue: BookQueue) async throws {
            try await until {
                queue.items(in: .analysing).isEmpty && !queue.items.contains(where: \.isLookingUp)
            }
        }

        let first = try await queue(source(false))
        await first.add([library.books.appending(path: "Frank_Herbert_-_Dune")])
        try await settled(first)
        let item = first.items[0]
        #expect(item.completion?.hasChapters == false && item.plan?.chapters.count == 1)
        // As the version before this one left it.
        item.chapterReader = 0
        first.save()

        // Not while the automatic search is off.
        let off = try await queue(source(true), isOn: false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(off.items[0].plan?.chapters.count == 1 && off.items[0].chapterReader == 0)

        let second = try await queue(source(true))
        let updated = second.items[0]
        try await until { updated.chapterReader == SilenceFit.version }
        #expect(updated.plan?.chapters.map(\.title).last == "Chapter 6")
        #expect(updated.completion?.hasChapters == true && !updated.hasUnconvertedEdits)
        #expect(updated.completion?.tags == item.completion?.tags)
        library.undo.undo()
        #expect(updated.plan?.chapters.count == 1 && updated.completion?.hasChapters == false)
        second.save()

        // Undone means undone.
        let third = try await queue(source(true))
        try await Task.sleep(for: .milliseconds(200))
        #expect(third.items[0].plan?.chapters.count == 1)

        library.undo.redo()
        updated.revertCompletion(nil)
        #expect(updated.plan?.source == updated.original?.source && updated.completion == nil)
        #expect(updated.plan?.tags == updated.original?.tags)

        // One that the user edited is not touched.
        item.setTag(\.genre, "Mine", nil)
        #expect(item.chapterReader == 0 && !item.canCompleteChapters)
    }

    @Test func addsTheISBNToABookCompletedBefore() async throws {
        let library = try Library()
        try longBook(library, "Frank_Herbert_-_Dune")
        library.defaults.removeObject(forKey: "searchesNewBooks")
        var book = try await FakeSource().book(id: "A")
        book.duration = 120
        let found = book
        func queue(_ source: FakeSource, isOn: Bool = true) async throws -> BookQueue {
            library.defaults.set(isOn, forKey: "searchesNewBooks")
            let queue = BookQueue(
                defaults: library.defaults, store: library.store, source: { _ in source })
            queue.undo = library.undo
            library.undo.groupsByEvent = true
            await queue.restore()
            return queue
        }
        let first = try await queue(FakeSource(books: [found], lists: [:]))
        await first.add([library.books.appending(path: "Frank_Herbert_-_Dune")])
        let item = first.items[0]
        try await until { item.completion != nil }
        #expect(item.plan?.tags.isbn == nil)
        // As the version before this one left it, and with an edit.
        item.hasAskedISBN = false
        item.setTag(\.genre, "Mine", nil)
        first.save()

        let off = try await queue(FakeSource(isbn: "9780000000002"), isOn: false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(off.items[0].plan?.tags.isbn == nil && !off.items[0].hasAskedISBN)

        // Without connection it stays for the next time.
        let broken = try await queue(FakeSource(error: .offline))
        try await Task.sleep(for: .milliseconds(200))
        #expect(!broken.items[0].hasAskedISBN)

        library.undo.removeAllActions()
        let second = try await queue(FakeSource(isbn: "9780000000002"))
        let updated = second.items[0]
        try await until { updated.hasAskedISBN }
        #expect(updated.plan?.tags.isbn == "9780000000002")
        #expect(updated.plan?.tags.genre == "Mine" && !library.undo.canUndo)

        // The user takes it out, and it does not come back.
        updated.setTag(\.isbn, "", nil)
        second.save()
        let third = try await queue(FakeSource(isbn: "9780000000002"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(third.items[0].plan?.tags.isbn == nil && third.items[0].hasAskedISBN)

        updated.setTag(\.isbn, "9780000000002", nil)
        updated.revertCompletion(nil)
        #expect(updated.plan?.tags.isbn == nil && updated.plan?.tags.genre == "Mine")
    }

    @Test func dividesANewBook() async throws {
        let library = try Library()
        try longBook(library, "Frank_Herbert_-_Dune")
        library.defaults.removeObject(forKey: "searchesNewBooks")
        let list = ChapterList(
            chapters: (1...6).map { .init(title: "Chapter \($0)", duration: 20.4) },
            isAccurate: true)
        var book = try await FakeSource().book(id: "A")
        book.duration = 120
        let source = FakeSource(books: [book], lists: ["A": list])
        let queue = BookQueue(defaults: library.defaults, source: { _ in source })
        await queue.add([library.books])
        try await until { queue.items.first?.completion != nil }
        #expect(queue.items[0].plan?.source == .internet)
        #expect(queue.items[0].plan?.chapters.count == 6)
    }
}
