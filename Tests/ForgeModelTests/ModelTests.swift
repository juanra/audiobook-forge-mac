import AVFoundation
import Foundation
import Synchronization
import Testing

@testable import ForgeEngine
@testable import ForgeModel

/// A library in a temporary folder, with its own settings.
@MainActor
final class Library {
    let root = FileManager.default.temporaryDirectory.appending(path: "forge-model-\(UUID())")
    /// A path instead of a name keeps the settings there and not in ~/Library/Preferences,
    /// where the system leaves an empty file even after the suite is removed.
    var suite: String { root.appending(path: "settings").path }
    let defaults: UserDefaults
    let undo = UndoManager()
    var books: URL { root.appending(path: "books", directoryHint: .isDirectory) }
    var output: URL { root.appending(path: "out", directoryHint: .isDirectory) }

    init() throws {
        defaults = UserDefaults(suiteName: root.appending(path: "settings").path)!
        undo.groupsByEvent = false
        // No test asks the real catalogue.
        defaults.set(false, forKey: "searchesNewBooks")
        // Most tests are about the answer of the user. The others choose what to do.
        defaults.set("ask", forKey: "existingFile")
        for folder in [books, output] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    func book(_ name: String, tracks: Int = 2, unreadable: Bool = false) throws {
        let folder = books.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for track in 1...tracks {
            let file = try AVAudioFile(
                forWriting: folder.appending(path: "\(track).m4a"),
                settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100.0,
                    AVNumberOfChannelsKey: 1,
                ])
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100)!
            buffer.frameLength = 44_100
            try file.write(from: buffer)
            file.close()
        }
        if unreadable {
            try Data(repeating: 0, count: 5000).write(to: folder.appending(path: "bad.mp3"))
        }
    }

    var store: QueueStore { QueueStore(folder: root.appending(path: "store")) }

    /// The list as the next launch of the app finds it.
    func relaunch() async throws -> BookQueue {
        let queue = BookQueue(defaults: defaults, store: store)
        await queue.restore()
        try await until { queue.items(in: .analysing).isEmpty }
        return queue
    }

    /// A finished book, with one chapter per track.
    func finished(_ name: String) async throws -> URL {
        try book(name)
        let folder = books.appending(path: name)
        let url = books.appending(path: "\(name).m4b")
        let plan = try await BookAnalyzer.analyze(folder: folder)
        try await BookConverter().convert(plan, to: url)
        try FileManager.default.removeItem(at: folder)
        return url
    }

    func queue(convert: BookQueue.Convert? = nil) async throws -> BookQueue {
        let queue =
            convert.map { BookQueue(defaults: defaults, convert: $0) }
            ?? BookQueue(defaults: defaults)
        await queue.add([books])
        try await until { queue.items(in: .analysing).isEmpty }
        return queue
    }

    func group(_ change: () -> Void) {
        undo.beginUndoGrouping()
        change()
        undo.endUndoGrouping()
    }
}

@MainActor
func until(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while !condition() {
        try #require(ContinuousClock.now < deadline, "It took too long")
        try await Task.sleep(for: .milliseconds(5))
    }
}

let wait: BookQueue.Convert = { _, onEvent in
    onEvent(.progress(0.5))
    try await Task.sleep(for: .seconds(60))
    throw CancellationError()
}

@MainActor @Suite struct QueueTests {
    @Test func convertsALibrary() async throws {
        let library = try Library()
        try library.book("Dune")
        try library.book("Emma")
        let queue = try await library.queue()
        #expect(queue.items.map(\.title) == ["Dune", "Emma"])
        #expect(queue.selected?.title == "Dune")
        #expect(queue.convertible.count == 2)

        queue.convertReady()
        #expect(queue.isChoosingDestination)
        #expect(!queue.isConverting)
        var summary: BookQueue.Summary?
        queue.onBatchEnd = { summary = $0 }
        var starts = 0
        queue.onBatchStart = { starts += 1 }
        queue.setDestination(library.output)
        try await until { !queue.isConverting }
        #expect(starts == 1)
        #expect(summary == BookQueue.Summary(done: 2, withWarnings: 0, failed: 0))
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: library.output.path).sorted()
                == ["Dune.m4b", "Emma.m4b"])
        guard case .done(let outcome) = queue.items[0].phase else {
            Issue.record("It is not done")
            return
        }
        #expect(outcome.chapters == 2)
        #expect(outcome.byteCount > 0)
        // The folder is remembered.
        let next = BookQueue(defaults: library.defaults)
        #expect(next.destination?.lastPathComponent == "out")
    }

    @Test func asksAboutUnreadableFilesAndMarksTheResult() async throws {
        let library = try Library()
        try library.book("Dune", unreadable: true)
        let queue = try await library.queue()
        var summary: BookQueue.Summary?
        queue.onBatchEnd = { summary = $0 }
        queue.setDestination(library.output)
        let item = queue.items[0]
        #expect(item.problems == [.unreadable(["bad.mp3"])])
        #expect(item.group == .review)
        queue.convertReady()
        #expect(!queue.isConverting)

        item.excludeUnreadable(nil)
        #expect(item.group == .ready)
        #expect(item.notes.contains(.leavesOutUnreadable(["bad.mp3"])))
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(summary == BookQueue.Summary(done: 0, withWarnings: 1, failed: 0))
        guard case .done(let outcome) = item.phase else {
            Issue.record("It is not done")
            return
        }
        #expect(outcome.missing == ["bad.mp3"])
    }

    @Test func needsAnAnswerBeforeReplacing() async throws {
        let library = try Library()
        try library.book("Dune")
        let previous = Data("previous".utf8)
        let file = library.output.appending(path: "Dune.m4b")
        try previous.write(to: file)
        let queue = try await library.queue()
        queue.setDestination(library.output)
        let item = queue.items[0]
        #expect(item.problems == [.outputExists("Dune.m4b")])

        library.group { queue.chooseFreeName(item, library.undo) }
        #expect(item.outputName == "Dune 2.m4b")
        #expect(item.group == .ready)
        library.undo.undo()
        queue.checkOutputs()
        #expect(item.group == .review)

        item.setReplacesExisting(true, nil)
        #expect(item.group == .ready)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(try Data(contentsOf: file) != previous)
        // The permission was for the previous file, not for this result.
        queue.reopen(item)
        #expect(!item.replacesExisting)
        #expect(item.group == .review)
    }

    @Test func noticesTwoBooksWithOneName() async throws {
        let library = try Library()
        try library.book("Dune")
        try library.book("Emma")
        let queue = try await library.queue()
        // Nobody has to ask for the check.
        queue.items[1].rename("dune", nil)
        try await until { queue.items.allSatisfy { $0.group == .review } }
        queue.chooseFreeName(queue.items[1], nil)
        #expect(queue.items.allSatisfy { $0.group == .ready })
    }

    @Test func stoppingPutsBooksBack() async throws {
        let library = try Library()
        try library.book("Dune")
        try library.book("Emma")
        let queue = try await library.queue(convert: wait)
        queue.preferences.booksAtOnce = 1
        var summary: BookQueue.Summary?
        queue.onBatchEnd = { summary = $0 }
        queue.setDestination(library.output)
        queue.convertReady()
        try await until {
            if case .converting(let fraction, _) = queue.items[0].phase {
                fraction == 0.5
            } else {
                false
            }
        }
        #expect(queue.items[1].phase == .waiting)
        #expect(!queue.items[0].isEditable)
        #expect(queue.items[1].isEditable)
        #expect(queue.batchPosition == 1)
        #expect(abs(queue.batchFraction - 0.25) < 0.01)
        queue.remove([queue.items[0]])
        #expect(queue.items.count == 2)
        await queue.stop()
        #expect(queue.items.allSatisfy { $0.group == .ready })
        #expect(summary == nil)
    }

    @Test func continuesAfterAFailureAndRetries() async throws {
        let library = try Library()
        try library.book("Dune")
        try library.book("Emma")
        let full = NSError(
            domain: "AVFoundationErrorDomain", code: -11800,
            userInfo: [
                NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
            ])
        let queue = try await library.queue { job, _ in
            if job.plan.tags.title == "Dune" { throw full }
            return try await BookConverter().convert(job.plan, to: job.output)
        }
        var summary: BookQueue.Summary?
        queue.onBatchEnd = { summary = $0 }
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(summary == BookQueue.Summary(done: 1, withWarnings: 0, failed: 1))
        guard case .failed(let failure) = queue.items[0].phase else {
            Issue.record("It did not fail")
            return
        }
        #expect(failure.kind == .diskFull("out"))
        queue.items[0].phase = .editing
        queue.items[0].setTag(\.title, "Fixed", nil)
        queue.items[0].phase = .failed(failure)
        queue.retryFailed()
        try await until { !queue.isConverting }
        #expect(queue.items(in: .done).count == 2)
    }

    @Test func explainsAMissingDestinationOrSource() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        queue.setDestination(library.output)
        try FileManager.default.removeItem(at: library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        guard case .failed(let first) = queue.items[0].phase else {
            Issue.record("It did not fail")
            return
        }
        #expect(first.kind == .destinationMissing("out"))
        // It must not be created behind the user's back: it may be an unplugged disk.
        #expect(!FileManager.default.fileExists(atPath: library.output.path))

        try FileManager.default.createDirectory(
            at: library.output, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: library.books.appending(path: "Dune/2.m4a"))
        queue.retryFailed()
        try await until { !queue.isConverting }
        guard case .failed(let second) = queue.items[0].phase else {
            Issue.record("It did not fail")
            return
        }
        #expect(second.kind == .sourceMissing("2.m4a"))
    }

    @Test func joinsWhatDoesNotLookLikeOneBook() async throws {
        let library = try Library()
        try library.book("Dune/CD 1")
        try library.book("Dune/CD 3")
        let queue = try await library.queue()
        let item = try #require(queue.items.first)
        #expect(queue.items.count == 1)
        guard case .analysis(let failure) = item.problems.first else {
            Issue.record("It has no problem")
            return
        }
        #expect(failure.kind == .severalBooks(["CD 1", "CD 3"]))
        queue.joinAsOneBook(item)
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(item.plan?.chapters.count == 4)
        #expect(item.group == .ready)
    }

    @Test func tellsWhatCouldNotBeAdded() async throws {
        let library = try Library()
        let queue = try await library.queue()
        #expect(queue.notice == .nothingFound(["books"]))
        try library.book("Dune")
        await queue.add([library.books.appending(path: "Dune/1.m4a")])
        #expect(queue.notice == .looseTracks)
        await queue.add([library.books])
        await queue.add([library.books])
        #expect(queue.items.count == 1)
    }
}

/// Permission to replace belongs to one file, whatever changes around it.
@MainActor @Suite struct ReplacementTests {
    /// A queue with "Dune", whose output exists and may be replaced.
    private func approved(_ library: Library, convert: BookQueue.Convert? = nil) async throws
        -> (queue: BookQueue, item: BookItem)
    {
        try library.book("Dune")
        for name in ["Dune", "Other"] { try previous.write(to: file(library, name)) }
        let queue = try await library.queue(convert: convert)
        queue.setDestination(library.output)
        library.group { queue.items[0].setReplacesExisting(true, library.undo) }
        #expect(queue.items[0].group == .ready)
        return (queue, queue.items[0])
    }

    private let previous = Data("previous".utf8)

    private func file(_ library: Library, _ name: String) -> URL {
        library.output.appending(path: "\(name).m4b")
    }

    @Test func doesNotFollowARename() async throws {
        let library = try Library()
        let (queue, item) = try await approved(library)
        item.rename("Other", nil)
        #expect(!item.replacesExisting)
        queue.convertReady()
        #expect(!queue.isConverting)
        #expect(item.problems == [.outputExists("Other.m4b")])
    }

    @Test func doesNotFollowAChangeOfTitle() async throws {
        let library = try Library()
        let (queue, item) = try await approved(library)
        item.setTag(\.album, "Other", nil)
        queue.convertReady()
        #expect(!queue.isConverting)
        #expect(item.problems == [.outputExists("Other.m4b")])
    }

    @Test func undoWithdrawsItAndNeverGivesIt() async throws {
        let library = try Library()
        let (queue, item) = try await approved(library)
        library.undo.undo()
        #expect(!item.replacesExisting)
        library.undo.redo()
        #expect(!item.replacesExisting)

        // An unrelated change is undone without asking again.
        item.setReplacesExisting(true, nil)
        library.group { item.setTag(\.genre, "Novel", library.undo) }
        library.undo.undo()
        #expect(item.replacesExisting)

        // Undoing after converting must not revive the old permission.
        library.group { item.setTag(\.genre, "Novel", library.undo) }
        queue.convertReady()
        try await until { !queue.isConverting }
        queue.reopen(item)
        library.undo.undo()
        #expect(!item.replacesExisting)
        #expect(item.group == .review)
    }

    @Test func doesNotFollowTheDestination() async throws {
        let library = try Library()
        let (queue, item) = try await approved(library)
        let second = library.root.appending(path: "second", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try previous.write(to: second.appending(path: "Dune.m4b"))
        queue.setDestination(second)
        #expect(!item.replacesExisting)
        queue.convertReady()
        #expect(!queue.isConverting)
        #expect(item.problems == [.outputExists("Dune.m4b")])
    }

    @Test func doesNotFollowANewAnalysis() async throws {
        let library = try Library()
        let (queue, item) = try await approved(library)
        // The files say another name now, and nobody agreed to replace that one.
        #expect(item.replacesExisting)
        let list = library.books.appending(path: "Dune/list.m3u")
        try Data("#PLAYLIST:Emma\n#EXTINF:1,B\n2.m4a\n#EXTINF:1,A\n1.m4a".utf8).write(to: list)
        try Data().write(to: library.output.appending(path: "Emma.m4b"))
        queue.analyseAgain(item)
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(item.outputName == "Emma.m4b")
        #expect(!item.replacesExisting)
        #expect(item.group == .review)
    }

    @Test func endsWhenTheFileIsGone() async throws {
        let library = try Library()
        let (queue, item) = try await approved(library)
        try FileManager.default.removeItem(at: file(library, "Dune"))
        queue.checkOutputs()
        try Data("newer".utf8).write(to: file(library, "Dune"))
        queue.checkOutputs()
        #expect(item.group == .review)
    }

    @Test func neverCoversTheResultOfAnotherBook() async throws {
        let library = try Library()
        try library.book("Emma")
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let (queue, dune) = try await approved(library) { job, _ in
            for await _ in gate { break }
            return try await BookConverter().convert(
                job.plan, to: job.output, replacingExisting: job.replacing)
        }
        let emma = queue.items[1]
        emma.rename("dune", nil)
        queue.checkOutputs()
        #expect(dune.problems == [.sameNameAsAnother("Dune.m4b")])
        emma.rename("", nil)
        queue.convert([dune])
        try await until { queue.isBusy(dune) }

        // Emma takes the name while Dune is on its way there.
        emma.rename("Dune", nil)
        emma.setReplacesExisting(true, nil)
        queue.convert([emma])
        #expect(emma.problems == [.sameNameAsAnother("Dune.m4b")])
        open.finish()
        try await until { !queue.isConverting }
        let result = try Data(contentsOf: file(library, "Dune"))
        #expect(result != previous)
        #expect(emma.problems == [.outputExists("Dune.m4b")])
        queue.convertReady()
        #expect(!queue.isConverting)
    }

    @Test func sparesAFileThatAppearsWhileConverting() async throws {
        let library = try Library()
        try library.book("Dune")
        let output = file(library, "Dune")
        let newcomer = previous
        let queue = try await library.queue { job, _ in
            try await BookConverter().convert(
                job.plan, to: job.output, replacingExisting: job.replacing
            ) {
                if $0 == .stage(.verifying) { try? newcomer.write(to: job.output) }
            }
        }
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        guard case .failed(let failure) = queue.items[0].phase else {
            Issue.record("It did not fail")
            return
        }
        #expect(failure.kind == .outputExists("Dune.m4b"))
        #expect(try Data(contentsOf: output) == previous)
        queue.retryFailed()
        #expect(!queue.isConverting)
        #expect(queue.items[0].group == .review)
    }
}

@MainActor @Suite struct EditingTests {
    private func item(_ library: Library) async throws -> BookItem {
        try library.book("Dune", tracks: 4)
        return try await library.queue().items[0]
    }

    @Test func movesChaptersAndUndoes() async throws {
        let library = try Library()
        let item = try await item(library)
        func titles() -> [String] { item.plan!.chapters.map(\.title) }
        let ids = item.plan!.chapters.map(\.id)

        library.group { item.moveChapters([ids[2]], up: true, library.undo) }
        #expect(titles() == ["1", "3", "2", "4"])
        library.group { item.moveChapters([ids[2], ids[1]], up: false, library.undo) }
        #expect(titles() == ["1", "4", "3", "2"])
        library.group { item.moveChapters(from: [3], to: 0, library.undo) }
        #expect(titles() == ["2", "1", "4", "3"])
        #expect(!item.canMoveChapters([ids[1]], up: true))
        for _ in 1...3 { library.undo.undo() }
        #expect(titles() == ["1", "2", "3", "4"])
        library.undo.redo()
        #expect(titles() == ["1", "3", "2", "4"])
    }

    @Test func undoesTypingInOneStep() async throws {
        let library = try Library()
        let item = try await item(library)
        library.group {
            for text in ["D", "Du", "Dune!"] { item.setTag(\.title, text, library.undo) }
        }
        #expect(item.title == "Dune!")
        library.group {
            item.endEditing()
            item.setTag(\.title, "Other", library.undo)
        }
        library.undo.undo()
        #expect(item.title == "Dune!")
        library.undo.undo()
        #expect(item.title == "Dune")
    }

    @Test func excludedChaptersMoveTheRest() async throws {
        let library = try Library()
        let item = try await item(library)
        let ids = item.plan!.chapters.map(\.id)
        item.setIncluded(false, [ids[0]], nil)
        #expect(item.chapterStarts[ids[0]] == nil)
        #expect(item.chapterStarts[ids[1]] == 0)
        item.setIncluded(false, Set(ids), nil)
        #expect(item.problems == [.nothingIncluded])
    }

    @Test func numbersOnlyWhatIsInTheBook() async throws {
        let library = try Library()
        let item = try await item(library)
        let ids = item.plan!.chapters.map(\.id)
        item.toggleIncluded([ids[0], ids[1]], nil)
        #expect(item.chapterNumbers == [ids[2]: 1, ids[3]: 2])
        item.toggleIncluded([ids[0]], nil)
        #expect(item.chapterNumbers[ids[0]] == 1)
    }

    @Test func describesEachLineOfTheTable() async throws {
        let library = try Library()
        try library.book("Dune", tracks: 2, unreadable: true)
        let queue = try await library.queue()
        let item = queue.items[0]
        item.setIncluded(false, [item.plan!.chapters[0].id], nil)
        #expect(item.lines.map(\.fileNames) == [["1.m4a"], ["2.m4a"], ["bad.mp3"]])
        #expect(item.lines.map(\.number) == [nil, 1, 2])
        #expect(item.lines.map(\.isReadable) == [true, true, false])
        #expect(item.lines[0].start == nil && item.lines[1].start == 0)
        #expect(item.lines[2].duration == nil)
        #expect(abs(queue.duration - 1) < 0.2)
    }

    @Test func dropsChaptersWhereTheyAreLeft() async throws {
        let library = try Library()
        let item = try await item(library)
        let ids = item.plan!.chapters.map(\.id)
        item.moveChapters([ids[0], ids[2]], to: 4, nil)
        #expect(item.plan!.chapters.map(\.title) == ["2", "4", "1", "3"])
        item.moveChapters([UUID()], to: 0, nil)
        #expect(item.plan!.chapters.map(\.title) == ["2", "4", "1", "3"])
    }

    @Test func standsInForACoverWithInitials() async throws {
        let library = try Library()
        let item = try await item(library)
        for (title, initials) in [
            ("Siete noches en el observatorio", "SN"), ("Cuentos de la abuela", "CA"),
            ("Dune", "D"), ("El fin", "EF"), ("1984", "1"), ("¿?", ""),
        ] {
            item.setTag(\.title, title, nil)
            #expect(item.initials == initials)
        }
    }

    @Test func takesOnlyImagesAsCovers() async throws {
        let library = try Library()
        let item = try await item(library)
        let file = library.root.appending(path: "cover")
        try Data("text".utf8).write(to: file)
        #expect(!item.setCover(from: file, nil))
        #expect(item.plan?.cover == nil)
        try Data([0xFF, 0xD8, 0xFF]).write(to: file)
        #expect(item.setCover(from: file, nil))
        #expect(item.plan?.cover != nil)
    }

    @Test func remembersWhereTheCoverCameFrom() async throws {
        let library = try Library()
        let item = try await item(library)
        #expect(item.coverSource == nil)
        let image = Data([0x89, 0x50, 0x4E, 0x47])
        #expect(item.setCover(image, nil) && item.coverSource == .user)
        #expect(item.setCover(image, from: .audible, nil) && item.coverSource == .audible)
        // It is kept with the book, and older plans have none.
        try library.store.save(item.saved(position: 0))
        let saved = try #require(library.store.load().books.first?.plan)
        #expect(saved.coverSource == .audible && saved.cover != nil)
        item.removeCover(nil)
        #expect(item.coverSource == nil)
    }

    @Test func looksForTheCoverOfTheCatalogue() async throws {
        let library = try Library()
        func queue(_ source: FakeSource) -> BookQueue {
            BookQueue(defaults: library.defaults, store: library.store, source: { _ in source })
        }
        #expect(try await queue(FakeSource()).onlineCover(asin: "A") != nil)
        await #expect(throws: MetadataError.self) {
            try await queue(FakeSource(unknown: "A")).onlineCover(asin: "A")
        }
    }

    @Test func looksForCoversWithWhatIsKnown() async throws {
        let library = try Library()
        let queue = BookQueue(
            defaults: library.defaults, store: library.store, source: { _ in FakeSource() })
        let item = try await item(library)
        item.setTag(\.title, "Dune", nil)
        #expect(queue.coverSources(for: item) == [.apple])
        item.setTag(\.asin, "B000000001", nil)
        item.setTag(\.isbn, "9780000000002", nil)
        #expect(queue.coverSources(for: item) == [.audible, .apple, .libro])
        #expect(try await queue.onlineCover(from: .audible, for: item) != nil)
    }

    @Test func makesSafeFileNames() {
        #expect(OutputNaming.clean("AC/DC: ¿Qué?") == "AC-DC- ¿Qué")
        #expect(OutputNaming.clean("..hidden") == "hidden")
        #expect(OutputNaming.clean(String(repeating: "ñ", count: 300)).utf8.count <= 240)
    }
}

struct FakeSource: MetadataSource {
    var error: MetadataError?
    var books: [BookMetadata]?
    var unknown: String?
    var lists: [String: ChapterList]?
    var isbn: String?
    var chapterError: MetadataError?

    func search(_ query: MetadataQuery) async throws -> SearchResults {
        if let error { throw error }
        if let books { return SearchResults(books: books, unavailable: []) }
        return SearchResults(
            books: [try await book(id: "A"), try await book(id: "B")], unavailable: [])
    }

    func book(id: String) async throws -> BookMetadata {
        if let error { throw error }
        if id == unknown { throw MetadataError.notFound(id: id) }
        return BookMetadata(
            id: id, title: "Dune", subtitle: id, authors: ["Frank Herbert"], narrators: ["Reader"],
            publisher: nil, year: "2007", language: "english", duration: 2, edition: "unabridged",
            series: [.init(name: "Dune", position: "1")], genres: [], description: nil,
            coverURL: URL(string: "https://example.com"), isbn: isbn)
    }

    func chapters(id: String) async throws -> ChapterList {
        if let chapterError { throw chapterError }
        if let lists {
            guard let list = lists[id] else { throw MetadataError.notFound(id: id) }
            return list
        }
        return ChapterList(
            chapters: id == "A"
                ? ["Uno", "Dos"].map { .init(title: $0, duration: 1) }
                : [.init(title: "Uno", duration: 60)],
            isAccurate: true)
    }

    func cover(of book: BookMetadata) async throws -> CoverArt? {
        CoverArt(data: Data([0xFF, 0xD8, 0xFF]))
    }
}

@MainActor @Suite struct SearchTests {
    @Test func appliesOnlyWhatWasChosen() async throws {
        let library = try Library()
        try library.book("Dune")
        let item = try await library.queue().items[0]
        let search = MetadataSearch(item: item) { _ in FakeSource() }
        #expect(search.title == "Dune")
        search.search()
        try await until { search.coverState == .ready && search.chapterState == .ready }
        #expect(search.candidates.count == 2)
        // The book already has a title, so it is not chosen by default.
        #expect(search.fields == [.author, .narrator, .series, .year, .asin])
        #expect(search.takesCover)
        #expect(search.chapterChoice == .keep)
        #expect(search.chapterChoices == [.keep, .names])
        #expect(search.chapterRows.map(\.current?.title) == ["1", "2"])
        #expect(search.chapterRows.map(\.proposed?.title) == ["Uno", "Dos"])
        #expect(item.plan?.tags.artist == nil)

        search.fields = [.author, .series]
        search.chapterChoice = .names
        library.group { search.apply(library.undo) }
        #expect(item.plan?.tags.artist == "Frank Herbert")
        #expect(item.plan?.tags.seriesPosition == "1")
        #expect(item.plan?.tags.year == nil)
        #expect(item.plan?.cover != nil)
        #expect(item.plan?.chapters.map(\.title) == ["Uno", "Dos"])
        library.undo.undo()
        #expect(item.plan?.tags.artist == nil)
        #expect(item.plan?.cover == nil)

        search.select("B")
        try await until { search.chapterState == .ready }
        #expect(search.proposal?.catalogueCount == 1)
        #expect(search.chapterChoices == [.keep])
        #expect(search.chapterRows.isEmpty)
    }

    @Test func onlyChoosesARecordingOfTheSameLength() async throws {
        func book(_ title: String, _ duration: Double) -> BookMetadata {
            BookMetadata(
                id: "\(title) \(duration)", title: title, subtitle: nil, authors: [],
                narrators: [], publisher: nil, year: nil, language: nil, duration: duration,
                edition: nil, series: [], genres: [], description: nil, coverURL: nil)
        }
        let library = try Library()
        try library.book("Dune")
        let item = try await library.queue().items[0]
        var found = [book("Dune Messiah", 9000), book("DUNE", 8000), book("Other", 7000)]
        let far = MetadataSearch(item: item) { [found] _ in
            FakeSource(books: found, lists: [:])
        }
        far.search()
        try await until { far.state == .results }
        #expect(far.candidates.map(\.book.title) == ["DUNE", "Dune Messiah", "Other"])
        #expect(far.selection == nil)
        #expect(!far.hasChoice)
        far.order = [KeyPathComparator(\.distance)]
        #expect(far.candidates.map(\.book.title) == ["Other", "DUNE", "Dune Messiah"])

        found.append(book("Dune: a novel", 3))
        let near = MetadataSearch(item: item) { [found] _ in
            FakeSource(books: found, lists: [:])
        }
        near.search()
        try await until { near.state == .results }
        #expect(near.selected?.book.title == "Dune: a novel")
    }

    @Test func showsTheLengthThatItCompares() async throws {
        let library = try Library()
        try library.book("Dune")
        let item = try await library.queue().items[0]
        var book = try await FakeSource().book(id: "A")
        // Hours off, as the catalogue sometimes is, with chapters that add up.
        book.duration = 9 * 3600
        let search = MetadataSearch(item: item) { [book] _ in FakeSource(books: [book]) }
        search.search()
        try await until { search.chapterState == .ready }
        let found = try #require(search.selected)
        #expect(found.hasSameDuration == true)
        #expect(abs(try #require(found.duration) - 2) < 1)

        // One that is not out yet says nothing.
        book.duration = nil
        let empty = ChapterList(
            chapters: [.init(title: "Uno", duration: 0)], isAccurate: false)
        let early = MetadataSearch(item: item) { [book] _ in
            FakeSource(books: [book], lists: ["A": empty])
        }
        early.search()
        try await until { early.state == .results }
        #expect(early.candidates.first?.duration == nil)
    }

    @Test func offersOnlyWhatIsDifferent() async throws {
        let library = try Library()
        try library.book("Dune")
        let item = try await library.queue().items[0]
        let isbn = "9780000000002"
        func look(_ isbn: String?) async throws -> MetadataSearch {
            let search = MetadataSearch(item: item) { _ in FakeSource(isbn: isbn) }
            search.search()
            // Not while the cover may still change what is taken.
            try await until { search.coverState == .loading }
            search.fields = [.author]
            #expect(!search.hasChoice)
            try await until { search.coverState == .ready && search.chapterState == .ready }
            #expect(search.hasChoice)
            return search
        }
        let first = try await look(nil)
        #expect(first.changes.map(\.field) == [.title, .author, .narrator, .series, .year, .asin])
        #expect(first.sameFields.isEmpty && !first.hasSameCover && !first.hasSameNames)
        first.fields = Set(first.changes.map(\.field))
        first.takesCover = true
        first.chapterChoice = .names
        library.group { first.apply(library.undo) }

        let second = MetadataSearch(item: item) { _ in FakeSource(isbn: isbn) }
        second.title = "Dune"
        second.search()
        try await until { second.coverState == .ready && second.chapterState == .ready }
        // Only the ISBN was not known before.
        #expect(second.changes.map(\.field) == [.asin])
        #expect(second.fields == [.asin])
        #expect(second.sameFields == [.title, .author, .narrator, .series, .year])
        #expect(second.hasSameCover && second.hasSameNames)
        #expect(second.chapterChoices == [.keep])
        #expect(second.chapterRows.count == 2)
        library.group { second.apply(library.undo) }
        #expect(item.plan?.tags.isbn == isbn)
        #expect(second.changes.isEmpty)
    }

    @Test func searchesAgainInAnotherRegion() async throws {
        let library = try Library()
        try library.book("Dune")
        let item = try await library.queue().items[0]
        let books = [try await FakeSource().book(id: "S")]
        let search = MetadataSearch(item: item) { region in
            region == .es ? FakeSource(books: books) : FakeSource()
        }
        // Nothing was asked for yet.
        search.change(to: .uk)
        #expect(search.state == .idle)
        search.search()
        await search.finish()
        search.change(to: .es)
        #expect(search.candidates.isEmpty && search.selection == nil)
        try await until { search.state == .results }
        #expect(search.candidates.map(\.id) == ["S"])
        search.title = ""
        search.author = ""
        search.change(to: .us)
        #expect(search.state == .idle && search.candidates.isEmpty)
    }

    @Test(arguments: [(MetadataError.offline, true), (.notFound(id: "A"), false)])
    func tellsAFailureFromABookWithoutChapters(error: MetadataError, hasFailed: Bool) async throws {
        let library = try Library()
        try library.book("Dune")
        let item = try await library.queue().items[0]
        let search = MetadataSearch(item: item) { _ in FakeSource(chapterError: error) }
        search.search()
        try await until { search.state == .results }
        search.select("A")
        try await until { search.chapterState != .loading }
        #expect(search.chapterState == (hasFailed ? .failed : .missing))
    }

    @Test func showsWhyASearchFailed() async throws {
        let library = try Library()
        try library.book("Dune")
        let item = try await library.queue().items[0]
        let search = MetadataSearch(item: item) { _ in
            FakeSource(error: .offline)
        }
        search.search()
        try await until { search.state == .failed(.offline) }
    }
}

@MainActor @Suite struct SourceTests {
    private let backwards = "#EXTINF:1,Second\n2.m4a\n#EXTINF:1,First\n1.m4a"

    @Test func saysWhichListItUsesAndGoesBack() async throws {
        let library = try Library()
        try library.book("Dune")
        try Data(backwards.utf8).write(to: library.books.appending(path: "Dune/list.m3u"))
        let item = try await library.queue().items[0]
        #expect(item.plan!.chapters.map(\.title) == ["Second", "First"])
        #expect(item.notes.isEmpty)
        #expect(!item.hasUnconvertedEdits)
        library.group { item.use(.fileNames, library.undo) }
        #expect(item.plan!.chapters.map(\.title) == ["1", "2"])
        library.undo.undo()
        #expect(item.plan!.chapters.map(\.title) == ["Second", "First"])
        #expect(!item.hasUnconvertedEdits)
    }

    @Test func takesAListChosenByHand() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        let item = queue.items[0]
        let elsewhere = library.root.appending(path: "other.m3u8")
        try Data(backwards.utf8).write(to: elsewhere)
        library.undo.beginUndoGrouping()
        await queue.add([elsewhere], library.undo)
        library.undo.endUndoGrouping()
        #expect(item.plan?.source == .list(elsewhere.standardizedFileURL))
        #expect(item.plan!.chapters.map(\.title) == ["Second", "First"])
        library.undo.undo()
        #expect(item.plan?.source == .fileNames)

        let foreign = library.root.appending(path: "foreign.m3u")
        try Data("x.mp3".utf8).write(to: foreign)
        #expect(throws: ListError.nothingInCommon(foreign.standardizedFileURL)) {
            try item.useList(foreign, nil)
        }
        await queue.add([foreign])
        #expect(queue.notice == .listWithoutBook("foreign.m3u"))
        #expect(item.plan?.source == .fileNames)
    }
}

@MainActor @Suite struct EditsTests {
    @Test func removingABookCanBeUndone() async throws {
        let library = try Library()
        for name in ["Dune", "Emma", "Ulysses"] { try library.book(name) }
        let queue = try await library.queue()
        let emma = queue.items[1]
        library.group { emma.renameChapter(emma.plan!.chapters[0].id, "Mine", library.undo) }
        library.group { queue.remove([emma], library.undo) }
        #expect(queue.items.map(\.title) == ["Dune", "Ulysses"])
        library.undo.undo()
        #expect(queue.items.map(\.title) == ["Dune", "Emma", "Ulysses"])
        #expect(queue.selected === emma)
        #expect(emma.plan!.chapters[0].title == "Mine")
        library.undo.undo()
        #expect(emma.plan!.chapters[0].title == "1")
        library.undo.redo()
        library.undo.redo()
        #expect(queue.items.map(\.title) == ["Dune", "Ulysses"])
    }

    @Test func theSelectionDoesNotDependOnTheOtherBooks() async throws {
        let library = try Library()
        for name in ["Dune", "Emma", "Ulysses"] { try library.book(name) }
        let queue = try await library.queue()
        queue.selection = [queue.items[1].id]
        // The window would do its work again with each change in any book.
        let changes = Mutex(0)
        withObservationTracking {
            #expect(queue.selected === queue.items[1])
        } onChange: { changes.withLock { $0 += 1 } }
        queue.items[0].setTag(\.title, "Other", nil)
        queue.items[2].phase = .waiting
        #expect(changes.withLock { $0 } == 0)
        // Several are in the order of the list, where the ready ones are before the waiting.
        queue.selection = Set(queue.items.map(\.id))
        let order = BookItem.Group.allCases.flatMap(queue.items(in:)).map(\.id)
        #expect(queue.selectedItems.map(\.id) == order)
    }

    @Test func whatIsKeptOfABookFollowsItsChanges() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        queue.setDestination(library.output)
        let item = queue.items[0]
        #expect(item.outputName == "Dune.m4b")
        library.group { item.setTag(\.album, "Arrakis", library.undo) }
        #expect(item.outputName == "Arrakis.m4b" && item.output?.lastPathComponent == "Arrakis.m4b")
        library.undo.undo()
        #expect(item.output?.lastPathComponent == "Dune.m4b")
        item.setTag(\.artist, "Herbert", nil)
        queue.preferences.namePattern = "{author}/{title}"
        #expect(item.outputFolders == ["Herbert"] && item.output?.path.hasSuffix("/Herbert/Dune.m4b") == true)
        queue.setDestination(library.books)
        #expect(item.output?.path.contains("/books/Herbert/") == true)
    }

    @Test func excludingWhatCannotBeReadIsNoticed() async throws {
        let library = try Library()
        try library.book("Dune", unreadable: true)
        let item = try await library.queue().items[0]
        #expect(item.group == .review && item.missingFiles.isEmpty)
        item.excludeUnreadable(nil)
        #expect(item.group == .ready && item.missingFiles == ["bad.mp3"])
    }

    @Test func undoingInAFinishedBookReopensIt() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        queue.setDestination(library.output)
        let item = queue.items[0]
        library.group { item.setTag(\.genre, "Novel", library.undo) }
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(item.group == .done)
        library.undo.undo()
        #expect(item.isEditable && item.plan?.tags.genre == nil)
        library.undo.redo()
        #expect(item.plan?.tags.genre == "Novel")
    }

    @Test func undoingWhileConvertingKeepsTheStep() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        let item = queue.items[0]
        library.group { item.setTag(\.genre, "Novel", library.undo) }
        item.phase = .converting(fraction: 0, timeLeft: nil)
        library.undo.undo()
        #expect(item.plan?.tags.genre == "Novel")
        try await until { library.undo.canUndo }
        item.phase = .editing
        library.undo.undo()
        #expect(item.plan?.tags.genre == nil && !library.undo.canUndo)
    }

    @Test func aFileWithChaptersSaysThatItNeedsABook() async throws {
        let library = try Library()
        let queue = BookQueue(defaults: library.defaults)
        let list = library.root.appending(path: "alone.m3u")
        try Data("x.mp3".utf8).write(to: list)
        await queue.add([list])
        #expect(queue.notice == .noBook("alone.m3u"))
    }

    @Test func removingFinishedBooksIsOneStep() async throws {
        let library = try Library()
        for name in ["Dune", "Emma"] { try library.book(name) }
        let queue = try await library.queue()
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { queue.items(in: .done).count == 2 }
        library.group { queue.removeDone(library.undo) }
        #expect(queue.items.isEmpty)
        library.undo.undo()
        #expect(queue.items.map(\.title) == ["Dune", "Emma"])
        #expect(queue.items(in: .done).count == 2)
    }

    @Test func readingAgainKeepsTheEdits() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        let item = queue.items[0]
        item.renameChapter(item.plan!.chapters[0].id, "Mine", nil)
        item.edit(nil, .details) { $0.tags.artist = "Herbert" }
        try library.book("Dune", tracks: 3)
        queue.analyseAgain(item)
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(item.plan!.chapters.map(\.title) == ["Mine", "2", "3"])
        #expect(item.plan?.tags.artist == "Herbert")
        #expect(item.rereadLosingEdits == nil)
        #expect(item.hasUnconvertedEdits)
    }

    @Test func readingAgainAsksBeforeLosingEdits() async throws {
        let library = try Library()
        try library.book("Dune", tracks: 1)
        let queue = try await library.queue()
        let item = queue.items[0]
        let file = item.plan!.files[0]
        item.edit(nil, .details) {
            $0.apply([
                PlannedChapter(file: file.id, range: 0..<0.5, title: "x"),
                PlannedChapter(file: file.id, range: 0.5..<file.audio!.duration, title: "y"),
            ])
        }
        // Another recording under the same name.
        let longer = library.books.appending(path: "Dune/1.m4a")
        let audio = try AVAudioFile(
            forWriting: longer,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100.0,
                AVNumberOfChannelsKey: 1,
            ])
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 88_200)!
        buffer.frameLength = 88_200
        try audio.write(from: buffer)
        audio.close()

        queue.analyseAgain(item)
        try await until { item.rereadLosingEdits != nil }
        #expect(item.plan!.chapters.map(\.title) == ["x", "y"])
        queue.answerReread(item, losingEdits: false, nil)
        #expect(item.plan!.chapters.map(\.title) == ["x", "y"])
        queue.analyseAgain(item)
        try await until { item.rereadLosingEdits != nil }
        library.group { queue.answerReread(item, losingEdits: true, library.undo) }
        #expect(item.plan!.chapters.map(\.title) == ["1"])
        library.undo.undo()
        #expect(item.plan!.chapters.map(\.title) == ["x", "y"])
    }

    @Test func knowsWhatWouldBeLost() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        let item = queue.items[0]
        #expect(queue.withUnconvertedEdits.isEmpty)
        library.group { item.renameChapter(item.plan!.chapters[0].id, "Mine", library.undo) }
        #expect(queue.withUnconvertedEdits.count == 1)
        library.undo.undo()
        #expect(queue.withUnconvertedEdits.isEmpty)
        library.undo.redo()
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { queue.items(in: .done).count == 1 }
        #expect(queue.withUnconvertedEdits.isEmpty)
    }

    @Test func stopsAlsoAfterMovingToTheNextChapter() async throws {
        let library = try Library()
        try library.book("Dune")
        let item = try await library.queue().items[0]
        let ids = item.plan!.chapters.map(\.id)
        let listener = Listener(isMuted: true)
        listener.playOrStop(ids[0], in: item)
        #expect(listener.chapter == ids[0])
        try await until { listener.chapter == ids[1] }
        // The first one is still selected.
        listener.playOrStop(ids[0], in: item)
        #expect(!listener.isPlaying)
        listener.playOrStop(ids[0], in: item)
        listener.playOrStop(nil, in: nil)
        #expect(!listener.isPlaying)
        listener.playOrStop(nil, in: item)
        #expect(!listener.isPlaying)
    }
}
