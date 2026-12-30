import Foundation

/// Audible's catalogue search to find books, and Audnexus to describe them.
///
/// The app is not affiliated with either. The data stays theirs, under their terms, so
/// requests are limited and the answers are kept for days. See `docs/design.md`.
public struct AudnexusSource: MetadataSource {
    public enum Region: String, Sendable, CaseIterable {
        case us, ca, uk, au, fr, de, jp, it, `in`, es

        var shop: String {
            switch self {
            case .us: "audible.com"
            case .uk: "audible.co.uk"
            case .au: "audible.com.au"
            case .jp: "audible.co.jp"
            default: "audible.\(rawValue)"
            }
        }
        var audibleHost: String { "api.\(shop)" }
    }

    public let region: Region
    private let web: WebClient

    /// The limit is for the whole program, however many books are looked up.
    private static let limiter = RateLimiter(perMinute: 100)

    public init(region: Region = .us, cache: ResponseCache? = .standard) {
        self.region = region
        web = WebClient(limiter: Self.limiter, cache: cache)
    }

    init(region: Region = .us, web: WebClient) {
        self.region = region
        self.web = web
    }

    public func search(_ query: MetadataQuery) async throws -> SearchResults {
        let terms = [("title", query.title), ("author", query.author)].compactMap { name, value in
            value.flatMap { $0.isEmpty ? nil : URLQueryItem(name: name, value: $0) }
        }
        guard !terms.isEmpty else { throw MetadataError.emptyQuery }

        let found: AudibleSearch = try await web.get(
            region.audibleHost, "/1.0/catalog/products",
            [
                // Podcasts come mixed in, sometimes before any book.
                URLQueryItem(name: "num_results", value: "50"),
                URLQueryItem(name: "response_groups", value: "product_attrs"),
                URLQueryItem(name: "products_sort_by", value: "Relevance"),
            ] + terms, id: "")
        var results = SearchResults(books: [], unavailable: [])
        for product in found.products.filter({ $0.content_type != "Podcast" }).prefix(10) {
            try Task.checkCancellation()
            do {
                results.books.append(try await book(id: product.asin))
            } catch MetadataError.notFound, MetadataError.unexpectedResponse,
                MetadataError.invalidID
            {
                results.unavailable.append(product.asin)
            }
        }
        return results
    }

    public func book(id: String) async throws -> BookMetadata {
        let book: AudnexusBook = try await web.get(
            "api.audnex.us", "/books/\(try valid(id))", [regionItem], id: id)
        return book.metadata
    }

    public func chapters(id: String) async throws -> ChapterList {
        let list: AudnexusChapters = try await web.get(
            "api.audnex.us", "/books/\(try valid(id))/chapters", [regionItem], id: id)
        // With one length wrong, the times of all that follow are too.
        guard list.chapters.allSatisfy({ ($0.lengthMs / 1000).isPlausibleLength }) else {
            throw MetadataError.unexpectedResponse
        }
        // They are part of the first and the last chapter, so they cannot be longer.
        func part(_ milliseconds: Double?, of chapter: Double?) -> Double {
            guard let seconds = milliseconds.map({ $0 / 1000 })?.plausibleLength, let chapter,
                seconds * 1000 <= chapter
            else { return 0 }
            return seconds
        }
        return ChapterList(
            chapters: list.chapters.map {
                ChapterList.Chapter(title: $0.title, duration: $0.lengthMs / 1000)
            }, isAccurate: list.isAccurate ?? false,
            intro: part(list.brandIntroDurationMs, of: list.chapters.first?.lengthMs),
            outro: part(list.brandOutroDurationMs, of: list.chapters.last?.lengthMs))
    }

    public func cover(of book: BookMetadata) async throws -> CoverArt? {
        guard let url = book.coverURL else { return nil }
        guard url.scheme == "https", let cover = CoverArt(data: try await web.data(url, id: book.id))
        else { throw MetadataError.unexpectedResponse }
        return cover
    }

    private var regionItem: URLQueryItem { URLQueryItem(name: "region", value: region.rawValue) }

    /// Identifiers end up in a URL path, so accept nothing else.
    private func valid(_ id: String) throws -> String {
        guard id.wholeMatch(of: /[A-Z0-9]{10}/) != nil else { throw MetadataError.invalidID(id) }
        return id
    }
}

// MARK: Answers

private struct AudibleSearch: Decodable {
    struct Product: Decodable {
        let asin: String
        let content_type: String?
    }
    let products: [Product]
}

private struct AudnexusChapters: Decodable {
    struct Chapter: Decodable {
        let title: String
        let lengthMs: Double
    }
    let chapters: [Chapter]
    let isAccurate: Bool?
    let brandIntroDurationMs: Double?
    let brandOutroDurationMs: Double?
}

private struct AudnexusBook: Decodable {
    struct Person: Decodable { let name: String }
    struct Genre: Decodable {
        let name: String
        let type: String?
    }
    struct Series: Decodable {
        let name: String
        let position: String?
    }
    let asin: String
    let title: String
    let subtitle: String?
    let authors: [Person]?
    let narrators: [Person]?
    let publisherName: String?
    let releaseDate: String?
    let language: String?
    let runtimeLengthMin: Double?
    let formatType: String?
    let genres: [Genre]?
    let seriesPrimary: Series?
    let seriesSecondary: Series?
    let summary: String?
    let image: String?
    let isbn: String?

    var metadata: BookMetadata {
        BookMetadata(
            id: asin, title: title, subtitle: subtitle,
            authors: onlyAuthors(authors?.map(\.name) ?? []),
            narrators: narrators?.map(\.name) ?? [],
            publisher: publisherName, year: releaseDate.map { String($0.prefix(4)) },
            language: language, duration: runtimeLengthMin.flatMap { ($0 * 60).plausibleLength },
            edition: formatType,
            series: [seriesPrimary, seriesSecondary].compactMap { series in
                series.map {
                    BookMetadata.Series(
                        name: $0.name,
                        // "Book 3" and "3" are both in use.
                        position: $0.position.map { position in
                            position.firstMatch(of: /\d+(?:\.\d+)?/).map { String($0.0) }
                                ?? position
                        })
                }
            },
            genres: genres?.filter { $0.type == "genre" }.map(\.name) ?? [],
            description: summary.map(plainText), coverURL: image.flatMap(URL.init(string:)),
            // Empty when it does not know it.
            isbn: isbn.flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// The catalogue lists everyone who contributed as an author, with what they did after
/// a dash: "Ken Liu - translator". Someone without a dash wrote the book.
func onlyAuthors(_ names: [String]) -> [String] {
    let people = names.map { $0.split(separator: /\ [-–—]\ /, maxSplits: 1).map(String.init) }
    let authors = people.filter { $0.count == 1 }
    // A collection may only have an editor, which is better than nobody.
    return (authors.isEmpty ? people : authors).compactMap(\.first)
}

/// Summaries are HTML with a handful of tags and entities.
func plainText(_ html: String) -> String {
    var text = html.replacing(/(?i)<br\s*\/?>|<\/p>|<\/li>/, with: "\n")
    text = text.replacing(/<[^>]+>/, with: "")
    for (entity, character) in [
        ("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"),
        ("&gt;", ">"), ("&amp;", "&"),
    ] {
        text = text.replacing(entity, with: character)
    }
    text = text.replacing(/[ \t]*\n[ \t]*/, with: "\n").replacing(/\n{3,}/, with: "\n\n")
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}
