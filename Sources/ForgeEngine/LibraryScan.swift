import CryptoKit
import Foundation

/// The names and sizes of the files of a book, to recognise it in another place. Names alone
/// say little, since many books have a `01.mp3`.
public struct BookSignature: Sendable, Hashable {
    public let digest: String

    /// Nil when some size is not known: then no two books are the same.
    public init?(_ files: [(name: String, size: Int?)]) {
        guard !files.isEmpty, files.allSatisfy({ ($0.size ?? 0) > 0 }) else { return nil }
        // A name cannot have a slash, so no name can look like the next size.
        let lines = files.map { "\($0.size!)/\(DiskName.key($0.name))" }.sorted()
        digest = SHA256.hash(data: Data(lines.joined(separator: "/").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

}

package enum DiskName {
    /// The same for names that only differ in case or in how accents are written, which most
    /// disks take as one.
    package static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
    }
}

/// A book of a library that has no finished file with it.
public struct LibraryBook: Sendable, Identifiable, Equatable {
    public let url: URL
    /// From the library, such as "Author/Title".
    public let path: String
    public let fileCount: Int
    public let signature: BookSignature?

    public var id: String { url.path }
}

/// Looks for the books of a library that are not converted. It only lists folders: no file is
/// opened, and nothing is written.
///
/// A book counts as converted when there is a finished M4B in its folder, or one with the
/// same name beside it. Whatever is not clear is taken as not converted.
public struct LibraryScan: Sendable {
    public private(set) var books: [LibraryBook] = []
    /// Folders that could not be listed.
    public private(set) var unreadable: [URL] = []

    private let onProgress: @Sendable (Int) -> Void
    private var visited = 0

    /// Cancel the surrounding task to stop it. `onProgress` gets the folders listed.
    public init(
        _ root: URL, onProgress: @escaping @Sendable (Int) -> Void = { _ in }
    ) throws {
        self.onProgress = onProgress
        // Without this one there is no answer at all.
        _ = try BookFolder.contents(of: root)
        try visit(root, path: "", depth: 5)
    }

    private mutating func visit(_ folder: URL, path: String, depth: Int) throws {
        try Task.checkCancellation()
        visited += 1
        onProgress(visited)
        do {
            try look(in: folder, path: path, depth: depth)
        } catch let error as CancellationError {
            throw error
        } catch {
            unreadable.append(folder)
        }
    }

    private mutating func look(in folder: URL, path: String, depth: Int) throws {
        let (files, folders) = try BookFolder.contents(of: folder)
        let audio = files.filter(BookFolder.isAudio)
        let finished = audio.filter { $0.pathExtension.lowercased() == "m4b" }
        var inside = folders
        if audio.isEmpty {
            do {
                let book = try BookFolder(folder)
                if !Self.isFinished(book.audio) { add(folder, path, book.audio) }
                return
            } catch ForgeError.emptyDisc {
                add(folder, path, [])
                return
            } catch ForgeError.noAudioFiles {
            } catch ForgeError.notOneBook(_, let parts) {
                // An incomplete disc set.
                if parts.count > 1, parts.allSatisfy({ BookFolder.discNumber($0) != nil }) {
                    add(folder, path, [])
                    return
                }
            } catch  where !(error is ForgeError) {
                // One of its folders cannot be listed. The others are looked at one by one.
            }
        } else if finished.isEmpty || audio.count > 1 && BookFolder.isOneBook(audio) {
            // The second ones are parts that still have to be joined.
            add(folder, path, audio)
        } else {
            // Its original files can be in folders of their own.
            if BookFolder.isCompleteDiscSet(folders)
                || folders.count == 1 && BookFolder.isGenericContainer(folders[0])
            {
                return
            }
            let names = Set(
                finished.map { DiskName.key($0.deletingPathExtension().lastPathComponent) })
            inside.removeAll { names.contains(DiskName.key($0.lastPathComponent)) }
        }
        guard depth > 0 else { return }
        for folder in inside {
            let name = folder.lastPathComponent
            try visit(folder, path: path.isEmpty ? name : "\(path)/\(name)", depth: depth - 1)
        }
    }

    private static func isFinished(_ audio: [URL]) -> Bool {
        audio.count == 1 && audio[0].pathExtension.lowercased() == "m4b"
    }

    private mutating func add(_ folder: URL, _ path: String, _ audio: [URL]) {
        books.append(
            LibraryBook(
                url: folder, path: path.isEmpty ? folder.lastPathComponent : path,
                fileCount: audio.count,
                signature: BookSignature(
                    audio.map {
                        (
                            $0.lastPathComponent,
                            (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                        )
                    })))
    }
}
