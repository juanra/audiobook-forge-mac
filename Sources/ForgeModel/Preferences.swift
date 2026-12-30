import ForgeEngine
import Foundation
import Observation

public enum Placement: String, CaseIterable, Sendable {
    /// The folder that the user chose.
    case folder
    /// The one that holds the original, where the app may write in it.
    case original
}

/// What to do with a book when there is already a file with its name.
public enum ExistingFile: String, CaseIterable, Sendable {
    /// Replace the same book, and keep both when it is another one or that is not certain.
    case sameBook
    case ask, skip, keepBoth, replace
}

/// When a place with covers is asked for the one of a book.
public enum CoverFetch: String, CaseIterable, Sendable {
    /// By itself, for each new book.
    case whenAdded
    /// Only when the user looks for a cover.
    case onDemand
    case never
}

/// A way to name files that the user wrote. The name is optional: the pattern says it too.
public struct NameTemplate: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var pattern: String

    public init(name: String, pattern: String) {
        self.name = name
        self.pattern = pattern
    }
}

/// What the Settings window changes. New books and searches follow it.
@MainActor @Observable
public final class Preferences {
    @ObservationIgnored private let defaults: UserDefaults

    public var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: "appearance") }
    }
    /// When a long job ends while the user is in another app.
    public var notifies: Bool { didSet { defaults.set(notifies, forKey: "notifies") } }
    public var quality: ConversionQuality {
        didSet { defaults.set(quality.rawValue, forKey: "quality") }
    }
    /// Of new books. Never of those whose audio would be copied.
    public var evensVolume: Bool { didSet { defaults.set(evensVolume, forKey: "evensVolume") } }
    public var namePattern: String {
        didSet { defaults.set(namePattern, forKey: "namePattern") }
    }
    /// Each with a pattern that no other has.
    public private(set) var templates: [NameTemplate] {
        didSet { defaults.set(try? JSONEncoder().encode(templates), forKey: "nameTemplates") }
    }
    public var subfolders: Subfolders {
        didSet { defaults.set(subfolders.rawValue, forKey: "subfolders") }
    }
    public var format: OutputFormat { didSet { defaults.set(format.rawValue, forKey: "format") } }
    public var placement: Placement {
        didSet { defaults.set(placement.rawValue, forKey: "placement") }
    }
    public var existingFile: ExistingFile {
        didSet { defaults.set(existingFile.rawValue, forKey: "existingFile") }
    }
    /// A book that is already an M4B takes the changes itself, instead of a copy. Then it goes
    /// where the results go, with their naming.
    public var updatesOriginals: Bool {
        didSet { defaults.set(updatesOriginals, forKey: "updatesOriginals") }
    }
    public static let filesAtOnceRange = 1...16
    /// Of one book. Nil shares the processor among the books.
    public var filesAtOnce: Int? { didSet { defaults.set(filesAtOnce, forKey: "filesAtOnce") } }
    public var chapters: PreferredChapters {
        didSet { defaults.set(chapters.rawValue, forKey: "chapters") }
    }
    /// The details of each one, by itself.
    public var searchesNewBooks: Bool {
        didSet {
            defaults.set(searchesNewBooks, forKey: "searchesNewBooks")
            if !searchesNewBooks { onSearchesOff?() }
        }
    }
    /// Along with the details, never without them.
    public var takesOnlineChapters: Bool {
        didSet { defaults.set(takesOnlineChapters, forKey: "takesOnlineChapters") }
    }
    /// At once, because the next request may be about to leave.
    @ObservationIgnored var onSearchesOff: (() -> Void)?
    /// When it is not for new books, the cover in the results of a search starts unticked.
    public var audibleCovers: CoverFetch { didSet { save(audibleCovers, "audibleCovers") } }
    public var appleCovers: CoverFetch { didSet { save(appleCovers, "appleCovers") } }
    public var libroCovers: CoverFetch { didSet { save(libroCovers, "libroCovers") } }

    private func save(_ covers: CoverFetch, _ key: String) {
        defaults.set(covers.rawValue, forKey: key)
        if !looksUpNewBooks { onSearchesOff?() }
    }

    public func fetch(of source: CoverSource) -> CoverFetch {
        switch source {
        case .audible: audibleCovers
        case .apple: appleCovers
        case .libro: libroCovers
        case .files, .user: .never
        }
    }

    public var hasCoverSources: Bool {
        CoverSource.online.contains { fetch(of: $0) != .never }
    }

    /// Whether anything is asked for a new book by itself.
    var looksUpNewBooks: Bool {
        searchesNewBooks || CoverSource.online.contains { fetch(of: $0) == .whenAdded }
    }

    public static let cacheDaysChoices = [0, 1, 7, 30]
    /// How long the answers of the catalogue are kept. Zero keeps none.
    public var cacheDays: Int { didSet { defaults.set(cacheDays, forKey: "cacheDays") } }
    public var region: AudnexusSource.Region {
        didSet { defaults.set(region.rawValue, forKey: "region") }
    }
    public static let booksAtOnceRange = 1...4
    public var booksAtOnce: Int { didSet { defaults.set(booksAtOnce, forKey: "booksAtOnce") } }
    /// Separated by commas, the preferred one first.
    public var coverNames: String { didSet { defaults.set(coverNames, forKey: "coverNames") } }
    public var usesEmbeddedCovers: Bool {
        didSet { defaults.set(usesEmbeddedCovers, forKey: "usesEmbeddedCovers") }
    }

    public init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = defaults.string(forKey: "appearance").flatMap(Appearance.init) ?? .system
        notifies = defaults.object(forKey: "notifies") as? Bool ?? true
        quality =
            defaults.string(forKey: "quality").flatMap(ConversionQuality.init) ?? .original
        evensVolume = defaults.bool(forKey: "evensVolume")
        func choice<Choice: RawRepresentable<String> & Sendable>(_ key: String, _ standard: Choice)
            -> Choice
        {
            defaults.string(forKey: key).flatMap(Choice.init) ?? standard
        }
        let pattern = defaults.string(forKey: "namePattern") ?? OutputNaming.presets[0]
        namePattern = pattern
        if let data = defaults.data(forKey: "nameTemplates") {
            templates = (try? JSONDecoder().decode([NameTemplate].self, from: data)) ?? []
        } else {
            // Before there were templates, only one pattern of the user could be kept.
            templates =
                OutputNaming.presets.contains(pattern)
                ? [] : [NameTemplate(name: "", pattern: pattern)]
        }
        subfolders = choice("subfolders", .none)
        format = choice("format", .m4b)
        placement = choice("placement", .folder)
        existingFile = choice("existingFile", .sameBook)
        updatesOriginals = defaults.object(forKey: "updatesOriginals") as? Bool ?? true
        filesAtOnce = (defaults.object(forKey: "filesAtOnce") as? Int).map {
            min(max($0, Self.filesAtOnceRange.lowerBound), Self.filesAtOnceRange.upperBound)
        }
        chapters = choice("chapters", .automatic)
        let searches = defaults.object(forKey: "searchesNewBooks") as? Bool ?? true
        searchesNewBooks = searches
        takesOnlineChapters = defaults.object(forKey: "takesOnlineChapters") as? Bool ?? true
        if defaults.object(forKey: "audibleCovers") == nil {
            // It was one switch, which did nothing without the search. Kept now, because later
            // the search can be turned off on its own.
            let took = defaults.object(forKey: "takesOnlineCovers") as? Bool ?? true
            let covers = searches && took ? CoverFetch.whenAdded : .onDemand
            defaults.set(covers.rawValue, forKey: "audibleCovers")
        }
        audibleCovers = choice("audibleCovers", .onDemand)
        appleCovers = choice("appleCovers", .onDemand)
        libroCovers = choice("libroCovers", .onDemand)
        let days = defaults.object(forKey: "cacheDays") as? Int ?? 7
        cacheDays = Self.cacheDaysChoices.contains(days) ? days : 7
        region = defaults.string(forKey: "region").flatMap(AudnexusSource.Region.init) ?? .us
        let books = defaults.object(forKey: "booksAtOnce") as? Int ?? 2
        booksAtOnce = min(
            max(books, Self.booksAtOnceRange.lowerBound), Self.booksAtOnceRange.upperBound)
        coverNames = defaults.string(forKey: "coverNames") ?? "cover, folder"
        usesEmbeddedCovers = defaults.object(forKey: "usesEmbeddedCovers") as? Bool ?? true
    }

    public var naming: OutputNaming {
        var naming = OutputNaming()
        naming.pattern = namePattern
        naming.subfolders = subfolders
        naming.format = format
        return naming
    }

    // MARK: Name templates

    /// Whether another one, or one that comes with the app, already has it.
    public func hasPattern(_ pattern: String, besides id: NameTemplate.ID? = nil) -> Bool {
        OutputNaming.presets.contains(pattern)
            || templates.contains { $0.id != id && $0.pattern == pattern }
    }

    /// Add it, or change the one with its id. False when it would leave every book without a
    /// name of its own, or be repeated.
    @discardableResult
    public func save(_ template: NameTemplate) -> Bool {
        guard OutputNaming.hasToken(template.pattern),
            !hasPattern(template.pattern, besides: template.id)
        else { return false }
        if let index = templates.firstIndex(where: { $0.id == template.id }) {
            let previous = templates[index].pattern
            templates[index] = template
            if namePattern == previous { namePattern = template.pattern }
        } else {
            templates.append(template)
        }
        return true
    }

    /// The books that use it keep its pattern.
    public func remove(_ template: NameTemplate) {
        templates.removeAll { $0.id == template.id }
        if namePattern == template.pattern { namePattern = OutputNaming.presets[0] }
    }

    /// The answers that are still good, and where new ones go.
    public var cache: ResponseCache {
        ResponseCache.standard.lasting(TimeInterval(cacheDays) * 86_400)
    }

    var reading: ReadingOptions {
        ReadingOptions(
            coverNames: coverNames.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty },
            usesEmbeddedCover: usesEmbeddedCovers, chapters: chapters)
    }
}
