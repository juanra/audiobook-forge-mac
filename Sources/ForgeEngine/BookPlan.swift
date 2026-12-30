import Foundation
import ImageIO

/// Everything needed to build one audiobook. Analysis fills it in, the user may
/// edit any of it, and `BookConverter` executes it as it stands.
///
/// The book is one flat list of chapters, and each chapter is made of pieces of files.
/// Its order and its exclusions apply to the audio itself, not only to the marks:
/// what the list shows is what will be heard. Files are never edited; to move or
/// exclude a whole file, move or exclude its chapters.
///
/// The list can come from several sources, see `ChapterOption`. Each one keeps its own
/// version of the list, so that changing the source never loses what was edited.
public struct BookPlan: Sendable, Codable {
    public let folder: URL
    /// The files found, in their original order.
    public let files: [SourceFile]
    /// In playback order. Together they cover all the audio of every file.
    public var chapters: [PlannedChapter]
    public var tags: BookTags
    public private(set) var cover: CoverArt?
    /// Nil when it came with the files, or in plans saved before it was kept.
    public internal(set) var coverSource: CoverSource?
    /// Subfolders with audio that is not part of this book.
    public let ignoredFolders: [URL]
    /// Where the chapters can come from.
    public internal(set) var options: [ChapterOption]
    /// The one in use.
    public internal(set) var source: ChapterSource
    /// The list file that was used without asking, because it fits the audio exactly.
    public internal(set) var automaticSource: ChapterSource?
    /// List files in the folder that could not be read or are for other files.
    public internal(set) var unusableLists: [URL]
    /// What the name of the folder says. Nil in plans saved by the first versions.
    public internal(set) var name: BookName?
    /// The lists of the sources not in use that the user had edited.
    var edited: [ChapterSource: [PlannedChapter]] = [:]

    init(
        folder: URL, files: [SourceFile], chapters: [PlannedChapter], tags: BookTags = BookTags(),
        cover: CoverArt? = nil, ignoredFolders: [URL] = [], options: [ChapterOption] = [],
        source: ChapterSource = .fileNames, unusableLists: [URL] = []
    ) {
        self.folder = folder
        self.files = files
        self.chapters = chapters
        self.tags = tags
        self.cover = cover
        self.ignoredFolders = ignoredFolders
        self.options = options
        self.source = source
        self.unusableLists = unusableLists
    }

    /// Every change says where the new one comes from.
    public mutating func setCover(_ cover: CoverArt?, from source: CoverSource?) {
        self.cover = cover
        coverSource = source
    }

    public var includedChapters: [PlannedChapter] { chapters.filter(\.isIncluded) }

    /// Length of the book as planned, in seconds.
    public var duration: Double { includedChapters.reduce(0) { $0 + $1.duration } }

    /// The files that a chapter takes its audio from, in order.
    public func files(of chapter: PlannedChapter) -> [SourceFile] {
        chapter.pieces.compactMap { piece in files.first { $0.id == piece.file } }
    }
}

public struct SourceFile: Sendable, Identifiable, Codable {
    public let id: UUID
    public let url: URL
    /// The title the file gives itself.
    public let title: String?
    public let content: Content

    public enum Content: Sendable, Codable {
        case readable(AudioInfo)
        /// Such a file gets one empty chapter. Converting fails while it is included:
        /// leaving a part of the book out has to be the user's decision.
        case unreadable(reason: String)
    }

    public var audio: AudioInfo? {
        if case .readable(let info) = content { info } else { nil }
    }
}

public struct PlannedChapter: Sendable, Identifiable, Equatable, Codable {
    public let id: UUID
    /// The audio it covers, in playback order. Usually one, but a chapter can begin in a
    /// file and end in the next one. To join two chapters, put the pieces together.
    public var pieces: [Piece]
    public var title: String
    public var isIncluded: Bool

    public struct Piece: Sendable, Hashable, Codable {
        public var file: SourceFile.ID
        /// In seconds.
        public var range: Range<Double>
        public var duration: Double { range.upperBound - range.lowerBound }

        public init(file: SourceFile.ID, range: Range<Double>) {
            self.file = file
            self.range = range
        }
    }

    public var duration: Double { pieces.reduce(0) { $0 + $1.duration } }

    public init(id: UUID = UUID(), pieces: [Piece], title: String, isIncluded: Bool = true) {
        self.id = id
        self.pieces = pieces
        self.title = title
        self.isIncluded = isIncluded
    }

    public init(
        id: UUID = UUID(), file: SourceFile.ID, range: Range<Double>, title: String,
        isIncluded: Bool = true
    ) {
        self.init(
            id: id, pieces: [Piece(file: file, range: range)], title: title, isIncluded: isIncluded)
    }
}

public struct AudioInfo: Sendable, Equatable, Codable {
    public var codec: Codec
    /// Measured from the audio itself, not taken from a header estimate.
    public var duration: Double
    public var sampleRate: Double
    public var channels: Int
    /// Average, in bits per second.
    public var bitRate: Int

    public enum Codec: Sendable, Equatable, Codable {
        case aacLC
        case lossy
        case lossless
    }
}

public struct BookTags: Sendable, Equatable, Codable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    /// Audiobook players show the composer as the narrator.
    public var composer: String?
    public var genre: String?
    public var year: String?
    public var comment: String?
    /// The publisher's summary.
    public var description: String?
    public var publisher: String?
    /// Audible's identifier for the book.
    public var asin: String?
    /// Of the audiobook, which is not the one of the printed book.
    public var isbn: String?
    public var series: String?
    /// Place in the series, usually a number such as "2" or "1.5".
    public var seriesPosition: String?

    public init() {}
}

public enum CoverSource: String, Sendable, Codable {
    case files, audible, apple, libro, user

    public static let online = [CoverSource.audible, .apple, .libro]
}

public struct CoverArt: Sendable, Equatable, Codable {
    public let data: Data
    public let format: Format

    public enum Format: Sendable, Codable { case jpeg, png }

    /// Fails when the data is neither JPEG nor PNG, the two formats M4B players accept.
    public init?(data: Data) {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            format = .jpeg
        } else if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            format = .png
        } else {
            return nil
        }
        self.data = data
    }

    /// Nil when the image cannot be read.
    public var pixels: (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height)
    }

    /// False when either cannot be read: what is there stays.
    public func isLarger(than other: CoverArt) -> Bool {
        guard let new = pixels, let old = other.pixels else { return false }
        return new.width * new.height > old.width * old.height
    }
}
