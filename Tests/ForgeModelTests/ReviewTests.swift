import Foundation
import Testing

@testable import ForgeEngine
@testable import ForgeModel

/// What must not be lost, nor happen to a book that the user is not looking at.
@MainActor @Suite struct ReviewTests {
    private func added(_ names: [String], to queue: BookQueue, _ library: Library) async throws {
        for name in names { try library.book(name) }
        library.undo.beginUndoGrouping()
        await queue.add(names.map { library.books.appending(path: $0) }, library.undo)
        library.undo.endUndoGrouping()
        try await until { queue.items(in: .analysing).isEmpty }
    }

    @Test func addingIsUndoneAtOnce() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        try await added(["Emma", "Ulysses"], to: queue, library)
        #expect(queue.items.map(\.title) == ["Dune", "Emma", "Ulysses"])
        // What was just added is what the user looks for.
        #expect(queue.selected?.title == "Emma")
        library.undo.undo()
        #expect(queue.items.map(\.title) == ["Dune"])
        library.undo.redo()
        #expect(queue.items.map(\.title) == ["Dune", "Emma", "Ulysses"])
        // Everything that came back is shown, and not only the last one.
        #expect(Set(queue.selectedItems.map(\.title)) == ["Emma", "Ulysses"])
    }

    @Test func joiningWhatIsNotOneBookCanBeUndone() async throws {
        let library = try Library()
        try library.book("Dune/CD 1")
        try library.book("Dune/CD 3")
        let queue = try await library.queue()
        let item = queue.items[0]
        library.group { queue.joinAsOneBook(item, library.undo) }
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(item.group == .ready)
        library.undo.undo()
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(item.group == .review && item.plan == nil && !item.asOneBook)
        library.undo.redo()
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(item.group == .ready)
    }

    @Test func removingGoesToTheNextOneAsItIsSeen() async throws {
        let library = try Library()
        for name in ["Dune", "Emma", "Ulysses", "Walden"] { try library.book(name) }
        let queue = try await library.queue()
        // In the order they were added, Emma is next to Dune. In the list, Walden is.
        queue.items[1].phase = .failed(Failure(CocoaError(.fileNoSuchFile)))
        queue.items[2].phase = .failed(Failure(CocoaError(.fileNoSuchFile)))
        let (dune, walden) = (queue.items[0], queue.items[3])
        queue.selection = [dune.id]
        queue.remove([dune])
        #expect(queue.selected === walden)
        // Nor one that the search hides.
        queue.filter = "ulysses"
        let emma = queue.items[0]
        queue.selection = [emma.id]
        queue.remove([emma])
        #expect(queue.selected == nil || queue.selected?.title == "Ulysses")
    }

    @Test func removingFinishedBooksLeavesTheHiddenOnes() async throws {
        let library = try Library()
        for name in ["Dune", "Emma"] { try library.book(name) }
        let queue = try await library.queue()
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        queue.filter = "emma"
        queue.removeDone()
        #expect(queue.items.map(\.title) == ["Dune"])
    }

    @Test func aResultThatComesBackIsNotAnotherBook() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        await queue.add([try #require(queue.items[0].finished?.output)])
        #expect(queue.items.count == 1 && queue.selected === queue.items[0])
    }

    @Test func aBookUnderReviewWaitsForItsEnd() async throws {
        let library = try Library()
        for name in ["Dune", "Emma"] { try library.book(name) }
        let queue = try await library.queue()
        queue.setDestination(library.output)
        let dune = queue.items[0]
        var isOpen = true
        queue.isUnderReview = { $0 === dune && isOpen }
        queue.convertReady()
        try await until { queue.items[1].finished != nil }
        #expect(dune.phase == .waiting && queue.isConverting)
        #expect(queue.isWaitingForReview)
        dune.setTag(\.artist, "Herbert", nil)
        isOpen = false
        try await until { !queue.isConverting }
        #expect(dune.finished != nil && dune.plan?.tags.artist == "Herbert")
    }

    @Test func stoppingDoesNotWaitForAReview() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        queue.setDestination(library.output)
        queue.isUnderReview = { _ in true }
        queue.convertReady()
        await queue.stop()
        #expect(!queue.isConverting && queue.items[0].phase == .editing)
    }

    @Test func retryingInABatchDoesNotCountTwice() async throws {
        let library = try Library()
        for name in ["Dune", "Emma"] { try library.book(name) }
        let queue = try await library.queue { job, _ in
            if job.output.lastPathComponent == "Dune.m4b" { throw CocoaError(.fileNoSuchFile) }
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.failed.isEmpty }
        queue.retryFailed()
        #expect(queue.batch.count == 2)
        await queue.stop()
    }

    @Test func tellsEverythingThatWasWrong() async throws {
        let library = try Library()
        let queue = try await library.queue()
        try library.book("Dune")
        for name in ["One", "Two"] {
            try FileManager.default.createDirectory(
                at: library.books.appending(path: name), withIntermediateDirectories: true)
        }
        await queue.add(["Dune/1.m4a", "One", "Two"].map { library.books.appending(path: $0) })
        #expect(queue.notice == .several([.looseTracks, .nothingFound(["One", "Two"])]))
    }

    @Test func onlyReadableChaptersCanBePlayed() async throws {
        let library = try Library()
        try library.book("Dune", unreadable: true)
        let item = try await library.queue().items[0]
        let lines = item.lines
        #expect(lines.contains { !$0.isReadable } && lines.contains(where: \.isReadable))
        for line in lines { #expect(item.canPlay([line.id]) == line.isReadable) }
        #expect(!item.canPlay([]))
    }

    @Test func aCoverIsNeverDownloadedHere() async throws {
        let library = try Library()
        try library.book("Dune")
        let item = try await library.queue().items[0]
        #expect(!item.setCover(from: URL(string: "https://example.com/cover.jpg")!, nil))
    }

    @Test func aStoppedSearchOfTheLibraryIsNotComplete() async throws {
        let library = try Library()
        let queue = try await library.relaunch()
        let folder = LibraryFolder(queue: queue, defaults: library.defaults)
        #expect(folder.choose(library.books))
        folder.stop()
        #expect(folder.state == .idle && !folder.isComplete)
        folder.look()
        try await until { folder.isComplete }
        #expect(folder.isEmpty)
    }
}
