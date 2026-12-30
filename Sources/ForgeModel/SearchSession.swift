import Foundation
import Observation

/// Looking up one book, or several one after another. Each one waits for the user, who
/// applies what was found or leaves the book as it is.
@MainActor @Observable
public final class SearchSession: Identifiable {
    public let searches: [MetadataSearch]
    public var current: MetadataSearch
    public private(set) var applied: Set<BookItem.ID> = []
    public private(set) var skipped: Set<BookItem.ID> = []
    @ObservationIgnored private var work: Task<Void, Never>?

    public init(_ searches: [MetadataSearch]) {
        precondition(!searches.isEmpty)
        self.searches = searches
        current = searches[0]
    }

    public var isGroup: Bool { searches.count > 1 }
    /// Neither applied nor skipped.
    public var pending: [MetadataSearch] {
        searches.filter { !applied.contains($0.item.id) && !skipped.contains($0.item.id) }
    }

    public func start() {
        work = Task {
            for search in searches where search.state == .idle {
                guard !Task.isCancelled else { return }
                search.search()
                await search.finish()
            }
        }
    }

    public func stop() {
        work?.cancel()
        for search in searches { search.stop() }
    }

    public func apply(_ undo: UndoManager?) {
        guard current.hasChoice else { return }
        current.apply(undo)
        applied.insert(current.item.id)
        skipped.remove(current.item.id)
        advance()
    }

    public func skip() {
        skipped.insert(current.item.id)
        advance()
    }

    /// To the next one that waits, going back to the first after the last.
    private func advance() {
        guard let index = searches.firstIndex(where: { $0 === current }) else { return }
        let next = (searches[index...] + searches[..<index]).first { search in
            pending.contains { $0 === search }
        }
        if let next { current = next }
    }
}
