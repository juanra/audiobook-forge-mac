import CryptoKit
import ForgeEngine
import Foundation

/// A book of the list as it is kept on disk.
struct SavedBook: Codable, Sendable {
    struct Part: Codable, Sendable {
        var url: URL
        var bookmark: Data?
    }

    var version = 1
    var id: UUID
    var position: Int
    var parts: [Part]
    var asOneBook: Bool
    var customName: String?
    var quality: ConversionQuality
    var savesInPlace: Bool
    var isOutdated: Bool
    var fingerprint: Fingerprint
    var ended: Date?
    /// Without their covers, which are files of their own.
    var plan: BookPlan?
    var original: BookPlan?
    var cover: String?
    var originalCover: String?
    var hasUnconvertedEdits: Bool
    var outcome: BookItem.Outcome?
    var failure: Failure?
    /// Not in the lists of the first versions.
    var folderBookmark: Data?
    var evensVolume: Bool?
    var evensByDefault: Bool?
    var isFromLibrary: Bool?
    /// The version of the reader that made the plan. Without it, the first one.
    var reader: Int?
    var lookup: BookItem.Lookup?
    var completion: BookItem.Completion?
    /// The version of `SilenceFit` that looked for its chapters. Without it, none did.
    var chapterReader: Int?
    /// Not in the lists from before the app knew about ISBNs.
    var hasAskedISBN: Bool?
    /// The user chose not to touch the original. Not in the lists from before the setting.
    var savesCopy: Bool?
    /// Only of the books with a template of their own.
    var namePattern: String?

    var isConsistent: Bool {
        version == 1 && !parts.isEmpty && (plan == nil) == (original == nil)
            && plan?.isConsistent != false && original?.isConsistent != false
    }
}

/// Size and date of some files, enough to notice that they changed.
struct Fingerprint: Codable, Equatable, Sendable {
    struct Mark: Codable, Equatable, Sendable {
        var size: Int
        /// In whole seconds: some disks do not keep more.
        var modified: Int
    }

    var marks: [String: Mark] = [:]

    init() {}

    init(_ files: [URL]) {
        for file in files {
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            guard let attributes, let date = attributes[.modificationDate] as? Date else {
                continue
            }
            marks[file.path] = Mark(
                size: attributes[.size] as? Int ?? 0,
                modified: Int(date.timeIntervalSince1970.rounded(.down)))
        }
    }

    func moved(from old: URL, to new: URL) -> Fingerprint {
        var result = self
        result.marks = Dictionary(
            marks.map { path, mark in
                (path.path(below: old.path).map { new.path + $0 } ?? path, mark)
            }, uniquingKeysWith: { first, _ in first })
        return result
    }
}

/// Keeps the list between launches: one file per book, so that damage to one never reaches
/// the others, and each cover once.
public struct QueueStore: Sendable {
    let folder: URL

    public init(folder: URL) { self.folder = folder }

    public static let standard = QueueStore(
        folder: URL.applicationSupportDirectory.appending(
            path: "\(Bundle.main.bundleIdentifier ?? "AudiobookForge")/Queue",
            directoryHint: .isDirectory))

    /// Not in the same folder, where every file is a book of the list.
    var history: URL { folder.deletingLastPathComponent().appending(path: "Converted.json") }

    private var covers: URL { folder.appending(path: "Covers", directoryHint: .isDirectory) }
    private var damaged: URL { folder.appending(path: "Damaged", directoryHint: .isDirectory) }

    private func file(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).json") }

    func save(_ book: SavedBook) throws {
        var book = book
        try FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
        book.cover = try book.plan?.cover.map(keep)
        book.originalCover = try book.original?.cover.map(keep)
        let source = book.plan?.coverSource
        book.plan?.setCover(nil, from: source)
        book.original?.setCover(nil, from: nil)
        try JSONEncoder().encode(book).write(to: file(book.id), options: .atomic)
    }

    func remove(_ id: UUID) throws {
        do {
            try FileManager.default.removeItem(at: file(id))
        } catch CocoaError.fileNoSuchFile {}
    }

    private func keep(_ cover: CoverArt) throws -> String {
        let name = SHA256.hash(data: cover.data).map { String(format: "%02x", $0) }.joined()
        let file = covers.appending(path: name)
        if !FileManager.default.fileExists(atPath: file.path) {
            try cover.data.write(to: file, options: .atomic)
        }
        return name
    }

    /// Every book that can be read, in order. The others are set aside, not deleted.
    func load() -> (books: [SavedBook], damaged: Int) {
        let files = FileManager.default
        let found =
            (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var books: [SavedBook] = []
        var failures = 0
        for file in found where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
                var book = try? JSONDecoder().decode(SavedBook.self, from: data), book.isConsistent,
                // A copy made by hand would be the same book twice.
                file.deletingPathExtension().lastPathComponent == book.id.uuidString
            {
                let source = book.plan?.coverSource
                book.plan?.setCover(cover(book.cover), from: source)
                book.original?.setCover(cover(book.originalCover), from: nil)
                books.append(book)
            } else {
                failures += 1
                try? files.createDirectory(at: damaged, withIntermediateDirectories: true)
                let place = damaged.appending(path: file.lastPathComponent)
                try? files.removeItem(at: place)
                try? files.moveItem(at: file, to: place)
            }
        }
        // Those of books that are gone, or that were changed. Not while one waits to be fixed.
        if failures == 0, !files.fileExists(atPath: damaged.path) {
            let used = Set(books.flatMap { [$0.cover, $0.originalCover] }.compactMap(\.self))
            for name in (try? files.contentsOfDirectory(atPath: covers.path)) ?? []
            where !used.contains(name) { try? files.removeItem(at: covers.appending(path: name)) }
        }
        return (books.sorted { $0.position < $1.position }, failures)
    }

    private func cover(_ name: String?) -> CoverArt? {
        // The name comes from a file, so it must not lead anywhere else.
        guard let name, name.wholeMatch(of: /[0-9a-f]{64}/) != nil else { return nil }
        return (try? Data(contentsOf: covers.appending(path: name))).flatMap(CoverArt.init)
    }
}

extension URL {
    /// The one real path of something that exists, whatever links lead to it. Two ways to
    /// write a path would make a book look like another one.
    var canonical: URL {
        let values = try? resourceValues(forKeys: [.canonicalPathKey, .isDirectoryKey])
        guard let path = values?.canonicalPath else { return standardizedFileURL }
        return URL(
            filePath: path,
            directoryHint: values?.isDirectory == true ? .isDirectory : .notDirectory)
    }
}

/// Lasting access to a folder that the user chose.
enum Bookmark {
    static func make(_ url: URL) -> Data? {
        // Without a sandbox there is no scope to ask for.
        (try? url.bookmarkData(options: .withSecurityScope)) ?? makeReadOnly(url)
            ?? (try? url.bookmarkData())
    }

    static func makeReadOnly(_ url: URL) -> Data? {
        try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
    }

    /// Where it is now, with access to it. It never mounts a disk or asks anything.
    static func resolve(_ bookmark: Data) -> URL? {
        var isStale = false
        let quiet: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        let url =
            (try? URL(
                resolvingBookmarkData: bookmark, options: quiet.union(.withSecurityScope),
                bookmarkDataIsStale: &isStale))
            ?? (try? URL(
                resolvingBookmarkData: bookmark, options: quiet, bookmarkDataIsStale: &isStale))
        _ = url?.startAccessingSecurityScopedResource()
        return url
    }
}
