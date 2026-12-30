import ForgeEngine
import Foundation
import Observation

/// Looking a book up online and choosing what to take from it.
@MainActor @Observable
public final class MetadataSearch {
    public enum State: Equatable {
        case idle
        case searching
        case results
        case failed(MetadataError)
    }

    public enum Extra: Equatable {
        case none
        case loading
        case ready
        case failed
        /// The catalogue does not have it.
        case missing
    }

    /// What to do with the chapters of the book. Always the user's decision.
    public enum ChapterChoice: Hashable {
        case keep
        /// The names, on the chapters the book has.
        case names
        /// The catalogue's chapters, with their names and times.
        case marks
    }

    /// A detail that is not the same in the book and in the catalogue.
    public struct FieldRow: Identifiable {
        public let field: MetadataField
        public let current: String?
        public let proposed: String

        public var id: MetadataField { field }
    }

    /// A chapter of the book next to the one the catalogue has in its place.
    public struct ChapterRow: Identifiable {
        public struct Side: Equatable {
            public let title: String
            public let start: Double
        }

        public let id: Int
        public let current: Side?
        public let proposed: Side?
    }

    public let item: BookItem
    public var title: String
    public var author: String
    public private(set) var region: AudnexusSource.Region
    public private(set) var state = State.idle
    /// In the order the user asked for. Until then, the likeliest first.
    public var candidates: [MatchCandidate] { order.isEmpty ? found : found.sorted(using: order) }
    public var order: [KeyPathComparator<MatchCandidate>] = []
    private var found: [MatchCandidate] = []
    public private(set) var selection: MatchCandidate.ID?
    /// The one that is this recording beyond doubt, if any.
    public private(set) var certain: MatchCandidate?
    /// Some chapters or the cover did not arrive, and may if it is asked again.
    private(set) var isIncomplete = false
    /// What will be copied. Starts with what the book lacks, never with a replacement.
    public var fields: Set<MetadataField> = []
    public var takesCover = false
    public var chapterChoice = ChapterChoice.keep
    public private(set) var cover: CoverArt?
    public private(set) var coverState = Extra.none
    public private(set) var proposal: ChapterProposal?
    public private(set) var chapterState = Extra.none

    /// The identifier found in the names or tags of the files.
    public let asin: String?
    /// It is not in the catalogue of this region.
    public private(set) var isASINMissing = false
    @ObservationIgnored private let suggestion: MetadataQuery?

    @ObservationIgnored private let makeSource: (AudnexusSource.Region) -> any MetadataSource
    private let startsWithCover: Bool
    @ObservationIgnored private var loadsCover: Bool
    @ObservationIgnored private var work: Task<Void, Never>?

    public init(
        item: BookItem, region: AudnexusSource.Region = .us, takesCover: Bool = true,
        loadsCover: Bool = true,
        source: @escaping (AudnexusSource.Region) -> any MetadataSource = {
            AudnexusSource(region: $0)
        }
    ) {
        self.item = item
        makeSource = source
        startsWithCover = takesCover
        self.loadsCover = loadsCover
        let query = item.plan?.suggestedQuery
        suggestion = query
        asin = item.plan?.tags.asin
        title = query?.title ?? ""
        author = query?.author ?? ""
        self.region = region
    }

    public var selected: MatchCandidate? { candidates.first { $0.id == selection } }
    public var canSearch: Bool { !title.isEmpty || !author.isEmpty }
    public var hasChoice: Bool {
        // Until the cover arrives, it is not known whether it is taken.
        selected != nil && coverState != .loading
            && (!fields.isEmpty || takesCover || chosenChapters != nil)
    }

    /// What was found in another region is of no use in this one.
    public func change(to region: AudnexusSource.Region) {
        guard region != self.region else { return }
        self.region = region
        guard state != .idle else { return }
        if canSearch {
            search()
        } else {
            work?.cancel()
            clear()
            state = .idle
        }
    }

    /// The details worth choosing.
    public var changes: [FieldRow] {
        guard let book = selected?.book, let tags = item.plan?.tags else { return [] }
        return MetadataField.allCases.compactMap { field in
            guard let new = Self.value(field, in: book), !Self.isSame(field, book, tags) else {
                return nil
            }
            return FieldRow(field: field, current: Self.value(field, in: tags), proposed: new)
        }
    }

    /// The details that the book already has as they are in the catalogue.
    public var sameFields: [MetadataField] {
        guard let book = selected?.book, let tags = item.plan?.tags else { return [] }
        return MetadataField.allCases.filter {
            Self.value($0, in: book) != nil && Self.isSame($0, book, tags)
        }
    }

    public var hasSameCover: Bool { cover != nil && cover?.data == item.plan?.cover?.data }

    private static func isSame(
        _ field: MetadataField, _ book: BookMetadata, _ tags: BookTags
    ) -> Bool {
        // The catalogue does not always know the ISBN.
        if field == .asin {
            return tags.asin == book.id && (book.isbn == nil || book.isbn == tags.isbn)
        }
        return value(field, in: book) == value(field, in: tags)
    }

    private static func isLacking(
        _ field: MetadataField, _ book: BookMetadata, _ tags: BookTags
    ) -> Bool {
        if field == .asin, tags.asin == book.id { return tags.isbn == nil && book.isbn != nil }
        return value(field, in: book) != nil && value(field, in: tags) == nil
    }

    public func search() {
        guard canSearch, let plan = item.plan else { return }
        work?.cancel()
        let typed = ASIN.read(title)
        if let shop = typed?.region { region = shop }
        clear()
        state = .searching
        let source = makeSource(region)
        let query = MetadataQuery(
            title: title.isEmpty ? nil : title, author: author.isEmpty ? nil : author)
        work = Task {
            do {
                // The identifier is only about the book as it was suggested.
                let known = typed?.id ?? (query == suggestion ? asin : nil)
                var exact: BookMetadata?
                if let known { exact = try await Self.book(known, in: source) }
                try Task.checkCancellation()
                var books: [BookMetadata] = []
                if typed == nil {
                    do { books = try await Self.books(query, in: source) } catch {
                        // One is enough to go on.
                        guard exact != nil, error is MetadataError else { throw error }
                    }
                }
                guard !Task.isCancelled else { return }
                isASINMissing = known != nil && exact == nil
                let first = [exact].compactMap(\.self)
                var found = (first + books.filter { $0.id != exact?.id }).map(plan.compare)
                let hasAll = await Self.addChapters(
                    to: &found, of: plan, asin: exact?.id, title: query.title, in: source)
                guard !Task.isCancelled else { return }
                isIncomplete = !hasAll
                self.found =
                    found.prefix(first.count)
                    + Self.sorted(Array(found.dropFirst(first.count)), title: query.title)
                certain = plan.certainMatch(among: found, asin: known)
                state = .results
                // Choosing one also ticks fields, so it has to look like the same recording.
                if let likeliest = certain ?? self.found.first,
                    likeliest.hasSameDuration == true
                {
                    select(likeliest.id)
                }
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(error as? MetadataError ?? .unexpectedResponse)
            }
        }
    }

    public func stop() { work?.cancel() }

    /// The automatic search left the cover out, and now the user is looking.
    func loadCover() {
        guard !loadsCover else { return }
        loadsCover = true
        guard let selection else { return }
        work?.cancel()
        select(nil)
        select(selection)
    }

    /// Wait for the results.
    public func finish() async { await work?.value }

    /// Nil when the catalogue does not have it.
    private static func book(
        _ id: String, in source: any MetadataSource
    ) async throws -> BookMetadata? {
        do {
            return try await source.book(id: id)
        } catch MetadataError.notFound, MetadataError.invalidID, MetadataError.unexpectedResponse {
            return nil
        }
    }

    /// When the author finds nothing, it may be the narrator or be written in another way.
    /// And "A - B" may have the author at either end.
    private static func books(
        _ query: MetadataQuery, in source: any MetadataSource
    ) async throws -> [BookMetadata] {
        var queries = [query]
        if let title = query.title {
            if query.author != nil { queries.append(MetadataQuery(title: title, author: nil)) }
            let parts = title.components(separatedBy: " - ")
            if parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) {
                queries.append(MetadataQuery(title: parts[1], author: parts[0]))
                queries.append(MetadataQuery(title: parts[0], author: parts[1]))
            }
        }
        for query in queries {
            try Task.checkCancellation()
            let books = try await source.search(query).books
            if !books.isEmpty { return books }
        }
        return []
    }

    /// Ask for the chapters of those that may be the book, to know their real length.
    /// False when some could not be asked for.
    private static func addChapters(
        to found: inout [MatchCandidate], of plan: BookPlan, asin: String?, title: String?,
        in source: any MetadataSource
    ) async -> Bool {
        var hasAll = true
        let titles = [title, plan.tags.title].compactMap(\.self)
        // More than a handful with one title is not worth the wait.
        let likely = found.indices.filter { index in
            found[index].id == asin || titles.contains(where: found[index].book.hasTitle)
        }.prefix(5)
        for index in likely {
            guard !Task.isCancelled else { return false }
            do {
                found[index].add(try await source.chapters(id: found[index].id), for: plan)
            } catch {
                // Without them, the length that the catalogue gives has to do.
                if Self.isTemporary(error) { hasAll = false }
            }
        }
        return hasAll
    }

    private static func isTemporary(_ error: any Error) -> Bool {
        (error as? MetadataError)?.isTemporary == true
    }

    /// First the ones as long as the book, then the ones with its title. Otherwise the
    /// order of the service.
    private static func sorted(_ found: [MatchCandidate], title: String?) -> [MatchCandidate] {
        func rank(_ candidate: MatchCandidate) -> Int {
            let isNamed =
                candidate.book.title.compare(
                    title ?? "", options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            return (candidate.hasSameDuration == true ? 0 : 2) + (isNamed ? 0 : 1)
        }
        return found.enumerated().sorted {
            (rank($0.element), $0.offset) < (rank($1.element), $1.offset)
        }.map(\.element)
    }

    private func clear() {
        found = []
        certain = nil
        isIncomplete = false
        isASINMissing = false
        order = []
        selection = nil
        clearChoice()
    }

    private func clearChoice() {
        fields = []
        takesCover = false
        chapterChoice = .keep
        cover = nil
        coverState = .none
        proposal = nil
        chapterState = .none
    }

    /// Look at one candidate, fetching its cover and chapters. Nothing is applied.
    public func select(_ id: MatchCandidate.ID?) {
        guard id != selection else { return }
        clearChoice()
        selection = id
        guard let selected, let plan = item.plan else { return }
        let book = selected.book
        fields = Set(
            MetadataField.allCases.filter { Self.isLacking($0, book, plan.tags) })
        let source = makeSource(region)
        let hasCover = loadsCover && book.coverURL != nil
        coverState = hasCover ? .loading : .none
        chapterState = .loading
        work = Task {
            async let art = hasCover ? source.cover(of: book) : nil
            var loadedCover: CoverArt?
            var isCut = false
            do { loadedCover = try await art } catch { isCut = Self.isTemporary(error) }
            var loadedList = selected.chapters
            var hasFailed = false
            if loadedList == nil {
                do { loadedList = try await source.chapters(id: book.id) } catch {
                    hasFailed = Self.isTemporary(error)
                }
            }
            if loadedList?.chapters.isEmpty == true { loadedList = nil }
            guard !Task.isCancelled, selection == id else { return }
            if isCut { isIncomplete = true }
            cover = loadedCover
            coverState = loadedCover != nil ? .ready : hasCover ? .failed : .none
            takesCover =
                startsWithCover
                && loadedCover.map { new in plan.cover.map(new.isLarger) ?? true } ?? false
            // Without its audio, the times of the catalogue have to do.
            var fit: SilenceFit?
            if let loadedList { fit = try? await plan.silenceFit(for: loadedList) }
            guard !Task.isCancelled, selection == id else { return }
            proposal = loadedList.map { plan.propose($0, fit: fit) }
            chapterState = proposal != nil ? .ready : hasFailed ? .failed : .missing
        }
    }

    public var chapterChoices: [ChapterChoice] {
        [.keep] + (proposal?.names == nil || hasSameNames ? [] : [.names])
            + (proposal?.marks == nil ? [] : [.marks])
    }

    /// The chapters of the book already have the names of the catalogue.
    public var hasSameNames: Bool {
        guard let names = proposal?.names, let plan = item.plan else { return false }
        return names.chapters.map(\.title) == plan.chapters.map(\.title)
    }

    private var chosenChapters: [PlannedChapter]? { chapters(for: chapterChoice) }

    private func chapters(for choice: ChapterChoice) -> [PlannedChapter]? {
        switch choice {
        case .keep: nil
        case .names: proposal?.names?.chapters
        case .marks: proposal?.marks
        }
    }

    /// The chapters as they are and as they would be. While nothing is chosen, it shows
    /// the best of what is on offer, or the names that are the same.
    public var chapterRows: [ChapterRow] {
        func sides(_ chapters: [PlannedChapter]) -> [ChapterRow.Side] {
            var start = 0.0
            return chapters.filter(\.isIncluded).map { chapter in
                defer { start += chapter.duration }
                return ChapterRow.Side(title: chapter.title, start: start)
            }
        }
        let shown =
            chosenChapters ?? chapterChoices.dropFirst().first.flatMap(chapters)
            ?? (hasSameNames ? proposal?.names?.chapters : nil)
        guard let plan = item.plan, let shown else { return [] }
        let current = sides(plan.chapters)
        let proposed = sides(shown)
        return (0..<max(current.count, proposed.count)).map { index in
            ChapterRow(
                id: index + 1, current: index < current.count ? current[index] : nil,
                proposed: index < proposed.count ? proposed[index] : nil)
        }
    }

    /// Copy what was chosen into the book, as one change that can be undone.
    public func apply(_ undo: UndoManager?) {
        guard hasChoice, let book = selected?.book else { return }
        item.edit(undo, .online) { plan in
            plan.apply(book, fields: fields, cover: takesCover ? cover : nil)
            if let chosenChapters { plan.apply(chosenChapters) }
        }
        // It is the user's choice now.
        item.completion = nil
    }

    public static func value(_ field: MetadataField, in book: BookMetadata) -> String? {
        let value: String? =
            switch field {
            case .title: book.title + (book.subtitle.map { ": \($0)" } ?? "")
            case .author: book.authors.joined(separator: ", ")
            case .narrator: book.narrators.joined(separator: ", ")
            case .series:
                book.series.first.map { $0.name + ($0.position.map { " #\($0)" } ?? "") }
            case .genre: book.genres.joined(separator: "; ")
            case .year: book.year
            case .description: book.description
            case .publisher: book.publisher
            case .asin: Self.identifiers(book.id, book.isbn)
            }
        return value?.isEmpty == true ? nil : value
    }

    public static func value(_ field: MetadataField, in tags: BookTags) -> String? {
        let value: String? =
            switch field {
            case .title: tags.title
            case .author: tags.artist
            case .narrator: tags.composer
            case .series: tags.series.map { $0 + (tags.seriesPosition.map { " #\($0)" } ?? "") }
            case .genre: tags.genre
            case .year: tags.year
            case .description: tags.description
            case .publisher: tags.publisher
            case .asin: Self.identifiers(tags.asin, tags.isbn)
            }
        return value?.isEmpty == true ? nil : value
    }

    private static func identifiers(_ asin: String?, _ isbn: String?) -> String {
        [asin, isbn.map { "ISBN \($0)" }].compactMap(\.self).joined(separator: "\n")
    }
}

// What the results can be sorted by. Unknown values go last.
extension MatchCandidate {
    public var distance: Double { durationDifference.map(abs) ?? .infinity }
    public var narrator: String { book.narrators.joined(separator: ", ") }
    public var edition: String { book.edition ?? "" }
    public var language: String { book.language ?? "" }
    public var year: String { book.year ?? "" }
}
