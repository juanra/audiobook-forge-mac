import Foundation

public enum ForgeError: Error, Equatable {
    case noAudioFiles(folder: URL)
    /// The audio is spread over files or folders that do not look like one book.
    /// Analyse one of them, or insist with `asOneBook`.
    case notOneBook(folder: URL, parts: [URL])
    case emptyDisc(URL)
    case nothingToConvert
    /// The chapter covers no audio, or goes beyond its file.
    case invalidChapter(title: String)
    case unreadableTracks([UnreadableTrack])
    /// The audio ended well before the length the file declares.
    case truncatedTrack(URL, expected: Double, actual: Double)
    case outputExists(URL)
    case audio(String, file: URL?, status: Int32)
    case verification(String)

    public struct UnreadableTrack: Sendable, Equatable {
        public let url: URL
        public let reason: String
    }
}

extension ForgeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .noAudioFiles(let folder):
            "No audio files in \(folder.lastPathComponent)"
        case .notOneBook(let folder, let parts):
            "\(folder.lastPathComponent) does not look like a single book: "
                + parts.map(\.lastPathComponent).joined(separator: ", ")
        case .emptyDisc(let folder):
            "\(folder.lastPathComponent) has no audio, so the book would be incomplete"
        case .nothingToConvert:
            "Every chapter is excluded"
        case .invalidChapter(let title):
            "The chapter \"\(title)\" does not match the audio of its file"
        case .unreadableTracks(let tracks):
            "Cannot read "
                + tracks.map { "\($0.url.lastPathComponent) (\($0.reason))" }.joined(
                    separator: ", ")
        case .truncatedTrack(let url, let expected, let actual):
            "\(url.lastPathComponent) is cut short: "
                + String(format: "%.1f s of %.1f s could be read", actual, expected)
        case .outputExists(let url):
            "\(url.lastPathComponent) already exists"
        case .audio(let action, let file, let status):
            "Could not \(action)\(file.map { " \($0.lastPathComponent)" } ?? "") (error \(status))"
        case .verification(let problem):
            "The finished book failed its check: \(problem)"
        }
    }
}

/// Throw when a Core Audio or Core Media call did not succeed.
func check(_ status: OSStatus, _ action: String, _ file: URL? = nil) throws {
    guard status == noErr else {
        throw ForgeError.audio(action, file: file, status: status)
    }
}
