import ForgeEngine
import Foundation
import Observation

/// The folder where the user keeps EPUBs, whose tables of contents tell how the names of the
/// chapters are written. It is only read.
@MainActor @Observable
public final class EPUBFolder {
    /// Nil when there is none.
    public private(set) var name: String?
    /// It could not be reached the last time. Usually a disk that is not connected.
    public private(set) var isMissing = false

    @ObservationIgnored private var url: URL?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var shelf: Task<BookShelf?, Never>?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.data(forKey: "epubFolder") != nil {
            name = defaults.string(forKey: "epubFolderName")
        }
    }

    /// Returns whether the access to it can be kept.
    @discardableResult public func choose(_ url: URL) -> Bool {
        _ = url.startAccessingSecurityScopedResource()
        guard let bookmark = Bookmark.makeReadOnly(url) ?? (try? url.bookmarkData()) else {
            return false
        }
        turnOff()
        defaults.set(bookmark, forKey: "epubFolder")
        name = FileManager.default.displayName(atPath: url.path)
        defaults.set(name, forKey: "epubFolderName")
        self.url = url
        return true
    }

    public func turnOff() {
        for key in ["epubFolder", "epubFolderName"] { defaults.removeObject(forKey: key) }
        (name, url, shelf, isMissing) = (nil, nil, nil, false)
    }

    /// Read it again the next time that a book is looked for.
    public func refresh() { shelf = nil }

    /// The EPUBs of a book: the one that is in its own folder, or those of the EPUB folder with
    /// its title and author.
    public func editions(of item: BookItem) async -> [URL] {
        guard let plan = item.plan else { return [] }
        for part in item.parts where part.pathExtension.isEmpty || part.hasDirectoryPath {
            let own = await BookShelf.read(part)
            let editions = own.editions(of: plan.tags)
            if !editions.isEmpty { return editions }
            // Whatever its title says, it is with this audio and there is no other.
            if let only = own.only { return [only] }
        }
        return await shelf().editions(of: plan.tags)
    }

    private func shelf() async -> BookShelf {
        if shelf == nil, let bookmark = defaults.data(forKey: "epubFolder") {
            let known = url
            shelf = Task.detached(priority: .userInitiated) {
                func isThere(_ url: URL?) -> URL? {
                    url.flatMap { FileManager.default.isReadableFile(atPath: $0.path) ? $0 : nil }
                }
                guard let url = isThere(known) ?? isThere(Bookmark.resolve(bookmark)) else {
                    return nil
                }
                return await BookShelf.read(url)
            }
        }
        guard let shelf else { return BookShelf() }
        let result = await shelf.value
        isMissing = result == nil
        return result ?? BookShelf()
    }
}
