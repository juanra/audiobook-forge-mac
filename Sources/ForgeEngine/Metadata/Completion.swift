import Foundation

// What is taken from the catalogue without asking, and when.

extension BookPlan {
    /// How sure it is that a book of the catalogue is this very recording.
    private enum Certainty: Int, Comparable {
        case length, exactLength, identifier

        static func < (first: Self, second: Self) -> Bool { first.rawValue < second.rawValue }
    }

    /// The only one that is this recording beyond doubt. Nil when none is, or several are:
    /// then the user has to say. `asin` is the one found in the files.
    public func certainMatch(among found: [MatchCandidate], asin: String?) -> MatchCandidate? {
        let certain = found.compactMap { candidate in
            certainty(of: candidate, asin: asin).map { (candidate, $0) }
        }
        guard let best = certain.map(\.1).max() else { return nil }
        let first = certain.filter { $0.1 == best }
        return first.count == 1 ? first[0].0 : nil
    }

    private func certainty(of candidate: MatchCandidate, asin: String?) -> Certainty? {
        guard let difference = candidate.durationDifference.map(abs) else { return nil }
        let isExact = candidate.chapters != nil && difference <= ChapterProposal.totalTolerance
        // The chapters add up to the second. The length alone is often rounded, or wrong.
        let isClose =
            candidate.chapters == nil
            ? candidate.hasSameDuration == true : difference <= min(120, max(5, duration / 100))
        guard isClose else { return nil }
        if candidate.id == asin { return .identifier }
        guard let title = tags.title, candidate.book.hasTitle(title) else { return nil }
        let authors = [tags.artist, name?.author].compactMap(\.self)
        if authors.isEmpty { return isExact ? .exactLength : nil }
        guard authors.contains(where: candidate.book.hasAuthor) else { return nil }
        return isExact ? .exactLength : .length
    }

    /// Take from a certain match what the files do not say, and nothing else. `original` is
    /// the plan as it was read: what is different now was changed by the user. `fit` is what
    /// `silenceFit` found for its chapters, which can be left as they are.
    public mutating func complete(
        with match: MatchCandidate, cover new: CoverArt?, from source: CoverSource = .audible,
        original: BookPlan, takesChapters: Bool = true, fit: SilenceFit? = nil
    ) {
        let book = match.book
        var full = self
        full.apply(book, fields: Set(MetadataField.allCases))

        let hasSeries = tags.series?.isEmpty == false
        let guessed = original.name?.used ?? []
        for field in BookTags.all where tags[keyPath: field] == original.tags[keyPath: field] {
            let isGuess =
                switch field {
                case \.title: guessed.contains(.title)
                case \.album: guessed.contains(.album)
                case \.artist, \.albumArtist: guessed.contains(.author)
                default: false
                }
            // The place in one series says nothing about another.
            if field == \.seriesPosition, hasSeries { continue }
            if isGuess || tags[keyPath: field]?.isEmpty != false {
                tags[keyPath: field] = full.tags[keyPath: field]
            }
        }
        if let artist = tags.artist, artist == original.tags.artist, book.isReadBy(artist),
            !book.hasAuthor(artist), let author = name?.author, book.hasAuthor(author)
        {
            // The files give the narrator as the artist, and the folder has the author.
            if tags.albumArtist == artist { tags.albumArtist = full.tags.artist }
            tags.artist = full.tags.artist
            if tags.composer?.isEmpty != false { tags.composer = full.tags.composer }
        }
        // Covers in files are often small. One that the user chose or removed stays so.
        if cover == original.cover, let new, cover.map(new.isLarger) ?? true {
            setCover(new, from: source)
        }
        // Nothing is a guess any more.
        name?.used = []

        if takesChapters, let list = match.chapters {
            completeChapters(with: list, original: original, fit: fit)
        }
    }

    /// Only the chapters, when they are still the ones of the files and those of the
    /// catalogue are better beyond doubt.
    public mutating func completeChapters(
        with list: ChapterList, original: BookPlan, fit: SilenceFit?
    ) {
        guard source == original.source, !hasChapterEdits,
            let chapters = betterChapters(in: list, fit)
        else { return }
        apply(chapters)
    }

    /// Undo `complete`, except for what was changed after it. `tags` are the ones it left.
    public mutating func restore(
        _ original: BookPlan, tags left: BookTags, coverSize: Int?, chapters: Bool
    ) {
        for field in BookTags.all where tags[keyPath: field] == left[keyPath: field] {
            tags[keyPath: field] = original.tags[keyPath: field]
        }
        name = original.name
        if let coverSize, cover?.data.count == coverSize {
            setCover(original.cover, from: original.coverSource)
        }
        // Names that were heard are about the cuts of the catalogue, so they go with them.
        if chapters, source == .internet || source == .heard, !hasChapterEdits {
            use(original.source)
        }
    }

    /// The chapters of the catalogue, when those of the book only say their place and there
    /// is no doubt about where each one goes.
    private func betterChapters(in list: ChapterList, _ fit: SilenceFit?) -> [PlannedChapter]? {
        // The pauses count when all of them agree. If not, they are for the user to see.
        let fit = fit?.isCertain == true ? fit : nil
        let proposal = propose(list, fit: fit)
        // With every cut in a pause, even names that are only numbers are worth it.
        if includedChapters.count == 1, list.chapters.count > 1, fit != nil {
            return proposal.marks
        }
        guard hasGenericChapters, list.saysMore else { return nil }
        if let names = proposal.names, names.differentLengths == nil { return names.chapters }
        // The cuts of the book are only changed when the lengths are the same.
        return abs(proposal.difference) <= ChapterProposal.totalTolerance ? proposal.marks : nil
    }

    /// The name of this chapter only says its place, or none of the book says more.
    public func isGeneric(_ chapter: PlannedChapter) -> Bool {
        GenericTitle.isNumber(chapter.title) || GenericTitle.isEdge(chapter.title)
            || hasGenericChapters
    }

    /// It already says that it is the beginning or the end.
    public func isEdge(_ chapter: PlannedChapter) -> Bool { GenericTitle.isEdge(chapter.title) }

    /// Numbers, whatever goes around them in every one, or a single chapter.
    var hasGenericChapters: Bool {
        let titles = includedChapters.map {
            GenericTitle.plain($0.title.replacing("_", with: " ")).split(separator: " ")
        }
        guard titles.count > 1 else { return true }
        // "Dune 01" and "Dune 02" are numbers too.
        let shared = titles.dropFirst().reduce(Set(titles[0])) { $0.intersection($1) }
        let book = GenericTitle.plain(tags.title ?? "")
        return titles.allSatisfy { words in
            let title = words.joined(separator: " ")
            let own = words.filter { !shared.contains($0) || $0.allSatisfy(\.isNumber) }
            return GenericTitle.isEdge(title) || title == book || own.isEmpty
                || GenericTitle.isNumber(own.joined(separator: " "))
        }
    }
}

extension ChapterList {
    /// More than numbers, in a good part of it.
    var saysMore: Bool {
        let named = chapters.count {
            !GenericTitle.isNumber($0.title) && !GenericTitle.isEdge($0.title)
        }
        return named * 3 >= chapters.count && named > 0
    }
}

extension BookMetadata {
    /// The same title, whatever the case, the accents and the punctuation, with or without
    /// its subtitle.
    public func hasTitle(_ local: String) -> Bool {
        func forms(_ title: String) -> Set<String> {
            let short = title.prefix { !":([".contains($0) }
            return Set([title, String(short)].map(GenericTitle.plain).filter { !$0.isEmpty })
        }
        var own = forms(title)
        if let subtitle { own.insert(GenericTitle.plain("\(title) \(subtitle)")) }
        return !own.isDisjoint(with: forms(local))
    }

    /// At least one of its authors is among the local ones.
    public func hasAuthor(_ local: String) -> Bool { Self.share(authors, local) }

    func isReadBy(_ local: String) -> Bool { Self.share(narrators, local) }

    private static func share(_ people: [String], _ local: String) -> Bool {
        func words(_ name: some StringProtocol) -> [Substring] {
            let all = GenericTitle.plain(String(name)).split(separator: " ")
            // Middle initials come and go.
            let long = all.filter { $0.count > 1 }
            return long.isEmpty ? all : long
        }
        let parts = local.split(separator: /[,;&\/]|\ and\ |\ y\ |\ et\ |\ und\ /).map(words)
        return people.map(words).contains { person in
            !person.isEmpty
                && parts.contains { part in
                    part == person
                        // "Corina Dunlap ND MS" and "Corina Dunlap".
                        || (min(person.count, part.count) > 1
                            && (part.contains(person) || person.contains(part)))
                }
        }
    }
}
