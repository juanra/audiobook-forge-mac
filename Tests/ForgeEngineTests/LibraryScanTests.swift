import Foundation
import Synchronization
import Testing

@testable import ForgeEngine

@Suite struct LibraryScanTests {
    private func write(_ fixture: Fixture, _ files: [String: Int]) throws {
        for (path, size) in files {
            try fixture.touch(path)
            try Data(repeating: 1, count: size).write(to: fixture.book.appending(path: path))
        }
    }

    private func paths(_ fixture: Fixture) throws -> [String] {
        try LibraryScan(fixture.book).books.map(\.path)
    }

    @Test func findsTheBooksWithoutAFinishedFile() throws {
        let fixture = try Fixture()
        try fixture.touch(
            // Not converted, at several depths.
            "Dune/01.mp3", "Dune/02.mp3", "Asimov/Foundation/CD1/1.mp3",
            "Asimov/Foundation/CD2/1.mp3", "Asimov/Robots/Caves/a.flac", "Emma/MP3/1.mp3",
            // Converted, with and without their originals.
            "Ubik/01.mp3", "Ubik/Ubik.m4b", "Solaris/Solaris.m4b", "Persuasion/M4B/book.m4b",
            "It/It.m4b", "It/CD1/1.mp3", "It/CD2/1.mp3",
            // Parts that are not joined yet.
            "Dracula/Dracula Part 1.m4b", "Dracula/Dracula Part 2.m4b",
            // Nothing to hear.
            "Scans/page.jpg", "Empty/notes.txt", ".hidden/1.mp3")
        #expect(
            try paths(fixture).sorted() == [
                "Asimov/Foundation", "Asimov/Robots/Caves", "Dracula", "Dune", "Emma",
            ])
    }

    /// As "Next to the original" leaves them.
    @Test func seesTheResultBesideTheFolder() throws {
        let fixture = try Fixture()
        try fixture.touch(
            "Dune/01.mp3", "Dune.m4b", "Emma/01.mp3", "EMMA.m4b", "Ubik/01.mp3",
            "Asimov/Caf\u{E9}/1.mp3", "Asimov/Cafe\u{301}.m4b", "Asimov/Robots/1.mp3")
        // Two loose results do not hide the folders beside them.
        #expect(try paths(fixture).sorted() == ["Asimov/Robots", "Ubik"])
    }

    @Test func offersWhatNeedsADecision() throws {
        let fixture = try Fixture()
        try fixture.touch("Lost/CD1/1.mp3", "Lost/CD3/1.mp3", "Half/CD1/1.mp3", "Half/CD2/a.txt")
        let books = try LibraryScan(fixture.book).books
        #expect(books.map(\.path).sorted() == ["Half", "Lost"])
        // They cannot be recognised, so they are never hidden as known.
        #expect(books.allSatisfy { $0.signature == nil })
    }

    @Test func recognisesABookByNamesAndSizes() throws {
        func signature(_ files: [(String, Int?)]) -> BookSignature? {
            BookSignature(files.map { (name: $0.0, size: $0.1) })
        }
        let book = signature([("01.mp3", 100), ("02.mp3", 200)])
        #expect(book != nil)
        #expect(book == signature([("02.MP3", 200), ("01.mp3", 100)]))
        #expect(book != signature([("01.mp3", 100), ("02.mp3", 201)]))
        #expect(book != signature([("01.mp3", 200), ("02.mp3", 100)]))
        #expect(book != signature([("01.mp3", 100)]))
        #expect(signature([("01.mp3", 100), ("02.mp3", nil)]) == nil)
        #expect(signature([("01.mp3", 0)]) == nil)
        #expect(signature([]) == nil)
    }

    @Test func keepsTheSignatureWhenTheFolderMoves() throws {
        let fixture = try Fixture()
        try write(fixture, ["A/Dune/01.mp3": 10, "A/Dune/02.mp3": 20, "Emma/01.mp3": 11])
        let before = try LibraryScan(fixture.book).books
        try FileManager.default.moveItem(
            at: fixture.book.appending(path: "A/Dune"),
            to: fixture.book.appending(path: "Dune (1965)"))
        let after = try LibraryScan(fixture.book).books
        let dune = try #require(before.first { $0.path == "A/Dune" }?.signature)
        #expect(after.first { $0.path == "Dune (1965)" }?.signature == dune)
        #expect(after.first { $0.path == "Emma" }?.signature != dune)
    }

    @Test func goesOnWithoutAFolderItCannotList() throws {
        let fixture = try Fixture()
        try fixture.touch("Dune/01.mp3", "Closed/01.mp3", "Emma/01.mp3")
        let closed = fixture.book.appending(path: "Closed")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: closed.path)
        }
        let scan = try LibraryScan(fixture.book)
        #expect(scan.books.map(\.path) == ["Dune", "Emma"])
        #expect(scan.unreadable.map(\.lastPathComponent) == ["Closed"])
    }

    @Test func changesNothing() throws {
        let fixture = try Fixture()
        try write(fixture, ["Dune/01.mp3": 10, "A/B/01.mp3": 20, "Emma.m4b": 5])
        // Without permission to write, anything it tried would fail.
        let folders = ["", "Dune", "A", "A/B"].map { fixture.book.appending(path: $0).path }
        func set(_ mode: Int) {
            for folder in folders {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: mode], ofItemAtPath: folder)
            }
        }
        let before = try FileManager.default.subpathsOfDirectory(atPath: fixture.book.path)
        set(0o555)
        defer { set(0o755) }
        #expect(try LibraryScan(fixture.book).books.count == 2)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: fixture.book.path) == before)
    }

    @Test func canBeStopped() async throws {
        let fixture = try Fixture()
        for number in 0..<300 { try fixture.touch("Book \(number)/01.mp3") }
        let root = fixture.book
        let visited = Mutex(0)
        let scan = Task {
            try LibraryScan(root) { count in
                visited.withLock { $0 = count }
                if count == 5 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await scan.value }
        #expect(visited.withLock { $0 } == 5)
    }
}
