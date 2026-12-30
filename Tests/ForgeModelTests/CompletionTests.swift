import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing

@testable import ForgeEngine
@testable import ForgeModel

/// Answers only to some titles and authors, and remembers what it was asked.
private final class Catalogue: MetadataSource {
    let answers: @Sendable (MetadataQuery) -> [BookMetadata]
    private let asked = Mutex<[MetadataQuery]>([])
    var queries: [MetadataQuery] { asked.withLock { $0 } }

    init(_ answers: @escaping @Sendable (MetadataQuery) -> [BookMetadata]) {
        self.answers = answers
    }

    func search(_ query: MetadataQuery) async throws -> SearchResults {
        asked.withLock { $0.append(query) }
        return SearchResults(books: answers(query), unavailable: [])
    }

    func book(id: String) async throws -> BookMetadata { try await FakeSource().book(id: id) }
    func chapters(id: String) async throws -> ChapterList {
        try await FakeSource().chapters(id: "A")
    }
    func cover(of book: BookMetadata) async throws -> CoverArt? {
        try await FakeSource().cover(of: book)
    }
}

private enum Cut { case chapters, cover }

/// Fails at one step until the connection comes back.
private final class Unsteady: MetadataSource {
    private let cut: Mutex<Cut?>
    private let failed = Mutex(0)
    var failures: Int { failed.withLock { $0 } }

    init(_ cut: Cut) { self.cut = Mutex(cut) }

    func reconnect() { cut.withLock { $0 = nil } }

    private func pass(_ step: Cut) throws {
        guard cut.withLock({ $0 }) == step else { return }
        failed.withLock { $0 += 1 }
        throw MetadataError.offline
    }

    func search(_ query: MetadataQuery) async throws -> SearchResults {
        SearchResults(books: [try await FakeSource().book(id: "A")], unavailable: [])
    }
    func book(id: String) async throws -> BookMetadata { try await FakeSource().book(id: id) }
    func chapters(id: String) async throws -> ChapterList {
        try pass(.chapters)
        return try await FakeSource().chapters(id: id)
    }
    func cover(of book: BookMetadata) async throws -> CoverArt? {
        try pass(.cover)
        return try await FakeSource().cover(of: book)
    }
}

@MainActor @Suite struct CompletionTests {
    private func queue(
        _ library: Library, store: QueueStore? = nil, _ source: any MetadataSource = FakeSource()
    ) -> BookQueue {
        library.defaults.removeObject(forKey: "searchesNewBooks")
        let queue = BookQueue(defaults: library.defaults, store: store, source: { _ in source })
        queue.undo = library.undo
        // As in the app, where each turn of the loop is one step.
        library.undo.groupsByEvent = true
        return queue
    }

    private func settled(_ queue: BookQueue) async throws {
        try await until {
            queue.items(in: .analysing).isEmpty && !queue.items.contains(where: \.isLookingUp)
        }
    }

    @Test func completesABookItIsSureAbout() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = queue(library)
        await queue.add([library.books])
        try await settled(queue)
        let item = queue.items[0]
        let completion = try #require(item.completion)
        #expect(item.notes == [.completed(completion)] && completion.asin == "A")
        #expect(completion.narrator == "Reader" && completion.hasChapters)
        #expect(item.plan?.tags.title == "Dune: A" && item.plan?.tags.artist == "Frank Herbert")
        #expect(item.plan?.tags.asin == "A" && item.plan?.cover != nil)
        #expect(item.plan?.chapters.map(\.title) == ["Uno", "Dos"])
        // Nothing of the user would be lost.
        #expect(!item.hasUnconvertedEdits && item.suggestion == nil && item.group == .ready)

        library.undo.undo()
        #expect(item.plan?.tags == item.original?.tags && item.plan?.cover == nil)
        #expect(item.completion == nil && item.notes.isEmpty)
        #expect(item.plan?.source == .fileNames && !library.undo.canUndo)
        library.undo.redo()
        #expect(item.completion == completion && item.plan?.tags.asin == "A")
    }

    @Test func goesBackKeepingWhatTheUserChanged() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = queue(library)
        await queue.add([library.books])
        try await settled(queue)
        let item = queue.items[0]
        item.setTag(\.year, "1965", nil)
        item.revertCompletion(nil)
        #expect(item.plan?.tags.title == "Dune" && item.plan?.tags.year == "1965")
        #expect(item.plan?.tags.asin == nil && item.plan?.cover == nil && item.notes.isEmpty)
        #expect(item.plan?.source == .fileNames)
    }

    @Test func leavesTheDoubtfulForTheUser() async throws {
        let library = try Library()
        try library.book("Dune")
        let one = try await FakeSource().book(id: "A")
        let source = Catalogue { _ in
            var other = one
            other.id = "C"
            return [one, other]
        }
        let first = queue(library, store: library.store, source)
        await first.restore()
        await first.add([library.books])
        try await settled(first)
        #expect(first.items[0].completion == nil)
        #expect(first.items[0].notes == [.suggestion("Dune")])
        #expect(first.items[0].plan?.tags == first.items[0].original?.tags)
        first.save()

        // The next time it says so without asking again.
        let second = queue(library, store: library.store, source)
        await second.restore()
        try await settled(second)
        #expect(second.items[0].notes == [.nothingCertain])
        #expect(source.queries.count == 1)
        _ = second.search(for: second.items[0])
        #expect(second.items[0].notes.isEmpty)
    }

    @Test func triesTheTitleAlone() async throws {
        let library = try Library()
        try library.book("Frank_Herbert_-_Dune")
        let book = try await FakeSource().book(id: "A")
        let source = Catalogue { $0.author == nil ? [book] : [] }
        let queue = queue(library, source)
        await queue.add([library.books])
        try await settled(queue)
        #expect(
            source.queries == [
                MetadataQuery(title: "Dune", author: "Frank Herbert"),
                MetadataQuery(title: "Dune", author: nil),
            ])
        #expect(queue.items[0].completion != nil)
    }

    @Test func triesBothOrdersOfANameWithSpaces() async throws {
        let library = try Library()
        try library.book("Dune - Frank Herbert")
        let book = try await FakeSource().book(id: "A")
        let source = Catalogue { $0.author == "Frank Herbert" ? [book] : [] }
        let queue = queue(library, source)
        await queue.add([library.books])
        try await settled(queue)
        // Which half is the title is a guess, so the user decides.
        #expect(queue.items[0].completion == nil)
        #expect(queue.items[0].notes == [.suggestion("Dune")])
    }

    @Test func keepsTheCompletionBetweenSessions() async throws {
        let library = try Library()
        try library.book("Dune")
        let source = Catalogue { _ in [] }
        let first = queue(library, store: library.store)
        await first.restore()
        await first.add([library.books])
        try await settled(first)
        let completion = try #require(first.items[0].completion)
        first.save()
        let second = queue(library, store: library.store, source)
        await second.restore()
        try await settled(second)
        #expect(second.items[0].completion == completion)
        #expect(source.queries.isEmpty)

        library.undo.undo()
        first.save()
        let third = queue(library, store: library.store, source)
        await third.restore()
        try await settled(third)
        // Undone means undone: it is not looked up again.
        #expect(third.items[0].completion == nil && third.items[0].plan?.tags.asin == nil)
        #expect(source.queries.isEmpty)
    }

    @Test func looksUpTheNextTimeWhatHadNoConnection() async throws {
        let library = try Library()
        try library.book("Dune")
        let first = queue(library, store: library.store, FakeSource(error: .offline))
        await first.restore()
        await first.add([library.books])
        try await until { first.items.first?.notes == [.searchFailed(.offline)] }
        first.save()
        let second = queue(library, store: library.store)
        await second.restore()
        try await settled(second)
        #expect(second.items[0].completion != nil)
    }

    /// The connection went away after the results and before the chapters or the cover.
    @Test(arguments: [Cut.chapters, .cover])
    fileprivate func doesNotTakeHalfABook(_ cut: Cut) async throws {
        let library = try Library()
        try library.book("Dune")
        let source = Unsteady(cut)
        let queue = queue(library, source)
        await queue.add([library.books])
        try await until { source.failures > 0 && queue.items[0].suggestion == nil }
        let item = queue.items[0]
        #expect(item.completion == nil && item.isLookingUp && item.plan?.tags.asin == nil)

        source.reconnect()
        try await until {
            queue.retryLookups()
            return item.completion != nil
        }
        #expect(item.plan?.cover != nil && item.plan?.chapters.map(\.title) == ["Uno", "Dos"])
        #expect(!item.isLookingUp)
    }

    @Test func doesNotLookUpABookThatComesBackOnceItIsOff() async throws {
        let library = try Library()
        try library.book("Dune")
        let source = Unsteady(.chapters)
        let queue = queue(library, source)
        await queue.add([library.books])
        try await until { source.failures > 0 && queue.items[0].suggestion == nil }
        let item = queue.items[0]
        queue.remove([item], library.undo)
        queue.preferences.searchesNewBooks = false
        library.undo.undo()
        try #require(queue.items.first === item && item.isLookingUp)
        let failures = source.failures
        queue.retryLookups()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!item.isLookingUp && source.failures == failures && item.completion == nil)
    }

    /// Lists saved before the tags and names were read as now.
    @Test func readsTheBooksOfAnOlderVersionOnce() async throws {
        let library = try Library()
        for name in ["Frank_Herbert_-_Dune", "Frank_Herbert_-_Edited"] { try library.book(name) }
        let old = BookQueue(defaults: library.defaults, store: library.store)
        await old.restore()
        await old.add([library.books])
        try await settled(old)
        for item in old.items {
            // As the first version left them.
            let raw = item.source.lastPathComponent
            for path in [\BookItem.plan, \BookItem.original] {
                item[keyPath: path]?.tags = BookTags()
                item[keyPath: path]?.tags.title = raw
                item[keyPath: path]?.tags.album = raw
                item[keyPath: path]?.name = nil
            }
            item.reader = 0
            item.markEdited()
        }
        let edited = try #require(old.items.first { $0.title.hasSuffix("Edited") })
        edited.setTag(\.title, "Mine", nil)
        edited.renameChapter(edited.plan!.chapters[0].id, "My chapter", nil)
        old.save()

        let source = Catalogue { _ in [] }
        let new = queue(library, store: library.store, source)
        await new.restore()
        try await settled(new)
        let dune = try #require(new.items.first { $0.id != edited.id })
        #expect(dune.plan?.tags.title == "Dune" && dune.plan?.tags.artist == "Frank Herbert")
        #expect(dune.notes == [.nothingCertain])
        let kept = try #require(new.items.first { $0.id == edited.id })
        #expect(kept.plan?.tags.title == "Mine" && kept.plan?.tags.artist == "Frank Herbert")
        #expect(kept.plan?.chapters[0].title == "My chapter" && kept.rereadLosingEdits == nil)
        let count = source.queries.count
        #expect(count > 0)
        new.save()

        let again = queue(library, store: library.store, source)
        await again.restore()
        try await settled(again)
        #expect(source.queries.count == count)
        #expect(again.items.map(\.plan?.tags) == new.items.map(\.plan?.tags))
    }
}

/// A real image, because covers are compared by their size.
private func cover(_ side: Int) -> CoverArt? {
    let data = NSMutableData()
    guard
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
        let image = context.makeImage(),
        let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(file, image, nil)
    CGImageDestinationFinalize(file)
    return CoverArt(data: data as Data)
}

/// Every place has the book, each with a cover of its own size.
private final class Places: MetadataSource {
    let hasBook: Bool
    let failure = Mutex<MetadataError?>(nil)
    private let log = Mutex<[CoverSource]>([])
    private let searches = Mutex(0)
    var asked: [CoverSource] { log.withLock { $0 } }
    var searched: Int { searches.withLock { $0 } }

    init(hasBook: Bool = true) { self.hasBook = hasBook }

    func search(_ query: MetadataQuery) async throws -> SearchResults {
        searches.withLock { $0 += 1 }
        return SearchResults(books: hasBook ? [try await book(id: "A")] : [], unavailable: [])
    }
    func book(id: String) async throws -> BookMetadata {
        try await FakeSource(isbn: "9780000000002").book(id: id)
    }
    func chapters(id: String) async throws -> ChapterList {
        try await FakeSource().chapters(id: id)
    }
    func cover(of book: BookMetadata) async throws -> CoverArt? {
        log.withLock { $0.append(.audible) }
        return ForgeModelTests.cover(20)
    }
    @Sendable func other(_ place: CoverSource, _ book: BookPlan) async throws -> CoverArt? {
        log.withLock { $0.append(place) }
        if let error = failure.withLock({ $0 }) { throw error }
        return ForgeModelTests.cover(place == .apple ? 30 : 10)
    }
}

@MainActor @Suite struct NewCoverTests {
    private func add(
        _ places: Places, _ library: Library, name: String = "Frank_Herbert_-_Dune",
        _ choose: (Preferences) -> Void
    ) async throws -> BookQueue {
        library.defaults.removeObject(forKey: "searchesNewBooks")
        try library.book(name)
        let queue = BookQueue(
            defaults: library.defaults, source: { _ in places }, otherCovers: places.other)
        queue.undo = library.undo
        library.undo.groupsByEvent = true
        choose(queue.preferences)
        await queue.add([library.books])
        try await until { queue.items(in: .analysing).isEmpty }
        return queue
    }

    private func settled(_ queue: BookQueue) async throws {
        try await until { !queue.items.contains(where: \.isLookingUp) }
    }

    @Test func asksOnlyAudibleUntilToldOtherwise() async throws {
        let (library, places) = (try Library(), Places())
        let queue = try await add(places, library) { _ in }
        try await settled(queue)
        #expect(places.asked == [.audible] && queue.items[0].coverSource == .audible)
    }

    @Test func takesTheLargestOfThePlaces() async throws {
        let (library, places) = (try Library(), Places())
        let queue = try await add(places, library) {
            $0.appleCovers = .whenAdded
            $0.libroCovers = .whenAdded
        }
        try await settled(queue)
        let item = queue.items[0]
        // The ISBN that Libro.fm needs comes with the details.
        #expect(places.asked == [.audible, .apple, .libro])
        #expect(item.coverSource == .apple && item.plan?.cover?.pixels?.width == 30)
        // It is one change with the details, which goes back whole.
        item.revertCompletion(nil)
        #expect(item.plan?.cover == nil && item.plan?.tags.asin == nil)
    }

    @Test func leavesCoversAndChaptersForWhenTheyAreAsked() async throws {
        let (library, places) = (try Library(), Places())
        let queue = try await add(places, library) {
            $0.audibleCovers = .onDemand
            $0.takesOnlineChapters = false
        }
        try await settled(queue)
        let item = queue.items[0]
        #expect(places.asked.isEmpty && item.plan?.cover == nil)
        #expect(item.plan?.tags.asin == "A" && item.completion?.hasChapters == false)
        #expect(item.plan?.source == .fileNames)

        // The user searches: it is shown, and not ticked.
        let search = queue.search(for: item)
        search.search()
        try await until { search.coverState == .ready && search.chapterState == .ready }
        #expect(!search.takesCover)
        #expect(queue.coverSources(for: item) == [.audible, .apple, .libro])
        queue.preferences.audibleCovers = .never
        #expect(queue.coverSources(for: item) == [.apple, .libro])
        let without = queue.search(for: item)
        without.search()
        try await until { without.chapterState == .ready }
        #expect(without.coverState == .none && places.asked == [.audible])
    }

    @Test func takesACoverWithoutTheDetails() async throws {
        let (library, places) = (try Library(), Places())
        let queue = try await add(places, library) {
            $0.appleCovers = .whenAdded
            $0.searchesNewBooks = false
        }
        try await settled(queue)
        let item = queue.items[0]
        #expect(places.searched == 0 && places.asked == [.apple])
        #expect(item.coverSource == .apple && item.plan?.tags == item.original?.tags)
        #expect(!item.hasUnconvertedEdits)
        library.undo.undo()
        #expect(item.plan?.cover == nil)
    }

    /// Nobody looks at it, so the title alone is not enough.
    @Test func asksAppleOnlyWithAnAuthor() async throws {
        let (library, places) = (try Library(), Places())
        let queue = try await add(places, library, name: "Dune") {
            $0.appleCovers = .whenAdded
            $0.searchesNewBooks = false
        }
        try await settled(queue)
        #expect(places.asked.isEmpty && queue.items[0].plan?.cover == nil)
    }

    @Test func looksElsewhereWhenAudibleDoesNotHaveIt() async throws {
        let (library, places) = (try Library(), Places(hasBook: false))
        let queue = try await add(places, library) { $0.appleCovers = .whenAdded }
        let item = queue.items[0]
        try await until { item.plan?.cover != nil }
        #expect(item.coverSource == .apple && item.completion == nil)
    }

    @Test func waitsForTheConnection() async throws {
        let (library, places) = (try Library(), Places())
        places.failure.withLock { $0 = .offline }
        let queue = try await add(places, library) {
            $0.appleCovers = .whenAdded
            $0.searchesNewBooks = false
        }
        let item = queue.items[0]
        try await until { places.asked == [.apple] }
        try await Task.sleep(for: .milliseconds(50))
        #expect(item.isLookingUp && item.plan?.cover == nil)
        places.failure.withLock { $0 = nil }
        queue.retryLookups()
        try await settled(queue)
        #expect(item.coverSource == .apple)
        // With nothing left to ask, nothing waits.
        item.lookup = .waiting
        queue.preferences.audibleCovers = .onDemand
        queue.preferences.appleCovers = .onDemand
        #expect(!item.isLookingUp)
    }
}
