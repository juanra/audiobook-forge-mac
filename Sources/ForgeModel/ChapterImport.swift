import ForgeEngine
import Foundation
import Observation

/// Choosing which names of a text file or an EPUB go to the chapters of a book, and
/// whether their times are used too.
@MainActor @Observable
public final class ChapterImport: Identifiable {
    public struct Row: Identifiable {
        public let id: Int
        public let entry: ChapterFile.Entry
        /// The chapter of the book that would get this name.
        public let current: String?
    }

    public let item: BookItem
    public let file: ChapterFile
    /// The entries to use. An EPUB also lists its cover, its index and so on.
    public var used: Set<Int>
    public var takesTimes = false

    public init(item: BookItem, contentsOf url: URL) throws {
        self.item = item
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        file = try ChapterFile(contentsOf: url.standardizedFileURL)
        used = Self.likely(file.entries, count: item.plan?.includedChapters.count ?? 0)
        takesTimes = fit.names == nil && fit.times != nil
    }

    /// Start with the level of the contents that has as many names as the book has
    /// chapters, or else with the ones that have nothing inside.
    private static func likely(_ entries: [ChapterFile.Entry], count: Int) -> Set<Int> {
        let all = Set(entries.indices)
        let leaves = all.filter {
            $0 + 1 == entries.count || entries[$0 + 1].depth <= entries[$0].depth
        }
        let levels = Set(entries.map(\.depth)).sorted().map { depth in
            all.filter { entries[$0].depth == depth }
        }
        return ([all, leaves] + levels).first { $0.count == count } ?? leaves
    }

    private var chosen: [ChapterFile.Entry] { used.sorted().map { file.entries[$0] } }

    public var fit: ChapterFit { item.plan?.fit(chosen) ?? .nothing }

    public var chapters: [PlannedChapter]? { takesTimes ? fit.times : fit.names }

    public var rows: [Row] {
        let titles = item.plan?.includedChapters.map(\.title) ?? []
        var next = 0
        return file.entries.enumerated().map { index, entry in
            guard used.contains(index), !takesTimes else {
                return Row(id: index, entry: entry, current: nil)
            }
            defer { next += 1 }
            return Row(id: index, entry: entry, current: next < titles.count ? titles[next] : nil)
        }
    }

    public func apply(_ undo: UndoManager?) {
        guard let chapters else { return }
        let source = takesTimes ? ChapterSource.times(file.url) : .names(file.url)
        item.edit(undo, .chapterSource) { $0.apply(chapters, from: source) }
    }
}
