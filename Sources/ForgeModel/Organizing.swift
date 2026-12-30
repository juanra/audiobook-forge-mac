import ForgeEngine
import Foundation
import Observation

/// Sorting a library: first the list of what would move, then the moves.
@MainActor @Observable
public final class Organizing: Identifiable {
    public let root: URL
    /// Nil while it looks.
    public private(set) var plan: LibraryOrganizer?
    public private(set) var error: (any Error)?
    /// What could not be moved, or put back.
    public private(set) var failed: [LibraryOrganizer.Failed] = []
    public private(set) var hasMoved = false
    /// Undoing happens when the list is no longer on screen.
    @ObservationIgnored public var onUndoFailure: ((Organizing) -> Void)?

    public init(root: URL) {
        self.root = root
        // Kept until the app quits, because undoing needs it.
        _ = root.startAccessingSecurityScopedResource()
    }

    /// The books in the list, and the folder where books are saved, stay where they are.
    public func look(_ queue: BookQueue) async {
        let inUse = queue.items.flatMap(\.parts) + [queue.destination].compactMap(\.self)
        let root = root
        do {
            plan = try await Task.detached { try LibraryOrganizer(root: root, inUse: inUse) }.value
        } catch { self.error = error }
    }

    /// Returns whether everything was moved.
    @discardableResult public func move(_ undo: UndoManager?) -> Bool {
        guard let plan, !hasMoved else { return false }
        return perform(plan.moves, undo)
    }

    private func perform(_ moves: [LibraryOrganizer.Move], _ undo: UndoManager?) -> Bool {
        let outcome = LibraryOrganizer.perform(moves)
        hasMoved = true
        failed = outcome.failed
        if !outcome.moved.isEmpty {
            // The undo manager does not keep its target, and nobody else does.
            undo?.registerUndo(withTarget: self) { _ in
                MainActor.assumeIsolated { self.revert(outcome, undo) }
            }
            BookItem.name(.organize, undo)
        }
        return failed.isEmpty
    }

    private func revert(_ outcome: LibraryOrganizer.Outcome, _ undo: UndoManager?) {
        failed = LibraryOrganizer.revert(outcome)
        let stuck = Set(failed.map(\.folder))
        let back = outcome.moved.filter { !stuck.contains($0.destination) }
        if !back.isEmpty {
            undo?.registerUndo(withTarget: self) { _ in
                MainActor.assumeIsolated {
                    if !self.perform(back, undo) { self.onUndoFailure?(self) }
                }
            }
            BookItem.name(.organize, undo)
        }
        if !failed.isEmpty { onUndoFailure?(self) }
    }
}
