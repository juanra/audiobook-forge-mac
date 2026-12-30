import Foundation
import Synchronization
import Testing

@testable import ForgeEngine
@testable import ForgeModel

@MainActor @Suite struct GroupTests {
    @Test func actsOnTheSelectionInOneStep() async throws {
        let library = try Library()
        for name in ["A", "B", "C"] { try library.book(name) }
        let queue = try await library.queue()
        queue.selection = [queue.items[2].id, queue.items[0].id]
        #expect(queue.selected == nil)
        #expect(queue.selectedItems.map(\.title) == ["A", "C"])
        library.group { queue.remove(queue.selectedItems, library.undo) }
        #expect(queue.items.map(\.title) == ["B"])
        #expect(queue.selected?.title == "B")
        library.undo.undo()
        #expect(queue.items.map(\.title) == ["A", "B", "C"])
        library.undo.redo()
        #expect(queue.items.map(\.title) == ["B"])
    }

    @Test func joinsInTheChosenOrderAndSeparates() async throws {
        let library = try Library()
        let urls = [try await library.finished("Alfa"), try await library.finished("Zeta")]
        let queue = try await library.queue()
        #expect(queue.items.count == 2)
        let (alfa, zeta) = (queue.items[0], queue.items[1])
        zeta.renameChapter(zeta.plan!.chapters[1].id, "Mine", nil)
        #expect(!queue.canJoin([alfa]))
        library.group { queue.join([zeta, alfa], library.undo) }
        let joined = try #require(queue.selected)
        #expect(queue.items.count == 1)
        #expect(joined.title == "Zeta")
        #expect(joined.plan!.chapters.map(\.title) == ["1", "Mine", "1", "2"])
        #expect(!joined.canSaveInPlace)

        // Reading again goes over every part, and what was edited stays.
        queue.analyseAgain(joined)
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(joined.plan!.chapters.map(\.title) == ["1", "Mine", "1", "2"])
        // Neither part can come in again on its own.
        await queue.add(urls)
        #expect(queue.items.count == 1)

        library.undo.undo()
        #expect(queue.items.map(\.title) == ["Alfa", "Zeta"])
        library.undo.redo()
        #expect(queue.items.map(\.title) == ["Zeta"])
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        let result = try await BookAnalyzer.analyze(
            folder: library.output.appending(path: "Zeta.m4b"))
        #expect(result.chapters.map(\.title) == ["1", "Mine", "1", "2"])
    }

    @Test func replacesOrSkipsExistingOnesAsAGroup() async throws {
        let library = try Library()
        for name in ["A", "B", "C"] {
            try library.book(name)
            if name != "C" {
                try Data("old".utf8).write(to: library.output.appending(path: "\(name).m4b"))
            }
        }
        let queue = try await library.queue()
        queue.setDestination(library.output)
        #expect(queue.existing(in: queue.items).map(\.title) == ["A", "B"])
        // Without permission they are skipped.
        queue.convert(queue.items)
        try await until { !queue.isConverting }
        #expect(queue.items(in: .done).map(\.title) == ["C"])
        let old = library.output.appending(path: "A.m4b")
        #expect(try Data(contentsOf: old) == Data("old".utf8))

        library.group { queue.replaceExisting(queue.items, library.undo) }
        #expect(queue.existing(in: queue.items).isEmpty)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(queue.items(in: .done).count == 3)
        #expect(try Data(contentsOf: old).count > 1000)
    }

    @Test(arguments: [1, 3]) func convertsAsManyAtOnceAsChosen(atOnce: Int) async throws {
        let library = try Library()
        for name in ["A", "B", "C", "D"] { try library.book(name) }
        let running = Mutex((now: 0, most: 0))
        let queue = try await library.queue { job, _ in
            running.withLock {
                $0.now += 1
                $0.most = max($0.most, $0.now)
            }
            defer { running.withLock { $0.now -= 1 } }
            try await Task.sleep(for: .milliseconds(100))
            return try await BookConverter().convert(job.plan, to: job.output)
        }
        queue.preferences.booksAtOnce = atOnce
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(running.withLock(\.most) == atOnce)
        #expect(queue.items(in: .done).count == 4)
    }

    @Test func updatesAFinishedBookUnlessACopyIsWanted() async throws {
        let library = try Library()
        let url = try await library.finished("Dune")
        try library.book("Emma")
        let queue = try await library.queue()
        queue.preferences.placement = .original
        queue.checkOutputs()
        let (dune, emma) = (queue.items[0], queue.items[1])
        #expect(dune.work == .update && emma.work == .convert)
        #expect(dune.output?.path == url.canonical.path)
        #expect(dune.problems.isEmpty)
        // One that was in the list before the setting follows it too.
        #expect(!dune.saved(position: 0).savesInPlace)

        dune.setSavesInPlace(false, nil)
        #expect(dune.work == .copy)
        let restored = BookItem(dune.saved(position: 0))
        restored.preferences = queue.preferences
        #expect(restored.work == .copy)

        dune.setSavesInPlace(true, nil)
        queue.preferences.updatesOriginals = false
        #expect(dune.work == .update)
        #expect(!Preferences(library.defaults).updatesOriginals)
        queue.preferences.updatesOriginals = true
        dune.setQuality(.mono64, nil)
        #expect(dune.work == (dune.keepsAudio ? .update : .convert))
        dune.setQuality(.original, nil)

        dune.setTag(\.artist, "Herbert", nil)
        queue.convert([dune])
        try await until { !queue.isConverting }
        #expect(dune.wasUpdated)
        #expect(try await BookAnalyzer.analyze(folder: url).tags.artist == "Herbert")
    }

    @Test func doesNotUpdateOverTheChangesOfAnotherApp() async throws {
        let library = try Library()
        let url = try await library.finished("Dune")
        let converted = Mutex(false)
        let queue = try await library.queue { job, _ in
            converted.withLock { $0 = true }
            return try await BookConverter().convert(job.plan, to: job.output)
        }
        let item = queue.items[0]
        item.setTag(\.artist, "Herbert", nil)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: url.path)
        queue.convertReady()
        try await until { !queue.isConverting && queue.items(in: .analysing).isEmpty }
        #expect(!converted.withLock { $0 })
        // It was read again, with the change kept, and is ready for another try.
        #expect(item.group == .ready && item.plan?.tags.artist == "Herbert")
    }

    @Test func savesOverTheOriginalOnlyWhenAsked() async throws {
        let library = try Library()
        library.defaults.set(false, forKey: "updatesOriginals")
        let url = try await library.finished("Dune")
        let queue = try await library.queue()
        queue.preferences.placement = .original
        let item = queue.items[0]
        #expect(item.canSaveInPlace && !item.savesInPlace)
        library.group { item.setTag(\.artist, "Herbert", library.undo) }
        library.group { item.setSavesInPlace(true, library.undo) }
        queue.checkOutputs()
        #expect(item.output?.path == url.canonical.path)
        #expect(item.problems.isEmpty)

        // Undoing and redoing never gives the permission back.
        library.undo.undo()
        library.undo.redo()
        queue.checkOutputs()
        #expect(item.savesInPlace)
        #expect(item.problems == [.replacesOriginal("Dune.m4b")])
        item.setSavesInPlace(true, nil)

        // No destination is needed.
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(item.group == .done)
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.books.path).count == 1)

        // Going on starts from the new file, with nothing to undo about the old one.
        queue.reopen(item, library.undo)
        try await until { queue.items(in: .analysing).isEmpty }
        queue.checkOutputs()
        #expect(item.plan?.tags.artist == "Herbert")
        #expect(!item.hasUnconvertedEdits)
        #expect(!library.undo.canUndo)
        #expect(item.problems == [.replacesOriginal("Dune.m4b")])
    }

    @Test func aNewFolderIsForTheBooksThatHaveNotStarted() async throws {
        let library = try Library()
        for name in ["A", "B"] { try library.book(name) }
        let started = Mutex(false)
        let queue = try await library.queue { job, _ in
            started.withLock { $0 = true }
            try await Task.sleep(for: .milliseconds(200))
            return try await BookConverter().convert(job.plan, to: job.output)
        }
        queue.preferences.booksAtOnce = 1
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { started.withLock(\.self) }
        queue.setDestination(library.books)
        try await until { !queue.isConverting }
        let files = FileManager.default
        #expect(files.fileExists(atPath: library.output.appending(path: "A.m4b").path))
        #expect(files.fileExists(atPath: library.books.appending(path: "B.m4b").path))
    }

    @Test func searchesOneAfterAnotherAndWaitsForEachAnswer() async throws {
        let library = try Library()
        for name in ["A", "B", "C"] { try library.book(name) }
        let queue = try await library.queue()
        let session = SearchSession(
            queue.items.map { MetadataSearch(item: $0) { _ in FakeSource() } })
        session.start()
        try await until { session.searches.allSatisfy { $0.state == .results } }
        // Nothing changes by itself.
        #expect(queue.items.allSatisfy { $0.plan?.tags.artist == nil })
        try await until { session.current.chapterState == .ready }
        library.group { session.apply(library.undo) }
        #expect(session.current === session.searches[1])
        #expect(queue.items.map { $0.plan?.tags.artist } == ["Frank Herbert", nil, nil])
        session.skip()
        #expect(session.current === session.searches[2])
        session.current = session.searches[1]
        try await until { session.searches.allSatisfy { $0.coverState == .ready } }
        library.group { session.apply(library.undo) }
        #expect(session.current === session.searches[2])
        #expect(session.pending.count == 1)
        library.group { session.apply(library.undo) }
        #expect(session.pending.isEmpty)
        #expect(queue.items.allSatisfy { $0.plan?.tags.artist == "Frank Herbert" })
    }

    @Test func looksForTheIdentifierFirst() async throws {
        let library = try Library()
        try library.book("Dune [B00G3L6JMS]")
        let item = try await library.queue().items[0]
        #expect(item.title == "Dune")
        let search = MetadataSearch(item: item) { _ in FakeSource() }
        #expect(search.asin == "B00G3L6JMS")
        search.search()
        await search.finish()
        #expect(search.candidates.map(\.id).first == "B00G3L6JMS")
        #expect(search.candidates.count == 3)
        #expect(!search.isASINMissing)

        // Another title is another book.
        search.title = "Emma"
        search.search()
        await search.finish()
        #expect(search.candidates.map(\.id) == ["A", "B"])

        search.title = "https://www.audible.es/pd/Dune/B082BHJMFF"
        search.search()
        await search.finish()
        #expect(search.region == .es)
        #expect(search.candidates.map(\.id) == ["B082BHJMFF"])
    }

    @Test func saysThatTheIdentifierIsUnknownAndStillSearches() async throws {
        let library = try Library()
        try library.book("Dune [B00G3L6JMS]")
        let item = try await library.queue().items[0]
        let search = MetadataSearch(item: item) { _ in FakeSource(unknown: "B00G3L6JMS") }
        search.search()
        await search.finish()
        #expect(search.isASINMissing)
        #expect(search.candidates.map(\.id) == ["A", "B"])
    }

    @Test func importsChaptersFromAText() async throws {
        let library = try Library()
        try library.book("Dune")
        let item = try await library.queue().items[0]
        let file = library.root.appending(path: "list.txt")
        try Data("0:00:00 Uno\n0:00:01 Dos\n0:00:01.5 Tres".utf8).write(to: file)
        let chapters = try ChapterImport(item: item, contentsOf: file)
        // Three for two: only the times say where they go.
        #expect(chapters.takesTimes && chapters.fit.names == nil)
        library.group { chapters.apply(library.undo) }
        #expect(item.plan!.chapters.map(\.title) == ["Uno", "Dos", "Tres"])
        #expect(item.plan!.source == .times(file.standardizedFileURL))
        #expect(item.chapterText() == "0:00:00 Uno\n0:00:01 Dos\n0:00:01 Tres")
        library.undo.undo()
        #expect(item.plan!.chapters.map(\.title) == ["1", "2"])

        chapters.takesTimes = false
        #expect(chapters.chapters == nil)
        chapters.used = [0, 2]
        #expect(chapters.rows.map(\.current) == ["1", nil, "2"])
        chapters.apply(nil)
        #expect(item.plan!.chapters.map(\.title) == ["Uno", "Tres"])
        try Data().write(to: file)
        #expect(throws: ListError.self) { try ChapterImport(item: item, contentsOf: file) }
    }

    @Test func namesWhatIsUndoneAndShowsTheBook() async throws {
        let library = try Library()
        for name in ["A", "B"] { try library.book(name) }
        BookItem.actionName = { "\($0)" }
        defer { BookItem.actionName = nil }
        let queue = try await library.queue()
        let first = queue.items[0]
        library.group { first.renameChapter(first.plan!.chapters[0].id, "Mine", library.undo) }
        #expect(library.undo.undoActionName == "renameChapter")
        queue.selection = [queue.items[1].id]
        library.undo.undo()
        #expect(queue.selected === first)
        #expect(library.undo.redoActionName == "renameChapter")
        library.group { queue.remove([first], library.undo) }
        #expect(library.undo.undoActionName == "remove")
    }

    @Test func organizesWithUndoAndLeavesTheListAlone() async throws {
        let library = try Library()
        try library.book("Mine")
        let queue = try await library.queue()
        for name in ["A", "B"] { try library.book(name) }
        func names() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: library.books.path).sorted()
        }
        do {
            // Nobody keeps it once its window closes.
            let organizing = Organizing(root: library.books)
            await organizing.look(queue)
            #expect(organizing.plan?.moves.count == 2)
            #expect(organizing.plan?.kept.map(\.reason) == [.inUse])
            library.group { #expect(organizing.move(library.undo)) }
        }
        #expect(try names() == ["Mine", "To_Convert"])
        library.undo.undo()
        #expect(try names() == ["A", "B", "Mine"])
        library.undo.redo()
        #expect(try names() == ["Mine", "To_Convert"])
        library.undo.undo()
        #expect(try names() == ["A", "B", "Mine"])
    }

    @Test func reportsWhatHappened() async throws {
        let library = try Library()
        for name in ["Dune", "Emma"] { try library.book(name) }
        let queue = try await library.queue { job, _ in
            if job.plan.tags.title == "Emma" { throw CocoaError(.fileWriteOutOfSpace) }
            return try await BookConverter().convert(job.plan, to: job.output)
        }
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        let text = Report.text(for: queue.items, version: "1.0")
        #expect(text.hasPrefix("Audiobook Forge 1.0, macOS "))
        #expect(text.contains("Dune\n  From: "))
        #expect(text.contains("Result: finished"))
        #expect(text.contains("2 chapters, original audio"))
        #expect(text.contains("Result: failed\n    diskFull"))
    }

    @Test func remembersTheSettings() throws {
        let library = try Library()
        let first = Preferences(library.defaults)
        #expect(first.quality == .original && first.booksAtOnce == 2 && first.usesEmbeddedCovers)
        first.quality = .mono64
        first.region = .es
        first.coverNames = " front.jpg , cover,, "
        first.usesEmbeddedCovers = false
        library.defaults.set(99, forKey: "booksAtOnce")
        let second = Preferences(library.defaults)
        #expect(second.quality == .mono64 && second.region == .es && second.booksAtOnce == 4)
        #expect(
            second.reading
                == ReadingOptions(coverNames: ["front.jpg", "cover"], usesEmbeddedCover: false))
    }
}

@MainActor @Suite struct RestoreTests {
    /// Three books, the second one edited, saved as when quitting.
    private func saved(_ library: Library) async throws {
        for name in ["A", "B", "C"] { try library.book(name) }
        let queue = try await library.relaunch()
        await queue.add([library.books])
        try await until { queue.items(in: .analysing).isEmpty }
        let item = queue.items[1]
        item.renameChapter(item.plan!.chapters[0].id, "Mine", nil)
        item.setTag(\.artist, "Me", nil)
        item.setQuality(.stereo96, nil)
        _ = item.setCover(Data([0xFF, 0xD8, 0xFF, 7]), nil)
        queue.selection = [item.id]
        #expect(queue.save())
    }

    private func files(_ library: Library) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: library.store.folder, includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "json" }
    }

    @Test func bringsBackTheListWithItsEdits() async throws {
        let library = try Library()
        try await saved(library)
        let queue = try await library.relaunch()
        #expect(queue.items.map(\.title) == ["A", "B", "C"])
        let item = try #require(queue.selected)
        #expect(item.plan!.chapters.map(\.title) == ["Mine", "2"])
        #expect(item.plan?.tags.artist == "Me" && item.quality == .stereo96)
        #expect(item.plan?.cover?.data.count == 4)
        #expect(item.hasUnconvertedEdits)
        #expect(item.plan!.hasChapterEdits)
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(queue.save())

        // Finished books come back finished, and removed ones do not come back.
        let next = try await library.relaunch()
        #expect(next.items(in: .done).count == 3)
        #expect(next.withUnconvertedEdits.isEmpty)
        next.remove([next.items[0]])
        #expect(next.save())
        #expect(try files(library).count == 2)
        #expect(try await library.relaunch().items.map(\.title) == ["B", "C"])
    }

    @Test func savesByItselfAfterAChange() async throws {
        let library = try Library()
        try await saved(library)
        let queue = try await library.relaunch()
        #expect(queue.save())
        let item = queue.items[0]
        item.renameChapter(item.plan!.chapters[0].id, "Later", nil)
        try await until {
            library.store.load().books.first?.plan?.chapters.first?.title == "Later"
        }
    }

    @Test func followsAFolderThatMoved() async throws {
        let library = try Library()
        try await saved(library)
        let place = library.root.appending(path: "elsewhere/New name")
        try FileManager.default.createDirectory(
            at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: library.books.appending(path: "B"), to: place)
        let queue = try await library.relaunch()
        #expect(queue.items.count == 3)
        let item = queue.items[1]
        #expect(!item.isMissing)
        #expect(item.source.lastPathComponent == "New name")
        #expect(item.plan!.chapters.map(\.title) == ["Mine", "2"])
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(queue.items(in: .done).count == 3)
    }

    @Test func waitsForFilesThatAreNotThere() async throws {
        let library = try Library()
        try await saved(library)
        let folder = library.books.appending(path: "B")
        // A copy, so that the bookmark cannot follow it.
        let copy = library.root.appending(path: "copy")
        try FileManager.default.copyItem(at: folder, to: copy)
        try FileManager.default.removeItem(at: folder)
        let queue = try await library.relaunch()
        let item = queue.items[1]
        #expect(item.isMissing && item.problems == [.missing("B")])
        #expect(queue.items(in: .ready).count == 2)
        #expect(item.plan!.chapters.map(\.title) == ["Mine", "2"])
        // It is kept as it was even when the list is saved meanwhile.
        #expect(queue.save())

        let again = try await library.relaunch()
        try FileManager.default.copyItem(at: copy, to: folder)
        again.lookAgain()
        try await until { again.items(in: .analysing).isEmpty }
        #expect(again.items(in: .ready).count == 3)
        #expect(again.items[1].plan!.chapters.map(\.title) == ["Mine", "2"])

        // Or the user says where it is.
        #expect(item.isMissing)
        queue.locate(item, at: copy)
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(!item.isMissing && item.source.lastPathComponent == "copy")
        #expect(item.plan!.chapters.map(\.title) == ["Mine", "2"])
    }

    @Test func setsADamagedBookAside() async throws {
        let library = try Library()
        try await saved(library)
        let store = library.store
        let victim = try #require(store.load().books.first)
        let file = store.folder.appending(path: "\(victim.id.uuidString).json")
        try Data(contentsOf: file).prefix(200).write(to: file)
        let queue = try await library.relaunch()
        #expect(queue.items.map(\.title) == ["B", "C"])
        #expect(queue.notice == .damaged(1))
        #expect(
            FileManager.default.fileExists(
                atPath: store.folder.appending(path: "Damaged/\(file.lastPathComponent)").path))
        #expect(queue.items[0].plan?.cover != nil)
        // The next time there is nothing to say.
        #expect(try await library.relaunch().notice == nil)
    }

    @Test func survivesAnyDamage() async throws {
        let library = try Library()
        try await saved(library)
        let store = library.store
        let all = try files(library)
        for text in [
            "", "null", "[]", "{}", #"{"version":1}"#, #"{"version":99,"parts":[]}"#,
        ] {
            try Data(text.utf8).write(to: store.folder.appending(path: "\(UUID()).json"))
        }
        try Data("x".utf8).write(to: store.folder.appending(path: "stray.txt"))
        let (books, damaged) = store.load()
        #expect(books.count == 3 && damaged == 6)

        // A cover that is gone does not take the book with it.
        try FileManager.default.removeItem(at: store.folder.appending(path: "Covers"))
        #expect(store.load().books.count == 3)
        // Everything damaged at once still opens.
        for file in all { try Data("garbage".utf8).write(to: file) }
        let queue = try await library.relaunch()
        #expect(queue.items.isEmpty && queue.notice == .damaged(3))
        try FileManager.default.removeItem(at: store.folder)
        try Data("not a folder".utf8).write(to: store.folder)
        let broken = try await library.relaunch()
        #expect(broken.items.isEmpty)
        try library.book("D")
        await broken.add([library.books.appending(path: "D")])
        try await until { broken.items(in: .analysing).isEmpty }
        #expect(!broken.save() && broken.cannotSave)
    }

    @Test func readsAgainWhatChangedMeanwhile() async throws {
        let library = try Library()
        try await saved(library)
        let folder = library.books.appending(path: "B")
        try FileManager.default.copyItem(
            at: folder.appending(path: "1.m4a"), to: folder.appending(path: "2b.m4a"))
        try FileManager.default.removeItem(at: folder.appending(path: "2.m4a"))
        let queue = try await library.relaunch()
        #expect(queue.items[1].plan!.chapters.map(\.title) == ["Mine", "2b"])
    }
}
