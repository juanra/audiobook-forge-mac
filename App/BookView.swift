import ForgeEngine
import ForgeModel
import SwiftUI
import UniformTypeIdentifiers

/// The selected book: what it is, what it needs and its chapters.
struct BookView: View {
    let state: AppState
    let item: BookItem

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 0) {
            // It cannot be changed in a finished book, where how it ended is what matters.
            if item.isEditable || !item.hasEnded {
                ChapterSourceControl(state: state, item: item)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            MessageList(state: state, item: item).id(item.id)
            if item.plan != nil {
                Divider()
                ChapterTable(state: state, item: item)
            } else {
                Spacer()
            }
        }
        // Without a minimum, the split view measures the messages at no width at all and
        // grows taller than the window. With a minimum height that depends on what it shows, the
        // limits of the pane change while the window is measured, and macOS can end the app.
        .frame(
            minWidth: 380, idealWidth: 620, maxWidth: .infinity, minHeight: 0,
            maxHeight: .infinity, alignment: .topLeading
        )
        .fileImporter(
            isPresented: $state.isChoosingList, allowedContentTypes: UTType.chapterFiles
        ) {
            if case .success(let url) = $0 { state.useFile(url) }
        }
        .background { Locator(state: state) }
        .alert(
            state.fileError?.title ?? "",
            isPresented: Binding(
                get: { state.fileError != nil }, set: { if !$0 { state.fileError = nil } }),
            presenting: state.fileError
        ) { _ in
        } message: {
            Text($0.advice)
        }
        .alert("Your chapters do not fit the files any more", isPresented: asksToDiscard) {
            Button("Keep Your Chapters", role: .cancel) {
                state.queue.answerReread(item, losingEdits: false, state.undo)
            }
            Button("Discard and Read Again", role: .destructive) {
                state.queue.answerReread(item, losingEdits: true, state.undo)
            }
        } message: {
            Text(
                "The length of a file has changed, so the chapters you edited begin in other places. Reading it again discards them and keeps the rest of your changes."
            )
        }
    }

    private var asksToDiscard: Binding<Bool> {
        Binding(get: { item.rereadLosingEdits != nil }, set: { _ in })
    }
}

/// Asks where the files of a book are now.
private struct Locator: View {
    @Bindable var state: AppState

    var body: some View {
        Color.clear
            .fileImporter(
                isPresented: Binding(
                    get: { state.located != nil }, set: { if !$0 { state.located = nil } }),
                allowedContentTypes: [.folder, .m4b]
            ) { [item = state.located] in
                if case .success(let url) = $0, let item { state.queue.locate(item, at: url) }
            }
            // With two importers on one view, only the last one works.
            .background {
                Color.clear
                    .fileImporter(
                        isPresented: Binding(
                            get: { state.folderless != nil },
                            set: { if !$0 { state.folderless = nil } }),
                        allowedContentTypes: [.folder]
                    ) {
                        if case .success(let url) = $0 { state.queue.allowFolder(url) }
                    }
                    .fileDialogDefaultDirectory(
                        state.folderless?.finishedFile?.deletingLastPathComponent())
            }
    }
}
