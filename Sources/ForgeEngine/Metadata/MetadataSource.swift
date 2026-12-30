import Foundation

/// An online catalogue of audiobooks. Nothing outside its implementation knows
/// which one it is, so that it can be replaced.
public protocol MetadataSource: Sendable {
    /// Books that may match, in the catalogue's own order.
    func search(_ query: MetadataQuery) async throws -> SearchResults
    func book(id: String) async throws -> BookMetadata
    func chapters(id: String) async throws -> ChapterList
    func cover(of book: BookMetadata) async throws -> CoverArt?
}

/// The only information that leaves the Mac, besides a book identifier.
public struct MetadataQuery: Sendable, Equatable {
    public var title: String?
    public var author: String?

    public init(title: String?, author: String?) {
        self.title = title
        self.author = author
    }
}

public struct SearchResults: Sendable {
    public var books: [BookMetadata]
    /// Matches the catalogue listed but could not describe.
    public var unavailable: [String]
}

public struct BookMetadata: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var authors: [String]
    public var narrators: [String]
    public var publisher: String?
    public var year: String?
    public var language: String?
    /// In seconds. Catalogues usually round it to the minute.
    public var duration: Double?
    /// As the catalogue words it, such as "unabridged" or "abridged".
    public var edition: String?
    public var series: [Series]
    public var genres: [String]
    /// Plain text.
    public var description: String?
    public var coverURL: URL?
    public var isbn: String?

    public struct Series: Sendable, Equatable {
        public var name: String
        public var position: String?
    }
}

public struct ChapterList: Sendable, Equatable {
    public var chapters: [Chapter]
    /// Whether the catalogue vouches for the positions.
    public var isAccurate: Bool
    /// What the shop adds before and after the publisher's recording, in seconds. It is
    /// counted in the first and last chapters.
    public var intro = 0.0
    public var outro = 0.0

    public struct Chapter: Sendable, Equatable {
        public var title: String
        /// In seconds.
        public var duration: Double
    }
}

public enum MetadataError: Error, Equatable {
    /// There is no connection, or the service's address cannot be reached.
    case offline
    /// The service exists but did not answer properly.
    case unavailable(status: Int?)
    case notFound(id: String)
    case rateLimited(retryAfter: Duration?)
    case invalidID(String)
    case emptyQuery
    case unexpectedResponse

    /// Asking again later may work.
    public var isTemporary: Bool {
        switch self {
        case .offline, .rateLimited, .unavailable(nil): true
        case .unavailable(let status?): status == 408 || status >= 500
        case .notFound, .invalidID, .emptyQuery, .unexpectedResponse: false
        }
    }
}

extension MetadataError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .offline: "There is no connection to the metadata service"
        case .unavailable(let status):
            "The metadata service is not answering" + (status.map { " (HTTP \($0))" } ?? "")
        case .notFound(let id): "\(id) is not in the catalogue of this region"
        case .rateLimited(let wait):
            "Too many requests to the metadata service"
                + (wait.map { ". Try again in \($0.components.seconds) s" } ?? "")
        case .invalidID(let id): "\"\(id)\" is not a valid book identifier"
        case .emptyQuery: "A title or an author is needed to search"
        case .unexpectedResponse: "The metadata service sent an answer that cannot be read"
        }
    }
}
