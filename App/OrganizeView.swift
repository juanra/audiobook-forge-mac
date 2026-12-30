import ForgeEngine
import ForgeModel
import SwiftUI

/// Every folder that would move, before moving any.
struct OrganizeView: View {
    let library: Organizing
    let undo: UndoManager?
    @Environment(\.dismiss) private var dismiss

    private var moves: [LibraryOrganizer.Move] { library.plan?.moves ?? [] }
    private var canMove: Bool { !moves.isEmpty && !library.hasMoved }
    private var isPending: Bool { canMove || (library.plan == nil && library.error == nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Organize “\(library.root.lastPathComponent)”")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content
            HStack {
                Spacer()
                Button(isPending ? "Cancel" : "Close", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    // Otherwise the focus ring keeps the width of the other name.
                    .id(isPending)
                if canMove {
                    // Not the default one: Return must not move folders by accident.
                    Button("Move \(moves.count) Folders") {
                        if library.move(undo) { dismiss() }
                    }
                }
            }
        }
        .padding(Sheet.margin)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 420)
    }

    @ViewBuilder private var content: some View {
        if let error = library.error {
            ContentUnavailableView {
                Label("The folder cannot be read", systemImage: "folder.badge.questionmark")
            } description: {
                Text(error.localizedDescription)
            }
        } else if !library.failed.isEmpty {
            Text("These folders could not be moved and stay where they are.")
                .foregroundStyle(.secondary)
            List(library.failed, id: \.folder) { failed in
                row(failed.folder) { Text(failed.error.localizedDescription) }
            }
            .border(.separator)
        } else if let plan = library.plan {
            if plan.isBook {
                ContentUnavailableView(
                    "This folder is a book", systemImage: "book.closed",
                    description: Text("Choose the folder that holds your books."))
            } else if plan.moves.isEmpty, plan.kept.isEmpty {
                ContentUnavailableView("Nothing to move", systemImage: "checkmark.circle")
            } else {
                list(plan)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func list(_ plan: LibraryOrganizer) -> some View {
        Text(
            "Folders with a finished M4B go to “M4B” and the others to “To_Convert”. A book converted to another folder still counts as not converted."
        )
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        List {
            ForEach(LibraryOrganizer.Group.allCases, id: \.self) { group in
                let moves = plan.moves.filter { $0.group == group }
                if !moves.isEmpty {
                    Section("To “\(group.rawValue)” (\(moves.count))") {
                        ForEach(moves, id: \.source) { row($0.source) { EmptyView() } }
                    }
                }
            }
            if !plan.kept.isEmpty {
                Section("Not moved (\(plan.kept.count))") {
                    ForEach(plan.kept, id: \.folder) { kept in
                        row(kept.folder) { Text(kept.reason.text) }
                    }
                }
            }
        }
        .border(.separator)
    }

    private func row(_ folder: URL, @ViewBuilder detail: () -> some View) -> some View {
        HStack {
            Label(name(folder), systemImage: "folder").lineLimit(1).help(folder.path)
            Spacer()
            detail().font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    /// From the library, because some come from inside `M4B` or `To_Convert`.
    private func name(_ folder: URL) -> String {
        let depth = library.root.standardizedFileURL.pathComponents.count
        return folder.standardizedFileURL.pathComponents.dropFirst(depth).joined(separator: "/")
    }
}

extension LibraryOrganizer.Reason {
    var text: LocalizedStringKey {
        switch self {
        case .severalBooks: "Holds several books"
        case .incompleteDiscs: "A disc is missing"
        case .nameTaken: "Its name is already taken there"
        case .inUse: "In the list, or your folder for finished books"
        case .unreadable: "Cannot be read"
        }
    }
}
