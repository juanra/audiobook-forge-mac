import Foundation

extension HeardTitle {
    /// The names that a table of contents gives to the chapters, according to what is said at
    /// the beginning of each one. Nil for those it does not have, such as the credits.
    ///
    /// What was heard says where each name goes, and the contents say how it is written.
    public static func names(
        in contents: [ChapterFile.Entry], for chapters: [[HeardWord]], in locale: Locale
    ) -> [String?] {
        ContentsMatcher(TitleReader(locale: locale)).names(contents, chapters)
    }
}

private struct ContentsMatcher {
    /// How much of a name has to be the same: the transcript has "Hila" for "Gila".
    static let likeness = 0.72
    /// Shorter names look like the first words of any text.
    static let likenessOfShort = 0.86
    /// With the same number before it.
    static let likenessOfNumbered = 0.5
    /// In words. The name is at the beginning.
    static let depth = 50

    private let reader: TitleReader

    init(_ reader: TitleReader) { self.reader = reader }

    private enum Kind { case part, chapter }

    /// "Part 2" or "Chapter 4", and what comes after it.
    private struct Place {
        var kind: Kind?
        var heading: String?
        var number: String?
        /// Letters and figures only.
        var text: [Character]
    }

    private struct Opening {
        var part: Place?
        var chapter: Place?
        /// All of it.
        var whole: Place
    }

    func names(_ contents: [ChapterFile.Entry], _ chapters: [[HeardWord]]) -> [String?] {
        let entries = contents.map { place(of: words($0.title)) }
        let openings = chapters.map(opening)
        let rows = openings.count
        let columns = entries.count
        guard rows > 0, columns > 0 else { return Array(repeating: nil, count: rows) }

        // Both are in the same order, so the best set of pairs that keeps it is the answer.
        // A chapter can open a part too, and then it takes two entries.
        enum Step { case skipEntry, skipChapter, one, two }
        var best = Array(repeating: 0.0, count: columns + 1)
        var steps: [[Step]] = []
        for opening in openings {
            let scores = entries.map { score($0, in: opening) }
            var next = Array(repeating: 0.0, count: columns + 1)
            var row = Array(repeating: Step.skipChapter, count: columns + 1)
            for column in 0...columns {
                next[column] = best[column]
                guard column > 0 else { continue }
                if next[column - 1] > next[column] {
                    (next[column], row[column]) = (next[column - 1], .skipEntry)
                }
                if let score = scores[column - 1], best[column - 1] + score > next[column] {
                    (next[column], row[column]) = (best[column - 1] + score, .one)
                }
                if column > 1, entries[column - 2].kind == .part, entries[column - 1].kind != .part,
                    let part = opening.part, let chapter = opening.chapter,
                    let first = score(entries[column - 2], at: part),
                    let second = score(entries[column - 1], at: chapter),
                    best[column - 2] + first + second > next[column]
                {
                    (next[column], row[column]) = (best[column - 2] + first + second, .two)
                }
            }
            best = next
            steps.append(row)
        }

        var names = [String?](repeating: nil, count: rows)
        var (row, column) = (rows - 1, columns)
        while row >= 0 {
            switch steps[row][column] {
            case .skipEntry: column -= 1
            case .skipChapter: row -= 1
            case .one:
                names[row] = name(contents[column - 1].title, entries[column - 1], openings[row])
                (row, column) = (row - 1, column - 1)
            case .two:
                names[row] =
                    tidy(contents[column - 2].title) + ". "
                    + name(contents[column - 1].title, entries[column - 1], openings[row])
                (row, column) = (row - 1, column - 2)
            }
        }
        return names
    }

    // MARK: Reading

    private func words(_ title: String) -> ArraySlice<TitleReader.Word> {
        title.split(whereSeparator: \.isWhitespace)
            .map { TitleReader.Word(text: String($0), pause: 0) }[...]
    }

    private func place(of words: ArraySlice<TitleReader.Word>) -> Place {
        for (kind, names) in [(Kind.part, TitleReader.parts), (.chapter, TitleReader.chapters)] {
            guard let found = reader.heading(words, of: names), found.isNumbered else { continue }
            return Place(
                kind: kind, heading: found.text, number: found.text.filter(\.isNumber),
                text: text(found.rest))
        }
        return Place(text: text(words))
    }

    private func opening(_ heard: [HeardWord]) -> Opening {
        let words = heard.prefix(Self.depth).map {
            TitleReader.Word(
                text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), pause: 0)
        }.filter { !$0.text.isEmpty }[...]
        let first = place(of: words)
        var opening = Opening(whole: Place(text: text(words)))
        if first.kind == .part { opening.part = first } else { opening.chapter = first }
        if first.kind == .part {
            for index in words.indices.dropFirst()
            where TitleReader.chapters.contains(words[index].plain) {
                let next = place(of: words[index...])
                if next.kind == .chapter {
                    opening.chapter = next
                    break
                }
            }
        }
        return opening
    }

    /// "3" and "three" are the same word, and spaces and hyphens do not count.
    private func text(_ words: ArraySlice<TitleReader.Word>) -> [Character] {
        words.flatMap { word in
            word.plain.split(separator: " ").flatMap { part -> [Character] in
                let digits = part.replacing(/(st|nd|rd|th)$/, with: "")
                guard digits.count < 4, let number = Int(digits) else { return Array(part) }
                let spelled =
                    digits.count < part.count
                    ? TitleReader.ordinal(number)?.lowercased() : reader.spelled(number)
                return Array(GenericTitle.plain(spelled ?? String(part)).filter { $0 != " " })
            }
        }
    }

    // MARK: Comparing

    /// Nil when the entry is not what the chapter begins with.
    private func score(_ entry: Place, in opening: Opening) -> Double? {
        [opening.part, opening.chapter, opening.whole].compactMap { $0 }
            .compactMap { score(entry, at: $0) }.max()
    }

    private func score(_ entry: Place, at place: Place) -> Double? {
        // Only a number says nothing.
        guard !entry.text.isEmpty else { return nil }
        let isSameNumber = entry.number != nil && entry.number == place.number
        if entry.number != nil, place.number != nil,
            !isSameNumber || (entry.kind == .part) != (place.kind == .part)
        {
            return nil
        }
        let least =
            entry.text.count < 8
            ? Self.likenessOfShort : isSameNumber ? Self.likenessOfNumbered : Self.likeness
        let likeness = Self.likeness(entry.text, startOf: place.text, least)
        // Of two that fit, the longer one says more.
        return likeness >= least ? likeness + Double(min(entry.text.count, 60)) / 300 : nil
    }

    /// One minus the edits it takes to turn the name into the beginning of the text.
    private static func likeness(
        _ name: [Character], startOf text: [Character], _ least: Double
    ) -> Double {
        let allowed = Int(Double(name.count) * (1 - least)) + 1
        let text = text.prefix(name.count + allowed)
        guard text.count + allowed >= name.count else { return 0 }
        var previous = Array(0...text.count)
        for (row, letter) in name.enumerated() {
            var current = [row + 1]
            current.reserveCapacity(text.count + 1)
            var lowest = row + 1
            for (column, other) in text.enumerated() {
                let cost = min(
                    previous[column] + (letter == other ? 0 : 1), previous[column + 1] + 1,
                    current[column] + 1)
                current.append(cost)
                lowest = min(lowest, cost)
            }
            // It can only get worse.
            if lowest > allowed { return 0 }
            previous = current
        }
        return 1 - Double(previous.min()!) / Double(name.count)
    }

    // MARK: Writing

    private func name(_ title: String, _ entry: Place, _ opening: Opening) -> String {
        guard entry.number == nil, let heading = opening.chapter?.heading,
            score(entry, at: opening.whole) == nil
        else { return tidy(title) }
        // Some contents leave the numbers out.
        return heading + (heading.hasSuffix(".") ? " " : ": ") + tidy(title)
    }

    /// Without the capitals of a printed page: "CHAPTER 1: The Path", "THE PATH".
    private func tidy(_ title: String) -> String {
        let letters = title.filter(\.isLetter)
        if letters.count > 4, !letters.contains(where: \.isLowercase),
            letters.contains(where: \.isUppercase)
        {
            return title.capitalized(with: reader.locale)
        }
        let first = title.prefix(while: \.isLetter)
        guard first.count > 2, first.allSatisfy(\.isUppercase),
            TitleReader.isHeading(GenericTitle.plain(String(first)))
        else { return title }
        return first.capitalized(with: reader.locale) + title.dropFirst(first.count)
    }
}
