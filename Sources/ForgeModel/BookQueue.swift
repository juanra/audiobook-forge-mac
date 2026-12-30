import ForgeEngine
import Foundation
import Observation

/// The books on the way to becoming M4B files, and the work done on them.
@MainActor @Observable
public final class BookQueue {
    public enum Notice: Equatable {
        case nothingFound([String])
        /// A playlist or cue sheet was added, and no book in the list has its files.
        case listWithoutBook(String)
        /// A file with chapters was added, and there is no book that could take them.
        case noBook(String)
        /// Loose tracks were added instead of the folder that holds them.
        case looseTracks
        case cannotRead([String])
        /// Books of the last session whose saved copy could not be read.
        case damaged(Int)
        /// A finished file was not renamed: there is another one, or the disk did not let it.
        case nameTaken(String)
        case cannotRename(String)
        /// What was added had more than one problem.
        indirect case several([Notice])
    }

    /// One book on its way to a file.
    public struct Job: Sendable {
        public let plan: BookPlan
        public let output: URL
        public let quality: ConversionQuality
        public let replacing: Bool
        /// How many files can be encoded at once, to share the processor among the books.
        public let encodes: Int
        public var evensVolume = false
    }

    /// What the last batch did, for the window and the notification.
    public struct Summary: Equatable, Sendable {
        public var done = 0
        public var withWarnings = 0
        public var failed = 0
    }

    public private(set) var items: [BookItem] = []
    public var selection: Set<BookItem.ID> = [] {
        didSet { if selection != oldValue { onSelectionChange?() } }
    }
    @ObservationIgnored public var onSelectionChange: (() -> Void)?
    /// For what is completed without asking.
    @ObservationIgnored public weak var undo: UndoManager?
    public var notice: Notice?
    public private(set) var destination: URL?
    /// The user pressed Convert before there was a destination.
    public var isChoosingDestination = false

    public private(set) var batch: [BookItem.ID] = []
    public private(set) var batchTimeLeft: TimeInterval?
    /// Called when a batch ends by itself, not when it is stopped.
    @ObservationIgnored public var onBatchStart: (() -> Void)?
    /// The user has it open in a sheet. It is converted when they are done, or what they choose
    /// there would be lost.
    @ObservationIgnored public var isUnderReview: (BookItem) -> Bool = { _ in false }
    @ObservationIgnored private var restored: [BookItem] = []
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored public var onBatchEnd: ((Summary) -> Void)?

    public let preferences: Preferences
    /// The books that were converted, which outlives the list.
    let history: ConvertedBooks
    /// Something could not be kept for the next session, usually for lack of space.
    public private(set) var cannotSave = false

    @ObservationIgnored private let store: QueueStore?
    @ObservationIgnored private var saved: [BookItem.ID: BookItem.SaveKey] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Nothing is saved before the previous list is back, which would delete it.
    @ObservationIgnored private var isRestored = false
    @ObservationIgnored private var batchStart = ContinuousClock.now
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var pending: [BookItem.ID] = []
    @ObservationIgnored private var conversion: Task<Void, Never>?
    @ObservationIgnored private var existing: [String: Existing] = [:]
    @ObservationIgnored private var comparisons: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var analyses: [BookItem.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private let convertBook: Convert
    @ObservationIgnored private let source: ((AudnexusSource.Region) -> any MetadataSource)?
    @ObservationIgnored private let otherCovers: OtherCovers?
    @ObservationIgnored private var lookups: [BookItem] = []
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var current: (item: BookItem, search: MetadataSearch)?

    /// The cover of a book in a place that is not the catalogue.
    public typealias OtherCovers =
        @Sendable (_ place: CoverSource, _ book: BookPlan) async throws -> CoverArt?

    public typealias Convert =
        @Sendable (
            _ job: Job, _ onEvent: @escaping @Sendable (ConversionEvent) -> Void
        ) async throws -> ConversionResult

    public init(
        defaults: UserDefaults = .standard, store: QueueStore? = nil,
        source: ((AudnexusSource.Region) -> any MetadataSource)? = nil,
        otherCovers: OtherCovers? = nil,
        convert: @escaping Convert = { job, onEvent in
            var converter = BookConverter(maxConcurrentEncodes: job.encodes)
            converter.quality = job.quality
            converter.evensVolume = job.evensVolume
            return try await converter.convert(
                job.plan, to: job.output, replacingExisting: job.replacing, onEvent: onEvent)
        }
    ) {
        self.defaults = defaults
        self.store = store
        history = ConvertedBooks(file: store?.history)
        self.source = source
        self.otherCovers = otherCovers
        preferences = Preferences(defaults)
        self.convertBook = convert
        destination = Self.savedDestination(defaults)
        followNames()
        preferences.onSearchesOff = { [weak self] in self?.stopLookups() }
    }

    /// Any edit can change the name of a result: the title, the name itself, an undo or
    /// the settings.
    private func followNames() {
        withObservationTracking {
            _ = items.map { $0.output?.path ?? $0.outputName }
            _ = (preferences.placement, preferences.existingFile, preferences.updatesOriginals)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.checkOutputs()
                self?.followNames()
            }
        }
    }

    // MARK: Queue

    /// The book, when there is only one selected.
    /// The window asks for it all the time, so it must not look into the other books.
    public var selected: BookItem? {
        selection.count == 1 ? items.first { selection.contains($0.id) } : nil
    }
    /// In the order of the list.
    public var selectedItems: [BookItem] {
        let chosen = items.filter { selection.contains($0.id) }
        guard chosen.count > 1 else { return chosen }
        let groups = Dictionary(grouping: chosen, by: \.group)
        return BookItem.Group.allCases.flatMap { groups[$0] ?? [] }
    }

    private func select(_ items: [BookItem]) { selection = Set(items.map(\.id)) }

    public func items(in group: BookItem.Group) -> [BookItem] { items.filter { $0.group == group } }

    /// What is typed to find a book in the list.
    public var filter = ""
    /// Those of a group that have what is typed.
    public func found(in group: BookItem.Group) -> [BookItem] {
        items(in: group).filter { $0.has(filter) }
    }

    /// Length of what the books in the list will contain, in seconds.
    public var duration: Double { items.reduce(0) { $0 + ($1.plan?.duration ?? 0) } }

    public var isConverting: Bool { conversion != nil }
    public var convertible: [BookItem] { items(in: .ready) }
    public var failed: [BookItem] { items(in: .failed) }

    /// Place of the current book in the batch, counting from one.
    public var batchPosition: Int {
        batch.count { id in
            switch item(id)?.phase {
            case .done, .failed, .converting: true
            default: false
            }
        }
    }

    /// Progress of the whole batch, by length of audio.
    public var batchFraction: Double {
        var done = 0.0
        var total = 0.0
        for item in batch.compactMap(item) {
            let length = item.plan?.duration ?? 0
            total += length
            switch item.phase {
            case .done, .failed: done += length
            case .converting(let fraction, _): done += length * fraction
            default: break
            }
        }
        return total > 0 ? done / total : 0
    }

    private func item(_ id: BookItem.ID) -> BookItem? { items.first { $0.id == id } }

    /// Add folders or finished books. A library yields every book in it.
    ///
    /// A playlist or cue sheet goes to the book in its folder, or else to the selected one.
    public func add(_ urls: [URL], _ undo: UndoManager? = nil) async {
        var empty: [String] = []
        var unreadable: [String] = []
        var problems: [Notice] = []
        let known = Set(items.map(\.id))
        let selected = selection
        for url in urls {
            // Drops and open panels grant access until the app quits.
            _ = url.startAccessingSecurityScopedResource()
            if ListFile.isList(url) {
                if let problem = addList(url, undo) { problems.append(problem) }
                continue
            }
            let isFolder =
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            guard isFolder || url.pathExtension.lowercased() == "m4b" else {
                if !problems.contains(.looseTracks) { problems.append(.looseTracks) }
                continue
            }
            do {
                let books = try await Task.detached { try BookAnalyzer.findBooks(in: url) }.value
                if books.isEmpty { empty.append(url.lastPathComponent) }
                for book in books { addBook(book) }
            } catch {
                unreadable.append(url.lastPathComponent)
            }
        }
        let new = items.filter { !known.contains($0.id) }
        // Unless the user has gone to another one in the meantime.
        if let first = new.first, selection == selected { select([first]) }
        registerAdding(new, undo)
        if !unreadable.isEmpty { problems.append(.cannotRead(unreadable)) }
        if !empty.isEmpty { problems.append(.nothingFound(empty)) }
        if !problems.isEmpty { notice = problems.count == 1 ? problems[0] : .several(problems) }
    }

    private func registerAdding(_ new: [BookItem], _ undo: UndoManager?) {
        guard let undo, !new.isEmpty else { return }
        undo.registerUndo(withTarget: self) { queue in
            MainActor.assumeIsolated { queue.remove(new, undo, as: .add) }
        }
        BookItem.name(.add, undo)
    }

    /// Returns what was wrong with it.
    private func addList(_ url: URL, _ undo: UndoManager?) -> Notice? {
        let folder = url.deletingLastPathComponent().standardizedFileURL.path
        let item =
            items.first { $0.source.standardizedFileURL.path == folder && $0.isEditable }
            ?? selected
        guard let item, item.isEditable else { return .noBook(url.lastPathComponent) }
        guard (try? item.useList(url, undo)) != nil else {
            return .listWithoutBook(url.lastPathComponent)
        }
        select([item])
        return nil
    }

    /// Add books that the library folder offers.
    func add(_ books: [LibraryBook], _ undo: UndoManager? = nil) {
        let known = Set(items.map(\.id))
        for book in books { addBook(book.url, isFromLibrary: true) }
        registerAdding(items.filter { !known.contains($0.id) }, undo)
    }

    private func addBook(_ url: URL, isFromLibrary: Bool = false) {
        let url = url.canonical
        let known = items.first { item in
            if item.parts.contains(where: { $0.path == url.path }) { return true }
            // The result of one in the list, usually dragged from here and dropped back.
            guard case .done(let outcome) = item.phase,
                outcome.output.lastPathComponent == url.lastPathComponent
            else { return false }
            return outcome.output.canonical.path == url.path
        }
        if let known {
            select([known])
            return
        }
        let item = BookItem(parts: [url], quality: preferences.quality)
        item.bookmarks = [Bookmark.make(url)]
        item.evensByDefault = preferences.evensVolume
        item.isFromLibrary = isFromLibrary
        let folder = url.deletingLastPathComponent()
        if !isFromLibrary, FileManager.default.isWritableFile(atPath: folder.path) {
            item.folderBookmark = Bookmark.make(folder)
        }
        insert([item], at: items.count)
        if selectedItems.isEmpty { select([item]) }
        analyse(item)
    }

    private func insert(_ new: [BookItem], at index: Int) {
        for item in new {
            item.destination = destination
            item.preferences = preferences
            // Undoing something in a book that is out of sight would go unnoticed.
            item.onRestore = { [weak self, weak item] in
                if let self, let item { selectRestored(item) }
            }
            item.onReopen = { [weak self, weak item] in
                if let self, let item { reopen(item) }
            }
        }
        items.insert(contentsOf: new, at: min(index, items.count))
    }

    /// All those that one undo changes.
    private func selectRestored(_ item: BookItem) {
        if restored.isEmpty { Task { restored = [] } }
        restored.append(item)
        select(restored)
    }

    private func analyse(_ item: BookItem, _ undo: UndoManager? = nil) {
        item.phase = .analysing(read: 0, total: 0)
        item.analysisFailure = nil
        // One at a time, in order: each already reads several files at once.
        let previous = Array(analyses.values)
        analyses[item.id] = Task {
            for task in previous { await task.value }
            guard !Task.isCancelled else { return }
            do {
                var plans: [BookPlan] = []
                for part in item.parts {
                    plans.append(
                        try await BookAnalyzer.analyze(
                            folder: part, asOneBook: item.asOneBook, options: preferences.reading
                        ) { read, total in
                            Task { @MainActor in
                                if case .analysing(let last, _) = item.phase, read > last {
                                    item.phase = .analysing(read: read, total: total)
                                }
                            }
                        })
                }
                let read = BookPlan.joined(plans)
                let files = read.files.map(\.url)
                let fingerprint = await Task.detached { Fingerprint(files) }.value
                let hasSameFiles = fingerprint == item.fingerprint
                item.fingerprint = fingerprint
                guard !Task.isCancelled else { return }
                item.reading = UUID()
                item.phase = .editing
                // A list from before the last improvement counts as new, once.
                let isUpdate = item.reader < BookAnalyzer.version
                item.reader = BookAnalyzer.version
                if let previous = item.plan, let original = item.original {
                    let (plan, losesEdits) = read.keepingEdits(of: previous, original: original)
                    if losesEdits, isUpdate, hasSameFiles {
                        // Nothing changed on disk, so there is nothing to ask about.
                    } else if losesEdits {
                        item.rereadLosingEdits = read
                    } else {
                        item.replacePlan(plan, original: read, undo)
                    }
                } else {
                    item.plan = read
                    item.original = read
                }
                if isUpdate, preferences.looksUpNewBooks {
                    item.lookup = .waiting
                    suggest(item)
                }
            } catch is CancellationError {
                return
            } catch {
                item.analysisFailure = Failure(error)
            }
            item.phase = .editing
            analyses[item.id] = nil
            checkOutputs()
        }
    }

    /// Take everything in the folder as one book, although it does not look like it.
    public func joinAsOneBook(_ item: BookItem, _ undo: UndoManager? = nil) {
        read(item, asOneBook: true, undo)
    }

    private func read(_ item: BookItem, asOneBook: Bool, _ undo: UndoManager?) {
        undo?.registerUndo(withTarget: self) { queue in
            MainActor.assumeIsolated {
                // While it is being converted it stays as it is.
                guard !queue.isBusy(item) else { return }
                if asOneBook { (item.plan, item.original) = (nil, nil) }
                queue.read(item, asOneBook: !asOneBook, undo)
                queue.selectRestored(item)
            }
        }
        BookItem.name(.join, undo)
        item.asOneBook = asOneBook
        analyse(item)
    }

    /// Read the folder again, after the user fixed something in it. What was edited stays,
    /// and when some of it cannot, `BookItem.rereadLosingEdits` waits for an answer.
    public func analyseAgain(_ item: BookItem, _ undo: UndoManager? = nil) {
        guard !isBusy(item) else { return }
        analyse(item, undo)
    }

    public func answerReread(_ item: BookItem, losingEdits: Bool, _ undo: UndoManager?) {
        guard let read = item.rereadLosingEdits else { return }
        item.rereadLosingEdits = nil
        guard losingEdits, let previous = item.plan, let original = item.original else { return }
        item.replacePlan(
            read.keepingEdits(of: previous, original: original).plan, original: read, undo)
        checkOutputs()
    }

    public func isBusy(_ item: BookItem) -> Bool {
        if case .converting = item.phase { true } else { false }
    }

    /// The ones being converted stay.
    public func remove(
        _ removed: [BookItem], _ undo: UndoManager? = nil, as action: BookItem.Action = .remove
    ) {
        let removed = removed.filter { !isBusy($0) }
        guard !removed.isEmpty else { return }
        let next = neighbour(of: removed)
        let wasSelected = removed.contains { selection.contains($0.id) }
        undo?.beginUndoGrouping()
        for item in removed { removeOne(item, undo, action) }
        undo?.endUndoGrouping()
        if wasSelected, selectedItems.isEmpty {
            select(next.map { [$0] } ?? [])
        }
        checkOutputs()
    }

    /// The one that takes their place in the list as it is seen, in the same group if there is any.
    private func neighbour(of removed: [BookItem]) -> BookItem? {
        let ids = Set(removed.map(\.id))
        let shown = BookItem.Group.allCases.flatMap { group in
            found(in: group).map { (group: group, item: $0) }
        }
        guard let index = shown.firstIndex(where: { ids.contains($0.item.id) }) else { return nil }
        let after = shown[index...].filter { !ids.contains($0.item.id) }
        let before = shown[..<index]
        return
            (after.first { $0.group == shown[index].group }
            ?? before.last { $0.group == shown[index].group } ?? after.first ?? before.last)?.item
    }

    private func removeOne(_ item: BookItem, _ undo: UndoManager?, _ action: BookItem.Action) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        // It keeps the book itself, with everything edited in it and its own undo.
        undo?.registerUndo(withTarget: self) { queue in
            MainActor.assumeIsolated { queue.putBack(item, at: index, undo, action) }
        }
        BookItem.name(action, undo)
        analyses.removeValue(forKey: item.id)?.cancel()
        items.remove(at: index)
        batch.removeAll { $0 == item.id }
        selection.remove(item.id)
    }

    private func putBack(
        _ item: BookItem, at index: Int, _ undo: UndoManager?, _ action: BookItem.Action
    ) {
        guard !items.contains(where: { $0.id == item.id }) else { return }
        undo?.registerUndo(withTarget: self) { queue in
            MainActor.assumeIsolated { queue.remove([item], undo, as: action) }
        }
        BookItem.name(action, undo)
        insert([item], at: index)
        // It may have been waiting for a batch that has ended.
        if item.phase == .waiting { item.phase = .editing }
        if item.plan == nil, item.analysisFailure == nil { analyse(item) }
        selectRestored(item)
        checkOutputs()
    }

    /// Never those that the search hides.
    public func removeDone(_ undo: UndoManager? = nil) {
        remove(found(in: .done), undo)
    }

    // MARK: Several books

    public func canJoin(_ books: [BookItem]) -> Bool {
        books.count > 1
            && books.allSatisfy { $0.phase == .editing && $0.plan != nil && !$0.isMissing }
    }

    /// Make one book of several, in that order, with what was edited in each. Undoing brings
    /// them back.
    public func join(_ books: [BookItem], _ undo: UndoManager? = nil) {
        guard canJoin(books), let first = items.firstIndex(where: { $0.id == books[0].id })
        else { return }
        let joined = BookItem(parts: books.flatMap(\.parts), quality: books[0].quality)
        joined.bookmarks = books.flatMap(\.bookmarks)
        joined.folderBookmark = books[0].folderBookmark
        joined.isFromLibrary = books[0].isFromLibrary
        joined.evensByDefault = books[0].evensByDefault
        if let choice = books[0].volumeChoice { joined.setInitialVolume(choice) }
        joined.asOneBook = books.contains(where: \.asOneBook)
        joined.plan = BookPlan.joined(books.compactMap(\.plan))
        joined.original = BookPlan.joined(books.compactMap(\.original))
        for book in books {
            joined.fingerprint.marks.merge(book.fingerprint.marks) { first, _ in first }
        }
        joined.reader = BookAnalyzer.version
        joined.phase = .editing
        joined.markEdited()

        let index = items[..<first].count { item in !books.contains { $0.id == item.id } }
        undo?.beginUndoGrouping()
        for book in books { removeOne(book, undo, .join) }
        undo?.registerUndo(withTarget: self) { queue in
            MainActor.assumeIsolated { queue.removeOne(joined, undo, .join) }
        }
        BookItem.name(.join, undo)
        undo?.endUndoGrouping()
        insert([joined], at: index)
        select([joined])
        checkOutputs()
    }

    /// Those that would land on a file that is already there.
    public func existing(in books: [BookItem]) -> [BookItem] {
        books.filter {
            $0.isEditable
                && ($0.outputExists && !$0.replacesExisting
                    || $0.savesInPlace && !$0.mayChangeOriginal)
        }
    }

    /// Permission to replace the file of each one.
    public func replaceExisting(_ books: [BookItem], _ undo: UndoManager?) {
        undo?.beginUndoGrouping()
        for book in existing(in: books) {
            if book.savesInPlace, !book.mayChangeOriginal { book.setSavesInPlace(true, undo) }
            if book.outputExists, !book.replacesExisting { book.setReplacesExisting(true, undo) }
        }
        undo?.endUndoGrouping()
    }

    // MARK: Between sessions

    /// Bring back the list of the last session. A book whose files are not there now stays,
    /// waiting for them.
    public func restore() async {
        guard let store, !isRestored else { return }
        let (books, damaged) = await Task.detached { store.load() }.value
        let restored = books.map(BookItem.init)
        insert(restored, at: 0)
        for (position, item) in restored.enumerated() {
            saved[item.id] = item.saveKey(position: position)
        }
        for item in restored { locate(item) }
        // Those of before there was a history.
        for item in items(in: .done) { history.add(item.signatures) }
        let wasSelected = Set(defaults.stringArray(forKey: "selection") ?? [])
        if selection.isEmpty { select(restored.filter { wasSelected.contains($0.id.uuidString) }) }
        if damaged > 0 { notice = .damaged(damaged) }
        isRestored = true
        checkOutputs()
        followChanges()
    }

    /// Look for the files that were missing, in case their disk is back.
    public func lookAgain() {
        for item in items where item.isMissing { locate(item) }
    }

    private func locate(_ item: BookItem) {
        for index in item.parts.indices {
            guard index < item.bookmarks.count, let bookmark = item.bookmarks[index],
                let url = Bookmark.resolve(bookmark)?.canonical,
                FileManager.default.fileExists(atPath: url.path)
            else { continue }
            if url.path != item.parts[index].path { item.movePart(index, to: url) }
            item.bookmarks[index] = Bookmark.make(url) ?? bookmark
        }
        // Only for its access: where the result goes depends on where the book is now.
        _ = item.folderBookmark.flatMap(Bookmark.resolve)
        found(item)
    }

    private func found(_ item: BookItem) {
        item.isMissing = !item.parts.allSatisfy {
            FileManager.default.fileExists(atPath: $0.path)
        }
        guard !item.isMissing, item.phase == .editing else { return }
        let files = item.plan?.files.map(\.url) ?? []
        if files.isEmpty || item.reader < BookAnalyzer.version
            || Fingerprint(files) != item.fingerprint
        {
            analyse(item)
        } else if item.needsCatalogue {
            if preferences.looksUpNewBooks { suggest(item) } else { item.lookup = nil }
        }
    }

    /// The user says where the missing folder or file is now.
    public func locate(_ item: BookItem, at url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        let url = url.canonical
        let index =
            item.parts.firstIndex { !FileManager.default.fileExists(atPath: $0.path) } ?? 0
        item.movePart(index, to: url)
        if index < item.bookmarks.count { item.bookmarks[index] = Bookmark.make(url) }
        found(item)
        checkOutputs()
    }

    /// Save shortly after any change, not with every key.
    private func followChanges() {
        withObservationTracking {
            _ = items.enumerated().map { $1.saveKey(position: $0) }
            _ = selection
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // Not started over with each change: progress would put it off for hours.
                if self.saving == nil {
                    self.saving = Task {
                        try? await Task.sleep(for: .seconds(1))
                        self.saving = nil
                        self.save()
                    }
                }
                self.followChanges()
            }
        }
    }

    /// Write what changed since the last time. False when something could not be kept.
    @discardableResult
    public func save() -> Bool {
        guard let store, isRestored else { return true }
        var keys: [BookItem.ID: BookItem.SaveKey] = [:]
        cannotSave = false
        for (position, item) in items.enumerated() {
            let key = item.saveKey(position: position)
            do {
                if saved[item.id] != key { try store.save(item.saved(position: position)) }
                keys[item.id] = key
            } catch {
                cannotSave = true
            }
        }
        for id in saved.keys where !items.contains(where: { $0.id == id }) {
            do { try store.remove(id) } catch {
                cannotSave = true
                keys[id] = saved[id]
            }
        }
        if !history.save() { cannotSave = true }
        saved = keys
        defaults.set(selection.map(\.uuidString), forKey: "selection")
        return !cannotSave
    }

    /// Books with changes that would be lost by quitting.
    public var withUnconvertedEdits: [BookItem] { items.filter(\.hasUnconvertedEdits) }

    /// Back to editing, to convert it again.
    public func reopen(_ item: BookItem, _ undo: UndoManager? = nil) {
        switch item.phase {
        case .done, .failed: item.phase = .editing
        default: return
        }
        if item.isOutdated {
            // Everything that was edited is in the file now, and what could be undone was
            // about the previous one.
            undo?.removeAllActions(withTarget: item)
            item.isOutdated = false
            item.plan = nil
            item.original = nil
            analyse(item)
        }
        checkOutputs()
    }

    /// The one that holds these books, so that they can be renamed in it.
    public func allowFolder(_ folder: URL) {
        _ = folder.startAccessingSecurityScopedResource()
        let folder = folder.canonical
        let bookmark = Bookmark.make(folder)
        for item in items {
            guard let file = item.finishedFile, file.path.path(below: folder.path) != nil else {
                continue
            }
            item.folderBookmark = bookmark
            // Something new to save.
            item.reading = UUID()
        }
        checkOutputs()
    }

    /// Another name for a file that is already finished, without making it again. It never
    /// replaces one.
    public func renameFinished(_ item: BookItem, _ name: String, _ undo: UndoManager?) {
        guard case .done(var outcome) = item.phase else { return }
        let old = outcome.output
        let name = OutputNaming.clean(name)
        let previous = old.deletingPathExtension().lastPathComponent
        guard !name.isEmpty, name != previous else { return }
        let path = [name + "." + old.pathExtension]
        guard let new = BookItem.place(path, in: old.deletingLastPathComponent()) else { return }
        // Only the case of its letters changes, and it would find itself.
        let isSame = DiskNames.key(name) == DiskNames.key(previous)
        guard isSame || !FileManager.default.fileExists(atPath: new.path) else {
            notice = .nameTaken(new.lastPathComponent)
            return
        }
        do {
            try FileManager.default.moveItem(at: old, to: new)
        } catch {
            notice = .cannotRename(old.lastPathComponent)
            return
        }
        if item.isOutdated { item.moveOriginal(to: new) }
        item.keepName(name)
        outcome.output = new
        item.phase = .done(outcome)
        item.reading = UUID()
        undo?.registerUndo(withTarget: self) { queue in
            MainActor.assumeIsolated { queue.renameFinished(item, previous, undo) }
        }
        BookItem.name(.fileName, undo)
        checkOutputs()
    }

    /// Name them all in the same way, in one step.
    public func name(_ books: [BookItem], _ pattern: String?, _ undo: UndoManager?) {
        undo?.beginUndoGrouping()
        for book in books { book.setNamePattern(pattern, undo) }
        undo?.endUndoGrouping()
        checkOutputs()
    }

    // MARK: Searching

    /// With what the automatic search already found, if it was not used.
    public func search(for item: BookItem) -> MetadataSearch {
        defer {
            item.suggestion = nil
            item.lookup = nil
        }
        if preferences.audibleCovers != .never { item.suggestion?.loadCover() }
        return item.suggestion ?? newSearch(item, loadsCover: preferences.audibleCovers != .never)
    }

    private func newSearch(_ item: BookItem, loadsCover: Bool) -> MetadataSearch {
        MetadataSearch(
            item: item, region: preferences.region,
            takesCover: preferences.audibleCovers == .whenAdded, loadsCover: loadsCover,
            source: makeSource)
    }

    /// The one of the catalogue for the book with that ASIN. Nothing is changed.
    public func onlineCover(asin: String) async throws -> CoverArt? {
        let source = makeSource(preferences.region)
        return try await source.cover(of: try await source.book(id: asin))
    }

    /// Where a cover for the book can be looked for, with what is known about it and what the
    /// settings allow.
    public func coverSources(for item: BookItem) -> [CoverSource] {
        guard let plan = item.plan else { return [] }
        return coverSources(for: plan).filter { preferences.fetch(of: $0) != .never }
    }

    private func coverSources(for plan: BookPlan) -> [CoverSource] {
        var sources: [CoverSource] = []
        if plan.tags.asin?.isEmpty == false { sources.append(.audible) }
        if plan.suggestedQuery.title?.isEmpty == false { sources.append(.apple) }
        if plan.tags.isbn?.isEmpty == false { sources.append(.libro) }
        return sources
    }

    /// Nil when that place does not have it. Nothing is changed.
    public func onlineCover(from place: CoverSource, for item: BookItem) async throws -> CoverArt? {
        guard let plan = item.plan else { return nil }
        return try await onlineCover(from: place, for: plan)
    }

    private func onlineCover(
        from place: CoverSource, for plan: BookPlan
    ) async throws -> CoverArt? {
        if place != .audible, let otherCovers { return try await otherCovers(place, plan) }
        let covers = CoverCatalogue(region: preferences.region, cache: preferences.cache)
        switch place {
        case .audible:
            guard let asin = plan.tags.asin else { return nil }
            return try await onlineCover(asin: asin)
        case .apple: return try await covers.apple(plan)
        case .libro: return try await covers.libro(isbn: plan.tags.isbn ?? "")
        case .files, .user: return nil
        }
    }

    /// The largest one of the places that are asked for each new book. `found` is the one of
    /// Audible, when the search already brought it.
    private func newCover(
        for plan: BookPlan, found: CoverArt? = nil, places: [CoverSource] = CoverSource.online
    ) async -> (cover: CoverArt?, source: CoverSource, isCut: Bool) {
        var best = (cover: found, source: CoverSource.audible, isCut: false)
        for place in coverSources(for: plan) where places.contains(place) {
            // It may have been changed while another one answered.
            guard preferences.fetch(of: place) == .whenAdded else { continue }
            // Nobody looks at it, and a title alone can be of another book.
            if place == .apple, plan.suggestedQuery.author?.isEmpty != false { continue }
            do {
                guard let cover = try await onlineCover(from: place, for: plan) else { continue }
                if best.cover.map(cover.isLarger) ?? true { best = (cover, place, best.isCut) }
            } catch {
                // The others may have it, and the user can still look for it.
                if (error as? MetadataError)?.isTemporary == true { best.isCut = true }
            }
        }
        return best
    }

    /// Only the cover, for a book whose details are not asked for or were not found.
    /// False when it has to wait for the connection.
    private func completeCover(_ item: BookItem) async -> Bool {
        guard let plan = item.plan, plan.cover == item.original?.cover else { return true }
        let new = await newCover(for: plan)
        guard let cover = new.cover else { return !new.isCut }
        if items.contains(where: { $0.id == item.id }),
            preferences.fetch(of: new.source) == .whenAdded
        {
            item.completeCover(cover, from: new.source, undo)
        }
        return true
    }

    private var makeSource: (AudnexusSource.Region) -> any MetadataSource {
        let cache = preferences.cache
        return source ?? { AudnexusSource(region: $0, cache: cache) }
    }

    /// Look a new book up, one at a time. What is certain completes it; the rest is left for
    /// the user to review.
    private func suggest(_ item: BookItem) {
        // It may still be waiting from before it was turned off, if its removal was undone.
        guard preferences.looksUpNewBooks else {
            item.lookup = nil
            return
        }
        lookups.append(item)
        guard lookup == nil else { return }
        // The user is waiting for other things.
        lookup = Task(priority: .utility) {
            while !lookups.isEmpty {
                let item = lookups.removeFirst()
                if preferences.searchesNewBooks,
                    item.canCompleteChapters || item.canCompleteISBN,
                    items.contains(where: { $0.id == item.id })
                {
                    if item.canCompleteChapters { await completeChapters(item) }
                    if item.canCompleteISBN { await completeISBN(item) }
                    continue
                }
                guard item.lookup == .waiting, items.contains(where: { $0.id == item.id }),
                    item.isEditable
                else { continue }
                guard preferences.searchesNewBooks else {
                    if await completeCover(item), item.lookup == .waiting { item.lookup = nil }
                    try? await Task.sleep(for: .milliseconds(10))
                    continue
                }
                let search = newSearch(
                    item, loadsCover: preferences.audibleCovers == .whenAdded)
                item.suggestion = search
                current = (item, search)
                search.search()
                // First the results, then the cover and the chapters of the likeliest.
                await search.finish()
                await search.finish()
                // Otherwise the user opened it, or it was turned off.
                if item.suggestion === search { await settle(item, search) }
                current = nil
                // Another turn, so that each book is undone on its own.
                try? await Task.sleep(for: .milliseconds(10))
            }
            lookup = nil
        }
    }

    private func settle(_ item: BookItem, _ search: MetadataSearch) async {
        // Without connection it waits for the next time.
        guard search.state == .results else { return }
        // Half of it would look finished and never be asked for again.
        guard !search.isIncomplete else {
            item.suggestion = nil
            return
        }
        guard let match = search.certain, item.isEditable, let plan = item.plan,
            let original = item.original
        else {
            item.lookup = .unsure
            // With something to review, the user sees its cover there.
            if search.candidates.isEmpty { _ = await completeCover(item) }
            return
        }
        let audible =
            preferences.audibleCovers == .whenAdded && search.selection == match.id
            ? search.cover : nil
        var full = plan
        full.complete(with: match, cover: nil, original: original, takesChapters: false)
        let new = await newCover(for: full, found: audible, places: [.apple, .libro])
        // The user opened it or removed it, or it was turned off, meanwhile.
        guard item.suggestion === search, item.isEditable,
            items.contains(where: { $0.id == item.id })
        else { return }
        item.suggestion = nil
        item.lookup = nil
        item.complete(
            with: match, cover: new.cover, from: new.source,
            takesChapters: preferences.takesOnlineChapters,
            fit: search.selection == match.id ? search.proposal?.fit : nil, undo)
    }

    /// The book was completed by an earlier version of the app, which left it in one chapter.
    /// Only its chapters are asked for, once.
    private func completeChapters(_ item: BookItem) async {
        guard preferences.searchesNewBooks, preferences.takesOnlineChapters,
            let asin = item.completion?.asin, let plan = item.plan
        else { return }
        let list: ChapterList
        do {
            list = try await makeSource(preferences.region).chapters(id: asin)
        } catch {
            // The next time, unless there is nothing to wait for.
            if (error as? MetadataError)?.isTemporary != true {
                item.chapterReader = SilenceFit.version
            }
            return
        }
        let fit: SilenceFit?
        do { fit = try await plan.silenceFit(for: list) } catch {
            // The files are not readable now.
            return
        }
        // It may have been edited or removed, or this turned off, meanwhile.
        guard preferences.searchesNewBooks, preferences.takesOnlineChapters,
            items.contains(where: { $0.id == item.id })
        else { return }
        item.completeChapters(with: list, fit: fit, undo)
        item.chapterReader = SilenceFit.version
        // Another turn, so that each book is undone on its own.
        try? await Task.sleep(for: .milliseconds(10))
    }

    /// The same for its ISBN.
    private func completeISBN(_ item: BookItem) async {
        guard preferences.searchesNewBooks, let asin = item.completion?.asin else { return }
        var isbn: String?
        do { isbn = try await makeSource(preferences.region).book(id: asin).isbn } catch {
            // The next time, unless there is nothing to wait for.
            if (error as? MetadataError)?.isTemporary == true { return }
        }
        // It may have been edited or removed, or this turned off, meanwhile.
        guard preferences.searchesNewBooks, items.contains(where: { $0.id == item.id }) else {
            return
        }
        if let isbn { item.completeISBN(isbn) }
        item.hasAskedISBN = true
    }

    /// Look up what is still waiting because the connection failed.
    public func retryLookups() {
        for item in items
        where item.needsCatalogue && !item.isMissing
            && item !== current?.0 && item.plan != nil
            && !lookups.contains(where: { $0 === item })
        {
            suggest(item)
        }
    }

    /// Nothing else leaves this Mac. What was already found stays.
    private func stopLookups() {
        lookups = []
        for item in items where item.lookup == .waiting { item.lookup = nil }
        // If the user opened it, it is not automatic any more.
        guard let (item, search) = current, item.suggestion === search else { return }
        search.stop()
        item.suggestion = nil
    }

    // MARK: Destination

    public func setDestination(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        destination = url
        for item in items { item.destination = url }
        // Without a bookmark the choice only lasts until the app quits.
        let bookmark = try? url.bookmarkData(options: .withSecurityScope)
        defaults.set(bookmark ?? (try? url.bookmarkData()), forKey: "destination")
        checkOutputs()
        let waiting = pending.compactMap(item)
        pending = []
        if !waiting.isEmpty { convert(waiting) }
    }

    private static func savedDestination(_ defaults: UserDefaults) -> URL? {
        guard let bookmark = defaults.data(forKey: "destination") else { return nil }
        var isStale = false
        let url =
            (try? URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                bookmarkDataIsStale: &isStale))
            ?? (try? URL(
                resolvingBookmarkData: bookmark, options: .withoutUI, bookmarkDataIsStale: &isStale))
        _ = url?.startAccessingSecurityScopedResource()
        return url
    }

    /// Whether each result would land on another file. Call it when the app comes back
    /// to the front.
    public func checkOutputs() {
        let active = items.filter {
            $0.plan != nil && ($0.phase == .editing || $0.phase == .waiting)
        }
        for item in active { placeNextToOriginal(item) }
        var disk = DiskNames()
        let owners = filesOfBooks
        numberRepeated(active, owners, &disk)
        // The one being converted has already claimed its name.
        let names = Dictionary(grouping: active + items.filter(isBusy)) {
            DiskNames.key($0.output?.path ?? $0.outputName)
        }
        for item in active {
            let name = DiskNames.key(item.output?.path ?? item.outputName)
            let conflict = (names[name]?.count ?? 0) > 1
            let isOriginal = item.isOriginal(item.output)
            let exists =
                !isOriginal
                && item.base.map { disk.contains(item.outputPath(item.number), in: $0) } ?? false
            let isOfAnother = exists && owners[name]?.contains { $0 != item.id } == true
            let isSame = exists && item.output.map { isSameBook(item, $0) } == true
            if item.outputIsSameBook != isSame { item.outputIsSameBook = isSame }
            if item.outputIsOriginal != isOriginal { item.outputIsOriginal = isOriginal }
            if item.outputIsOfAnother != isOfAnother { item.outputIsOfAnother = isOfAnother }
            if item.hasNameConflict != conflict { item.hasNameConflict = conflict }
            if item.outputExists != exists { item.outputExists = exists }
            // The approved file is gone. Whatever takes its place is another one.
            // And it was never about another path.
            if item.approvedOutput != nil, !exists || !item.isReplacementApproved {
                item.withdrawApproval()
            }
        }
    }

    // MARK: What is already there

    /// What was read from a file that has the name of a result. Nil when it is not a book.
    private struct Existing {
        var fingerprint: Fingerprint
        var identity: BookIdentity?
    }

    /// False until the file has been read, which is asked for here.
    private func isSameBook(_ item: BookItem, _ file: URL) -> Bool {
        guard item.existingFile == .sameBook, let plan = item.plan else { return false }
        guard let known = existing[file.path], known.fingerprint == Fingerprint([file]) else {
            if comparisons[file.path] == nil {
                comparisons[file.path] = Task {
                    await read(existing: file)
                    comparisons[file.path] = nil
                    checkOutputs()
                }
            }
            return false
        }
        return known.identity?.isSameBook(as: BookIdentity(plan)) == true
    }

    private func read(existing file: URL) async {
        let fingerprint = await Task.detached { Fingerprint([file]) }.value
        let plan = try? await BookAnalyzer.analyze(folder: file)
        existing[file.path] = Existing(
            fingerprint: fingerprint, identity: plan.map(BookIdentity.init))
    }

    /// Whatever has the name of a result is known before one takes its place.
    private func finishComparing() async {
        checkOutputs()
        while let task = comparisons.values.first { await task.value }
    }

    /// The files that some book of the list comes from, or that were made from it.
    private var filesOfBooks: [String: [BookItem.ID]] {
        var owners: [String: [BookItem.ID]] = [:]
        for item in items {
            var files = item.plan?.files.map(\.url) ?? []
            if case .done(let outcome) = item.phase { files.append(outcome.output) }
            for file in Set(files.map { DiskNames.key($0.path) }) {
                owners[file, default: []].append(item.id)
            }
        }
        return owners
    }

    /// Only where the app may write: when a folder was added, the one around it is closed.
    private func placeNextToOriginal(_ item: BookItem) {
        // A finished book can be deeper in the folder that was added.
        let original = item.savesInPlace ? item.finishedFile : nil
        let folder = (original ?? item.source).deletingLastPathComponent()
        let isUsed =
            preferences.placement == .original && !item.isFromLibrary
            && FileManager.default.isWritableFile(atPath: folder.path)
        if item.originalFolder != (isUsed ? folder : nil) {
            item.originalFolder = isUsed ? folder : nil
        }
    }

    /// Give each book the first number that is free, in the order of the list.
    private func numberRepeated(
        _ active: [BookItem], _ owners: [String: [BookItem.ID]], _ disk: inout DiskNames
    ) {
        func isNumbered(_ item: BookItem) -> Bool {
            item.existingFile == .keepBoth || item.existingFile == .sameBook
        }
        var taken = Set(
            items.filter(isBusy).compactMap(\.output?.path).map(DiskNames.key))
        for item in active where !isNumbered(item) {
            if item.number != nil { item.number = nil }
            if let path = item.output?.path { taken.insert(DiskNames.key(path)) }
        }
        for item in active where isNumbered(item) {
            var number: Int?
            while true {
                let output = item.output(number)
                let key = DiskNames.key(output?.path ?? item.outputPath(number).last ?? "")
                let isThere =
                    !item.isOriginal(output)
                    && item.base.map { disk.contains(item.outputPath(number), in: $0) } ?? false
                let isApproved = output != nil && item.approvedOutput == output
                let isSame =
                    isThere && item.existingFile == .sameBook
                    && owners[key]?.contains { $0 != item.id } != true
                    && output.map { isSameBook(item, $0) } == true
                if !taken.contains(key), !isThere || isApproved || isSame {
                    taken.insert(key)
                    break
                }
                number = (number ?? 1) + 1
            }
            if item.number != number { item.number = number }
        }
    }

    /// Pick the first free name, such as "Emma 2".
    public func chooseFreeName(_ item: BookItem, _ undo: UndoManager?) {
        let name = (item.outputName as NSString).deletingPathExtension
            .replacing(/\ \d+$/, with: "")
        let fileExtension = (item.outputName as NSString).pathExtension
        let folders = item.outputFolders
        func key(_ path: [String], _ base: URL?) -> String {
            DiskNames.key(((base.map { [$0.path] } ?? []) + path).joined(separator: "/"))
        }
        let taken = Set(
            items.filter { $0.id != item.id }.map { other in
                other.output.map { DiskNames.key($0.path) } ?? key([other.outputName], nil)
            })
        var disk = DiskNames()
        var number = 2
        while true {
            let path = folders + ["\(name) \(number).\(fileExtension)"]
            let isThere = item.base.map { disk.contains(path, in: $0) } ?? false
            if !isThere, !taken.contains(key(item.base == nil ? [path.last!] : path, item.base)) {
                break
            }
            number += 1
        }
        item.rename("\(name) \(number)", undo)
        checkOutputs()
    }

    // MARK: Converting

    public func convertReady() { convert(convertible) }

    public func retryFailed() {
        let books = failed
        for item in books { item.phase = .editing }
        checkOutputs()
        convert(books.filter { $0.group == .ready })
    }

    public func convert(_ books: [BookItem]) {
        guard !books.isEmpty else { return }
        checkOutputs()
        guard books.allSatisfy({ $0.base != nil }) else {
            pending = books.map(\.id)
            isChoosingDestination = true
            return
        }
        let ready = books.filter { $0.group == .ready }
        for item in ready { item.phase = .waiting }
        if conversion != nil {
            // One that failed in this same batch is already in it.
            batch += ready.map(\.id).filter { !batch.contains($0) }
            return
        }
        guard !ready.isEmpty else { return }
        batch = ready.map(\.id)
        conversion = Task { await runBatch() }
        onBatchStart?()
    }

    /// Forget the books that were going to be converted once there was a destination.
    public func cancelDestination() { pending = [] }

    /// Stop everything. The book in progress leaves nothing behind.
    public func stop() async {
        conversion?.cancel()
        await conversion?.value
    }

    private func runBatch() async {
        stayAwake(true)
        batchStart = .now
        var summary = Summary()
        let atOnce = preferences.booksAtOnce
        await withTaskGroup(of: Summary.self) { group in
            for _ in 0..<atOnce {
                group.addTask { await self.convertInTurn(sharing: atOnce) }
            }
            for await part in group {
                summary.done += part.done
                summary.withWarnings += part.withWarnings
                summary.failed += part.failed
            }
        }
        let wasStopped = Task.isCancelled
        for item in items(in: .waiting) { item.phase = .editing }
        stayAwake(false)
        conversion = nil
        batch = []
        batchTimeLeft = nil
        checkOutputs()
        if !wasStopped { onBatchEnd?(summary) }
    }

    /// Take waiting books until there are none.
    private func convertInTurn(sharing atOnce: Int) async -> Summary {
        var summary = Summary()
        while !Task.isCancelled {
            await finishComparing()
            guard let item = nextWaiting() else {
                guard batch.contains(where: { self.item($0)?.phase == .waiting }) else { break }
                // The user may take hours to come back.
                if isWaitingForReview { stayAwake(false) }
                try? await Task.sleep(for: .milliseconds(300))
                continue
            }
            stayAwake(true)
            await convertOne(item, sharing: atOnce)
            switch item.phase {
            case .done(let outcome) where !outcome.hasWarnings: summary.done += 1
            case .done: summary.withWarnings += 1
            case .failed: summary.failed += 1
            default: break
            }
        }
        return summary
    }

    /// Converting must not be cut short by the Mac going to sleep on its own.
    private func stayAwake(_ isOn: Bool) {
        if isOn, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Converting audiobooks")
        } else if !isOn, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }

    /// The batch has nothing left but the books that the user has open.
    public var isWaitingForReview: Bool {
        let books = batch.compactMap(item)
        return isConverting && nextWaiting() == nil
            && books.contains { $0.phase == .waiting }
            && !books.contains { if case .converting = $0.phase { true } else { false } }
    }

    private func nextWaiting() -> BookItem? {
        batch.lazy.compactMap(item).first { $0.phase == .waiting && !isUnderReview($0) }
    }

    private func convertOne(_ item: BookItem, sharing atOnce: Int) async {
        checkOutputs()
        guard item.problems.isEmpty, let plan = item.plan, let output = item.output,
            let folder = item.base
        else {
            // It was edited while waiting and now needs a decision.
            item.phase = .editing
            return
        }
        /// The finished book that is being changed, and moved if its place is another one.
        let original = item.savesInPlace ? item.finishedFile : nil
        let isInPlace = original != nil && item.outputIsOriginal
        // The same file, whatever the new name changes in the case of its letters.
        let target = isInPlace ? original ?? output : output
        if let original, FileManager.default.fileExists(atPath: original.path),
            Fingerprint([original]) != item.fingerprint
        {
            // Another app changed it since it was read, and that would be lost.
            analyse(item)
            return
        }
        let base = isInPlace ? target.deletingLastPathComponent() : folder
        item.started = output
        defer { item.started = nil }
        item.phase = .converting(fraction: 0, timeLeft: nil)
        let (events, feed) = AsyncStream.makeStream(
            of: Double.self, bufferingPolicy: .bufferingNewest(1))
        let start = ContinuousClock.now
        let progress = Task {
            for await fraction in events {
                guard isBusy(item) else { break }
                let elapsed = (ContinuousClock.now - start) / .seconds(1)
                // The first moments say nothing about the rest.
                let isTelling = fraction > 0.03 && elapsed > 2
                item.phase = .converting(
                    fraction: fraction,
                    timeLeft: isTelling ? elapsed * (1 - fraction) / fraction : nil)
                batchTimeLeft = timeLeft
            }
        }
        do {
            try Self.checkFiles(plan, target, isInPlace: isInPlace, base: base)
            let cores = ProcessInfo.processInfo.activeProcessorCount
            let job = Job(
                plan: plan, output: target, quality: item.quality,
                replacing: isInPlace || item.replacesExisting,
                encodes: preferences.filesAtOnce ?? max(1, min(8, cores / atOnce)),
                evensVolume: item.evensVolume)
            // The list can change while it converts.
            let signatures = item.signatures
            let result = try await convertBook(job) {
                if case .progress(let fraction) = $0 { feed.yield(fraction) }
            }
            // There is a new file there now, and nobody agreed to lose that one.
            for other in items
            where other.approvedOutput.map({ DiskNames.key($0.path) })
                == DiskNames.key(output.path)
            {
                other.withdrawApproval()
            }
            var output = output
            var leftOriginal = false
            if isInPlace, target.path != output.path, rename(target.path, output.path) != 0 {
                output = target
            } else if let original, !isInPlace {
                // The new file is complete. The old one goes, unless another app changed it.
                do {
                    guard Fingerprint([original]) == item.fingerprint else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    try FileManager.default.removeItem(at: original)
                    Self.removeFolder(of: original, title: item.title)
                } catch {
                    leftOriginal = true
                }
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: output.path))?[.size]
            feed.finish()
            await progress.value
            item.markConverted()
            history.add(signatures)
            item.ended = .now
            item.isOutdated = original != nil && !leftOriginal
            if item.isOutdated {
                item.moveOriginal(to: output)
                // Its edits are in the file now, and undoing them would do nothing.
                undo?.removeAllActions(withTarget: item)
            }
            item.withdrawOriginalApproval()
            item.phase = .done(
                BookItem.Outcome(
                    output: output, duration: result.duration, byteCount: size as? Int ?? 0,
                    chapters: result.chapters, keptOriginalAudio: result.keptOriginalAudio,
                    missing: item.missingFiles,
                    quieter: result.quieter.isEmpty
                        ? nil : result.quieter.map(\.lastPathComponent),
                    leftOriginal: leftOriginal ? true : nil))
        } catch {
            feed.finish()
            await progress.value
            if Task.isCancelled {
                item.phase = .editing
            } else {
                item.ended = .now
                item.phase = .failed(Failure(error, destination: base))
            }
        }
    }

    /// Seconds left for the whole batch, going on as until now.
    private var timeLeft: TimeInterval? {
        let elapsed = (ContinuousClock.now - batchStart) / .seconds(1)
        let done = batchFraction
        // The first moments say nothing about the rest.
        return done > 0.02 && elapsed > 2 ? elapsed * (1 - done) / done : nil
    }

    /// The folder that was only for the book, if nothing is left in it. Without the name of the
    /// book it can be the one where the user keeps them all.
    private static func removeFolder(of original: URL, title: String) {
        let folder = original.deletingLastPathComponent()
        let names = [title, original.deletingPathExtension().lastPathComponent]
        guard
            names.contains(where: {
                !$0.isEmpty && folder.lastPathComponent.localizedStandardContains($0)
            })
        else { return }
        let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        // The Finder leaves one in every folder that it shows.
        if files == [".DS_Store"] {
            try? FileManager.default.removeItem(at: folder.appending(path: ".DS_Store"))
        }
        // It fails when there is anything in it.
        rmdir(folder.path)
    }

    /// Clearer than whatever error these would cause halfway through.
    private static func checkFiles(
        _ plan: BookPlan, _ output: URL, isInPlace: Bool, base: URL
    ) throws {
        let files = FileManager.default
        // To replace a file, access to its folder is not needed.
        let destination = isInPlace ? output : base
        if isInPlace, !files.fileExists(atPath: output.path) {
            throw Failure(kind: .sourceMissing(output.lastPathComponent), detail: output.path)
        }
        guard files.fileExists(atPath: destination.path) else {
            throw Failure(
                kind: .destinationMissing(destination.lastPathComponent), detail: destination.path)
        }
        guard files.isWritableFile(atPath: destination.path) else {
            throw Failure(
                kind: .destinationNotWritable(destination.lastPathComponent),
                detail: destination.path)
        }
        let used = Set(plan.includedChapters.flatMap(\.pieces).map(\.file))
        for file in plan.files where used.contains(file.id) {
            guard files.isReadableFile(atPath: file.url.path) else {
                throw Failure(
                    kind: .sourceMissing(file.url.lastPathComponent), detail: file.url.path)
            }
        }
    }
}

extension Failure: Error {}
