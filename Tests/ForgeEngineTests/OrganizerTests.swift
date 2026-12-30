import Foundation
import Testing

@testable import ForgeEngine

/// Only names count, so each file just holds its own path.
@Suite struct OrganizerTests {
    private let fixture: Fixture
    private var root: URL { fixture.root.appending(path: "Library", directoryHint: .isDirectory) }

    init() throws {
        fixture = try Fixture()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func add(_ paths: String...) throws {
        for path in paths {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
        }
    }

    /// Every file, with what it holds.
    private func files() throws -> [String: String] {
        let paths = try FileManager.default.subpathsOfDirectory(atPath: root.path)
        return try paths.reduce(into: [:]) { result, path in
            let url = root.appending(path: path)
            result[path] = url.isFolder ? "" : try String(contentsOf: url, encoding: .utf8)
        }
    }

    private func moves(_ plan: LibraryOrganizer) -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: plan.moves.map {
                ($0.source.lastPathComponent, $0.group.rawValue)
            })
    }

    private func kept(_ plan: LibraryOrganizer) -> [String: LibraryOrganizer.Reason] {
        Dictionary(uniqueKeysWithValues: plan.kept.map { ($0.folder.lastPathComponent, $0.reason) })
    }

    @Test func sortsAsTheCLIDoes() throws {
        try add(
            "Tracks/1.mp3", "Tracks/2.mp3", "One/a.mp3", "Done/a.m4b", "Both/a.m4b", "Both/1.mp3",
            "Parts/Dune Part 1.m4b", "Parts/Dune Part 2.m4b", "Pair/Emma.m4b", "Pair/Ulysses.m4b",
            "Discs/CD 1/1.mp3", "Discs/CD 2/1.mp3", "Photos/a.jpg", "loose.m4b", ".hidden/a.mp3")
        let before = try files()
        let plan = try LibraryOrganizer(root: root)
        #expect(
            moves(plan) == [
                "Tracks": "To_Convert", "One": "To_Convert", "Parts": "To_Convert",
                "Discs": "To_Convert", "Done": "M4B", "Both": "M4B", "Pair": "M4B",
            ])
        #expect(plan.kept.isEmpty)
        // Looking moves nothing.
        #expect(try files() == before)
    }

    @Test func movesAndPutsEverythingBack() throws {
        try add("A/1.mp3", "A/2.mp3", "B/b.m4b", "B/cover.jpg", "loose.m4b", "Notes/a.txt")
        let before = try files()
        let outcome = LibraryOrganizer.perform(try LibraryOrganizer(root: root).moves)
        #expect(outcome.failed.isEmpty)
        let after = try files()
        #expect(after["To_Convert/A/2.mp3"] == "A/2.mp3")
        #expect(after["M4B/B/cover.jpg"] == "B/cover.jpg")
        #expect(after["loose.m4b"] != nil && after["Notes/a.txt"] != nil)
        #expect(after["A"] == nil && after["B"] == nil)
        // A second time there is nothing to do.
        #expect(try LibraryOrganizer(root: root).moves.isEmpty)

        #expect(LibraryOrganizer.revert(outcome).isEmpty)
        #expect(try files() == before)
    }

    @Test func movesWhatChangedSinceTheLastTime() throws {
        try add("to_convert/A/a.m4b", "to_convert/B/1.mp3", "M4B/C/1.mp3")
        let plan = try LibraryOrganizer(root: root)
        #expect(moves(plan) == ["A": "M4B", "C": "To_Convert"])
        // The folder that was there, whatever the case of its name.
        let target = plan.moves.first { $0.group == .unconverted }?.destination
        #expect(target?.pathComponents.suffix(2) == ["to_convert", "C"])
    }

    @Test func leavesWhatItCannotDecide() throws {
        try add(
            "Author/Dune/1.mp3", "Author/Emma/1.mp3", "Deep/Series/Book/1.mp3", "Gap/CD 1/1.mp3",
            "Gap/CD 2/cover.jpg", "Same/1.mp3", "To_Convert/Same/1.mp3", "Mine/1.mp3",
            "Output/x.m4b")
        let plan = try LibraryOrganizer(
            root: root,
            inUse: [root.appending(path: "Mine/1.mp3"), root.appending(path: "Output")])
        #expect(plan.moves.isEmpty)
        #expect(
            kept(plan) == [
                "Author": .severalBooks, "Deep": .severalBooks, "Gap": .incompleteDiscs,
                "Same": .nameTaken, "Mine": .inUse, "Output": .inUse,
            ])
    }

    @Test(arguments: [["CD 1/1.mp3", "CD 2/1.mp3"], ["CD 1/1.mp3", "CD 3/1.mp3"], ["MP3/1.mp3"]])
    func doesNotScatterABook(paths: [String]) throws {
        for path in paths { try add(path) }
        let plan = try LibraryOrganizer(root: root)
        #expect(plan.isBook && plan.moves.isEmpty)
    }

    @Test func neverReplacesWhatAppearsAtTheLastMoment() throws {
        try add("A/1.mp3", "B/1.mp3", "C/1.mp3")
        let plan = try LibraryOrganizer(root: root)
        // Even an empty folder, which a plain rename would replace.
        try FileManager.default.createDirectory(
            at: root.appending(path: "To_Convert/A"), withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: root.appending(path: "C"))
        let outcome = LibraryOrganizer.perform(plan.moves)
        #expect(outcome.moved.map(\.source.lastPathComponent) == ["B"])
        #expect(outcome.failed.map(\.folder.lastPathComponent) == ["A", "C"])
        #expect(try files()["A/1.mp3"] == "A/1.mp3")

        // The same on the way back.
        try add("B/other.txt")
        #expect(LibraryOrganizer.revert(outcome).map(\.folder.lastPathComponent) == ["B"])
        #expect(try files()["B/other.txt"] == "B/other.txt")
        #expect(try files()["To_Convert/B/1.mp3"] == "B/1.mp3")
    }
}
