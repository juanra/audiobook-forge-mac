import Foundation

/// The names of the chapters, and sometimes their times, in a text file or in the table of
/// contents of an EPUB. Unlike a playlist, it says nothing about the audio files.
public struct ChapterFile: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public let title: String
        /// In seconds from the beginning of the book.
        public let start: Double?
        /// Zero for the outermost. Only EPUBs have several.
        public let depth: Int
    }

    public let url: URL
    public let entries: [Entry]
    /// Lines of a list with times that have none.
    public let skipped: Int

    public var hasTimes: Bool { entries.allSatisfy { $0.start != nil } }

    public static let extensions: Set = ["txt", "epub"]

    public static func isChapterFile(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    public init(contentsOf url: URL) throws {
        if url.pathExtension.lowercased() == "epub" {
            self.init(url: url, entries: try EPUB.contents(of: url), skipped: 0)
        } else {
            self.init(try ListFile.text(of: url), url: url)
        }
        guard !entries.isEmpty, entries.count <= ListFile.maximumEntries else {
            throw ListError.unreadable(url)
        }
    }

    /// Contents that were copied from somewhere, which often bring the number of the page.
    /// Nil when there is nothing in them.
    public static func pasted(_ text: String) -> [Entry]? {
        let entries = ChapterFile(text, url: URL(filePath: "/")).entries
        guard !entries.isEmpty, entries.count <= ListFile.maximumEntries else { return nil }
        let page = /(?:\s*[.…·]{2,}\s*|\s+)\d{1,4}$/
        let paged = entries.filter { $0.title.contains(page) }
        // "Catch 22" on its own is not one.
        guard paged.count > 2, paged.count * 2 > entries.count else { return entries }
        return entries.map {
            Entry(title: $0.title.replacing(page, with: ""), start: $0.start, depth: $0.depth)
        }
    }

    private init(url: URL, entries: [Entry], skipped: Int) {
        self.url = url
        self.entries = entries
        self.skipped = skipped
    }

    /// The three formats of the CLI: a name per line, `0:05:30 Name`, and `CHAPTER1=` with
    /// `CHAPTER1NAME=`.
    init(_ text: String, url: URL) {
        let lines = text.split(whereSeparator: \.isNewline)
            .filter { $0.utf8.count <= ListFile.maximumLine }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.contains(where: { $0.contains(/(?i)^CHAPTER\d+=\d/) }) {
            self.init(url: url, entries: Self.numbered(lines), skipped: 0)
        } else if let first = lines.first, Self.timed(first) != nil {
            let entries = lines.compactMap(Self.timed)
            self.init(url: url, entries: entries, skipped: lines.count - entries.count)
        } else {
            self.init(
                url: url, entries: lines.map { Entry(title: $0, start: nil, depth: 0) }, skipped: 0)
        }
    }

    /// `1:05:30`, `05:30` or `00:05:30.250`.
    private static func seconds(_ text: Substring) -> Double? {
        let parts = text.split(separator: ":").map { Double($0.replacing(",", with: ".")) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0?.isPlausibleLength == true })
        else { return nil }
        let numbers = parts.compactMap(\.self)
        guard numbers.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        return numbers.reduce(0) { $0 * 60 + $1 }.plausibleLength
    }

    private static func timed(_ line: String) -> Entry? {
        guard
            let match = line.wholeMatch(
                of: /\[?(\d+:\d{2}(?::\d{2})?(?:[.,]\d+)?)\]?(?:\s*[-–:]\s*|\s+)(.+)/),
            let start = seconds(match.1)
        else { return nil }
        return Entry(title: String(match.2), start: start, depth: 0)
    }

    private static func numbered(_ lines: [String]) -> [Entry] {
        var starts: [Int: Double] = [:]
        var titles: [Int: String] = [:]
        for line in lines {
            if let match = line.wholeMatch(of: /(?i)CHAPTER(\d+)=([\d:.,]+)/),
                let number = Int(match.1)
            {
                starts[number] = seconds(match.2)
            } else if let match = line.wholeMatch(of: /(?i)CHAPTER(\d+)NAME=(.+)/),
                let number = Int(match.1)
            {
                titles[number] = String(match.2)
            }
        }
        return starts.sorted { $0.key < $1.key }.map {
            Entry(title: titles[$0.key] ?? "Chapter \($0.key)", start: $0.value, depth: 0)
        }
    }
}

/// What a file of chapters gives for a book, for the user to accept or not.
public struct ChapterFit: Sendable {
    /// The chapters of the book with the names of the file. Nil when their numbers differ.
    public let names: [PlannedChapter]?
    /// The audio divided at the times of the file. Nil when it has none or some do not fit.
    public let times: [PlannedChapter]?
    /// Times that go back or are beyond the end of the audio.
    public let misplaced: Int
    public let bookCount: Int

    public static let nothing = ChapterFit(names: nil, times: nil, misplaced: 0, bookCount: 0)
}

extension BookPlan {
    public func fit(_ entries: [ChapterFile.Entry]) -> ChapterFit {
        var names: [PlannedChapter]?
        if !entries.isEmpty, includedChapters.count == entries.count {
            var renamed = chapters
            var next = entries.makeIterator()
            for index in renamed.indices where renamed[index].isIncluded {
                renamed[index].title = next.next()!.title
            }
            names = renamed
        }

        let starts = entries.compactMap(\.start)
        var times: [PlannedChapter]?
        var misplaced = 0
        if !entries.isEmpty, starts.count == entries.count {
            for (index, start) in starts.enumerated()
            where start > duration - 0.05 || (index > 0 && start <= starts[index - 1] + 0.05) {
                misplaced += 1
            }
            if misplaced == 0 {
                let ends = starts.dropFirst() + [duration]
                let list = ChapterList(
                    chapters: zip(entries, zip(starts, ends)).map {
                        .init(title: $0.title, duration: $1.1 - $1.0)
                    }, isAccurate: true)
                // Written in whole seconds, they miss the change of file by up to one.
                times = marks(from: list, shift: -starts[0], snap: 1)
            }
        }
        return ChapterFit(
            names: names, times: times, misplaced: misplaced, bookCount: includedChapters.count)
    }

    /// Use the chapters of a fit as they were shown.
    public mutating func apply(_ chapters: [PlannedChapter], from source: ChapterSource) {
        adopt(ChapterOption(source: source, chapters: chapters))
    }
}
