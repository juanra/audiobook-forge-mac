import ForgeModel
import SwiftUI

/// Several books selected, and what can be done with all of them.
struct GroupView: View {
    let state: AppState

    private var queue: BookQueue { state.queue }

    var body: some View {
        let books = queue.selectedItems
        let existing = queue.existing(in: books)
        VStack(spacing: 18) {
            HStack(spacing: 8) {
                ForEach(books.prefix(4)) { CoverView(item: $0, size: 64) }
            }
            .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("\(books.count) books selected").font(.title2)
                Text(books.reduce(0) { $0 + ($1.plan?.duration ?? 0) }.asLength)
                    .foregroundStyle(.secondary)
            }
            // All as wide as the widest.
            VStack { actions(books) }
                .buttonSizing(.flexible)
                .fixedSize()
            if !existing.isEmpty {
                VStack(spacing: 8) {
                    Text("Already in the folder: \(existing.map(\.outputName).formatted())")
                        .lineLimit(3)
                        .multilineTextAlignment(.center)
                    Button("Replace Existing Files", systemImage: "doc.badge.arrow.up") {
                        queue.replaceExisting(books, state.undo)
                    }
                    .help("Without this, these books are not converted.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .labelStyle(.button)
        .padding(20)
        .frame(minWidth: 380, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }

    @ViewBuilder private func actions(_ books: [BookItem]) -> some View {
        WorkButton(state: state, books: books).buttonStyle(.borderedProminent)
        Button("Search Online…", systemImage: "globe") { state.startSearch(books) }
            .disabled(!state.canSearch(books))
        Button("Listen for the Names…", systemImage: "ear") { state.listenForNames(books) }
            .disabled(!state.canListen(books))
        Button("Join as One Book…", systemImage: "arrow.triangle.merge") {
            state.joining = JoinRequest(books: books)
        }
        .disabled(!queue.canJoin(books))
        TemplateMenu(state: state, books: books).menuStyle(.button)
    }
}
