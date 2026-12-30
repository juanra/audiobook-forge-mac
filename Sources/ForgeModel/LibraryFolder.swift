import ForgeEngine
import Foundation
import Observation

/// The folder where the user keeps the books. The app looks in it for those that are not
/// converted and offers them. It never writes there, nor adds anything by itself.
@MainActor @Observable
public final class LibraryFolder {
    public enum State: Equatable {
        case idle
        /// With the folders listed so far.
        case looking(Int)
        /// Usually a disk that is not connected. What was found before stays.
        case notConnected
        case unreadable
    }

    public private(set) var state = State.idle
    /// Nil when there is none.
    public private(set) var name: String?
    /// Nil until it is reached for the first time.
    public private(set) var url: URL?
    /// Folders inside it that could not be listed the last time.
    public private(set) var unreadable = 0
    /// False until a search gets to the end.
    public private(set) var isComplete = false
    /// Whether there is any book in it at all, converted or not.
    public var isEmpty: Bool { found.isEmpty }
    private var found: [LibraryBook] = [] {
        didSet {
            let signatures = Dictionary(grouping: found.compactMap(\.signature)) { $0 }
            repeated = Set(signatures.filter { $1.count > 1 }.keys)
        }
    }
    /// Those of more than one book, which only tell that a book is known in its own place.
    private var repeated: Set<BookSignature> = []

    @ObservationIgnored private let queue: BookQueue
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var work: Task<Void, Never>?

    public init(queue: BookQueue, defaults: UserDefaults = .standard) {
        self.queue = queue
        self.defaults = defaults
        if defaults.data(forKey: "library") != nil { name = defaults.string(forKey: "libraryName") }
    }

    /// Not converted, not in the list and not dismissed.
    public var offered: [LibraryBook] {
        let parts = Set(queue.items.flatMap(\.parts).map(\.path))
        let joined = queue.items.filter(\.asOneBook).flatMap(\.parts).map(\.path)
        return found.filter { book in
            !isConverted(book) && !isDismissed(book)
                && !parts.contains(book.url.path)
                && !joined.contains { book.url.path.path(below: $0) != nil }
        }
    }

    public var isLooking: Bool { if case .looking = state { true } else { false } }

    /// Whether there is anything to say without being asked.
    public var hasNews: Bool { name != nil && (state != .idle || !offered.isEmpty) }

    public var dismissed: [LibraryBook] {
        found.filter { isDismissed($0) && !isConverted($0) }
    }

    private func isConverted(_ book: LibraryBook) -> Bool {
        queue.history.isConverted(book, isUnique: isUnique(book))
    }

    private func isDismissed(_ book: LibraryBook) -> Bool {
        queue.history.isDismissed(book, isUnique: isUnique(book))
    }

    private func isUnique(_ book: LibraryBook) -> Bool {
        book.signature.map { !repeated.contains($0) } ?? false
    }

    /// Returns whether the access to it can be kept.
    @discardableResult public func choose(_ url: URL) -> Bool {
        // Until the app quits, because the books that are added need it.
        _ = url.startAccessingSecurityScopedResource()
        guard let bookmark = Bookmark.makeReadOnly(url) ?? (try? url.bookmarkData()) else {
            return false
        }
        turnOff()
        let url = url.canonical
        defaults.set(bookmark, forKey: "library")
        name = FileManager.default.displayName(atPath: url.path)
        defaults.set(name, forKey: "libraryName")
        self.url = url
        look()
        return true
    }

    public func turnOff() {
        stop()
        for key in ["library", "libraryName"] { defaults.removeObject(forKey: key) }
        (name, url, found, unreadable, state) = (nil, nil, [], 0, .idle)
        isComplete = false
    }

    /// Look for books again, from the beginning.
    public func look() {
        guard let bookmark = defaults.data(forKey: "library") else { return }
        stop()
        state = .looking(0)
        let known = url
        let (counts, feed) = AsyncStream.makeStream(
            of: Int.self, bufferingPolicy: .bufferingNewest(1))
        // Off the main thread from the start: a disk of the network can take long to answer.
        let scan = Task.detached(priority: .utility) { () -> (URL, LibraryScan)? in
            defer { feed.finish() }
            func isThere(_ url: URL?) -> URL? {
                url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            }
            guard let url = isThere(known) ?? isThere(Bookmark.resolve(bookmark)?.canonical) else {
                return nil
            }
            let scan = try LibraryScan(url) { feed.yield($0) }
            // Folders that vanish while looking are a disk that went away, not missing books.
            return scan.unreadable.isEmpty || isThere(url) != nil ? (url, scan) : nil
        }
        work = Task {
            await withTaskCancellationHandler {
                for await count in counts where !Task.isCancelled { state = .looking(count) }
                let result = await scan.result
                // Whoever stopped it has already said what comes next.
                guard !Task.isCancelled else { return }
                switch result {
                case .success((let url, let scan)?):
                    self.url = url
                    found = scan.books
                    unreadable = scan.unreadable.count
                    isComplete = true
                    state = .idle
                case .success(nil): state = .notConnected
                case .failure: state = .unreadable
                }
            } onCancel: {
                scan.cancel()
            }
        }
    }

    public func stop() {
        work?.cancel()
        work = nil
        if case .looking = state { state = .idle }
    }

    /// Its disk may have been connected now.
    public func lookIfMissing() {
        if state == .notConnected { look() }
    }

    public func add(_ books: [LibraryBook], _ undo: UndoManager? = nil) { queue.add(books, undo) }

    public func setDismissed(_ isDismissed: Bool, _ books: [LibraryBook]) {
        queue.history.setDismissed(isDismissed, books.map { ($0, isUnique($0)) })
    }
}
