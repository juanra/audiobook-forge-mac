import ForgeEngine
import Foundation
import Observation

/// A book in the queue: where it comes from, what will be made of it and how it goes.
@MainActor @Observable
public final class BookItem: Identifiable {
    public enum Phase: Equatable {
        case analysing(read: Int, total: Int)
        /// Analysed. Whether it is ready depends on `problems`.
        case editing
        case waiting
        case converting(fraction: Double, timeLeft: TimeInterval?)
        case done(Outcome)
        case failed(Failure)
    }

    public struct Outcome: Equatable, Codable, Sendable {
        public internal(set) var output: URL
        public let duration: Double
        public let byteCount: Int
        public let chapters: Int
        public let keptOriginalAudio: Bool
        /// Files that could not be read and that the user agreed to leave out.
        public let missing: [String]
        /// Files that could not be made as loud as the others. Nil in older lists.
        public var quieter: [String]?
        /// The finished book it comes from could not be removed from where it was.
        public var leftOriginal: Bool?

        public var hasWarnings: Bool { !missing.isEmpty }
    }

    /// Something that has to be settled before converting.
    public enum Problem: Equatable {
        case analysis(Failure)
        /// Its files are not where they were: moved, deleted or on a disk that is not there.
        case missing(String)
        case unreadable([String])
        case nothingIncluded
        case outputExists(String)
        /// To rename it there, the app needs access to the folder that holds it.
        case needsFolder(String)
        /// It would be saved over the original file, and that needs permission again.
        case replacesOriginal(String)
        case sameNameAsAnother(String)
        /// It would not land where it says.
        case unusableName(String)
        /// There is a file with its name, and the user prefers to leave those alone.
        case skipped(String)
    }

    /// Something worth knowing that does not get in the way.
    public enum Note: Equatable {
        case leavesOutUnreadable([String])
        /// There are lists in the folder, but which one to use is up to the user.
        case hasLists([String])
        /// The only list there is, or the one in use, disagrees with the audio.
        case listDoesNotFit(String, [ListIssue])
        /// It is being looked up, or soon will be.
        case lookingUp
        /// What was missing was taken from the catalogue.
        case completed(Completion)
        /// The automatic search found nothing that looks like this book.
        case nothingCertain
        /// What the automatic search found, by title. Nothing has been taken from it.
        case suggestion(String)
        case searchFailed(MetadataError)

        var isFailedSearch: Bool { if case .searchFailed = self { true } else { false } }
    }

    /// Where the automatic search of a book is.
    enum Lookup: String, Codable, Sendable {
        /// Not done yet, or without connection.
        case waiting
        /// It found nothing certain. Up to the user.
        case unsure
    }

    /// Which book of the catalogue completed this one without asking.
    public struct Completion: Equatable, Codable, Sendable {
        public let asin: String
        public let title: String
        public let narrator: String?
        /// The details as they were left, to tell them from what the user changes later.
        var tags: BookTags
        /// In bytes, when the cover came from there too.
        let coverSize: Int?
        public let hasChapters: Bool
        /// As the catalogue words it, such as "english".
        var language: String?
    }

    public enum Group: CaseIterable {
        case converting, waiting, failed, review, analysing, ready, skipped, done
    }

    /// What a change does, for the Undo command.
    public enum Action: Sendable {
        case details, cover, fileName, quality, volume, saveInPlace, replace
        case include, exclude, renameChapter, moveChapters, chapterSource, discardChapters
        case hearNames
        case online, readAgain, add, remove, join, organize
    }

    /// The words for each action, which this module does not have.
    public static var actionName: ((Action) -> String)?

    public nonisolated let id: UUID
    /// The folder or finished book it comes from. The first one, when several were joined.
    public var source: URL { parts[0] }
    public internal(set) var parts: [URL]
    /// To find the parts again after quitting, even if they moved.
    @ObservationIgnored var bookmarks: [Data?] = []
    /// The folder around the original, when it came inside one that the user gave access to.
    /// Without it, saving there would only be possible until the app quits.
    @ObservationIgnored var folderBookmark: Data?
    /// Of the files as they were read, to notice changes made meanwhile.
    @ObservationIgnored var fingerprint = Fingerprint()
    /// Changes every time the files are read.
    var reading = UUID()
    public internal(set) var isMissing = false
    /// When the last conversion ended, well or not.
    public internal(set) var ended: Date?
    /// The original was replaced, so the plan is about a file that no longer exists.
    var isOutdated = false
    /// Called when undoing or redoing changes this book.
    @ObservationIgnored var onRestore: (() -> Void)?
    /// Undoing something in a book that has ended needs it back in editing.
    @ObservationIgnored var onReopen: (() -> Void)?
    public internal(set) var phase = Phase.analysing(read: 0, total: 0)
    public internal(set) var plan: BookPlan? {
        didSet {
            unreadableChapters = nil
            keptAudio = [:]
        }
    }
    /// Worked out from the plan, once for each one.
    @ObservationIgnored private var unreadableChapters: [PlannedChapter]?
    @ObservationIgnored private var keptAudio: [ConversionQuality: Bool] = [:]
    @ObservationIgnored private var lastNamed: Named?
    @ObservationIgnored private var lastPlace: (base: URL, path: [String], output: URL?)?
    public internal(set) var analysisFailure: Failure?
    /// The name typed by the user, if any, without extension.
    public private(set) var customName: String?
    /// The one chosen for this book. Nil follows the setting.
    public private(set) var namePattern: String?
    public private(set) var quality = ConversionQuality.original
    /// Nil until the user says it for this book.
    private(set) var volumeChoice: Bool?
    /// What the settings said when the book was added.
    @ObservationIgnored var evensByDefault = false
    /// It was offered by the library folder, where nothing is ever written.
    @ObservationIgnored var isFromLibrary = false
    /// Nil follows the setting.
    private var wantsInPlace: Bool?
    /// The only file that the user agreed to lose. Permission is never carried to another.
    private(set) var approvedOutput: URL?
    /// The finished book that the user agreed to change, wherever the result goes.
    private(set) var approvedOriginal: URL?
    var destination: URL?
    /// How to name the result. Without them, as always.
    var preferences: Preferences?
    /// The folder of the original, when the user wants the result there and it is allowed.
    var originalFolder: URL?
    /// To keep both when the name is taken.
    var number: Int?
    /// Where the conversion in progress writes, whatever changes meanwhile.
    var started: URL?
    /// What the automatic search prepared, until the user looks at it.
    public internal(set) var suggestion: MetadataSearch?
    var lookup: Lookup?
    /// It is, or will be, looked up online by itself.
    public var isLookingUp: Bool { lookup == .waiting }
    public internal(set) var completion: Completion?
    /// The version of `BookAnalyzer` that read it.
    @ObservationIgnored var reader = 0
    /// The version of `SilenceFit` that looked for its chapters in the audio.
    var chapterReader = SilenceFit.version
    /// False when it was completed by a version that did not take the ISBN.
    var hasAskedISBN = true
    /// The result would land on a file that is not the book itself.
    public internal(set) var outputExists = false
    /// The result takes the place of the finished book it comes from.
    var outputIsOriginal = false
    /// The file there is, or was made from, another book of the list.
    var outputIsOfAnother = false
    /// The file there is this same recording.
    var outputIsSameBook = false
    var hasNameConflict = false
    var asOneBook = false
    /// As it was read, to know what the user changed.
    @ObservationIgnored var original: BookPlan?
    /// What was read again, when using it would lose chapters edited by the user.
    public internal(set) var rereadLosingEdits: BookPlan?
    /// Changes with every edit, and goes back with undo.
    private var revision = UUID?.none
    private var convertedRevision = UUID?.none
    @ObservationIgnored private var lastEdit: String?

    init(parts: [URL], quality: ConversionQuality = .original) {
        id = UUID()
        self.parts = parts
        self.quality = quality
    }

    init(_ saved: SavedBook) {
        id = saved.id
        parts = saved.parts.map(\.url)
        bookmarks = saved.parts.map(\.bookmark)
        folderBookmark = saved.folderBookmark
        asOneBook = saved.asOneBook
        customName = saved.customName
        namePattern = saved.namePattern
        quality = saved.quality
        volumeChoice = saved.evensVolume
        evensByDefault = saved.evensByDefault ?? false
        isFromLibrary = saved.isFromLibrary ?? false
        wantsInPlace = saved.savesInPlace ? true : saved.savesCopy == true ? false : nil
        isOutdated = saved.isOutdated
        fingerprint = saved.fingerprint
        ended = saved.ended
        reader = saved.reader ?? 0
        chapterReader = saved.chapterReader ?? 0
        hasAskedISBN = saved.hasAskedISBN ?? false
        lookup = saved.lookup
        completion = saved.completion
        plan = saved.plan
        original = saved.original
        // The ones without a plan are read again.
        phase = .editing
        if let outcome = saved.outcome { phase = .done(outcome) }
        if let failure = saved.failure { phase = .failed(failure) }
        if saved.hasUnconvertedEdits { revision = UUID() }
    }

    /// Everything that has to survive quitting. Permission to replace a file does not: by
    /// then it may be another one.
    func saved(position: Int) -> SavedBook {
        var book = SavedBook(
            id: id, position: position,
            parts: parts.enumerated().map {
                .init(url: $1, bookmark: $0 < bookmarks.count ? bookmarks[$0] : nil)
            },
            asOneBook: asOneBook, customName: customName, quality: quality,
            savesInPlace: wantsInPlace == true, isOutdated: isOutdated, fingerprint: fingerprint,
            ended: ended, plan: plan, original: original, hasUnconvertedEdits: hasUnconvertedEdits,
            folderBookmark: folderBookmark, evensVolume: volumeChoice,
            evensByDefault: evensByDefault, isFromLibrary: isFromLibrary, reader: reader,
            lookup: lookup, completion: completion, chapterReader: chapterReader,
            hasAskedISBN: hasAskedISBN, savesCopy: wantsInPlace == false,
            namePattern: namePattern)
        if case .done(let outcome) = phase { book.outcome = outcome }
        if case .failed(let failure) = phase { book.failure = failure }
        return book
    }

    /// Equal while there is nothing new to save.
    struct SaveKey: Equatable {
        var position: Int
        var parts: [URL]
        var reading: UUID
        var revision: UUID?
        var convertedRevision: UUID?
        var ended: Date?
        var isFinal: Bool
        var asOneBook: Bool
        var lookup: Lookup?
        var completion: Completion?
        var chapterReader: Int
        var hasAskedISBN: Bool
    }

    func saveKey(position: Int) -> SaveKey {
        let isFinal =
            switch phase {
            case .done, .failed: true
            default: false
            }
        return SaveKey(
            position: position, parts: parts, reading: reading, revision: revision,
            convertedRevision: convertedRevision, ended: ended, isFinal: isFinal,
            asOneBook: asOneBook, lookup: lookup, completion: completion,
            chapterReader: chapterReader, hasAskedISBN: hasAskedISBN)
    }

    /// Everything that said where the part was now says where it is.
    func movePart(_ index: Int, to new: URL) {
        let old = parts[index]
        guard old != new else { return }
        parts[index] = new
        plan = plan?.moved(from: old, to: new)
        original = original?.moved(from: old, to: new)
        fingerprint = fingerprint.moved(from: old, to: new)
        reading = UUID()
    }

    // MARK: What to show

    /// Whether every word is in its details or in the names of its files, in any order.
    public func has(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let tags = plan?.tags
        let details =
            [
                title, tags?.title, tags?.artist, tags?.albumArtist, tags?.album, tags?.composer,
                tags?.series, tags?.asin, tags?.isbn,
            ].compactMap(\.self) + parts.map(\.lastPathComponent)
        let all = details.joined(separator: "\n")
        return words.allSatisfy { all.localizedStandardContains($0) }
    }

    public var title: String {
        if let title = plan?.tags.title, !title.isEmpty { return title }
        return source.hasDirectoryPath
            ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent
    }

    /// Up to two letters that stand for the title when there is no cover.
    public var initials: String {
        let words = title.split { !$0.isLetter && !$0.isNumber }
        // Articles and prepositions say little.
        let telling = words.filter { $0.count > 3 }
        return (telling.isEmpty ? words : telling).prefix(2).compactMap(\.first)
            .map(String.init).joined().uppercased()
    }

    public var isEditable: Bool { plan != nil && (phase == .editing || phase == .waiting) }

    public var group: Group {
        switch phase {
        case .analysing: .analysing
        case .editing:
            switch problems.first {
            case nil: .ready
            case .skipped: .skipped
            default: .review
            }
        case .waiting: .waiting
        case .converting: .converting
        case .done: .done
        case .failed: .failed
        }
    }

    public var problems: [Problem] {
        if isMissing { return [.missing(source.lastPathComponent)] }
        if let analysisFailure { return [.analysis(analysisFailure)] }
        guard let plan else { return [] }
        var problems: [Problem] = []
        let unreadable = unreadableChapters(of: plan)
        let included = unreadable.filter(\.isIncluded)
        if !included.isEmpty { problems.append(.unreadable(names(included, plan))) }
        if plan.includedChapters.isEmpty { problems.append(.nothingIncluded) }
        if base != nil, output == nil {
            problems.append(.unusableName(outputName))
        }
        if hasNameConflict { problems.append(.sameNameAsAnother(outputName)) }
        if savesInPlace, let finishedFile {
            let name = finishedFile.lastPathComponent
            if !mayChangeOriginal { problems.append(.replacesOriginal(name)) }
            if staysInFolder, originalFolder == nil, !outputIsOriginal {
                problems.append(.needsFolder(name))
            }
        }
        if outputExists, !replacesExisting {
            problems.append(
                existingFile == .skip ? .skipped(outputName) : .outputExists(outputName))
        }
        return problems
    }

    public var notes: [Note] {
        guard let plan, phase == .editing || phase == .waiting else { return [] }
        var notes: [Note] = []
        let excluded = unreadableChapters(of: plan).filter { !$0.isIncluded }
        if !excluded.isEmpty { notes.append(.leavesOutUnreadable(names(excluded, plan))) }
        let lists = plan.options.compactMap(\.list)
        if let list = plan.option?.list {
            if !list.issues.isEmpty {
                notes.append(.listDoesNotFit(list.urls[0].lastPathComponent, list.issues))
            }
        } else if !lists.isEmpty, plan.automaticSource == nil, plan.source == original?.source {
            if lists.count == 1, !lists[0].issues.isEmpty {
                notes.append(.listDoesNotFit(lists[0].urls[0].lastPathComponent, lists[0].issues))
            } else {
                notes.append(.hasLists(lists.map { $0.urls[0].lastPathComponent }))
            }
        }
        if let suggestion {
            if let found = suggestion.selected { notes.append(.suggestion(found.book.title)) }
            if case .failed(let error) = suggestion.state { notes.append(.searchFailed(error)) }
        }
        if let completion, completion.asin == plan.tags.asin {
            notes.append(.completed(completion))
        } else if lookup == .unsure, suggestion?.selected == nil, plan.tags.asin == nil {
            notes.append(.nothingCertain)
        } else if lookup == .waiting, !isMissing, !notes.contains(where: \.isFailedSearch) {
            notes.append(.lookingUp)
        }
        return notes
    }

    /// File name of the result, with extension.
    public var outputName: String {
        if let started { return started.lastPathComponent }
        return outputName(number)
    }

    private func outputName(_ number: Int?) -> String {
        let name = OutputNaming.clean(customName ?? "")
        return (name.isEmpty ? defaultName : name) + (number.map { " \($0)" } ?? "")
            + "." + (savesInPlace ? .m4b : preferences?.format ?? .m4b).rawValue
    }

    /// As the settings say, or the name of the source when that leaves nothing.
    public var defaultName: String { named.name }

    /// Every list and menu asks for the names of all the books, and making them is slow.
    /// What they come from is read each time, so that a change is always noticed.
    private struct Named {
        var naming: OutputNaming
        var tags: BookTags
        var title: String
        var name: String
        var folders: [String]
    }

    private var named: Named {
        let naming = naming
        let tags = plan?.tags ?? BookTags()
        let title = title
        if let last = lastNamed, last.naming == naming, last.tags == tags, last.title == title {
            return last
        }
        var used = tags
        if OutputNaming.clean(tags.album ?? "").isEmpty { used.album = title }
        let named = Named(
            naming: naming, tags: tags, title: title,
            name: naming.name(for: used, title: title), folders: naming.folders(for: used))
        lastNamed = named
        return named
    }

    private var naming: OutputNaming {
        var naming = preferences?.naming ?? OutputNaming()
        if let namePattern { naming.pattern = namePattern }
        return naming
    }

    /// Folders and name inside `base`, with another number.
    func outputPath(_ number: Int?) -> [String] {
        outputFolders + [outputName(number)]
    }

    /// The folder that has to be there. Those of the author and the like are made in it.
    public var base: URL? {
        originalFolder ?? (staysInFolder ? finishedFile?.deletingLastPathComponent() : destination)
    }

    /// The finished book only changes its name. In its own folder, more folders would nest
    /// with each update.
    private var staysInFolder: Bool { savesInPlace && preferences?.placement == .original }

    /// What to do with a file that is already there.
    var existingFile: ExistingFile { preferences?.existingFile ?? .ask }

    /// The folders that will be made in `base`.
    public var outputFolders: [String] { staysInFolder ? [] : named.folders }

    private func unreadableChapters(of plan: BookPlan) -> [PlannedChapter] {
        if let unreadableChapters { return unreadableChapters }
        let chapters = Self.unreadableChapters(of: plan)
        unreadableChapters = chapters
        return chapters
    }

    private static func unreadableChapters(of plan: BookPlan) -> [PlannedChapter] {
        let unreadable = Set(plan.files.filter { $0.audio == nil }.map(\.id))
        return plan.chapters.filter { chapter in
            chapter.pieces.contains { unreadable.contains($0.file) }
        }
    }

    private func names(_ chapters: [PlannedChapter], _ plan: BookPlan) -> [String] {
        let files = chapters.flatMap(plan.files).filter { $0.audio == nil }
        return files.map(\.url.lastPathComponent)
    }

    /// To recognise the folders it was made from, wherever they are later.
    var signatures: [String: BookSignature] {
        let files = plan?.files.map(\.url) ?? []
        func signature(_ files: [URL]) -> BookSignature? {
            BookSignature(files.map { ($0.lastPathComponent, fingerprint.marks[$0.path]?.size) })
        }
        var groups = [String: [URL]](
            uniqueKeysWithValues: parts.map { part in
                (part.path, files.filter { $0.path.path(below: part.path) != nil })
            })
        // A scan sees the folders that the user joined as separate books.
        if asOneBook {
            groups.merge(Dictionary(grouping: files) { $0.deletingLastPathComponent().path }) {
                whole, _ in whole
            }
        }
        return groups.compactMapValues(signature)
    }

    var missingFiles: [String] {
        plan.map { plan in names(unreadableChapters(of: plan).filter { !$0.isIncluded }, plan) }
            ?? []
    }

    /// Where the result will be, once there is a destination.
    public var output: URL? {
        if let started { return started }
        return output(number)
    }

    func output(_ number: Int?) -> URL? {
        guard let base else { return nil }
        let path = outputPath(number)
        if let lastPlace, lastPlace.base == base, lastPlace.path == path { return lastPlace.output }
        let output = Self.place(path, in: base)
        lastPlace = (base, path, output)
        return output
    }

    /// Nil unless the file is inside `base` with exactly these parts, each one as it is. The
    /// names are already clean: this is in case one ever is not.
    static func place(_ path: [String], in base: URL) -> URL? {
        guard base.isFileURL, !path.isEmpty,
            path.allSatisfy({ part in
                !["", ".", ".."].contains(part) && part.utf8.count <= 255
                    && !part.utf8.contains { $0 == UInt8(ascii: "/") || $0 == 0 }
            })
        else { return nil }
        let file = path.reduce(base) { $0.appending(path: $1, directoryHint: .notDirectory) }
        func parts(_ url: URL) -> [[UInt8]] {
            url.path.utf8.split(separator: UInt8(ascii: "/")).map(Array.init)
        }
        guard parts(file) == parts(base) + path.map({ Array($0.utf8) }) else { return nil }
        return file
    }

    /// Only a finished book whose audio is not encoded again: that would lose quality with
    /// no original to go back to.
    public var canSaveInPlace: Bool { finishedFile != nil && keepsAudio && !isFromLibrary }

    /// The finished book it comes from, which may be alone in the folder that was added.
    public var finishedFile: URL? {
        guard parts.count == 1, plan?.files.count == 1, let file = plan?.files.first?.url,
            file.pathExtension.lowercased() == "m4b"
        else { return nil }
        return file
    }

    /// Whether that is where the finished book already is, however the path is written.
    func isOriginal(_ output: URL?) -> Bool {
        guard savesInPlace, let output, let finishedFile else { return false }
        if output.path == finishedFile.path { return true }
        return DiskNames.key(output.lastPathComponent)
            == DiskNames.key(finishedFile.lastPathComponent)
            && FileManager.default.fileExists(atPath: output.path)
            && output.canonical.path == finishedFile.canonical.path
    }

    /// The finished book went to `new`, with everything that was edited.
    func moveOriginal(to new: URL) {
        guard let old = finishedFile else { return }
        plan = plan?.moved(from: old, to: new)
        original = original?.moved(from: old, to: new)
        fingerprint = Fingerprint([new])
        parts = [new]
        bookmarks = [Bookmark.make(new)]
        if originalFolder == nil { folderBookmark = nil }
        reading = UUID()
    }

    /// The changes go to the finished book it comes from, which is then moved and named like
    /// any other result, instead of leaving it as it was next to a copy.
    public var savesInPlace: Bool {
        (wantsInPlace ?? (preferences?.updatesOriginals == true)) && canSaveInPlace
    }

    /// What will be done with the book.
    public enum Work: CaseIterable, Sendable { case convert, update, copy }

    public var work: Work {
        savesInPlace ? .update : finishedFile != nil && keepsAudio ? .copy : .convert
    }

    /// The result took the place of the finished book it comes from.
    public var wasUpdated: Bool {
        if case .done = phase { isOutdated } else { false }
    }

    /// Whether the audio will be copied as it is.
    public var keepsAudio: Bool { couldKeepAudio && !evensVolume }

    /// Whether only evening the volume would make it be encoded again.
    public var couldKeepAudio: Bool {
        guard let plan else { return false }
        let quality = quality
        if let known = keptAudio[quality] { return known }
        let keeps = BookConverter.keepsAudio(plan, quality)
        keptAudio[quality] = keeps
        return keeps
    }

    /// Whether every file will be made equally loud. The setting alone never costs a book the
    /// audio that would be copied as it is.
    public var evensVolume: Bool { volumeChoice ?? (evensByDefault && !couldKeepAudio) }

    /// The setting to update the originals is a permission that lasts.
    var mayChangeOriginal: Bool {
        preferences?.updatesOriginals == true
            || (approvedOriginal != nil && approvedOriginal == finishedFile)
    }

    /// The settings never reach the file of another book of the list.
    public var replacesExisting: Bool {
        if isReplacementApproved { return true }
        guard !outputIsOfAnother else { return false }
        return existingFile == .replace || (existingFile == .sameBook && outputIsSameBook)
    }

    /// The user said so for this file.
    public var isReplacementApproved: Bool { approvedOutput != nil && approvedOutput == output }

    // MARK: Editing

    private struct Snapshot {
        var plan: BookPlan?
        var customName: String?
        var namePattern: String?
        var quality: ConversionQuality
        var volumeChoice: Bool?
        var wantsInPlace: Bool?
        var approvedOutput: URL?
        var approvedOriginal: URL?
        var revision: UUID?
        var completion: Completion?
    }

    /// There are changes that no finished file has yet.
    public var hasUnconvertedEdits: Bool { plan != nil && revision != convertedRevision }

    func markEdited() { revision = UUID() }

    func markConverted() { convertedRevision = revision }

    private var snapshot: Snapshot {
        get {
            Snapshot(
                plan: plan, customName: customName, namePattern: namePattern, quality: quality,
                volumeChoice: volumeChoice, wantsInPlace: wantsInPlace,
                approvedOutput: approvedOutput, approvedOriginal: approvedOriginal,
                revision: revision,
                completion: completion)
        }
        set {
            plan = newValue.plan
            customName = newValue.customName
            namePattern = newValue.namePattern
            quality = newValue.quality
            volumeChoice = newValue.volumeChoice
            wantsInPlace = newValue.wantsInPlace
            revision = newValue.revision
            completion = newValue.completion
            // Undoing can withdraw a permission but never give one: the file may be another by now.
            if approvedOutput != newValue.approvedOutput { approvedOutput = nil }
            if approvedOriginal != newValue.approvedOriginal { approvedOriginal = nil }
        }
    }

    /// Change the plan so that it can be undone. Consecutive edits with the same `key`,
    /// such as typing in one field, are undone together.
    public func edit(
        _ undo: UndoManager?, _ action: Action, key: String? = nil,
        _ change: (inout BookPlan) -> Void
    ) {
        guard isEditable, var plan else { return }
        change(&plan)
        register(undo, action, key: key)
        self.plan = plan
    }

    public func rename(_ name: String, _ undo: UndoManager?) {
        guard isEditable else { return }
        register(undo, .fileName, key: "name")
        customName = name.isEmpty ? nil : name
    }

    /// Name it with that template, or with that of the settings. A name that was typed gives way.
    public func setNamePattern(_ pattern: String?, _ undo: UndoManager?) {
        guard isEditable else { return }
        register(undo, .fileName)
        namePattern = pattern
        customName = nil
    }

    /// Of a file that is already on the disk with that name.
    func keepName(_ name: String) { customName = name }

    public func setQuality(_ quality: ConversionQuality, _ undo: UndoManager?) {
        guard isEditable else { return }
        register(undo, .quality)
        self.quality = quality
    }

    public func setEvensVolume(_ evens: Bool, _ undo: UndoManager?) {
        guard isEditable else { return }
        register(undo, .volume)
        volumeChoice = evens
    }

    /// What was chosen for the books that it was made of.
    func setInitialVolume(_ evens: Bool) { volumeChoice = evens }

    /// Asking for it is also the permission to change the original, this once.
    public func setSavesInPlace(_ isInPlace: Bool, _ undo: UndoManager?) {
        guard isEditable, canSaveInPlace || !isInPlace else { return }
        register(undo, .saveInPlace)
        wantsInPlace = isInPlace
        approvedOriginal = isInPlace ? finishedFile : nil
    }

    public func setReplacesExisting(_ replaces: Bool, _ undo: UndoManager?) {
        guard isEditable else { return }
        register(undo, .replace)
        approvedOutput = replaces ? output : nil
    }

    func withdrawApproval() { approvedOutput = nil }

    func withdrawOriginalApproval() { approvedOriginal = nil }

    private func register(_ undo: UndoManager?, _ action: Action, key: String? = nil) {
        defer { revision = UUID() }
        if let key, key == lastEdit { return }
        lastEdit = key
        registerRestore(of: snapshot, action, undo)
    }

    private func registerRestore(of old: Snapshot, _ action: Action, _ undo: UndoManager?) {
        undo?.registerUndo(withTarget: self) { item in
            MainActor.assumeIsolated {
                if !item.isEditable { item.onReopen?() }
                guard item.isEditable else {
                    item.keepStep(old, action, undo)
                    return
                }
                let current = item.snapshot
                item.snapshot = old
                item.lastEdit = nil
                item.registerRestore(of: current, action, undo)
                item.onRestore?()
            }
        }
        Self.name(action, undo)
    }

    /// A book that is being read or converted cannot change now, and the step must not be lost.
    /// shortcut: only for undo, one that is redone meanwhile is lost; keep it if anybody misses it
    private func keepStep(_ old: Snapshot, _ action: Action, _ undo: UndoManager?) {
        onRestore?()
        guard let undo, undo.isUndoing else { return }
        // Registered now, it would be something to redo.
        Task {
            undo.beginUndoGrouping()
            registerRestore(of: old, action, undo)
            undo.endUndoGrouping()
        }
    }

    static func name(_ action: Action, _ undo: UndoManager?) {
        if let undo, let name = actionName?(action) { undo.setActionName(name) }
    }

    /// The next edit is undone on its own, even in the same field.
    public func endEditing() { lastEdit = nil }

    // MARK: Chapters

    /// A chapter with everything a table shows about it.
    public struct Line: Identifiable {
        public let chapter: PlannedChapter
        /// Nil when it is left out of the book.
        public let number: Int?
        public let start: Double?
        /// Several when the chapter begins in one and ends in another.
        public let fileNames: [String]
        public let isReadable: Bool

        public var id: PlannedChapter.ID { chapter.id }
        public var duration: Double? {
            isReadable ? chapter.duration : nil
        }
    }

    public var lines: [Line] {
        guard let plan else { return [] }
        let files = Dictionary(uniqueKeysWithValues: plan.files.map { ($0.id, $0) })
        let numbers = chapterNumbers
        let starts = chapterStarts
        return plan.chapters.map { chapter in
            let files = chapter.pieces.compactMap { files[$0.file] }
            return Line(
                chapter: chapter, number: numbers[chapter.id], start: starts[chapter.id],
                fileNames: files.map(\.url.lastPathComponent),
                isReadable: files.allSatisfy { $0.audio != nil })
        }
    }

    public func setIncluded(_ isIncluded: Bool, _ ids: Set<PlannedChapter.ID>, _ undo: UndoManager?)
    {
        edit(undo, isIncluded ? .include : .exclude) { plan in
            for index in plan.chapters.indices where ids.contains(plan.chapters[index].id) {
                plan.chapters[index].isIncluded = isIncluded
            }
        }
    }

    public func renameChapter(_ id: PlannedChapter.ID, _ title: String, _ undo: UndoManager?) {
        edit(undo, .renameChapter, key: "chapter \(id)") { plan in
            guard let index = plan.chapters.firstIndex(where: { $0.id == id }) else { return }
            plan.chapters[index].title = title
        }
    }

    public func moveChapters(from offsets: IndexSet, to offset: Int, _ undo: UndoManager?) {
        edit(undo, .moveChapters) { plan in
            let moved = offsets.map { plan.chapters[$0] }
            let position = offset - offsets.count(in: 0..<offset)
            for index in offsets.reversed() { plan.chapters.remove(at: index) }
            plan.chapters.insert(contentsOf: moved, at: position)
        }
    }

    /// Drop the chapters before the one that is at `offset`.
    public func moveChapters(
        _ ids: Set<PlannedChapter.ID>, to offset: Int, _ undo: UndoManager?
    ) {
        guard let offsets = offsets(of: ids), !offsets.isEmpty else { return }
        moveChapters(from: offsets, to: offset, undo)
    }

    /// Move the chapters one place up or down, keeping them together.
    public func moveChapters(_ ids: Set<PlannedChapter.ID>, up: Bool, _ undo: UndoManager?) {
        guard canMoveChapters(ids, up: up), let offsets = offsets(of: ids),
            let first = offsets.first, let last = offsets.last
        else { return }
        moveChapters(from: offsets, to: up ? max(0, first - 1) : last + 2, undo)
    }

    public func canMoveChapters(_ ids: Set<PlannedChapter.ID>, up: Bool) -> Bool {
        guard isEditable, let plan, let offsets = offsets(of: ids), let first = offsets.first,
            let last = offsets.last
        else { return false }
        return up ? first > 0 : last < plan.chapters.count - 1
    }

    private func offsets(of ids: Set<PlannedChapter.ID>) -> IndexSet? {
        plan.map { plan in
            IndexSet(plan.chapters.indices.filter { ids.contains(plan.chapters[$0].id) })
        }
    }

    /// Where each included chapter will start in the finished book.
    public var chapterStarts: [PlannedChapter.ID: Double] {
        var starts: [PlannedChapter.ID: Double] = [:]
        var time = 0.0
        for chapter in plan?.includedChapters ?? [] {
            starts[chapter.id] = time
            time += chapter.duration
        }
        return starts
    }

    /// Position of each included chapter. The others are not in the book, so they have none.
    public var chapterNumbers: [PlannedChapter.ID: Int] {
        let chapters = plan?.includedChapters ?? []
        return Dictionary(uniqueKeysWithValues: chapters.enumerated().map { ($1.id, $0 + 1) })
    }

    /// Leave them out if any is in, otherwise bring them back.
    public func toggleIncluded(_ ids: Set<PlannedChapter.ID>, _ undo: UndoManager?) {
        setIncluded(!includesAny(of: ids), ids, undo)
    }

    public func includesAny(of ids: Set<PlannedChapter.ID>) -> Bool {
        plan?.includedChapters.contains { ids.contains($0.id) } ?? false
    }

    public func excludeUnreadable(_ undo: UndoManager?) {
        guard let plan else { return }
        setIncluded(false, Set(unreadableChapters(of: plan).map(\.id)), undo)
    }

    // MARK: Where the chapters come from

    public func use(_ source: ChapterSource, _ undo: UndoManager?) {
        guard source != plan?.source else { return }
        edit(undo, .chapterSource) { $0.use(source) }
    }

    public func discardChapterEdits(_ undo: UndoManager?) {
        edit(undo, .discardChapters) { $0.discardChapterEdits() }
    }

    /// Take the chapters from a playlist or cue sheet that the user chose.
    public func useList(_ url: URL, _ undo: UndoManager?) throws(ListError) {
        guard isEditable, var changed = plan else { return }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            try changed.add(try ListFile(contentsOf: url.standardizedFileURL))
        } catch let error as ListError {
            throw error
        } catch {
            throw .unreadable(url)
        }
        edit(undo, .chapterSource) { $0 = changed }
    }

    /// Replace the plan with what was read again. Undoing brings the previous one back.
    func replacePlan(_ new: BookPlan, original: BookPlan, _ undo: UndoManager?) {
        let revision = revision
        edit(undo, .readAgain) { $0 = new }
        self.original = original
        // Reading is not a change of the user.
        self.revision = revision
    }

    // MARK: What the catalogue completed

    /// Take what the files do not say from a book that is this one beyond doubt.
    func complete(
        with match: MatchCandidate, cover: CoverArt?, from source: CoverSource = .audible,
        takesChapters: Bool = true, fit: SilenceFit? = nil, _ undo: UndoManager?
    ) {
        guard isEditable, let plan, let original else { return }
        var new = plan
        new.complete(
            with: match, cover: cover, from: source, original: original,
            takesChapters: takesChapters, fit: fit)
        guard new.tags != plan.tags || new.cover != plan.cover || new.source != plan.source
        else { return }
        let revision = revision
        edit(undo, .online) { $0 = new }
        completion = Completion(
            asin: match.id, title: match.book.title,
            narrator: MetadataSearch.value(.narrator, in: match.book), tags: new.tags,
            coverSize: new.cover != plan.cover ? new.cover?.data.count : nil,
            hasChapters: new.source != plan.source, language: match.book.language)
        // Not a change of the user, so quitting loses nothing.
        self.revision = revision
    }

    /// Only a larger cover, when the user has neither chosen nor removed it.
    func completeCover(_ cover: CoverArt, from source: CoverSource, _ undo: UndoManager?) {
        guard isEditable, let plan, plan.cover == original?.cover,
            plan.cover.map(cover.isLarger) ?? true
        else { return }
        let revision = revision
        edit(undo, .online) { $0.setCover(cover, from: source) }
        // Not a change of the user, so quitting loses nothing.
        self.revision = revision
    }

    /// It was completed before the app knew how to find the chapters in the audio, and the
    /// user has changed nothing.
    var canCompleteChapters: Bool {
        guard let completion, let plan, let original else { return false }
        return chapterReader < SilenceFit.version && !completion.hasChapters
            && completion.asin == plan.tags.asin && revision == nil && phase == .editing
            && plan.includedChapters.count == 1 && plan.source == original.source
            && !plan.hasChapterEdits
    }

    /// Only the chapters of the book that completed it.
    func completeChapters(with list: ChapterList, fit: SilenceFit?, _ undo: UndoManager?) {
        guard canCompleteChapters, let completion, let plan, let original else { return }
        var new = plan
        new.completeChapters(with: list, original: original, fit: fit)
        guard new.source != plan.source else { return }
        let revision = revision
        edit(undo, .online) { $0 = new }
        self.completion = Completion(
            asin: completion.asin, title: completion.title, narrator: completion.narrator,
            tags: completion.tags, coverSize: completion.coverSize, hasChapters: true,
            language: completion.language)
        self.revision = revision
    }

    /// It was completed before the app knew about ISBNs.
    var canCompleteISBN: Bool {
        guard !hasAskedISBN, let completion, let plan, phase == .editing else { return false }
        return completion.asin == plan.tags.asin && plan.tags.isbn == nil
    }

    var needsCatalogue: Bool { lookup == .waiting || canCompleteChapters || canCompleteISBN }

    /// It cannot be undone on its own, or the first Undo of the day would be about something
    /// the user did not do. Reverting what the catalogue completed takes it away too.
    func completeISBN(_ isbn: String) {
        guard canCompleteISBN else { return }
        let revision = revision
        edit(nil, .online) { $0.tags.isbn = isbn }
        completion?.tags.isbn = isbn
        self.revision = revision
    }

    /// Back to what the files say, except for what the user changed since.
    public func revertCompletion(_ undo: UndoManager?) {
        guard let completion, let original else { return }
        edit(undo, .online) { plan in
            plan.restore(
                original, tags: completion.tags, coverSize: completion.coverSize,
                chapters: completion.hasChapters)
        }
        self.completion = nil
    }

    // MARK: Details

    /// False when the file is not an image that players can show.
    public func setCover(from url: URL, _ undo: UndoManager?) -> Bool {
        // One of the web would be downloaded here, with the window frozen.
        guard url.isFileURL else { return false }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        return (try? Data(contentsOf: url)).map { setCover($0, undo) } ?? false
    }

    public func setCover(
        _ data: Data, from source: CoverSource = .user, _ undo: UndoManager?
    ) -> Bool {
        guard let cover = CoverArt(data: data) else { return false }
        edit(undo, .cover) { $0.setCover(cover, from: source) }
        return true
    }

    public func removeCover(_ undo: UndoManager?) { edit(undo, .cover) { $0.setCover(nil, from: nil) } }

    /// Nil when there is no cover, or it was changed before the app kept its source.
    public var coverSource: CoverSource? {
        guard let cover = plan?.cover else { return nil }
        if cover == original?.cover { return .files }
        if let source = plan?.coverSource { return source }
        return completion?.coverSize == cover.data.count ? .audible : nil
    }

    // MARK: Text of the chapters

    /// One line for each chapter in the book, as players and `ChapterFile` read them.
    /// Whether there is anything to hear in them.
    public func canPlay(_ ids: Set<PlannedChapter.ID>) -> Bool {
        guard let plan, let first = plan.chapters.first(where: { ids.contains($0.id) }) else {
            return false
        }
        return !unreadableChapters(of: plan).contains { $0.id == first.id }
    }

    public func chapterText(_ ids: Set<PlannedChapter.ID>? = nil) -> String {
        let starts = chapterStarts
        return (plan?.includedChapters ?? []).filter { ids?.contains($0.id) ?? true }.map {
            let start = Duration.safeSeconds((starts[$0.id] ?? 0).rounded(.down))
            return "\(start.formatted(.time(pattern: .hourMinuteSecond))) \($0.title)"
        }.joined(separator: "\n")
    }

    public func setTag(
        _ tag: WritableKeyPath<BookTags, String?> & Sendable, _ value: String, _ undo: UndoManager?
    ) {
        edit(undo, .details, key: "\(tag)") { plan in
            // They are one thing for the user, but players look at one or the other.
            if tag == \.artist, plan.tags.albumArtist == plan.tags.artist {
                plan.tags.albumArtist = value.isEmpty ? nil : value
            }
            if tag == \.title, plan.tags.album == plan.tags.title {
                plan.tags.album = value.isEmpty ? nil : value
            }
            plan.tags[keyPath: tag] = value.isEmpty ? nil : value
        }
    }
}
