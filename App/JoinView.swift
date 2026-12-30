import ForgeModel
import SwiftUI

struct JoinRequest: Identifiable {
    let id = UUID()
    let books: [BookItem]
}

/// The order of the parts, before making one book of them.
struct JoinView: View {
    let state: AppState
    @State private var books: [BookItem]
    @State private var selection: BookItem.ID?
    @Environment(\.dismiss) private var dismiss

    init(state: AppState, request: JoinRequest) {
        self.state = state
        _books = State(initialValue: request.books)
    }

    private var index: Int? { books.firstIndex { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Join as One Book")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("The details and the cover are those of the first one.")
                .foregroundStyle(.secondary)
            List(selection: $selection) {
                ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                    HStack {
                        Text(index + 1, format: .number)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(book.title).lineLimit(1)
                        Spacer()
                        Text((book.plan?.duration ?? 0).asLength).foregroundStyle(.secondary)
                    }
                }
                .onMove { books.move(fromOffsets: $0, toOffset: $1) }
            }
            .border(.separator)
            .accessibilityLabel("Parts of the book")
            HStack {
                Button("Move Up") { move(-1) }.disabled(index == nil || index == 0)
                Button("Move Down") { move(1) }
                    .disabled(index == nil || index == books.count - 1)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Join") {
                    state.queue.join(books, state.undo)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Sheet.margin)
        .frame(minWidth: 460, minHeight: 320)
    }

    private func move(_ step: Int) {
        if let index { books.swapAt(index, index + step) }
    }
}
