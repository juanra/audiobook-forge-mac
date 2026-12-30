import Foundation

/// The name of a chapter according to what is said at its beginning.
public struct HeardTitle: Sendable, Equatable {
    public let text: String
    /// Whether it is clear where the name ends. If not, the user has to look at it.
    public let isCertain: Bool

    /// How much of each chapter is listened to, in seconds.
    public static let stretch = 20.0
}

/// Tells the names of the chapters from the text after them.
///
/// The punctuation of a transcript is not enough: "Chapter 5. How we got here. A brief
/// history of AI." is one name, and a name followed by a quote looks the same. The pause
/// after the name is what the readers of audiobooks keep constant, so all the chapters of a
/// book are looked at together.
struct TitleReader {
    /// In words. Longer names are rare and a sentence is not one.
    static let longest = 24
    /// The shortest pause that can end a name, in seconds.
    static let shortestPause = 0.3
    /// How much shorter than usual the pause after a name can be.
    static let tolerance = 0.85

    let locale: Locale
    private let numbers: NumberFormatter

    init(locale: Locale) {
        self.locale = locale
        numbers = NumberFormatter()
        numbers.locale = locale
        numbers.numberStyle = .spellOut
    }

    /// What is said in one chapter.
    private struct Opening {
        /// "Part 2" and its name, when the chapter also opens a part.
        var part: String?
        /// "Chapter 4", "Introduction".
        var heading: String?
        var isNumbered = false
        /// The pause after it.
        var headingPause = 0.0
        /// From here on, the name and then the text.
        var body: ArraySlice<Word>
        /// The longest pause where the name could end.
        var longestPause: Double { body.prefix(TitleReader.longest).map(\.pause).max() ?? 0 }
    }

    struct Word {
        /// As it was written, without spaces around it.
        var text: String
        /// Until the next one, in seconds.
        var pause: Double
        var bare: String { text.trimmingCharacters(in: .punctuationCharacters) }
        var plain: String { GenericTitle.plain(text) }
        var endsPhrase: Bool {
            text.last.map { ".,:;?!…。、：？！".contains($0) } == true || pause >= shortestPause
        }
    }

    /// The names of the chapters of one book. Nil for the ones where nothing is said.
    /// `isWhole` says which ones were listened to until their end.
    func titles(_ chapters: [(words: [HeardWord], isWhole: Bool)]) -> [HeardTitle?] {
        let openings = chapters.map { opening(words($0.words, isWhole: $0.isWhole)) }
        let pauses = openings.filter { !$0.body.isEmpty }.map(\.longestPause)
            .filter { $0 >= Self.shortestPause && $0.isFinite }.sorted()
        let usual = pauses.isEmpty ? 0 : pauses[pauses.count / 2]
        let titles = openings.enumerated().map { index, opening in
            title(opening, usual, isEdge: index == 0 || index == openings.count - 1)
        }
        // In a book whose chapters only have numbers, what looks like a name is the text.
        let numbered = zip(openings, titles).filter { $0.0.isNumbered }
        let bare = numbered.count { $0.0.heading == $0.1?.text }
        let hasOnlyNumbers = bare > 1 && bare * 3 > numbered.count
        return zip(openings, titles).map { opening, title in
            // And where the others have a name, a number alone means that it was not heard.
            guard opening.isNumbered, let title,
                title.text == opening.heading ? bare * 3 < numbered.count : hasOnlyNumbers
            else { return title }
            return HeardTitle(text: title.text, isCertain: false)
        }
    }

    private func words(_ heard: [HeardWord], isWhole: Bool) -> [Word] {
        var words: [Word] = []
        for (index, word) in heard.enumerated() {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let pause =
                index + 1 < heard.count
                ? heard[index + 1].start - word.end : isWhole ? .infinity : 0
            words.append(Word(text: text, pause: max(0, pause)))
        }
        return words
    }

    // MARK: Headings

    static let parts: Set = [
        "part", "section", "book", "act", "volume", "parte", "seccion", "libro", "acto",
        "partie", "livre", "teil", "buch", "abschnitt", "sezione", "atto", "livro", "ato",
    ]
    static let chapters: Set = [
        "chapter", "day", "week", "lesson", "letter", "category", "step", "capitulo", "dia",
        "semana", "leccion", "carta", "categoria", "paso", "chapitre", "jour", "lecon", "lettre",
        "kapitel", "tag", "woche", "lektion", "capitolo", "giorno", "lezione", "licao",
    ]
    /// Names on their own.
    private static let names: Set = [
        "introduction", "preface", "foreword", "prologue", "epilogue", "conclusion", "afterword",
        "acknowledgments", "acknowledgements", "dedication", "appendix", "interlude",
        "introduccion", "prefacio", "prologo", "epilogo", "agradecimientos", "dedicatoria",
        "apendice", "avant propos", "remerciements", "einleitung", "vorwort", "prolog", "epilog",
        "nachwort", "danksagung", "introduzione", "prefazione", "conclusione", "ringraziamenti",
        "introducao", "conclusao", "agradecimentos",
    ]

    /// "Chapter 4", "3." or "Introduction" at the start of `words`, and what is left.
    func heading(
        _ words: ArraySlice<Word>, of kinds: Set<String>
    ) -> (text: String, isNumbered: Bool, pause: Double, rest: ArraySlice<Word>)? {
        guard let first = words.first else { return nil }
        let rest = words.dropFirst()
        if kinds.contains(first.plain), let (number, count) = number(rest) {
            let last = rest.prefix(count).last!
            return (
                "\(capitalized(first.bare)) \(number)", true, last.pause, rest.dropFirst(count)
            )
        }
        guard kinds == Self.chapters else { return nil }
        // Chinese, Japanese and Korean write it as one word.
        if first.bare.wholeMatch(of: /第.{1,5}[章話回]|제?[0-9]+장/) != nil {
            return (first.bare, true, first.pause, rest)
        }
        if let (number, count) = number(words), words.prefix(count).last!.text.last == "." {
            return (number + ".", true, words.prefix(count).last!.pause, words.dropFirst(count))
        }
        if Self.names.contains(first.plain), first.endsPhrase {
            return (capitalized(first.bare), false, first.pause, rest)
        }
        return nil
    }

    static func isHeading(_ word: String) -> Bool {
        parts.contains(word) || chapters.contains(word) || names.contains(word)
    }

    func spelled(_ number: Int) -> String? { numbers.string(from: number as NSNumber) }

    private static let ordinals = [
        "First", "Second", "Third", "Fourth", "Fifth", "Sixth", "Seventh", "Eighth", "Ninth",
        "Tenth",
    ]

    static func ordinal(_ number: Int) -> String? {
        ordinals.indices.contains(number - 1) ? ordinals[number - 1] : nil
    }

    /// In figures or in letters, up to three words.
    private func number(_ words: ArraySlice<Word>) -> (text: String, count: Int)? {
        guard let first = words.first else { return nil }
        if !first.bare.isEmpty, first.bare.allSatisfy(\.isNumber) { return (first.bare, 1) }
        if first.bare.wholeMatch(of: /[IVXL]{1,7}/) != nil { return (first.bare, 1) }
        for count in stride(from: min(3, words.count), to: 0, by: -1) {
            // "One. Hundred" is not a hundred.
            guard !words.prefix(count).dropLast().contains(where: \.endsPhrase) else { continue }
            // Without its hyphen, "twenty one" is taken for 2001.
            for separator in ["-", " "] {
                let text = words.prefix(count).map { $0.bare.lowercased() }
                    .joined(separator: separator)
                if let number = numbers.number(from: text) { return (number.stringValue, count) }
            }
        }
        return nil
    }

    private func opening(_ words: [Word]) -> Opening {
        var opening = Opening(body: words[...])
        if let part = heading(words[...], of: Self.parts) {
            // Its chapter may come after it, without a file or a cut of its own.
            var next: Int?
            for index in part.rest.indices.prefix(Self.longest)
            where index == part.rest.startIndex || part.rest[index - 1].endsPhrase {
                if heading(part.rest[index...], of: Self.chapters)?.isNumbered == true,
                    Self.chapters.contains(part.rest[index].plain)
                {
                    next = index
                    break
                }
            }
            if let next {
                opening.part = Self.name(part.text, part.rest[..<next])
                opening.body = words[next...]
            } else {
                opening.heading = part.text
                opening.isNumbered = true
                opening.headingPause = part.pause
                opening.body = part.rest
                return opening
            }
        }
        if let chapter = heading(opening.body, of: Self.chapters) {
            opening.heading = chapter.text
            opening.isNumbered = chapter.isNumbered
            opening.headingPause = chapter.pause
            opening.body = chapter.rest
        }
        return opening
    }

    // MARK: Names

    private func title(_ opening: Opening, _ usual: Double, isEdge: Bool) -> HeardTitle? {
        let body = opening.body.prefix(Self.longest)
        let wanted = min(opening.longestPause, usual) * Self.tolerance
        let end = body.firstIndex { $0.pause >= max(wanted, Self.shortestPause) }
        let pause = end.map { body[$0].pause } ?? 0
        let name = end.map { body[...$0] } ?? []

        func full(_ heading: String?) -> String {
            [opening.part, Self.name(heading, name)].compactMap(\.self)
                .joined(separator: ". ")
        }

        if let heading = opening.heading {
            let alone = [opening.part, heading].compactMap(\.self).joined(separator: ". ")
            // The text begins right after the heading: there is no name. After a word like
            // "Introduction", the usual pause is enough to tell, and three sentences are
            // already the text.
            let isAlone =
                name.isEmpty || pause < opening.headingPause * 0.6
                || (!opening.isNumbered
                    && (opening.headingPause >= usual * Self.tolerance
                        || pause < usual * Self.tolerance
                        || name.count { $0.text.last.map { ".?!".contains($0) } == true } > 2))
            if isAlone { return HeardTitle(text: alone, isCertain: true) }
            return HeardTitle(
                text: full(heading),
                isCertain: pause >= max(0.7, usual * 0.75))
        }
        guard !name.isEmpty else {
            // Something is said, but it does not look like a name.
            return body.isEmpty
                ? nil : HeardTitle(text: Self.name(nil, body.prefix(12)), isCertain: false)
        }
        // The first and the last are often credits, which are not names, and a chapter that
        // is a single sentence is a note.
        return HeardTitle(
            text: full(nil),
            isCertain: name.count <= (isEdge ? 4 : 12) && pause.isFinite
                && pause >= max(1.3, usual * 0.75))
    }

    private static func name(_ heading: String?, _ words: ArraySlice<Word>) -> String {
        // Written together in Chinese and Japanese.
        var text = ""
        for word in words {
            let isJoined =
                text.unicodeScalars.last.map(isIdeographic) == true
                && word.text.unicodeScalars.first.map(isIdeographic) == true
            text += (text.isEmpty || isJoined ? "" : " ") + word.text
        }
        while let last = text.last, ".,:;。、".contains(last) { text.removeLast() }
        // The transcript has "AI's 1st frontier", which no book writes. Only English does it.
        text = text.replacing(/\b(\d{1,2})(?:st|nd|rd|th)\b/) {
            Int($0.1).flatMap(ordinal) ?? String($0.0)
        }
        // It was joined to the heading in the transcript: "Chapter 5 the power of".
        text = text.prefix(1).uppercased() + text.dropFirst()
        guard let heading else { return text }
        if text.isEmpty { return heading }
        return heading + (heading.hasSuffix(".") ? " " : ": ") + text
    }

    private static func isIdeographic(_ scalar: Unicode.Scalar) -> Bool {
        (0x3000...0x9FFF).contains(scalar.value) || (0xFF00...0xFFEF).contains(scalar.value)
    }

    private func capitalized(_ word: String) -> String {
        word.prefix(1).uppercased() + word.dropFirst()
    }
}

extension HeardTitle {
    /// The names of the chapters of one book, in the language it is read in.
    public static func titles(
        _ chapters: [(words: [HeardWord], isWhole: Bool)], in locale: Locale
    ) -> [HeardTitle?] {
        TitleReader(locale: locale).titles(chapters)
    }
}
