import Foundation

/// Finds the audio files that make up one book, in playback order.
///
/// The rules are those of the audiobook-forge CLI (`scanner.rs`, `merge_patterns.rs`):
/// when in doubt, folders and M4B files are taken as separate books.
struct BookFolder {
    var audio: [URL] = []
    /// Everything else next to the audio, where a cover may be.
    var covers: [URL] = []
    var lists: [URL] { covers.filter(ListFile.isList) }
    var isDiscSet = false
    var ignoredFolders: [URL] = []

    static let audioExtensions: Set = ["mp3", "m4a", "m4b", "flac"]

    /// `folder` may also be a single audio file.
    init(_ folder: URL, asOneBook: Bool = false) throws {
        if Self.isAudio(folder), !folder.isFolder {
            audio = [folder]
            // Those with its name. The folder may hold other books, or not be readable.
            covers = ListFile.extensions.sorted().map {
                folder.deletingPathExtension().appendingPathExtension($0)
            }.filter { FileManager.default.isReadableFile(atPath: $0.path) }
            return
        }
        let (files, subfolders) = try Self.contents(of: folder)
        let direct = files.filter(Self.isAudio)
        covers = files.filter { !Self.isAudio($0) }

        if !direct.isEmpty, !asOneBook {
            guard Self.isOneBook(direct) else {
                throw ForgeError.notOneBook(folder: folder, parts: direct)
            }
            audio = direct
            ignoredFolders = try subfolders.filter {
                try Self.contents(of: $0).files.contains(where: Self.isAudio)
            }
            return
        }

        // Folders such as "Scans" say nothing about the book, but an empty disc does.
        var parts = try subfolders.map { ($0, try Self.contents(of: $0).files) }
            .filter { folder, files in
                files.contains(where: Self.isAudio) || Self.discNumber(folder) != nil
            }
        let folders = parts.map(\.0)
        guard !parts.isEmpty || !direct.isEmpty else {
            throw ForgeError.noAudioFiles(folder: folder)
        }

        isDiscSet = Self.isCompleteDiscSet(folders)
        let isContainer = folders.count == 1 && Self.isGenericContainer(folders[0])
        guard isDiscSet || isContainer || asOneBook else {
            throw ForgeError.notOneBook(folder: folder, parts: folders)
        }
        if isDiscSet {
            // By number: `Pt. 1` comes before `Part 2`.
            parts.sort { Self.discNumber($0.0)!.number < Self.discNumber($1.0)!.number }
        }
        audio = direct
        for (folder, files) in parts {
            let tracks = files.filter(Self.isAudio)
            if tracks.isEmpty, !asOneBook { throw ForgeError.emptyDisc(folder) }
            audio += tracks
            covers += files.filter { !Self.isAudio($0) }
        }
        guard !audio.isEmpty else { throw ForgeError.noAudioFiles(folder: folder) }
    }

    /// The books in a folder, which may be one itself or a library of them. Each is a
    /// folder, or a file when several finished books share one. Folders that need the
    /// user to say whether they are one book are returned as they are.
    static func books(in folder: URL, depth: Int = 4) throws -> [URL] {
        let nested: [URL]
        do {
            let book = try BookFolder(folder)
            guard depth > 0 else { return [folder] }
            return try [folder]
                + book.ignoredFolders.flatMap { try books(in: $0, depth: depth - 1) }
        } catch ForgeError.emptyDisc {
            return [folder]
        } catch ForgeError.noAudioFiles {
            nested = try contents(of: folder).folders
        } catch ForgeError.notOneBook(_, let parts) {
            if !parts[0].isFolder {
                return parts.allSatisfy { $0.pathExtension.lowercased() == "m4b" }
                    ? parts : [folder]
            }
            // An incomplete disc set.
            if parts.count > 1, parts.allSatisfy({ discNumber($0) != nil }) { return [folder] }
            // Not `parts`: books can also be deeper, next to these.
            nested = try contents(of: folder).folders
        }
        guard depth > 0 else { return [] }
        return try nested.flatMap { try books(in: $0, depth: depth - 1) }
    }

    /// `2` before `10`, ignoring case, the same in every locale.
    static func naturallyPrecedes(_ a: String, _ b: String) -> Bool {
        let order = a.compare(
            b, options: [.numeric, .caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX"))
        return order == .orderedSame ? a < b : order == .orderedAscending
    }

    /// An M4B is usually a finished book, so several of them, or one next to its
    /// original files, are only joined when their names say they are parts.
    static func isOneBook(_ files: [URL]) -> Bool {
        let books = files.filter { $0.pathExtension.lowercased() == "m4b" }
        if books.isEmpty || files.count == 1 { return true }
        guard books.count == files.count else { return false }
        let names = files.map { $0.deletingPathExtension().lastPathComponent }
        let patterns = [
            /(?i)(.+?)\s*(?:part|pt\.?)\s*(\d+)/, /(?i)(.+?)\s*(?:disc|disk|cd)\s*(\d+)/,
            /(.+?)\s+(\d{1,2})/,
        ]
        return patterns.contains { pattern in
            let matches = names.compactMap { $0.wholeMatch(of: pattern) }
            let numbers = matches.compactMap { Int($0.2) }.sorted()
            return matches.count == names.count && Set(matches.map(\.1)).count == 1
                && (numbers == Array(1...names.count) || numbers == Array(0..<names.count))
        }
    }

    /// Whether the names are `CD 1`, `Title - Disc 02` or plain numbers, all of one
    /// kind and without gaps. `Series 1` and `Series 2` are different books.
    static func isCompleteDiscSet(_ folders: [URL]) -> Bool {
        let discs = folders.compactMap(discNumber)
        return folders.count > 1 && discs.count == folders.count
            && Set(discs.map(\.kind)).count == 1
            && discs.map(\.number).sorted() == Array(1...folders.count)
    }

    /// Whether the folder only holds the files of the book named by its parent.
    static func isGenericContainer(_ folder: URL) -> Bool {
        let name = folder.lastPathComponent
        let generic = /(?i)(?:mp3|m4a|m4b|aac|flac|ogg|audio|audiobook|files|tracks)/
        return name.wholeMatch(of: generic) != nil || discNumber(folder)?.kind == ""
    }

    /// `kind` is the text before the disc wording, or `#` for a plain number.
    static func discNumber(_ folder: URL) -> (kind: String, number: Int)? {
        let name = folder.lastPathComponent
        if name.wholeMatch(of: /[0-9]+/) != nil { return Int(name).map { ("#", $0) } }
        guard
            let match = name.wholeMatch(of: /(?i)(.*?)\b(?:part|pt\.?|disc|disk|cd)\s*([0-9]+)/),
            let number = Int(match.2)
        else { return nil }
        let kind = match.1.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " -_.,"))
        return (kind, number)
    }

    static func isAudio(_ file: URL) -> Bool {
        audioExtensions.contains(file.pathExtension.lowercased())
    }

    /// Visible regular files and folders, in natural order.
    static func contents(of folder: URL) throws -> (files: [URL], folders: [URL]) {
        // The size comes along, which on a network disk saves asking for it later.
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        let items = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ).sorted { naturallyPrecedes($0.lastPathComponent, $1.lastPathComponent) }
        return (
            try items.filter { try $0.resourceValues(forKeys: keys).isRegularFile == true },
            try items.filter { try $0.resourceValues(forKeys: keys).isDirectory == true }
        )
    }
}

extension URL {
    var isFolder: Bool { (try? resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
}

extension String {
    /// What follows `folder` in this path, with its slash, or an empty text when both are the
    /// same. Nil when it is not inside.
    ///
    /// Characters are no use here: a name can begin with a mark, which joins the slash.
    package func path(below folder: String) -> String? {
        let parts = unicodeScalars.split(separator: "/").map { String($0) }
        let base = folder.unicodeScalars.split(separator: "/").map { String($0) }
        guard parts.starts(with: base) else { return nil }
        return parts.dropFirst(base.count).map { "/" + $0 }.joined()
    }
}
