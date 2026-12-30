import ForgeEngine
import ForgeModel
import SwiftUI

/// The books of the library folder that are not converted, to choose from.
struct LibraryView: View {
    let state: AppState
    @State private var selection: Set<LibraryBook.ID> = []
    @Environment(\.dismiss) private var dismiss

    private var library: LibraryFolder { state.library }

    var body: some View {
        let offered = library.offered
        let hidden = library.dismissed
        let chosen = offered.filter { selection.contains($0.id) }
        let chosenHidden = hidden.filter { selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Not converted in “\(library.name ?? "")”")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                LibraryStatus(library: library, showsResult: false)
            }
            list(offered, hidden)
            if library.unreadable > 0 {
                Text("\(library.unreadable) folders cannot be read")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Look in the Library Again") { library.look() }
                    .disabled(library.isLooking)
                Spacer()
                if !chosenHidden.isEmpty, chosen.isEmpty {
                    Button("Show Again") { library.setDismissed(false, chosenHidden) }
                } else {
                    Button("Hide") { library.setDismissed(true, chosen) }
                        .disabled(chosen.isEmpty)
                        .help("Do not offer these books again")
                }
                Button("Close", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    library.add(chosen, state.undo)
                    dismiss()
                } label: {
                    if chosen.count > 1 { Text("Add \(chosen.count)") } else { Text("Add") }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding(Sheet.margin)
        .frame(minWidth: 580, idealWidth: 620, minHeight: 440)
    }

    @ViewBuilder private func list(_ offered: [LibraryBook], _ hidden: [LibraryBook]) -> some View {
        if offered.isEmpty, hidden.isEmpty {
            Group {
                if library.state == .idle, !library.isComplete {
                    ContentUnavailableView(
                        "The search did not finish", systemImage: "books.vertical",
                        description: Text("Look again to see the books that are not converted."))
                } else if library.state == .idle, library.isEmpty {
                    ContentUnavailableView("No audiobooks found", systemImage: "books.vertical")
                } else if library.state == .idle {
                    ContentUnavailableView(
                        "Every book is converted or in the list", systemImage: "checkmark.circle")
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                ForEach(offered) { LibraryRow(book: $0) }
                if !hidden.isEmpty {
                    Section("Hidden (\(hidden.count))") {
                        ForEach(hidden) { LibraryRow(book: $0).foregroundStyle(.secondary) }
                    }
                }
            }
            .border(.separator)
        }
    }
}

private struct LibraryRow: View {
    let book: LibraryBook

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: book.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                let parent = (book.path as NSString).deletingLastPathComponent
                if !parent.isEmpty {
                    Text(verbatim: parent)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            // None when a disc is missing.
            if book.fileCount > 0 {
                Text("\(book.fileCount) files")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .help(book.path)
        .accessibilityElement(children: .combine)
    }
}

/// What the library has to say, at the foot of the list. Nothing when there is nothing.
struct LibraryStrip: View {
    let state: AppState

    var body: some View {
        if state.library.hasNews {
            Button {
                state.isShowingLibrary = true
            } label: {
                LibraryStatus(library: state.library, showsResult: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Show the books that are not converted")
        }
    }
}

private struct LibraryStatus: View {
    let library: LibraryFolder
    let showsResult: Bool

    var body: some View {
        HStack(spacing: 6) {
            switch library.state {
            case .looking(let count):
                ProgressView().controlSize(.small)
                Text("Looking for books: \(count) folders").monospacedDigit()
                if !showsResult {
                    Button("Stop") { library.stop() }.controlSize(.small)
                }
            case .notConnected:
                Image(systemName: "externaldrive.badge.questionmark").accessibilityHidden(true)
                Text("“\(library.name ?? "")” is not connected")
            case .unreadable:
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                Text("“\(library.name ?? "")” cannot be read")
            case .idle:
                if showsResult {
                    Image(systemName: "books.vertical").accessibilityHidden(true)
                    Text("\(library.offered.count) books not converted in the library")
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(2)
    }
}
