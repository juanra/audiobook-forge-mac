import Foundation

/// A playlist or a cue sheet: which files make up the book, in what order, and where its
/// chapters begin. Reading one never opens the files it names.
public struct ListFile: Sendable, Equatable {
    public enum Kind: Sendable, Codable { case playlist, cue }

    public let url: URL
    public let kind: Kind
    var entries: [Entry] = []
    var album: String?
    var performer: String?
    var genre: String?
    var year: String?
    /// Tracks of a cue sheet without a usable position.
    var misplaced = 0

    struct Entry: Equatable {
        /// As written in the file.
        var path: String
        var title: String?
        /// Where it begins in the file, in seconds.
        var start = 0.0
        /// As the playlist says, in seconds.
        var duration: Double?
    }

    public static let extensions: Set = ["m3u", "m3u8", "cue"]

    public static func isList(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    public init(contentsOf url: URL) throws {
        self.init(try Self.text(of: url), url: url)
        guard !entries.isEmpty, entries.count <= Self.maximumEntries else {
            throw ListError.unreadable(url)
        }
    }

    static func text(of url: URL) throws -> String {
        guard let file = try? FileHandle(forReadingFrom: url) else {
            throw ListError.unreadable(url)
        }
        defer { try? file.close() }
        // The longest real ones take some hundred kilobytes.
        let limit = 1 << 20
        guard let data = try? file.read(upToCount: limit + 1), data.count <= limit else {
            throw ListError.unreadable(url)
        }
        return text(data)
    }

    /// Far more than any book has. Beyond them, the file is something else.
    static let maximumEntries = 10_000
    /// No path or title is longer, so such a line is damage and is skipped.
    static let maximumLine = 4_096

    init(_ text: String, url: URL) {
        self.url = url
        kind = url.pathExtension.lowercased() == "cue" ? .cue : .playlist
        // CRLF is a single character in Swift, and counts as a line break.
        let lines = text.split(whereSeparator: \.isNewline)
            .filter { $0.utf8.count <= Self.maximumLine }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if kind == .cue { readCue(lines) } else { readPlaylist(lines) }
    }

    /// By its mark, then as UTF-8, and otherwise in the encoding of old Windows programs.
    static func text(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
            let text = String(data: data, encoding: .utf16)
        {
            return text
        }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        // shortcut: old files in other than Western languages come out with wrong letters,
        // until someone has one and the encoding can be asked for.
        return String(data: body, encoding: .utf8) ?? String(data: body, encoding: .windowsCP1252)
            ?? String(data: body, encoding: .isoLatin1) ?? ""
    }

    // MARK: M3U

    private mutating func readPlaylist(_ lines: [String]) {
        var title: String?
        var duration: Double?
        for line in lines where !line.isEmpty {
            if let value = line.value(after: "#EXTINF:") {
                (duration, title) = Self.information(value)
            } else if let value = line.value(after: "#PLAYLIST:") ?? line.value(after: "#EXTALB:") {
                album = album ?? value.nonEmpty
            } else if let value = line.value(after: "#EXTART:") {
                performer = performer ?? value.nonEmpty
            } else if let value = line.value(after: "#EXTGENRE:") {
                genre = genre ?? value.nonEmpty
            } else if !line.hasPrefix("#") {
                entries.append(Entry(path: line, title: title, duration: duration))
                (title, duration) = (nil, nil)
            }
        }
    }

    /// `123,Title`, with optional attributes before the comma: `-1 logo="a,b",Title`.
    private static func information(_ text: String) -> (duration: Double?, title: String?) {
        var isQuoted = false
        let comma = text.firstIndex { character in
            if character == "\"" { isQuoted.toggle() }
            return character == "," && !isQuoted
        }
        let head = text[..<(comma ?? text.endIndex)]
        let seconds = head.prefixMatch(of: /\s*(\d+(?:\.\d+)?)/).flatMap { Double($0.1) }
        let title = comma.flatMap { String(text[text.index(after: $0)...]).nonEmpty }
        // Zero and -1 both mean unknown.
        return (seconds?.plausibleLength.flatMap { $0 > 0 ? $0 : nil }, title)
    }

    // MARK: Cue

    private mutating func readCue(_ lines: [String]) {
        var file: String?
        var track: (title: String?, isAudio: Bool, isPlaced: Bool)?

        func finish(_ list: inout ListFile) {
            if let track, track.isAudio, !track.isPlaced { list.misplaced += 1 }
        }
        for line in lines {
            if let value = line.value(after: "FILE ") {
                file = Self.fileName(value)
            } else if let value = line.value(after: "TRACK ") {
                finish(&self)
                // The others hold data, on discs that are also a CD-ROM.
                track = (nil, value.uppercased().hasSuffix("AUDIO"), false)
            } else if let value = line.value(after: "TITLE ") {
                if track == nil {
                    album = Self.unquoted(value).nonEmpty
                } else {
                    track?.title = Self.unquoted(value).nonEmpty
                    // Out of the usual order, but legal.
                    if track?.isPlaced == true { entries[entries.count - 1].title = track?.title }
                }
            } else if let value = line.value(after: "PERFORMER ") {
                // That of a track is usually whoever reads it.
                if track == nil { performer = Self.unquoted(value).nonEmpty }
            } else if let value = line.value(after: "REM GENRE ") {
                genre = Self.unquoted(value).nonEmpty
            } else if let value = line.value(after: "REM DATE ") {
                year = value.firstMatch(of: /\d{4}/).map { String($0.0) }
            } else if let value = line.value(after: "INDEX "), let file, let current = track,
                current.isAudio, !current.isPlaced,
                // The others mark the pause before the track, which belongs to the previous one.
                let index = value.wholeMatch(of: /0*1\s+(\d+):(\d{1,2}):(\d{1,2})/),
                let minutes = Double(index.1), let seconds = Double(index.2),
                let frames = Double(index.3), seconds < 60, frames < 75,
                (minutes * 60).isPlausibleLength
            {
                entries.append(
                    Entry(
                        path: file, title: current.title,
                        start: minutes * 60 + seconds + frames / 75))
                track?.isPlaced = true
            }
        }
        finish(&self)
    }

    /// `"Name.wav" WAVE`, or without quotes and with spaces.
    private static func fileName(_ value: String) -> String {
        if value.hasPrefix("\""), let end = value.lastIndex(of: "\""), end > value.startIndex {
            return String(value[value.index(after: value.startIndex)..<end])
        }
        let types: Set = ["WAVE", "MP3", "AIFF", "BINARY", "MOTOROLA", "FLAC", "AAC", "M4A", "MP4"]
        guard let space = value.lastIndex(where: \.isWhitespace),
            types.contains(value[value.index(after: space)...].uppercased())
        else { return value }
        return value[..<space].trimmingCharacters(in: .whitespaces)
    }

    private static func unquoted(_ value: String) -> String {
        value.count > 1 && value.hasPrefix("\"") && value.hasSuffix("\"")
            ? String(value.dropFirst().dropLast()) : value
    }

    // MARK: About the book

    /// Copy what the audio files do not say.
    func fillIn(_ plan: inout BookPlan) {
        let folder = plan.folder.isFolder ? plan.folder : plan.folder.deletingPathExtension()
        // The analysis takes the name of the folder when there is nothing better.
        let guessed = plan.name?.used ?? []
        if let album {
            let isGuess =
                guessed.contains(.album) && plan.tags.album == plan.tags.title
                || plan.tags.album == nil || plan.tags.album == folder.lastPathComponent
            if isGuess {
                if plan.tags.title == plan.tags.album { plan.tags.title = album }
                plan.tags.album = album
                plan.name?.used.subtract([.title, .album])
            }
        }
        if let performer,
            plan.tags.artist == nil
                || guessed.contains(.author) && plan.tags.artist == plan.name?.author
        {
            if plan.tags.albumArtist == nil || plan.tags.albumArtist == plan.tags.artist {
                plan.tags.albumArtist = performer
            }
            plan.tags.artist = performer
            plan.name?.used.remove(.author)
        }
        plan.tags.genre = plan.tags.genre ?? genre
        plan.tags.year = plan.tags.year ?? year
    }
}

public enum ListError: Error, Equatable {
    case unreadable(URL)
    /// It names none of the files of the book.
    case nothingInCommon(URL)
}

extension ListError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unreadable(let url): "\(url.lastPathComponent) is not a list that can be read"
        case .nothingInCommon(let url):
            "\(url.lastPathComponent) does not name any file of this book"
        }
    }
}

extension String {
    /// What follows `prefix`, whatever its case, without spaces around.
    fileprivate func value(after prefix: String) -> String? {
        guard let match = range(of: prefix, options: [.anchored, .caseInsensitive]) else {
            return nil
        }
        return self[match.upperBound...].trimmingCharacters(in: .whitespaces)
    }

    fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}
