import ForgeEngine
import Foundation
import Observation

/// What was converted, and what the user does not want to be offered. It outlives the list,
/// and recognises a book although its folder has moved.
@MainActor @Observable
final class ConvertedBooks {
    /// The folders where each book was, by its signature.
    private typealias Books = [String: Set<String>]

    private struct Saved: Codable {
        var version = 1
        var converted = Books()
        var dismissed = Books()
        /// Books without a signature are only known by their place.
        var dismissedPaths: Set<String> = []
    }

    private var content = Saved()
    @ObservationIgnored private var isSaved = true
    @ObservationIgnored private let file: URL?

    init(file: URL?) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file) else { return }
        if let content = try? JSONDecoder().decode(Saved.self, from: data), content.version == 1 {
            self.content = content
        } else {
            // Books are offered again, which is better than hiding the wrong ones. The file is
            // set aside in case it can be repaired.
            let place = file.deletingPathExtension().appendingPathExtension("damaged.json")
            try? FileManager.default.removeItem(at: place)
            try? FileManager.default.moveItem(at: file, to: place)
        }
    }

    func add(_ signatures: [String: BookSignature]) {
        let new = signatures.filter { content.converted[$1.digest]?.contains($0) != true }
        guard !new.isEmpty else { return }
        for (path, signature) in new {
            content.converted[signature.digest, default: []].insert(path)
        }
        changed()
    }

    /// `isUnique` is whether no other book there has the same files. Otherwise it has to be in
    /// the same place, so that a book is never hidden because of another one.
    func isConverted(_ book: LibraryBook, isUnique: Bool) -> Bool {
        isKnown(book, in: content.converted, isUnique)
    }

    func isDismissed(_ book: LibraryBook, isUnique: Bool) -> Bool {
        book.signature == nil
            ? content.dismissedPaths.contains(book.id)
            : isKnown(book, in: content.dismissed, isUnique)
    }

    private func isKnown(_ book: LibraryBook, in books: Books, _ isUnique: Bool) -> Bool {
        guard let places = book.signature.flatMap({ books[$0.digest] }) else { return false }
        return isUnique || places.contains(book.id)
    }

    func setDismissed(_ isDismissed: Bool, _ books: [(LibraryBook, isUnique: Bool)]) {
        for (book, isUnique) in books {
            switch (book.signature?.digest, isDismissed) {
            case (let digest?, true): content.dismissed[digest, default: []].insert(book.id)
            case (let digest?, false) where isUnique: content.dismissed[digest] = nil
            case (let digest?, false): content.dismissed[digest]?.remove(book.id)
            case (nil, true): content.dismissedPaths.insert(book.id)
            case (nil, false): content.dismissedPaths.remove(book.id)
            }
        }
        changed()
    }

    private func changed() {
        isSaved = false
        save()
    }

    /// False when it could not be written. The queue tries again whenever it is saved.
    @discardableResult func save() -> Bool {
        guard let file, !isSaved else { return true }
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(content).write(to: file, options: .atomic)
            isSaved = true
        } catch {
            return false
        }
        return true
    }
}
