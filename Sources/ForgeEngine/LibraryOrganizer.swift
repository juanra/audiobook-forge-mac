import Foundation

/// Sorts the book folders of a library into `M4B` and `To_Convert`, as `organize` does in
/// the CLI. Unlike there, a folder of several books stays where it is instead of being taken
/// apart, and a name that is taken is never replaced or numbered.
public struct LibraryOrganizer: Sendable {
    public enum Group: String, Sendable, CaseIterable {
        case finished = "M4B"
        case unconverted = "To_Convert"
    }

    public struct Move: Sendable, Equatable {
        public let source: URL
        public let destination: URL
        public let group: Group
    }

    public enum Reason: Sendable {
        case severalBooks, incompleteDiscs, nameTaken, inUse, unreadable
    }

    public struct Kept: Sendable, Equatable {
        public let folder: URL
        public let reason: Reason
    }

    public let root: URL
    public private(set) var moves: [Move] = []
    /// Folders with something to say about why they do not move. Those already in place, and
    /// those without audio, are not here.
    public private(set) var kept: [Kept] = []
    /// The folder chosen is a book, so its discs would be scattered.
    public private(set) var isBook = false

    /// Only looks. `inUse` are the files and folders that must stay where they are.
    public init(root: URL, inUse: [URL] = []) throws {
        self.root = root
        let children = try Self.folders(in: root)
        var targets: [Group: URL] = [:]
        for group in Group.allCases {
            // `m4b` and `M4B` are the same folder on most disks.
            targets[group] = children.first {
                $0.lastPathComponent.caseInsensitiveCompare(group.rawValue) == .orderedSame
            }
        }
        // `M4B` is also a usual name for the only folder inside a book.
        if targets.isEmpty, try BookFolder.books(in: root) == [root] {
            isBook = true
            return
        }
        let used = inUse.map(Self.path)
        var candidates = children.filter { !targets.values.contains($0) }
        for group in Group.allCases {
            if let target = targets[group] { candidates += try Self.folders(in: target) }
        }

        var taken: Set<String> = []
        for folder in candidates {
            let path = Self.path(folder)
            if used.contains(where: { $0.path(below: path) != nil }) {
                kept.append(Kept(folder: folder, reason: .inUse))
                continue
            }
            let group: Group
            do {
                guard let found = try Self.group(of: folder) else { continue }
                group = found
            } catch let error as ForgeError {
                kept.append(Kept(folder: folder, reason: Self.reason(error)))
                continue
            } catch {
                kept.append(Kept(folder: folder, reason: .unreadable))
                continue
            }
            let target =
                targets[group] ?? root.appending(path: group.rawValue, directoryHint: .isDirectory)
            guard Self.path(folder.deletingLastPathComponent()) != Self.path(target) else {
                continue
            }
            let destination = target.appending(
                path: folder.lastPathComponent, directoryHint: .isDirectory)
            guard !Self.exists(destination),
                taken.insert(destination.path.lowercased()).inserted
            else {
                kept.append(Kept(folder: folder, reason: .nameTaken))
                continue
            }
            moves.append(Move(source: folder, destination: destination, group: group))
        }
    }

    /// Nil when it has no audio.
    private static func group(of folder: URL) throws -> Group? {
        do {
            let audio = try BookFolder(folder).audio
            let isFinished = audio.count == 1 && audio[0].pathExtension.lowercased() == "m4b"
            return isFinished ? .finished : .unconverted
        } catch ForgeError.noAudioFiles {
            // Something deeper, such as author, series, book.
            guard try BookFolder.books(in: folder).isEmpty else {
                throw ForgeError.notOneBook(folder: folder, parts: [])
            }
            return nil
        } catch ForgeError.notOneBook(_, let parts) where parts.first?.isFolder == false {
            // A finished book beside its original files, or several finished ones.
            return .finished
        }
    }

    private static func reason(_ error: ForgeError) -> Reason {
        switch error {
        case .emptyDisc: .incompleteDiscs
        case .notOneBook: .severalBooks
        default: .unreadable
        }
    }

    private static func folders(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: .skipsHiddenFiles
        )
        .filter {
            let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return values?.isDirectory == true && values?.isPackage != true
        }
        .sorted { BookFolder.naturallyPrecedes($0.lastPathComponent, $1.lastPathComponent) }
    }

    /// The one way to write the path of something that exists.
    private static func path(_ url: URL) -> String {
        (try? url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
            ?? url.standardizedFileURL.path
    }

    private static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    // MARK: Moving

    /// What was moved, to be able to take it back.
    public struct Outcome: Sendable {
        public fileprivate(set) var moved: [Move] = []
        public fileprivate(set) var failed: [Failed] = []
        fileprivate var created: [URL] = []
    }

    public struct Failed: Sendable {
        public let folder: URL
        public let error: any Error
    }

    /// Move the folders. One that fails does not stop the others.
    public static func perform(_ moves: [Move]) -> Outcome {
        var outcome = Outcome()
        for move in moves {
            do {
                let target = move.destination.deletingLastPathComponent()
                if !exists(target) {
                    try FileManager.default.createDirectory(
                        at: target, withIntermediateDirectories: false)
                    outcome.created.append(target)
                }
                try rename(move.source, to: move.destination)
                outcome.moved.append(move)
            } catch {
                outcome.failed.append(Failed(folder: move.source, error: error))
            }
        }
        removeEmpty(outcome.created)
        return outcome
    }

    /// Put everything back, and remove the folders that were made for it if they are empty.
    /// What cannot go back stays, and is returned.
    public static func revert(_ outcome: Outcome) -> [Failed] {
        var failed: [Failed] = []
        for move in outcome.moved.reversed() {
            do { try rename(move.destination, to: move.source) } catch {
                failed.append(Failed(folder: move.destination, error: error))
            }
        }
        removeEmpty(outcome.created)
        return failed
    }

    /// Never over something, even if it appeared a moment ago.
    private static func rename(_ source: URL, to destination: URL) throws {
        if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        guard code == ENOTSUP || code == EINVAL else {
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        // Some network disks cannot promise it. This looks first, and also refuses.
        try FileManager.default.moveItem(at: source, to: destination)
    }

    /// `rmdir` refuses a folder with anything inside.
    private static func removeEmpty(_ folders: [URL]) {
        for folder in folders { rmdir(folder.path) }
    }
}
