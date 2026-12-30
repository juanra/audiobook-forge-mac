import Foundation

/// Something in which a list does not agree with the audio of the book.
public enum ListIssue: Sendable, Equatable, Codable {
    /// Entries that point outside the book's folder. They are never read.
    case outside([String])
    /// Entries without a file in the folder.
    case missing([String])
    /// Files of the book that are not in the list. They go at the end.
    case omitted([String])
    /// Entries that repeat a file. Only the first counts.
    case repeated([String])
    /// Files with another length than the list says; the largest difference, in seconds.
    case differentLengths(files: Int, largest: Double)
    /// Chapters that begin out of order or after the end of their file. They are left out.
    case misplaced(Int)
    /// The list is for a file with another name, and this is the only one there is.
    case otherName(String)
}

/// Turns list files into chapters of the files that were found. The entries are only
/// compared with those files: nothing they name is ever opened.
struct ListOptions {
    let files: [SourceFile]
    let folder: URL
    /// To recognise "Author - Title" in the titles.
    let tags: BookTags

    /// Playlists give whole seconds, and programs that estimate the length of an MP3 are
    /// a little off.
    static let lengthTolerance = 3.0

    /// What each list gives, without repeating equal ones, and the only one that fits
    /// exactly, if there is just one.
    func options(for lists: [ListFile]) -> (options: [ChapterOption], exact: ChapterOption?) {
        // The Unicode variant first, in case both are there.
        let lists = lists.sorted {
            ($0.url.pathExtension.lowercased() == "m3u8" ? 0 : 1, $0.url.path)
                < ($1.url.pathExtension.lowercased() == "m3u8" ? 0 : 1, $1.url.path)
        }
        var options: [ChapterOption] = []
        for kind in [ListFile.Kind.cue, .playlist] {
            let group = lists.filter { $0.kind == kind }
            options +=
                Self.arePartsOfOneBook(group.map(resolve), files: files.count)
                ? [option(group)].compactMap(\.self) : group.compactMap { option([$0]) }
        }
        var different: [ChapterOption] = []
        for option in options
        where !different.contains(where: { Self.isEqual($0.chapters, option.chapters) }) {
            different.append(option)
        }
        let exact = different.filter { $0.list?.issues.isEmpty == true }
        return (different, exact.count == 1 ? exact[0] : nil)
    }

    private static func isEqual(_ a: [PlannedChapter], _ b: [PlannedChapter]) -> Bool {
        a.map(\.pieces) == b.map(\.pieces) && a.map(\.title) == b.map(\.title)
    }

    /// One list per disc: each is right about its files, and together they have them all.
    private static func arePartsOfOneBook(_ lists: [Resolved], files: Int) -> Bool {
        let parts = lists.map { Set($0.marks.map(\.file)) }
        return lists.count > 1
            && lists.allSatisfy { list in
                list.issues.allSatisfy { if case .omitted = $0 { true } else { false } }
            }
            && parts.reduce(0) { $0 + $1.count } == files
            && parts.reduce(Set()) { $0.union($1) }.count == files
    }

    /// Nil when the lists name none of the files.
    func option(_ lists: [ListFile]) -> ChapterOption? {
        let resolved = lists.map(resolve).filter { !$0.marks.isEmpty }.sorted {
            index(of: $0.marks[0].file) < index(of: $1.marks[0].file)
        }
        guard let first = resolved.first else { return nil }
        let marks = resolved.flatMap(\.marks)
        let (chapters, hasTitles) = chapters(marks, isCue: first.list.kind == .cue)
        return ChapterOption(
            source: .list(first.list.url), chapters: chapters,
            list: ChapterOption.ListSummary(
                kind: first.list.kind, urls: resolved.map(\.list.url), hasTitles: hasTitles,
                issues: lists.count > 1 ? [] : first.issues))
    }

    private func index(of file: SourceFile.ID) -> Int {
        files.firstIndex { $0.id == file } ?? .max
    }

    // MARK: Resolving

    private struct Mark {
        var file: SourceFile.ID
        var start: Double
        var title: String?
    }

    private struct Resolved {
        var list: ListFile
        var marks: [Mark] = []
        var issues: [ListIssue] = []
    }

    private func resolve(_ list: ListFile) -> Resolved {
        var result = Resolved(list: list)
        let finder = EntryFinder(
            files: files.map(\.url),
            folder: folder.isFolder ? folder : folder.deletingLastPathComponent(),
            list: list.url, ignoresExtension: list.kind == .cue)
        var outside: [String] = []
        var missing: [String] = []
        var repeated: [String] = []
        var lengths: [Double] = []
        var misplaced = list.misplaced
        var found: [String: EntryFinder.Result] = [:]
        var closed: Set<SourceFile.ID> = []

        // A cue sheet for one file, renamed since.
        let names = Set(list.entries.map(\.path))
        if list.kind == .cue, names.count == 1, let name = names.first, files.count == 1,
            finder.find(name) != .file(0)
        {
            found[name] = .file(0)
            result.issues.append(.otherName(EntryFinder.name(of: name)))
        }
        for entry in list.entries {
            let place = found[entry.path] ?? finder.find(entry.path)
            found[entry.path] = place
            let name = EntryFinder.name(of: entry.path)
            guard case .file(let index) = place else {
                if place == .outside { outside.append(name) } else { missing.append(name) }
                continue
            }
            let file = files[index]
            let last = result.marks.last
            if last?.file != file.id {
                if let last { closed.insert(last.file) }
                if closed.contains(file.id) {
                    repeated.append(name)
                    continue
                }
            } else if list.kind == .playlist {
                repeated.append(name)
                continue
            }
            if let audio = file.audio {
                if let expected = entry.duration,
                    abs(expected - audio.duration) > Self.lengthTolerance
                {
                    lengths.append(abs(expected - audio.duration))
                }
                let isLate = entry.start > audio.duration - 0.01
                let isBackwards = last?.file == file.id && entry.start <= last!.start + 0.01
                if isLate || isBackwards {
                    misplaced += 1
                    continue
                }
            } else if last?.file == file.id {
                // There is no audio to divide.
                misplaced += 1
                continue
            }
            result.marks.append(Mark(file: file.id, start: entry.start, title: entry.title))
        }

        let used = Set(result.marks.map(\.file))
        let omitted = files.filter { !used.contains($0.id) }.map(\.url.lastPathComponent)
        if !outside.isEmpty { result.issues.append(.outside(outside.unique)) }
        if !missing.isEmpty { result.issues.append(.missing(missing.unique)) }
        if !omitted.isEmpty { result.issues.append(.omitted(omitted)) }
        if !repeated.isEmpty { result.issues.append(.repeated(repeated.unique)) }
        if let largest = lengths.max() {
            result.issues.append(.differentLengths(files: lengths.count, largest: largest))
        }
        if misplaced > 0 { result.issues.append(.misplaced(misplaced)) }
        return result
    }

    // MARK: Chapters

    private func chapters(
        _ marks: [Mark], isCue: Bool
    ) -> (chapters: [PlannedChapter], hasTitles: Bool) {
        let titles = withoutAuthor(marks.map(\.title))
        let distinct = Set(titles.compactMap(\.self))
        // Many programs write the title of the book in every entry.
        let hasTitles =
            isCue
            ? distinct.count > 1 || (titles.count == 1 && distinct.count == 1)
            : distinct.count == titles.count
        let defaults = Dictionary(
            uniqueKeysWithValues: zip(files.map(\.id), BookAnalyzer.defaultTitles(files)))
        let durations = Dictionary(
            uniqueKeysWithValues: files.map { ($0.id, $0.audio?.duration ?? 0) })
        let perFile = Dictionary(grouping: marks, by: \.file).mapValues(\.count)

        var chapters: [PlannedChapter] = []
        for (index, mark) in marks.enumerated() {
            let isFirst = index == 0 || marks[index - 1].file != mark.file
            let next = index + 1 < marks.count ? marks[index + 1] : nil
            let duration = durations[mark.file] ?? 0
            // No audio is left out: the first chapter takes whatever is before its mark.
            let start = isFirst ? 0 : mark.start
            let end = next?.file == mark.file ? next!.start : duration
            let fallback =
                perFile[mark.file] == 1 ? defaults[mark.file] : nil
            chapters.append(
                PlannedChapter(
                    file: mark.file, range: start..<end,
                    title: (hasTitles ? titles[index] : nil) ?? fallback ?? "Chapter \(index + 1)"))
        }
        let used = Set(marks.map(\.file))
        for file in files where !used.contains(file.id) {
            chapters.append(
                PlannedChapter(
                    file: file.id, range: 0..<(file.audio?.duration ?? 0),
                    title: defaults[file.id] ?? ""))
        }
        return (chapters, hasTitles)
    }

    /// Players write "Author - Title". Only what is known to be the author or the book
    /// is removed, because a title can also have a dash.
    private func withoutAuthor(_ titles: [String?]) -> [String?] {
        let known = [tags.artist, tags.albumArtist, tags.album, tags.composer].compactMap(\.self)
        for name in known where titles.count > 1 {
            let prefix = name + " - "
            let isEverywhere = titles.allSatisfy {
                $0?.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil
                    && $0!.count > prefix.count
            }
            if isEverywhere { return titles.map { $0.map { String($0.dropFirst(prefix.count)) } } }
        }
        return titles
    }
}

/// Finds which file of the book an entry means, by its text alone.
struct EntryFinder {
    enum Result: Equatable {
        case file(Int)
        case missing, outside
    }

    private let files: [[String]]
    /// The files with each last part, so that a long list does not go through all of them.
    private let byName: [String: [Int]]
    private let folder: [String]
    private let list: [String]
    private let ignoresExtension: Bool

    /// Cue sheets often name the `.wav` that the audio was made from.
    init(files: [URL], folder: URL, list: URL, ignoresExtension: Bool) {
        self.ignoresExtension = ignoresExtension
        self.folder = Self.parts(folder.standardizedFileURL.path)
        self.list = Self.parts(list.deletingLastPathComponent().standardizedFileURL.path)
        let files = files.map { Self.parts($0.standardizedFileURL.path) }
        self.files = files
        byName = Dictionary(
            grouping: files.indices, by: { Self.stem(files[$0], ignoresExtension).last ?? "" })
    }

    /// The last part of a path in the style of any system.
    static func name(of path: String) -> String {
        path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    }

    func find(_ path: String) -> Result {
        var isInside = false
        for path in variants(path) {
            switch look(for: path) {
            case .file(let index): return .file(index)
            // Before its separators are understood, a Windows path looks like a plain name.
            case .missing: isInside = isInside || !path.contains("\\")
            case .outside: break
            }
        }
        return isInside ? .missing : .outside
    }

    /// As written, with Windows separators, and with escaped characters.
    private func variants(_ path: String) -> [String] {
        var path = path
        if let match = path.prefixMatch(of: /(?i)file:\/\/(?:localhost)?/) {
            path = String(path[match.range.upperBound...])
        } else if path.contains(/^[A-Za-z][A-Za-z0-9+.\-]+:\/\//) {
            // An address on the internet.
            return []
        }
        let plain = [path, path.replacing("\\", with: "/")]
        return plain + plain.compactMap(\.removingPercentEncoding)
    }

    private func look(for path: String) -> Result {
        let isAbsolute = path.hasPrefix("/") || path.contains(/^[A-Za-z]:\//)
        let wanted = Self.parts(path)
        guard !wanted.isEmpty else { return .missing }
        if isAbsolute {
            if let index = match(wanted) { return .file(index) }
            // Written on another computer, or before the folder was moved.
            return .init(
                byEnd(wanted), otherwise: wanted.starts(with: folder) ? .missing : .outside)
        }
        var isInside = false
        for base in [list, folder] {
            guard let full = Self.resolve(wanted, from: base) else { continue }
            if let index = match(full) { return .file(index) }
            isInside = isInside || full.starts(with: folder)
        }
        // Going up is a precise statement, so it is not guessed by the name.
        if wanted.contains("..") { return isInside ? .missing : .outside }
        return .init(byEnd(wanted), otherwise: .missing)
    }

    private func match(_ path: [String]) -> Int? {
        let candidates = candidates(path)
        let exact = candidates.filter { files[$0] == path }
        if exact.count == 1 { return exact[0] }
        guard ignoresExtension else { return nil }
        let similar = candidates.filter { Self.stem(files[$0]) == Self.stem(path) }
        return similar.count == 1 ? similar[0] : nil
    }

    /// The only file whose path ends like this one, comparing as many parts as needed.
    private func byEnd(_ path: [String]) -> Int? {
        let wanted = Self.stem(path, ignoresExtension)
        var candidates = candidates(path)
        for count in 1...wanted.count {
            candidates = candidates.filter { index in
                let file = Self.stem(files[index], ignoresExtension)
                return file.suffix(count) == wanted.suffix(count)
            }
            if candidates.count < 2 { return candidates.first }
        }
        return nil
    }

    private func candidates(_ path: [String]) -> [Int] {
        byName[Self.stem(path, ignoresExtension).last ?? ""] ?? []
    }

    private static func stem(_ path: [String], _ ignoresExtension: Bool = true) -> [String] {
        guard ignoresExtension else { return path }
        return path.dropLast() + [((path.last ?? "") as NSString).deletingPathExtension]
    }

    /// Accents have two spellings, and other systems do not care about case.
    private static func parts(_ path: String) -> [String] {
        path.precomposedStringWithCanonicalMapping.lowercased().split(separator: "/")
            .map(String.init).filter { $0 != "." }
    }

    private static func resolve(_ path: [String], from base: [String]) -> [String]? {
        var result = base
        for part in path {
            if part == ".." {
                guard !result.isEmpty else { return nil }
                result.removeLast()
            } else {
                result.append(part)
            }
        }
        return result
    }
}

extension [String] {
    fileprivate var unique: [String] {
        var seen: Set<String> = []
        return filter { seen.insert($0).inserted }
    }
}

extension EntryFinder.Result {
    fileprivate init(_ index: Int?, otherwise: Self) {
        self = index.map(Self.file) ?? otherwise
    }
}
