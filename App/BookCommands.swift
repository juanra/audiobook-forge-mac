import ForgeModel
import SwiftUI

/// What can be done with some books, for the menu bar and for the menu of the list.
struct BookCommands: View {
    let state: AppState
    let books: [BookItem]
    /// Only the menu bar has them. In both, they would be registered twice.
    var hasShortcuts = false

    private var queue: BookQueue { state.queue }
    private var outputs: [URL] { books.compactMap(\.finishedOutput) }

    var body: some View {
        WorkButton(queue: queue, books: books)
        Button("Search Online…", systemImage: "globe") { state.startSearch(books) }
            .keyboardShortcut(hasShortcuts ? .init("f", modifiers: [.command, .shift]) : nil)
            .disabled(!state.canSearch(books))
        Button("Listen for the Names…", systemImage: "ear") { state.listenForNames(books) }
            .disabled(!state.canListen(books))
        Button("Join as One Book…", systemImage: "arrow.triangle.merge") {
            state.joining = JoinRequest(books: books)
        }
        .disabled(!queue.canJoin(books))
        TemplateMenu(state: state, books: books)
        Button("Replace Existing Files", systemImage: "doc.badge.arrow.up") {
            queue.replaceExisting(books, state.undo)
        }
        .disabled(queue.existing(in: books).isEmpty)
        Button("Paste Cover", systemImage: "photo") { state.pasteCover() }
            .keyboardShortcut(hasShortcuts ? .init("v", modifiers: [.command, .option]) : nil)
            .disabled(books.count != 1 || books[0].isEditable != true || books[0].plan == nil)
        Divider()
        Button("Read Again", systemImage: "arrow.clockwise") {
            for book in books { queue.analyseAgain(book, state.undo) }
        }
        .disabled(books.isEmpty || !books.allSatisfy { $0.phase == .editing })
        Button("Edit Again", systemImage: "pencil") {
            for book in books { queue.reopen(book, state.undo) }
        }
        .disabled(!books.contains(where: \.hasEnded))
        Divider()
        Button("Show in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting(outputs)
        }
        .keyboardShortcut(hasShortcuts ? .init("r", modifiers: [.command, .shift]) : nil)
        .disabled(outputs.isEmpty)
        Button("Open in Books", systemImage: "book") { state.openInBooks(outputs) }
            .disabled(outputs.isEmpty)
        if !hasShortcuts {
            // In the menu bar it is the one in Edit.
            Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copy(outputs) }
                .disabled(outputs.isEmpty)
        }
        Button("Save Report…", systemImage: "doc.text") { state.report = ReportFile(books) }
            .disabled(books.isEmpty)
        Divider()
        // Delete does it in the list. With Command it would also act from a text field.
        Button("Remove from List", systemImage: "minus.circle") { queue.remove(books, state.undo) }
            .disabled(books.isEmpty || books.allSatisfy(queue.isBusy))
    }
}

/// Starts the work on some books, and says which one it is.
struct WorkButton: View {
    let queue: BookQueue
    let books: [BookItem]
    /// The one of the toolbar, which is for the whole list and not for what is selected.
    var isForAll = false

    var body: some View {
        let ready = books.filter { $0.group == .ready }
        let label = WorkLabel(ready.isEmpty ? books : ready)
        // Next to another book, a single one without its number would seem to be that one.
        let isElsewhere = isForAll && ready.map(\.id) != queue.selectedItems.map(\.id)
        let title = label.title(alwaysCounting: isElsewhere)
        Button {
            queue.convert(ready)
        } label: {
            if isForAll {
                // The toolbar lays out a `Label` its own way, off centre in a filled button.
                HStack(spacing: 4) {
                    Image(systemName: label.symbol).accessibilityHidden(true)
                    Text(title)
                }
                .padding(.leading, 5)
                .padding(.trailing, 7)
            } else {
                Label(title, systemImage: label.symbol)
            }
        }
        .disabled(ready.isEmpty)
        .help(help(ready, label))
    }

    private func help(_ ready: [BookItem], _ label: WorkLabel) -> Text {
        if ready.count == 1 { return Text(verbatim: ready[0].title) }
        guard isForAll, !ready.isEmpty else { return Text(label.detail) }
        return queue.filter.isEmpty
            ? Text("All the ready books: \(label.detail)")
            : Text("All the ready books, also those that the search hides: \(label.detail)")
    }
}

enum Pasteboard {
    static func copy(_ urls: [URL]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls as [NSURL])
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// A picture copied from a page or an app, or its file.
    static var image: Data? {
        let board = NSPasteboard.general
        if let url = NSURL(from: board) as URL?, url.isFileURL { return try? Data(contentsOf: url) }
        for type in [NSPasteboard.PasteboardType("public.jpeg"), .png] {
            if let data = board.data(forType: type) { return data }
        }
        return board.data(forType: .tiff).flatMap(NSBitmapImageRep.init)?
            .representation(using: .png, properties: [:])
    }
}
