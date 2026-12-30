import Foundation

/// Where the list of chapters comes from.
public enum ChapterSource: Sendable, Hashable, Codable {
    /// One chapter per file, with the title in its tags.
    case fileTitles
    /// One chapter per file, with its name.
    case fileNames
    /// The chapters inside the files.
    case embedded
    /// A playlist or a cue sheet. When each disc has its own, the first one.
    case list(URL)
    /// The names in a text file or an EPUB, on the chapters the book had.
    case names(URL)
    /// The names and times in a text file.
    case times(URL)
    /// The online catalogue.
    case internet
    /// The names that are said at the beginning of each chapter.
    case heard
    /// Everything as one chapter.
    case whole
}

/// A source together with the chapters it gives for this book.
public struct ChapterOption: Sendable, Identifiable, Codable {
    public let source: ChapterSource
    public let chapters: [PlannedChapter]
    /// Only for `ChapterSource.list`.
    public let list: ListSummary?

    public var id: ChapterSource { source }

    init(source: ChapterSource, chapters: [PlannedChapter], list: ListSummary? = nil) {
        self.source = source
        self.chapters = chapters
        self.list = list
    }

    public struct ListSummary: Sendable, Equatable, Codable {
        public let kind: ListFile.Kind
        /// Several when each disc has its own.
        public let urls: [URL]
        /// False when it only says the order, and the names come from the files.
        public let hasTitles: Bool
        /// What does not agree with the audio. Empty when it fits exactly.
        public let issues: [ListIssue]
    }
}

extension BookPlan {
    public var option: ChapterOption? { options.first { $0.source == source } }

    /// Whether the user changed the list that the source in use gives.
    public var hasChapterEdits: Bool { option.map { $0.chapters != chapters } ?? false }

    /// Whether the user changed the list of a source, in use or not.
    public func hasEdits(in source: ChapterSource) -> Bool {
        source == self.source ? hasChapterEdits : edited[source] != nil
    }

    /// Change the source. What was edited in the list of the previous one stays with it,
    /// and comes back when it is chosen again.
    public mutating func use(_ source: ChapterSource) {
        guard source != self.source, let next = options.first(where: { $0.source == source })
        else { return }
        if let kept = edited.removeValue(forKey: source) {
            keepEdits()
            self.source = source
            chapters = kept
        } else {
            adopt(next)
        }
    }

    /// Offer an option and use it. One of the same source is replaced, edits included.
    mutating func adopt(_ new: ChapterOption) {
        let new = ChapterOption(
            source: new.source, chapters: withKnownIDs(new.chapters), list: new.list)
        let previous = chapters
        let wasReordered = option.map { $0.chapters.map(\.id) != chapters.map(\.id) } ?? false
        if source != new.source { keepEdits() }
        edited[new.source] = nil
        if let index = options.firstIndex(where: { $0.source == new.source }) {
            options[index] = new
        } else {
            options.append(new)
        }
        source = new.source
        chapters = new.chapters
        // The same pieces with other names: keep the order the user gave them.
        if wasReordered, Set(previous.map(\.id)) == Set(chapters.map(\.id)) {
            let position = Dictionary(
                uniqueKeysWithValues: previous.enumerated().map { ($1.id, $0) })
            chapters.sort { position[$0.id]! < position[$1.id]! }
        }
        leaveOut(whatIsLeftOutOf: previous)
    }

    private mutating func keepEdits() { edited[source] = hasChapterEdits ? chapters : nil }

    /// Back to the list as its source gives it.
    public mutating func discardChapterEdits() {
        if let option { chapters = option.chapters }
    }

    /// Exclude the chapters whose audio was already excluded, all of it.
    private mutating func leaveOut(whatIsLeftOutOf previous: [PlannedChapter]) {
        let included = Dictionary(
            grouping: previous.filter(\.isIncluded).flatMap(\.pieces), by: \.file)
        for index in chapters.indices {
            chapters[index].isIncluded = chapters[index].pieces.contains { piece in
                (included[piece.file] ?? []).contains { other in
                    // A file that cannot be read has an empty piece.
                    piece.range == other.range
                        || min(piece.range.upperBound, other.range.upperBound)
                            - max(piece.range.lowerBound, other.range.lowerBound) > 0.01
                }
            }
        }
    }

    /// Offer the list files of the folder. One is used right away only when it is the
    /// only one that fits the audio exactly, it says something the files do not, and they
    /// have no chapters of their own.
    mutating func offer(_ lists: [ListFile]) {
        let (found, exact) = ListOptions(files: files, folder: folder, tags: tags)
            .options(for: lists)
        options += found.map {
            ChapterOption(source: $0.source, chapters: withKnownIDs($0.chapters), list: $0.list)
        }
        // Those for another book, too.
        unusableLists += lists.filter { list in
            !found.contains { $0.list?.urls.contains(list.url) == true }
                && ListOptions(files: files, folder: folder, tags: tags).option([list]) == nil
        }.map(\.url)
        guard let exact, source != .embedded,
            let option = options.first(where: { $0.source == exact.source }),
            option.chapters != chapters
        else { return }
        useAlone(option, of: lists)
    }

    /// A list that the user did not choose for this book.
    private mutating func useAlone(_ option: ChapterOption, of lists: [ListFile]) {
        use(option.source)
        automaticSource = option.source
        for list in lists where option.list?.urls.contains(list.url) == true {
            list.fillIn(&self)
        }
    }

    /// Begin with what the user prefers for new books. Chapters inside the files stay: they
    /// would be lost if a finished book was saved without them.
    mutating func prefer(_ chapters: PreferredChapters, lists: [ListFile]) {
        guard source != .embedded else { return }
        switch chapters {
        case .automatic: break
        case .fileNames: use(.fileNames)
        case .list:
            if option?.list == nil, let option = options.first(where: { $0.list != nil }) {
                useAlone(option, of: lists)
            }
        case .none:
            let readable = files.compactMap { file in
                file.audio.map { PlannedChapter.Piece(file: file.id, range: 0..<$0.duration) }
            }
            // The ones that cannot be read stay apart, to be left out only by the user.
            let others = files.filter { $0.audio == nil }.map {
                PlannedChapter(file: $0.id, range: 0..<0, title: $0.url.lastPathComponent)
            }
            guard !readable.isEmpty else { return }
            adopt(
                ChapterOption(
                    source: .whole,
                    chapters: [PlannedChapter(pieces: readable, title: tags.title ?? "")] + others))
        }
    }

    /// Offer a list file that the user chose, and use it. Fails when it has nothing to do
    /// with the audio of this book. What the files do not say about the book is taken
    /// from it.
    public mutating func add(_ list: ListFile) throws {
        guard let option = ListOptions(files: files, folder: folder, tags: tags).option([list])
        else { throw ListError.nothingInCommon(list.url) }
        adopt(option)
        list.fillIn(&self)
    }

    /// A chapter with the same audio is the same one in every source, so that what is
    /// selected stays selected.
    private func withKnownIDs(_ chapters: [PlannedChapter]) -> [PlannedChapter] {
        let known = Dictionary(
            (options.flatMap(\.chapters) + self.chapters).map { ($0.pieces, $0.id) },
            uniquingKeysWith: { first, _ in first })
        return chapters.map { chapter in
            PlannedChapter(
                id: known[chapter.pieces] ?? chapter.id, pieces: chapter.pieces,
                title: chapter.title, isIncluded: chapter.isIncluded)
        }
    }
}
