import Foundation

/// A book from the catalogue next to what is known about the local one. It is not
/// a score: the user decides.
public struct MatchCandidate: Sendable, Identifiable {
    public let book: BookMetadata
    /// Catalogue minus local, in seconds. Within a minute it is just rounding.
    public private(set) var durationDifference: Double?
    /// The length that `durationDifference` is about, which may not be the one that the
    /// catalogue gives.
    public private(set) var duration: Double?
    /// Nil when either side does not say who narrates.
    public let hasSameNarrator: Bool?
    /// Once they were asked for.
    public private(set) var chapters: ChapterList?

    public var id: String { book.id }

    /// Judge the length by the chapters, which add up to the second. The length that the
    /// catalogue gives can be hours off.
    public mutating func add(_ list: ChapterList, for plan: BookPlan) {
        // One that is not out yet has a chapter without length.
        guard list.chapters.contains(where: { $0.duration > 0 }) else { return }
        chapters = list
        let difference = -list.alignment(with: plan.duration).difference
        durationDifference = difference
        duration = plan.duration + difference
    }

    /// Nil when the catalogue does not give a length. Editions differ in their credits.
    public var hasSameDuration: Bool? { durationDifference.map { abs($0) < 120 } }
}

public enum MetadataField: Sendable, CaseIterable {
    case title, author, narrator, series, genre, year, description, publisher
    /// With the ISBN, because both say which recording it is.
    case asin
}

extension BookPlan {
    /// The title without subtitle or notes in brackets, which make searches fail.
    public var suggestedQuery: MetadataQuery {
        let title = tags.title.map { title in
            let short = title.prefix { !":([".contains($0) }
                .trimmingCharacters(in: .whitespaces)
            return short.isEmpty ? title : short
        }
        return MetadataQuery(title: title, author: tags.artist)
    }

    public func compare(with book: BookMetadata) -> MatchCandidate {
        func words(_ name: String) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .split { !$0.isLetter }.joined(separator: " ")
        }
        var sameNarrator: Bool?
        if let local = tags.composer.map(words), !local.isEmpty, !book.narrators.isEmpty {
            sameNarrator = book.narrators.contains { local.contains(words($0)) }
        }
        return MatchCandidate(
            book: book, durationDifference: book.duration.map { $0 - duration }, duration: book.duration,
            hasSameNarrator: sameNarrator)
    }

    /// Copy the chosen fields. A field the catalogue does not have stays as it was.
    public mutating func apply(
        _ book: BookMetadata, fields: Set<MetadataField>, cover: CoverArt? = nil
    ) {
        func set(
            _ field: MetadataField, _ tag: WritableKeyPath<BookTags, String?>, _ value: String?
        ) {
            if fields.contains(field), let value, !value.isEmpty { tags[keyPath: tag] = value }
        }
        let subtitle = book.subtitle.map { ": \($0)" } ?? ""
        set(.title, \.title, book.title + subtitle)
        set(.title, \.album, book.title)
        set(.author, \.artist, book.authors.joined(separator: ", "))
        set(.author, \.albumArtist, book.authors.joined(separator: ", "))
        set(.narrator, \.composer, book.narrators.joined(separator: ", "))
        if fields.contains(.series), let series = book.series.first {
            tags.series = series.name
            // An old position would be wrong in another series.
            tags.seriesPosition = series.position
        }
        set(.genre, \.genre, book.genres.joined(separator: "; "))
        set(.year, \.year, book.year)
        set(.description, \.description, book.description)
        // Some players only show the comment, and an old one would contradict it.
        set(.description, \.comment, book.description)
        set(.publisher, \.publisher, book.publisher)
        if fields.contains(.asin) {
            // The one of another edition would contradict it.
            if let isbn = book.isbn {
                tags.isbn = isbn
            } else if tags.asin != nil, tags.asin != book.id {
                tags.isbn = nil
            }
            tags.asin = book.id
        }
        if let cover { setCover(cover, from: .audible) }
    }
}
