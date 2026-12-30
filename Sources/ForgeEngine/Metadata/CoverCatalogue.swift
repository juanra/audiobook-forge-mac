import Foundation

/// Other places with covers of audiobooks, for when the one of Audible is missing or wrong.
/// Neither needs an account.
public struct CoverCatalogue: Sendable {
    private let country: String
    private let web: WebClient

    /// Apple allows about 20 searches in a minute, and each one is followed by its image.
    private static let limiter = RateLimiter(perMinute: 40)

    public init(region: AudnexusSource.Region = .us, cache: ResponseCache? = .standard) {
        self.init(region: region, web: WebClient(limiter: Self.limiter, cache: cache))
    }

    init(region: AudnexusSource.Region = .us, web: WebClient) {
        country = region == .uk ? "gb" : region.rawValue
        self.web = web
    }

    /// Nil when it does not have the audiobook. Only its title and author are sent.
    public func apple(_ book: BookPlan) async throws -> CoverArt? {
        let query = book.suggestedQuery
        guard let title = query.title, !title.isEmpty else { return nil }
        let term = [title, query.author].compactMap(\.self).joined(separator: " ")
        let found: AppleSearch = try await web.get(
            "itunes.apple.com", "/search",
            [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "media", value: "audiobook"),
                URLQueryItem(name: "entity", value: "audiobook"),
                URLQueryItem(name: "country", value: country),
                URLQueryItem(name: "limit", value: "10"),
            ])
        // The first ones can be other books of the same author.
        let match = found.results.first {
            Self.isTitle($0.collectionName, title) && Self.isAuthor($0.artistName, query.author)
        }
        guard let small = match?.artworkUrl100, small.scheme == "https",
            small.host()?.hasSuffix(".mzstatic.com") == true
        else { return nil }
        // The last part is the size. It is never enlarged, and some are 5000 pixels wide.
        return try await image(
            small.deletingLastPathComponent().appending(path: "3000x3000bb.jpg"))
    }

    /// Nil when it does not have the audiobook. Only the ISBN is sent.
    public func libro(isbn: String) async throws -> CoverArt? {
        let isbn = isbn.filter { $0 != "-" && $0 != " " }
        guard isbn.wholeMatch(of: /[0-9]{13}/) != nil else { return nil }
        do {
            return try await image(URL(string: "https://covers.libro.fm/\(isbn)_1120.jpg")!)
        } catch MetadataError.notFound, MetadataError.unavailable(status: 403) {
            // Its answer for the ones it does not have.
            return nil
        }
    }

    private func image(_ url: URL) async throws -> CoverArt {
        guard let cover = CoverArt(data: try await web.data(url)) else {
            throw MetadataError.unexpectedResponse
        }
        return cover
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The same title, whatever subtitle or note follows it.
    private static func isTitle(_ name: String, _ title: String) -> Bool {
        let (name, title) = (name.replacing(" - ", with: ": "), title.replacing(" - ", with: ": "))
        func short(_ text: String) -> [String] { words(String(text.prefix { !":([".contains($0) })) }
        return !short(title).isEmpty && short(name) == short(title)
    }

    /// By a surname, because the rest is written in many ways.
    private static func isAuthor(_ names: String, _ author: String?) -> Bool {
        let surnames = (author ?? "").split(whereSeparator: { ",&;".contains($0) })
            .compactMap { words(String($0)).last }
        return surnames.isEmpty || !Set(surnames).isDisjoint(with: words(names))
    }
}

private struct AppleSearch: Decodable {
    struct Book: Decodable {
        let collectionName: String
        let artistName: String
        let artworkUrl100: URL?
    }
    let results: [Book]
}
