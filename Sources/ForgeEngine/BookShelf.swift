import Foundation

/// The EPUBs of a folder, to find the one of an audiobook by the title and author that each
/// one has inside. They are only read.
public struct BookShelf: Sendable {
    private struct Volume: Sendable {
        let url: URL
        let book: BookMetadata
    }

    private let volumes: [Volume]
    /// When there is just one.
    public var only: URL? { volumes.count == 1 ? volumes[0].url : nil }

    public init() { volumes = [] }

    private init(volumes: [Volume]) { self.volumes = volumes }

    /// More than anybody has, but not a whole disk.
    static let maximum = 20_000

    /// Look in the folder and in those inside it.
    @concurrent
    public static func read(_ folder: URL) async -> BookShelf {
        let files = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var volumes: [Volume] = []
        while !Task.isCancelled, volumes.count < maximum, let url = files?.nextObject() as? URL {
            guard url.pathExtension.lowercased() == "epub", let book = EPUB.details(of: url) else {
                continue
            }
            volumes.append(Volume(url: url, book: book))
        }
        return BookShelf(volumes: volumes.sorted { $0.url.path < $1.url.path })
    }

    /// The ones of that book. More than one when there are several editions.
    public func editions(of tags: BookTags) -> [URL] {
        guard let title = tags.title else { return [] }
        return volumes.filter { volume in
            guard volume.book.hasTitle(title) || tags.album.map(volume.book.hasTitle) == true else {
                return false
            }
            // Many books share a short title.
            let people = [tags.artist, tags.albumArtist].compactMap(\.self)
            return people.isEmpty || volume.book.authors.isEmpty
                || people.contains(where: volume.book.hasAuthor)
        }.map(\.url)
    }
}
