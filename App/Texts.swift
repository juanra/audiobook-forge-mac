import ForgeEngine
import ForgeModel
import SwiftUI

// The words for what the model says.

extension Double {
    /// "3 h 12 min", or seconds when it is shorter than a minute.
    var asLength: String {
        let duration = Duration.safeSeconds(self.rounded())
        return self < 60
            ? duration.formatted(.units(allowed: [.seconds], width: .abbreviated))
            : duration.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    /// "0:04:12"
    var asClock: String { Duration.safeSeconds(self).formatted(.time(pattern: .hourMinuteSecond)) }

    /// Without false precision: remaining time is a guess.
    var roughly: String {
        let seconds = self < 60 ? max(5, (self / 5).rounded() * 5) : (self / 60).rounded() * 60
        return seconds.asLength
    }
}

extension BookItem.Group {
    var title: LocalizedStringKey {
        switch self {
        case .converting: "In Progress"
        case .waiting: "Waiting"
        case .failed: "Failed"
        case .review: "Needs Review"
        case .analysing: "Reading"
        case .ready: "Ready"
        case .skipped: "Already Converted"
        case .done: "Finished"
        }
    }
}

extension BookItem.Work {
    var symbol: String {
        switch self {
        case .convert: "waveform"
        case .update: "tag"
        case .copy: "doc.on.doc"
        }
    }
}

/// The symbol and the name always at the same distance. The label of the system gives the symbol
/// a column of its own, so that distance changes with the width of each symbol.
struct ButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

extension LabelStyle where Self == ButtonLabelStyle {
    static var button: ButtonLabelStyle { ButtonLabelStyle() }
}

/// What the button that starts the work will do with some books, in its own words.
struct WorkLabel {
    private let counts: [(work: BookItem.Work, count: Int)]

    init(_ books: [BookItem]) {
        counts = BookItem.Work.allCases
            .map { work in (work, books.count { $0.work == work }) }
            .filter { $0.count > 0 }
    }

    var title: LocalizedStringKey { title(alwaysCounting: false) }

    func title(alwaysCounting: Bool) -> LocalizedStringKey {
        guard counts.count < 2 else { return "Process \(counts.reduce(0) { $0 + $1.count })" }
        let count = counts.first?.count ?? 0
        let showsOne = alwaysCounting && count > 0
        return switch counts.first?.work ?? .convert {
        case .convert: count > 1 || showsOne ? "Convert \(count)" : "Convert"
        case .update: count > 1 || showsOne ? "Update \(count)" : "Update"
        case .copy: count > 1 ? "Save \(count) Copies" : "Save a Copy"
        }
    }

    var symbol: String {
        counts.count > 1 ? "hammer" : (counts.first?.work ?? .convert).symbol
    }

    /// How many of each.
    var detail: String {
        counts.map { work, count in
            switch work {
            case .convert: String(localized: "\(count) to convert")
            case .update: String(localized: "\(count) to update")
            case .copy: String(localized: "\(count) to copy")
            }
        }.formatted()
    }
}

extension LocalizedStringResource {
    /// Of one book. The group with the same name in English is plural in other languages.
    static let finished = LocalizedStringResource("Finished (book)", defaultValue: "Finished")
    static let updated = LocalizedStringResource("Updated (book)", defaultValue: "Updated")
}

extension BookItem {
    private var hasWarnings: Bool {
        if case .done(let outcome) = phase { outcome.hasWarnings } else { false }
    }

    var symbol: String {
        switch group {
        case .converting: "gearshape.2"
        case .waiting: "clock"
        case .failed: "xmark.octagon.fill"
        case .review: "exclamationmark.triangle.fill"
        case .analysing: "doc.text.magnifyingglass"
        case .ready: work.symbol
        case .skipped: "checkmark.circle"
        case .done: hasWarnings ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
        }
    }

    var tint: Color {
        switch group {
        case .failed: .red
        case .review: .caution
        case .done: hasWarnings ? .caution : .green
        default: .secondary
        }
    }

    func progress(_ fraction: Double) -> LocalizedStringResource {
        let done = fraction.formatted(.percent.precision(.fractionLength(0)))
        return switch work {
        case .convert: "Converting, \(done)"
        case .update: "Updating, \(done)"
        case .copy: "Copying, \(done)"
        }
    }

    /// One line for the list, also read by VoiceOver.
    var status: LocalizedStringResource {
        switch phase {
        case .analysing(let read, let total):
            return total > 0 ? "Reading \(read) of \(total)" : "Waiting to be read"
        case .waiting: return "Waiting"
        case .converting(let fraction, _):
            return progress(fraction)
        case .done:
            return hasWarnings ? "Finished with missing parts" : wasUpdated ? .updated : .finished
        case .failed(let failure): return failure.kind.title
        case .editing: break
        }
        switch problems.first {
        case .analysis(let failure): return failure.kind.title
        case .unreadable(let names): return "\(names.count) files cannot be read"
        case .nothingIncluded: return "Every chapter is excluded"
        case .outputExists, .skipped: return "Already exists"
        case .missing: return "Cannot be found"
        case .needsFolder: return "Needs access to its folder"
        case .replacesOriginal: return "Would replace the original"
        case .sameNameAsAnother: return "Repeated name"
        case .unusableName: return "Name cannot be used"
        case nil:
            return "\((plan?.duration ?? 0).asLength)"
        }
    }
}

extension BookItem.Note {
    var isOffer: Bool {
        switch self {
        case .hasLists, .listDoesNotFit: true
        default: false
        }
    }

    var text: LocalizedStringResource {
        switch self {
        case .leavesOutUnreadable(let names):
            "The book will be missing \(names.formatted()), which cannot be read."
        case .hasLists(let names) where names.count > 1:
            "\(names.formatted()) also list the chapters. You can choose one in Chapters from."
        case .hasLists(let names): "“\(names.formatted())” also lists the chapters."
        case .suggestion(let title): "“\(title)” was found online."
        case .lookingUp: "Searching…"
        case .nothingCertain: "No certain match was found online."
        case .completed(let from):
            if let narrator = from.narrator {
                "Filled in from “\(from.title)”, narrated by \(narrator) (\(from.asin))."
            } else {
                "Filled in from “\(from.title)” (\(from.asin))."
            }
        case .searchFailed(let error): "Automatic search: \(String(localized: error.title))"
        case .listDoesNotFit(let name, let issues):
            "“\(name)” does not fit exactly.\n\(issues.map(\.text).joined(separator: "\n"))"
        }
    }
}

extension ListIssue {
    var text: String {
        switch self {
        case .outside(let names):
            String(localized: "It names \(names.brief) outside the folder, which is not read.")
        case .missing(let names): String(localized: "It names \(names.brief), not in the folder.")
        case .omitted(let names):
            String(localized: "It leaves out \(names.brief), added at the end.")
        case .repeated(let names):
            String(localized: "It repeats \(names.brief), used only once.")
        case .differentLengths(let files, let largest):
            String(
                localized:
                    "\(files) files have another length, by up to \(max(1, largest).asLength).")
        case .misplaced(let count):
            String(localized: "\(count) chapters begin outside the audio and are left out.")
        case .otherName(let name): String(localized: "It was made for “\(name)”.")
        }
    }
}

extension [String] {
    /// A list of files can be as long as the book.
    fileprivate var brief: String {
        count <= 3
            ? formatted()
            : (prefix(2) + [String(localized: "\(count - 2) more files")]).formatted()
    }
}

extension ListError {
    var title: LocalizedStringResource {
        switch self {
        case .unreadable(let url): "“\(url.lastPathComponent)” has no chapters to read"
        case .nothingInCommon(let url): "“\(url.lastPathComponent)” is for another book"
        }
    }

    var advice: LocalizedStringResource {
        switch self {
        case .unreadable:
            "Choose a playlist, a cue sheet, a text with a chapter in each line, or an EPUB with a table of contents."
        case .nothingInCommon: "It does not name any of the files of this one."
        }
    }
}

extension ChapterSource {
    var name: LocalizedStringResource {
        switch self {
        case .fileNames: "File Names"
        case .fileTitles: "File Tags"
        case .embedded: "Chapters in the Files"
        case .list(let url): "\(url.lastPathComponent)"
        case .names(let url): "\(url.lastPathComponent)"
        case .times(let url): "\(url.lastPathComponent), with its times"
        case .internet: "Internet"
        case .heard: "Names Heard"
        case .whole: "One Chapter"
        }
    }

    var symbol: String {
        switch self {
        case .fileNames: "doc"
        case .fileTitles: "music.note.list"
        case .embedded: "bookmark"
        case .list: "list.bullet"
        case .names: "text.book.closed"
        case .times: "clock"
        case .internet: "globe"
        case .heard: "ear"
        case .whole: "rectangle"
        }
    }
}

extension Failure.Kind {
    var isAboutDestination: Bool {
        switch self {
        case .destinationMissing, .destinationNotWritable, .diskFull: true
        default: false
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .noAudio: "There is no audio in this folder"
        case .severalBooks: "This does not look like a single book"
        case .emptyDisc(let disc): "There is no audio in “\(disc)”"
        case .unreadable(let names): "Cannot read \(names.formatted())"
        case .cutShort(let name): "“\(name)” is incomplete"
        case .sourceMissing(let name): "“\(name)” is no longer there"
        case .destinationMissing(let folder): "The folder “\(folder)” cannot be found"
        case .destinationNotWritable(let folder): "Cannot save in “\(folder)”"
        case .diskFull(let folder): "There is not enough space in “\(folder)”"
        case .outputExists(let name): "“\(name)” already exists"
        case .damagedResult: "The finished book did not pass its check"
        case .other: "Something went wrong"
        }
    }

    var advice: LocalizedStringResource {
        switch self {
        case .noAudio: "Add a folder with MP3, M4A, FLAC or M4B files."
        case .severalBooks(let parts):
            "It contains \(parts.formatted()). If they are parts of one book, join them. If not, add each one separately."
        case .emptyDisc:
            "The book would be incomplete. Copy the missing files and read the book again, or continue without that disc."
        case .unreadable, .cutShort:
            "Replace the file with a good copy and try again, or exclude it from the book."
        case .sourceMissing: "Put the file back, or connect its disk, and try again."
        case .destinationMissing: "Connect its disk and try again, or choose another folder."
        case .destinationNotWritable: "Choose another folder, or change its permissions in Finder."
        case .diskFull: "Free some space, or choose another folder."
        case .outputExists: "Edit the book to replace that file or use another name."
        case .damagedResult: "Nothing was saved. Try again."
        case .other:
            "Nothing was saved. Try again. If it happens again, the technical details say more."
        }
    }
}

extension BookQueue.Notice {
    var title: LocalizedStringResource {
        switch self {
        case .nothingFound: "No audiobooks found"
        case .looseTracks: "Add the folder, not its files"
        case .cannotRead(let names): "Cannot open \(names.formatted())"
        case .several: "Some items could not be added"
        case .listWithoutBook(let name): "“\(name)” does not match the book"
        case .noBook(let name): "There is no book for “\(name)”"
        case .nameTaken(let name): "“\(name)” already exists"
        case .cannotRename(let name): "“\(name)” could not be renamed"
        case .damaged(1): "One book of the list could not be restored"
        case .damaged(let count): "\(count) books of the list could not be restored"
        }
    }

    var message: LocalizedStringResource {
        switch self {
        case .nothingFound(let names):
            "There is no MP3, M4A, FLAC or M4B audio in \(names.formatted())."
        case .looseTracks: "The folder with the tracks becomes one book, in the right order."
        case .listWithoutBook:
            "Add the folder with its audio first, then choose it in Chapters from."
        case .noBook:
            "Choose a book that can be edited, or add the folder with its audio, and try again."
        case .damaged:
            "The saved details were damaged. Add the missing folders again. The other books are complete."
        case .nameTaken: "The file keeps its name. Write another one."
        case .cannotRename: "Check that it is still there and that you can change its folder in Finder."
        case .several(let notices):
            // Each one with its reason, as they would be alone.
            "\(notices.map { "\(String(localized: $0.title)). \(String(localized: $0.message))" }.joined(separator: "\n\n"))"
        case .cannotRead: "Check that you have permission to open it in Finder."
        }
    }
}

extension BookQueue.Summary {
    var text: LocalizedStringResource {
        let finished = done + withWarnings
        if failed > 0 { return "\(finished) finished, \(failed) failed" }
        if withWarnings > 0 { return "\(finished) finished, \(withWarnings) with missing parts" }
        return "\(finished) finished"
    }
}

extension MetadataError {
    var title: LocalizedStringResource {
        switch self {
        case .offline: "There is no connection"
        case .rateLimited: "Too many searches in a row"
        case .notFound, .invalidID: "The book was not found"
        case .emptyQuery: "Write a title or an author"
        case .unavailable, .unexpectedResponse: "The service is not answering"
        }
    }

    var advice: LocalizedStringResource {
        switch self {
        case .offline: "Check your internet connection. You can convert the book without it."
        case .rateLimited(let wait?): "Try again in \(wait.components.seconds) seconds."
        case .rateLimited: "Wait a minute and try again."
        case .notFound, .invalidID: "Try another region."
        case .emptyQuery: "At least one of them is needed."
        case .unavailable, .unexpectedResponse:
            "Try again later. You can convert the book without it."
        }
    }
}

extension MetadataField {
    var name: LocalizedStringResource {
        switch self {
        case .title: "Title"
        case .author: "Author"
        case .narrator: "Narrator"
        case .series: "Series"
        case .genre: "Genre"
        case .year: "Year"
        case .description: "Description"
        case .publisher: "Publisher"
        case .asin: "ASIN"
        }
    }
}

extension ChapterProposal {
    /// Why these chapters can be used, or cannot.
    var explanation: LocalizedStringResource {
        if let names {
            guard let (chapters, largest) = names.differentLengths else {
                return "Same number of chapters, with the same lengths."
            }
            return
                "\(chapters) chapters have another length, by up to \(largest.asLength). Compare the names before using them."
        }
        if marks != nil, let fit {
            return fit.isCertain
                ? "Your book has \(bookCount) chapters and this one has \(catalogueCount). There is a pause in your audio at each of its \(fit.cuts.count) changes of chapter."
                : "Your book has \(bookCount) chapters and this one has \(catalogueCount). Your audio pauses at \(fit.matched) of its \(fit.cuts.count) changes of chapter. Some may be out of place."
        }
        if marks != nil {
            return
                "Your book has \(bookCount) chapters and this one has \(catalogueCount). The total length is the same, so your audio can be divided at these times."
        }
        if !isAccurate {
            return
                "Your book has \(bookCount) chapters and this one has \(catalogueCount), and the catalog does not guarantee its times."
        }
        return difference > 0
            ? "Your book has \(bookCount) chapters and this one has \(catalogueCount). Your audio is \(max(1, difference).asLength) longer, so the times do not fit."
            : "Your book has \(bookCount) chapters and this one has \(catalogueCount). Your audio is \(max(1, -difference).asLength) shorter, so the times do not fit."
    }
}

extension ChapterListening {
    var status: LocalizedStringResource {
        switch state {
        case .waiting: "Waiting"
        case .needsLanguage: "Choose the language of the book"
        case .needsDownload: "This language is not on this Mac"
        case .downloading: "Downloading the speech model…"
        case .listening(let done, let total): "Listening to chapter \(done + 1) of \(total)…"
        case .ready: "\(chosen.count) of \(rows.count) chosen"
        case .unavailable: "This Mac cannot transcribe this language"
        case .failed: "The book could not be transcribed"
        case .notDownloaded: "The speech model could not be downloaded"
        }
    }
}

extension MetadataSearch.ChapterChoice {
    var name: LocalizedStringResource {
        switch self {
        case .keep: "Keep your chapters"
        case .names: "Use the new names"
        case .marks: "Use the new names and times"
        }
    }
}

extension AudnexusSource.Region {
    var name: String {
        Locale.current.localizedString(forRegionCode: self == .uk ? "GB" : rawValue.uppercased())
            ?? rawValue.uppercased()
    }
}

extension MatchCandidate {
    /// The words of the catalogue that have a translation, the others as they come.
    var editionName: String {
        switch edition.lowercased() {
        case "unabridged": String(localized: "Unabridged")
        case "abridged": String(localized: "Abridged")
        default: edition.replacing("_", with: " ").capitalized
        }
    }

    /// The catalogue gives it in English.
    var languageName: String {
        Self.languageCodes[language.lowercased()]
            .flatMap { Locale.current.localizedString(forLanguageCode: $0) }?.capitalized
            ?? language.capitalized
    }

    private static let languageCodes: [String: String] = {
        let english = Locale(identifier: "en")
        let names = Locale.LanguageCode.isoLanguageCodes.compactMap { code in
            english.localizedString(forLanguageCode: code.identifier).map {
                ($0.lowercased(), code.identifier)
            }
        }
        return Dictionary(names) { first, _ in first }
    }()
}

extension BookItem {
    /// The result, once it is finished.
    var finishedOutput: URL? {
        if case .done(let outcome) = phase { outcome.output } else { nil }
    }

    var hasEnded: Bool { group == .done || group == .failed }
}

extension BookItem.Action {
    /// After "Undo" and "Redo" in the Edit menu.
    var name: LocalizedStringResource {
        switch self {
        case .details: "Change of Details"
        case .cover: "Change of Cover"
        case .fileName: "Change of File Name"
        case .quality: "Change of Quality"
        case .volume: "Change of Volume"
        case .saveInPlace: "Change of Destination"
        case .replace: "Permission to Replace"
        case .include: "Include Chapters"
        case .exclude: "Exclude Chapters"
        case .renameChapter: "Rename Chapter"
        case .moveChapters: "Move Chapters"
        case .chapterSource: "Change of Chapters"
        case .discardChapters: "Discard Changes to Chapters"
        case .hearNames: "Use of Names Heard"
        case .online: "Search Online"
        case .readAgain: "Read Again"
        case .add: "Add Books"
        case .remove: "Remove from List"
        case .join: "Join as One Book"
        case .organize: "Organize Library"
        }
    }
}

extension ConversionQuality {
    /// By the size of the file, which is what changes. None sounds better than the source.
    var name: LocalizedStringResource {
        switch self {
        case .original: "Original"
        case .mono64: "Smallest: mono, 64 kbps"
        case .stereo96: "Small: stereo, 96 kbps"
        case .stereo128: "Medium: stereo, 128 kbps"
        case .stereo192: "Large: stereo, 192 kbps"
        case .stereo256: "Largest: stereo, 256 kbps"
        }
    }

    func effect(on plan: BookPlan, evensVolume: Bool) -> LocalizedStringResource {
        guard evensVolume || !BookConverter.keepsAudio(plan, self) else {
            return self == .original
                ? "The audio is copied as it is."
                : "The audio already takes no more than this, so it is copied as it is."
        }
        guard let bitRate else {
            let others = evensVolume ? [] : BookConverter.filesNotLikeTheRest(plan)
            return others.isEmpty
                ? "The audio is encoded as AAC, with a similar size."
                : "The audio is encoded as AAC, with a similar size. It cannot be copied as it is because these files have another format: \(others.map(\.lastPathComponent).brief)"
        }
        let size = Int64(plan.duration * Double(bitRate) / 8).formatted(.byteCount(style: .file))
        return bitRate > plan.sourceBitRate
            ? "About \(size). Larger than the source, but it does not sound better."
            : "About \(size)."
    }
}

extension ChapterImport {
    func explanation(_ fit: ChapterFit) -> LocalizedStringResource {
        if takesTimes {
            if fit.misplaced > 0 {
                return
                    "\(fit.misplaced) of the times go back or are after the end of the audio, so the times cannot be used."
            }
            return "Your audio is divided at these times."
        }
        if fit.names != nil { return "Same number of chapters as the book." }
        return
            "The book has \(fit.bookCount) chapters and there are \(used.count) names. Turn off those that are not in the audio."
    }
}

extension CoverSource {
    var name: LocalizedStringResource {
        switch self {
        case .files: "From the files"
        case .audible: "Audible"
        case .apple: "Apple Books"
        case .libro: "Libro.fm"
        case .user: "Chosen by you"
        }
    }
}

extension ShapeStyle where Self == Color {
    /// Orange that can be read as text on a light background too.
    static var caution: Color { Color("Caution") }
}

enum Sheet {
    /// Around what every sheet has inside.
    static let margin: CGFloat = 20
}
