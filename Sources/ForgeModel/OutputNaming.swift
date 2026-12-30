import ForgeEngine
import Foundation

/// The same audio, chapters and tags in both. They only differ in the name.
public enum OutputFormat: String, CaseIterable, Sendable { case m4b, m4a }

public enum Subfolders: String, CaseIterable, Sendable {
    case none, author, authorTitle, authorSeriesTitle

    var tokens: [OutputNaming.Token] {
        switch self {
        case .none: []
        case .author: [.author]
        case .authorTitle: [.author, .title]
        case .authorSeriesTitle: [.author, .series, .title]
        }
    }
}

/// How finished books are called, from their details.
public struct OutputNaming: Equatable, Sendable {
    public enum Token: String, CaseIterable, Sendable {
        /// The short one.
        case title
        case fulltitle, author, narrator, series, number, year, genre, publisher, asin, isbn
    }

    public static let presets = [
        "{title}", "{author} - {title}", "{title} ({year})", "{series} {number} - {title}",
        "{author} - {series} {number} - {title}", "{title} [{narrator}]",
    ]

    /// Free text with the names of the tokens in braces. Each `/` ends the name of a folder.
    public var pattern = presets[0]
    public var subfolders = Subfolders.none
    public var format = OutputFormat.m4b

    public init() {}

    private static func parts(_ pattern: String) -> [String] {
        pattern.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    }

    private static func hasAnyToken(_ text: String) -> Bool {
        Token.allCases.contains { text.contains("{\($0.rawValue)}") }
    }

    /// Whether the name of the file has one. Without any, every book would have the same name.
    public static func hasToken(_ pattern: String) -> Bool {
        hasAnyToken(parts(pattern).last ?? "")
    }

    /// Something in braces that is not a token, and would stay in the name as it is.
    public static func unknownToken(_ pattern: String) -> String? {
        pattern.matches(of: /\{([^{}]*)\}/).first { Token(rawValue: String($0.1)) == nil }
            .map { String($0.0) }
    }

    /// Whether the pattern says the folders too, instead of `subfolders`.
    public static func hasFolders(_ pattern: String) -> Bool { pattern.contains("/") }

    /// Nil when it leaves nothing of the book: they would all be called the same.
    func name(for tags: BookTags) -> String? {
        let name = Self.clean(fill(Self.parts(pattern).last ?? "", Self.values(tags)))
        return name.isEmpty ? nil : name
    }

    /// Never empty, which would hide the file.
    func name(for tags: BookTags, title: String) -> String {
        let title = Self.clean(title)
        return name(for: tags) ?? (title.isEmpty ? "Audiobook" : title)
    }

    /// The folders inside the destination. The ones without a name are left out.
    func folders(for tags: BookTags) -> [String] {
        let values = Self.values(tags)
        guard Self.hasFolders(pattern) else { return subfolders.tokens.compactMap { values[$0] } }
        return Self.parts(pattern).dropLast().map { part in
            // One with only fixed text is the same for every book, on purpose.
            Self.clean(Self.hasAnyToken(part) ? fill(part, values) : part)
        }.filter { !$0.isEmpty }
    }

    /// Of an example, or of a book. Folders and name, with extension.
    public func path(for tags: BookTags, title: String) -> [String] {
        var tags = tags
        if Self.values(tags)[.title] == nil { tags.album = title }
        return folders(for: tags) + [name(for: tags, title: title) + "." + format.rawValue]
    }

    /// Each value is cleaned on its own, so that none can add a folder or leave it.
    private static func values(_ tags: BookTags) -> [Token: String] {
        var values: [Token: String] = [:]
        values[.title] = tags.album
        values[.fulltitle] = tags.title ?? tags.album
        values[.author] = tags.artist
        // The catalogue gives several, and the first one is the main one.
        values[.genre] = tags.genre?.split(separator: ";").first.map(String.init)
        values[.publisher] = tags.publisher
        values[.asin] = tags.asin
        values[.isbn] = tags.isbn
        values[.narrator] = tags.composer
        values[.series] = tags.series
        values[.number] = tags.seriesPosition
        values[.year] = tags.year?.firstMatch(of: /\d{4}/).map { String($0.output) }
        values = values.mapValues(clean).filter { !$0.value.isEmpty }
        // A number alone says nothing.
        if values[.series] == nil { values[.number] = nil }
        return values
    }

    /// Safe as one part of a path on any disk, including the ones shared with Windows.
    ///
    /// It works on scalars, as disks do: a mark next to `/` makes one character with it, which
    /// is not equal to `/` but still ends the name of a folder.
    static func clean(_ text: String) -> String {
        var name = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar {
            case "/", ":", "\\": name.append("-")
            case "?", "*", "\"", "<", ">", "|": break
            // Lines, and marks that change the direction of the text to disguise the extension.
            case "\u{2028}", "\u{2029}", "\u{061C}", "\u{200E}", "\u{200F}",
                "\u{202A}"..."\u{202E}", "\u{2066}"..."\u{2069}":
                break
            case _ where scalar.properties.generalCategory == .control: break
            default: name.append(scalar)
            }
        }
        let edges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "."))
        name = String.UnicodeScalarView(name.drop(while: edges.contains))
        // The limit is 255 bytes with the extension and the number of a repeated name.
        var ends = edges
        if String(name).utf8.count > 240 {
            ends.insert(charactersIn: "-–—_,([{")
            var whole = String(name)
            while whole.utf8.count > 240, whole.count > 1 { whole.removeLast() }
            name = whole.unicodeScalars
            // A single letter can have more marks than fit.
            while String(name).utf8.count > 240 { name.removeLast() }
        }
        while let last = name.last, ends.contains(last) { name.removeLast() }
        return String(name)
    }

    // MARK: Filling in

    private enum Piece {
        case text(Character)
        case value(String)
        case missing

        var isSeparator: Bool {
            if case .text(let character) = self {
                character.isWhitespace || "-–—_,.;·#&+~|".contains(character)
            } else {
                false
            }
        }

        func isOne(of characters: String) -> Bool {
            if case .text(let character) = self { characters.contains(character) } else { false }
        }
    }

    /// What surrounds a missing value goes with it: "Dune ({year})" becomes "Dune".
    private func fill(_ pattern: String, _ values: [Token: String]) -> String {
        var pieces: [Piece] = []
        var rest = Substring(pattern)
        while let match = rest.firstMatch(of: /\{([a-z]+)\}/) {
            pieces += rest[..<match.range.lowerBound].map(Piece.text)
            if let token = Token(rawValue: String(match.1)) {
                pieces.append(values[token].map(Piece.value) ?? .missing)
            } else {
                pieces += match.0.map(Piece.text)
            }
            rest = rest[match.range.upperBound...]
        }
        pieces += rest.map(Piece.text)

        let hasValue = pieces.contains { if case .value = $0 { true } else { false } }
        guard hasValue else { return "" }
        return withoutGaps(withoutEmptyBrackets(pieces)).map {
            switch $0 {
            case .text(let character): String(character)
            case .value(let value): value
            case .missing: ""
            }
        }.joined()
    }

    /// Brackets left without any value count as a missing one, with the words in them.
    private func withoutEmptyBrackets(_ pieces: [Piece]) -> [Piece] {
        var result: [Piece] = []
        var openings: [Int] = []
        for piece in pieces {
            result.append(piece)
            if piece.isOne(of: "([{") { openings.append(result.count - 1) }
            guard piece.isOne(of: ")]}"), let start = openings.popLast() else { continue }
            let inside = result[start...]
            let hasValue = inside.contains { if case .value = $0 { true } else { false } }
            let hasGap = inside.contains { if case .missing = $0 { true } else { false } }
            if hasGap, !hasValue { result.replaceSubrange(start..., with: [.missing]) }
        }
        return result
    }

    /// One separator stays between two values, and none at the ends.
    private func withoutGaps(_ pieces: [Piece]) -> [Piece] {
        var result: [Piece] = []
        /// The separator before a missing value, in case there is none after it.
        var dropped: [Piece] = []
        var isAfterGap = false
        for piece in pieces {
            if case .missing = piece {
                var separator: [Piece] = []
                while let last = result.last, last.isSeparator {
                    separator.insert(last, at: 0)
                    result.removeLast()
                }
                if dropped.isEmpty { dropped = separator }
                isAfterGap = true
            } else if piece.isSeparator {
                if !isAfterGap || !(result.last?.isOne(of: "([{") ?? true) { result.append(piece) }
            } else {
                if isAfterGap, let last = result.last, !last.isSeparator,
                    !last.isOne(of: "([{"), !piece.isOne(of: ")]}")
                {
                    result += dropped
                }
                result.append(piece)
                dropped = []
                isAfterGap = false
            }
        }
        while isAfterGap, let last = result.last, last.isSeparator { result.removeLast() }
        return result
    }
}

/// Whether a file is there under any way to write its name. Two books whose names differ
/// in case would be one on another disk.
struct DiskNames {
    private var folders: [String: [String]] = [:]
    private var areExact: [URL: Bool] = [:]

    static func key(_ name: String) -> String { DiskName.key(name) }

    /// `path` is made of parts, below `base`.
    mutating func contains(_ path: [String], in base: URL) -> Bool {
        let file = path.reduce(base) { $0.appending(path: $1, directoryHint: .notDirectory) }
        if FileManager.default.fileExists(atPath: file.path) { return true }
        // Most disks already ignore case, and reading a large folder of another computer
        // takes long.
        let isExact =
            areExact[base]
            ?? (try? base.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                .volumeSupportsCaseSensitiveNames) ?? false
        areExact[base] = isExact
        return isExact && containsSimilar(path, in: base)
    }

    mutating func containsSimilar(_ path: [String], in base: URL) -> Bool {
        var found = [base.path]
        for part in path {
            var next: [String] = []
            for folder in found {
                let names =
                    folders[folder]
                    ?? (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                folders[folder] = names
                next += names.filter { Self.key($0) == Self.key(part) }.map { "\(folder)/\($0)" }
            }
            found = next
        }
        return !found.isEmpty
    }
}
