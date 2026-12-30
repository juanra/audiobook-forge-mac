import Foundation

/// What the name of a folder or file says about the book.
public struct BookName: Sendable, Equatable, Codable {
    public let author: String?
    public let title: String
    /// The details that no tag had. The album is then the title of the file, or this one.
    public internal(set) var used: Set<Use> = []

    public enum Use: String, Sendable, Codable { case title, album, author }

    init(author: String?, title: String) {
        self.author = author
        self.title = title
    }

    /// `Author_One,_Author_Two_-_Title_of_the_Book`. Nil for any other name: with spaces,
    /// "A - B" can be either way round.
    init?(underscored name: String) {
        guard !name.contains(" "), let dash = name.range(of: "_-_") else { return nil }
        func words(_ text: Substring) -> String {
            text.split(separator: "_").joined(separator: " ")
        }
        let author = words(name[..<dash.lowerBound])
        let title = words(name[dash.upperBound...])
        guard !author.isEmpty, !title.isEmpty else { return nil }
        self.init(author: author, title: title)
    }
}

/// Names of chapters that only say their place.
enum GenericTitle {
    private static let words: Set = [
        "chapter", "track", "part", "section", "disc", "disk", "cd", "file", "side", "book",
        "capitulo", "pista", "parte", "seccion", "disco", "chapitre", "piste", "partie",
        "kapitel", "teil", "abschnitt", "capitolo", "traccia", "faixa", "audio",
    ]
    private static let edges: Set = [
        "intro", "introduction", "outro", "opening", "closing", "end", "credits", "opening credits",
        "end credits", "closing credits", "untitled",
    ]

    /// "7", "Chapter 7", "Part 2 Chapter 7". With letters after it, it says something.
    static func isNumber(_ title: String) -> Bool {
        // "track01" is two.
        let parts = plain(title).replacing(/([a-z])([0-9])/) { "\($0.1) \($0.2)" }
            .split(separator: " ").map(String.init)
        let joined = parts.joined()
        if joined.wholeMatch(of: /(第)?[0-9]+(章|話|集|장|화)?/) != nil { return true }
        return parts.contains(where: isOrdinal)
            && parts.allSatisfy { isOrdinal($0) || words.contains($0) }
    }

    /// It can be next to numbers without the list saying more.
    static func isEdge(_ title: String) -> Bool { edges.contains(plain(title)) }

    private static func isOrdinal(_ word: String) -> Bool {
        // "I" to "XXXIX", in a word that can be nothing else.
        word.allSatisfy(\.isNumber) || word.wholeMatch(of: /x{0,3}(ix|iv|v?i{0,3})/) != nil
            || numbers.contains(word)
    }

    private static let numbers: Set = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
        "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
        "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
    ]

    /// Lowercase words, without accents or punctuation.
    static func plain(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil
        )
        .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
}
