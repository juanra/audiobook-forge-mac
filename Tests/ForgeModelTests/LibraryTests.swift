import Foundation
import Testing

@testable import ForgeEngine
@testable import ForgeModel

@MainActor @Suite struct LibraryTests {
    private func folder(_ library: Library, _ queue: BookQueue) async throws -> LibraryFolder {
        let folder = LibraryFolder(queue: queue, defaults: library.defaults)
        #expect(folder.choose(library.books))
        try await finish(folder)
        return folder
    }

    private func finish(_ folder: LibraryFolder) async throws {
        try await until { if case .looking = folder.state { false } else { true } }
    }

    private func paths(_ folder: LibraryFolder) -> [String] { folder.offered.map(\.path) }

    private func files(_ library: Library) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: library.books.path).sorted()
    }

    @Test func isOffUntilAFolderIsChosen() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.relaunch()
        let folder = LibraryFolder(queue: queue, defaults: library.defaults)
        folder.look()
        #expect(folder.name == nil && folder.state == .idle && folder.offered.isEmpty)
    }

    @Test func offersAndAddsNothingByItself() async throws {
        let library = try Library()
        try library.book("Dune")
        try library.book("Emma", tracks: 3)
        let before = try files(library)
        let queue = try await library.relaunch()
        queue.preferences.placement = .original
        queue.setDestination(library.output)
        let folder = try await folder(library, queue)
        #expect(paths(folder) == ["Dune", "Emma"])
        #expect(folder.offered.map(\.fileCount) == [2, 3])
        #expect(queue.items.isEmpty)

        folder.add([folder.offered[0]])
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(queue.items.map(\.title) == ["Dune"])
        #expect(paths(folder) == ["Emma"])
        // Not beside the original: nothing is written in the library.
        #expect(queue.items[0].output == library.output.appending(path: "Dune.m4b"))
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(queue.items[0].finished != nil)
        #expect(try files(library) == before)
    }

    @Test func remembersWhatWasConverted() async throws {
        let library = try Library()
        try library.book("Dune")
        try library.book("Emma", tracks: 3)
        let queue = try await library.relaunch()
        queue.setDestination(library.output)
        let first = try await folder(library, queue)
        first.add([first.offered[0]])
        try await until { queue.items(in: .analysing).isEmpty }
        queue.convertReady()
        try await until { !queue.isConverting }
        // Out of the list, in another folder and after quitting.
        queue.removeDone(nil)
        #expect(queue.items.isEmpty && paths(first) == ["Emma"])
        #expect(queue.save())
        try FileManager.default.createDirectory(
            at: library.books.appending(path: "Herbert"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(
            at: library.books.appending(path: "Dune"),
            to: library.books.appending(path: "Herbert/Dune (1965)"))

        let again = LibraryFolder(queue: try await library.relaunch(), defaults: library.defaults)
        #expect(again.name == "books")
        again.look()
        try await finish(again)
        #expect(paths(again) == ["Emma"])
        // Another file makes it another book.
        try Data([1, 2, 3]).write(
            to: library.books.appending(path: "Herbert/Dune (1965)/3.mp3"))
        again.look()
        try await finish(again)
        #expect(paths(again) == ["Emma", "Herbert/Dune (1965)"])
    }

    /// Equal files are common enough in rips cut every so many minutes.
    @Test func neverHidesABookBecauseOfAnother() async throws {
        let library = try Library()
        for name in ["Dune", "Emma", "Ubik"] { try library.book(name) }
        let first = library.books.appending(path: "Dune")
        for name in ["Emma", "Ubik"] {
            for file in try FileManager.default.contentsOfDirectory(atPath: first.path) {
                let copy = library.books.appending(path: "\(name)/\(file)")
                try Data(contentsOf: first.appending(path: file)).write(to: copy)
            }
        }
        let queue = try await library.relaunch()
        queue.setDestination(library.output)
        let folder = try await folder(library, queue)
        folder.add([folder.offered[0]])
        try await until { queue.items(in: .analysing).isEmpty }
        queue.convertReady()
        try await until { !queue.isConverting }
        queue.removeDone(nil)
        #expect(paths(folder) == ["Emma", "Ubik"])
        folder.setDismissed(true, [folder.offered[0]])
        #expect(paths(folder) == ["Ubik"] && folder.dismissed.map(\.path) == ["Emma"])
        folder.setDismissed(true, folder.offered)
        folder.setDismissed(false, [folder.dismissed[0]])
        #expect(paths(folder) == ["Emma"] && folder.dismissed.map(\.path) == ["Ubik"])
    }

    /// The list of a version without this record has books that are already finished.
    @Test func learnsFromTheListOfBefore() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.relaunch()
        await queue.add([library.books])
        try await until { queue.items(in: .analysing).isEmpty }
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(queue.save())
        try FileManager.default.removeItem(at: library.store.history)
        let next = try await library.relaunch()
        next.removeDone(nil)
        #expect(paths(try await folder(library, next)).isEmpty)
    }

    @Test func recognisesFoldersThatWereJoined() async throws {
        let library = try Library()
        try library.book("Dune/First half")
        try library.book("Dune/Second half", tracks: 3)
        let queue = try await library.relaunch()
        let folder = try await folder(library, queue)
        #expect(paths(folder) == ["Dune/First half", "Dune/Second half"])
        await queue.add([library.books.appending(path: "Dune")])
        try await until { queue.items(in: .analysing).isEmpty }
        queue.remove(queue.items)
        let item = BookItem(parts: [library.books.canonical.appending(path: "Dune")])
        item.asOneBook = true
        let plan = try await BookAnalyzer.analyze(folder: item.source, asOneBook: true)
        item.plan = plan
        item.fingerprint = Fingerprint(plan.files.map(\.url))
        queue.history.add(item.signatures)
        #expect(paths(folder).isEmpty)
    }

    @Test func dismissesForGoodAndBringsBack() async throws {
        let library = try Library()
        try library.book("Dune")
        try library.book("Emma", tracks: 3)
        // Without all its discs it has no signature.
        try library.book("Lost/CD1")
        try library.book("Lost/CD3")
        let queue = try await library.relaunch()
        let first = try await folder(library, queue)
        first.setDismissed(true, first.offered.filter { $0.path != "Emma" })
        #expect(paths(first) == ["Emma"])
        try FileManager.default.moveItem(
            at: library.books.appending(path: "Dune"),
            to: library.books.appending(path: "Dune again"))

        let again = LibraryFolder(queue: try await library.relaunch(), defaults: library.defaults)
        again.look()
        try await finish(again)
        #expect(paths(again) == ["Emma"])
        #expect(again.dismissed.map(\.path) == ["Dune again", "Lost"])
        again.setDismissed(false, again.dismissed)
        #expect(paths(again) == ["Dune again", "Emma", "Lost"])
    }

    @Test func aMissingDiskIsNotAnEmptyLibrary() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.relaunch()
        let folder = try await folder(library, queue)
        folder.setDismissed(true, folder.offered)
        folder.setDismissed(false, folder.dismissed)
        let away = library.root.appending(path: "away")
        // Another disk would not be followed as a folder that moves is.
        library.defaults.set(Data([0]), forKey: "library")
        try FileManager.default.moveItem(at: library.books, to: away)
        folder.look()
        try await finish(folder)
        #expect(folder.state == .notConnected && queue.notice == nil)
        #expect(paths(folder) == ["Dune"])
        try FileManager.default.moveItem(at: away, to: library.books)
        folder.lookIfMissing()
        try await finish(folder)
        #expect(folder.state == .idle && paths(folder) == ["Dune"])
    }

    @Test func stopsAndTurnsOff() async throws {
        let library = try Library()
        for number in 0..<50 {
            try FileManager.default.createDirectory(
                at: library.books.appending(path: "\(number) x"), withIntermediateDirectories: true)
            try Data([1]).write(to: library.books.appending(path: "\(number) x/1.mp3"))
        }
        let queue = try await library.relaunch()
        let folder = try await folder(library, queue)
        #expect(folder.offered.count == 50)
        folder.look()
        folder.stop()
        #expect(folder.state == .idle && folder.offered.count == 50)
        folder.look()
        folder.turnOff()
        try await Task.sleep(for: .milliseconds(200))
        #expect(folder.name == nil && folder.offered.isEmpty && folder.state == .idle)
        #expect(library.defaults.data(forKey: "library") == nil)
    }

    @Test func aDamagedRecordIsSetAside() throws {
        let library = try Library()
        let file = library.root.appending(path: "Converted.json")
        try Data("{".utf8).write(to: file)
        let books = ConvertedBooks(file: file)
        let signature = try #require(BookSignature([(name: "1.mp3", size: 3)]))
        books.add(["x": signature])
        let book = LibraryBook(url: file, path: "x", fileCount: 1, signature: signature)
        #expect(ConvertedBooks(file: file).isConverted(book, isUnique: true))
        #expect(
            FileManager.default.fileExists(
                atPath: library.root.appending(path: "Converted.damaged.json").path))
    }
}
