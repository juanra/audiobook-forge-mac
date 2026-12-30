import ForgeEngine
import Foundation
import NaturalLanguage
import Observation

/// Listening for the names of the chapters of one book. Nothing is changed until the user
/// has looked at them.
@MainActor @Observable
public final class ChapterListening {
    public enum State: Equatable {
        case waiting
        /// There is no telling which language it is read in.
        case needsLanguage
        /// The system does not have the model of the language, and has to be asked for it.
        case needsDownload
        case downloading(Double)
        case listening(done: Int, total: Int)
        case ready
        /// Not in this language, or not on this Mac.
        case unavailable
        case failed(String)
        case notDownloaded(String)
    }

    /// A chapter with the name it has and the one that was heard.
    public struct Row: Identifiable {
        public let id: PlannedChapter.ID
        public let number: Int
        public let current: String
        /// The user can correct it.
        public var heard: String
        /// If not, it was not clear where the name ends, or nothing was heard. With contents,
        /// that it is not in them.
        public let isCertain: Bool
        public var isUsed: Bool
        /// What was heard, when the name is the one in the contents.
        public let transcript: String?
        /// The name before the user corrects it.
        fileprivate let offered: String
    }

    /// A table of contents that says how the names are written.
    public struct Contents: Identifiable, Sendable {
        public enum Origin: Equatable, Sendable { case file(URL), pasted }
        public let id = UUID()
        public let origin: Origin
        let entries: [ChapterFile.Entry]
        /// One for each chapter, or nil.
        fileprivate(set) var names: [String?] = []
        var isUseful: Bool { names.contains { $0 != nil } }
    }

    public let item: BookItem
    public private(set) var state = State.waiting
    public private(set) var language: Locale?
    public var rows: [Row] = []
    /// Those that were found, and those that the user added.
    public private(set) var contents: [Contents] = []
    /// Nil to use what was heard.
    public private(set) var usedContents: Contents.ID?
    /// There are several for this book and they do not say the same.
    public private(set) var hasDoubts = false
    @ObservationIgnored private let reader: any SpeechReading
    /// The EPUBs of the book.
    @ObservationIgnored private let find: @MainActor (BookItem) async -> [URL]
    @ObservationIgnored private var hasLooked = false
    @ObservationIgnored private var heard: [HeardOpening] = []
    @ObservationIgnored private var titles: [HeardTitle?] = []
    @ObservationIgnored private var chapters: [PlannedChapter] = []
    @ObservationIgnored private var work: Task<Void, Never>?

    public init(
        item: BookItem, reader: any SpeechReading = SpeechReader(),
        find: @escaping @MainActor (BookItem) async -> [URL] = { _ in [] }
    ) {
        self.item = item
        self.reader = reader
        self.find = find
    }

    /// Without those of chapters that are not in the book any more.
    public var chosen: [Row] {
        let ids = Set(item.plan?.chapters.map(\.id) ?? [])
        return rows.filter { $0.isUsed && ids.contains($0.id) && !Self.clean($0.heard).isEmpty }
    }

    /// Names that the user wrote, which listening again would lose.
    public var hasCorrections: Bool { rows.contains { $0.heard != $0.offered } }

    private static func clean(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Everything that can be done without asking. It takes the language from the catalogue
    /// or from the details of the book.
    func run() async {
        await start { [self] in
            if language == nil, let guess = await guessLanguage() {
                language = await reader.language(for: guess)
            }
            guard let language else {
                state = await reader.languages().isEmpty ? .unavailable : .needsLanguage
                return
            }
            await listen(in: language)
        }
    }

    public func use(_ language: Locale) {
        guard language != self.language else { return }
        self.language = language
        Task { await start { [self] in await listen(in: language) } }
    }

    /// After a failure, which may have been for a moment.
    public func tryAgain() {
        if case .notDownloaded = state { return download() }
        guard case .failed = state, let language else { return }
        Task { await start { [self] in await listen(in: language) } }
    }

    /// Only ever at the request of the user.
    public func download() {
        guard let language else { return }
        Task {
            await start { [self] in
                state = .downloading(0)
                do {
                    try await reader.download(language) { fraction in
                        Task { @MainActor in
                            if case .downloading = self.state {
                                self.state = .downloading(fraction)
                            }
                        }
                    }
                } catch {
                    if !Task.isCancelled { state = .notDownloaded(error.localizedDescription) }
                    return
                }
                await listen(in: language)
            }
        }
    }

    public func stop() { work?.cancel() }

    /// It has nothing more to do, or needs an answer of the user.
    @ObservationIgnored var onEnd: (() -> Void)?

    fileprivate var isWorking: Bool {
        switch state {
        case .waiting, .downloading, .listening: true
        default: false
        }
    }

    /// One thing at a time: the last one that was asked for.
    private func start(_ job: @escaping @MainActor () async -> Void) async {
        work?.cancel()
        let previous = work
        let task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            // It can take long, and must not be cut short by the Mac going to sleep on its own.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Listening to a book")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            await job()
            if !Task.isCancelled { onEnd?() }
        }
        work = task
        await task.value
    }

    private func guessLanguage() async -> Locale? {
        guard let plan = item.plan else { return nil }
        if let name = item.completion?.language {
            let english = Locale(identifier: "en")
            let match = await reader.languages().compactMap(\.language.languageCode).first {
                english.localizedString(forLanguageCode: $0.identifier)?.lowercased()
                    == name.lowercased()
            }
            if let match { return Locale(languageCode: match) }
        }
        // A title alone is too short to tell.
        guard let text = plan.tags.description, text.count > 80 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, chance) = recognizer.languageHypotheses(withMaximum: 1).first,
            chance > 0.9
        else { return nil }
        return Locale(identifier: language.rawValue)
    }

    private func listen(in language: Locale) async {
        rows = []
        switch await reader.availability(of: language) {
        case .ready: break
        case .needsDownload:
            state = .needsDownload
            return
        case .unavailable:
            state = .unavailable
            return
        }
        guard let plan = item.plan else { return }
        let chapters = plan.includedChapters
        let (heard, failure) = await reader.openings(of: plan, language: language) {
            guard !Task.isCancelled else { return }
            state = .listening(done: $0, total: $1)
        }
        guard !Task.isCancelled else { return }
        if let failure, heard.allSatisfy(\.words.isEmpty) {
            state = .failed(failure.localizedDescription)
            return
        }
        let titles = HeardOpening.titles(heard, in: language)
        var contents = contents
        if !hasLooked {
            for url in await find(item) {
                guard let file = try? ChapterFile(contentsOf: url) else { continue }
                contents.append(Contents(origin: .file(url), entries: file.entries))
            }
        }
        for index in contents.indices {
            contents[index].names = await Self.names(contents[index], heard, language)
        }
        guard !Task.isCancelled else { return }
        (self.heard, self.titles, self.chapters) = (heard, titles, chapters)
        self.contents = contents
        if !hasLooked {
            hasLooked = true
            let useful = contents.filter(\.isUseful)
            hasDoubts = useful.contains { $0.names != useful[0].names }
            usedContents = hasDoubts ? nil : useful.first?.id
        }
        makeRows()
        state = .ready
    }

    // MARK: Contents

    @concurrent
    private static func names(
        _ contents: Contents, _ heard: [HeardOpening], _ language: Locale
    ) async -> [String?] {
        HeardOpening.names(in: contents.entries, for: heard, in: language)
    }

    public func use(_ contents: Contents.ID?) {
        hasDoubts = false
        usedContents = contents
        makeRows()
    }

    /// Returns whether any of its names was heard in the book. If not, it is not used.
    public func add(contentsOf url: URL) async throws -> Bool {
        await add(try ChapterFile(contentsOf: url).entries, .file(url))
    }

    public func paste(_ text: String) async -> Bool {
        guard let entries = ChapterFile.pasted(text) else { return false }
        return await add(entries, .pasted)
    }

    private func add(_ entries: [ChapterFile.Entry], _ origin: Contents.Origin) async -> Bool {
        guard let language, state == .ready else { return false }
        var added = Contents(origin: origin, entries: entries)
        added.names = await Self.names(added, heard, language)
        // The language may have changed meanwhile, and with it what was heard.
        guard added.isUseful, state == .ready, language == self.language else { return false }
        contents.removeAll { $0.origin == origin }
        contents.append(added)
        use(added.id)
        return true
    }

    /// What the user has corrected stays.
    private func makeRows() {
        guard let plan = item.plan else { return }
        let edited = Dictionary(
            uniqueKeysWithValues: rows.filter { $0.heard != $0.offered }.map { ($0.id, $0) })
        let names = contents.first { $0.id == usedContents }?.names
        rows = zip(chapters, titles).enumerated().map { index, pair in
            let (chapter, title) = pair
            let name = names?[index]
            let isCredits = name == nil && heard[index].isOnlyCredits
            let isCertain =
                names == nil || isCredits ? title?.isCertain == true : name != nil
            let text = name ?? title?.text ?? ""
            // A name that says something was written by somebody, unless it was heard before.
            let isFree =
                isCredits
                ? plan.isGeneric(chapter) && !plan.isEdge(chapter)
                : plan.isGeneric(chapter) || (name != nil && plan.source == .heard)
            var row = Row(
                id: chapter.id, number: index + 1, current: chapter.title, heard: text,
                isCertain: isCertain, isUsed: isCertain && text != chapter.title && isFree,
                transcript: name == nil ? nil : title?.text ?? "", offered: text)
            if let edited = edited[chapter.id] {
                (row.heard, row.isUsed) = (edited.heard, edited.isUsed)
            }
            return row
        }
    }

    func apply(_ undo: UndoManager?) {
        let names = Dictionary(
            uniqueKeysWithValues: chosen.map { ($0.id, Self.clean($0.heard)) })
        guard let plan = item.plan,
            plan.chapters.contains(where: { names[$0.id] != nil })
        else { return }
        let chapters = plan.chapters.map { chapter in
            var chapter = chapter
            if let name = names[chapter.id] { chapter.title = name }
            return chapter
        }
        item.edit(undo, .hearNames) { $0.apply(chapters, from: .heard) }
    }
}

/// One book, or several that are listened to one after another and applied together.
@MainActor @Observable
public final class ListeningSession: Identifiable {
    public let books: [ChapterListening]
    public var current: ChapterListening
    @ObservationIgnored private var work: Task<Void, Never>?
    /// No book can go on without the user. Not when it was stopped.
    @ObservationIgnored public var onEnd: (() -> Void)?

    public init(_ books: [ChapterListening]) {
        precondition(!books.isEmpty)
        self.books = books
        current = books[0]
    }

    public var isGroup: Bool { books.count > 1 }
    /// In all the books.
    public var chosenCount: Int { books.reduce(0) { $0 + $1.chosen.count } }

    /// Some still have names to come.
    public var isWorking: Bool { books.contains(where: \.isWorking) }

    /// How much of the work is done, by books.
    public var fraction: Double {
        books.reduce(0) { sum, book in
            switch book.state {
            case .waiting, .downloading: sum
            case .listening(let done, let total): sum + Double(done) / Double(max(1, total))
            default: sum + 1
            }
        } / Double(books.count)
    }

    /// Closing would lose names that took a while to hear.
    public var hasNames: Bool { books.contains { $0.rows.contains { !$0.heard.isEmpty } } }

    public static func canListen(to item: BookItem) -> Bool {
        item.isEditable && !item.isMissing && (item.plan?.includedChapters.count ?? 0) > 1
    }

    /// `quietly` leaves the processor to a conversion.
    public func start(quietly: Bool) {
        for book in books {
            book.onEnd = { [weak self] in
                guard let self, !books.contains(where: \.isWorking) else { return }
                onEnd?()
            }
        }
        work = Task(priority: quietly ? .utility : .userInitiated) {
            for book in books where book.state == .waiting {
                guard !Task.isCancelled else { return }
                await book.run()
            }
        }
    }

    public func stop() {
        work?.cancel()
        for book in books { book.stop() }
    }

    /// Everything that is ticked, as one change.
    public func apply(_ undo: UndoManager?) {
        undo?.beginUndoGrouping()
        for book in books { book.apply(undo) }
        BookItem.name(.hearNames, undo)
        undo?.endUndoGrouping()
    }
}
