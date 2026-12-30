import ForgeModel
import SwiftUI

/// The list of books, grouped by what they need.
struct SidebarView: View {
    let state: AppState
    @FocusState private var hasFocus: Bool
    @FocusState private var isFinding: Bool

    var body: some View {
        @Bindable var queue = state.queue
        @Bindable var state = state
        let found = BookItem.Group.allCases.map { (group: $0, items: queue.found(in: $0)) }
        List(selection: $queue.selection) {
            ForEach(found, id: \.group) { group, items in
                if !items.isEmpty {
                    Section {
                        ForEach(items) { item in
                            SidebarRow(
                                item: item,
                                isEmphasized: hasFocus && queue.selection.contains(item.id)
                            )
                            .modifier(FinishedFile(url: item.finishedOutput))
                        }
                    } header: {
                        HStack {
                            HStack {
                                Text(group.title)
                                Spacer()
                                Text(items.count, format: .number).monospacedDigit()
                            }
                            .accessibilityElement(children: .combine)
                            if group == .done { finishedMenu(items) }
                        }
                        .padding(.leading, 4)
                        .padding(.trailing, 10)
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .dragContainer(for: URL.self, itemID: \.self) { $0 }
        .dragContainerSelection(queue.selectedItems.compactMap(\.finishedOutput))
        .searchable(
            text: $queue.filter, isPresented: $state.isSearchingList, placement: .sidebar,
            prompt: "Find a Book"
        )
        .searchFocused($isFinding)
        .onChange(of: state.findRequests) { isFinding = true }
        .onSubmit(of: .search) {
            if let first = found.lazy.flatMap(\.items).first { queue.selection = [first.id] }
        }
        .overlay {
            if found.allSatisfy(\.items.isEmpty) {
                ContentUnavailableView.search(text: queue.filter)
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if queue.cannotSave { SaveWarning() }
                LibraryStrip(state: state)
            }
        }
        .contextMenu(forSelectionType: BookItem.ID.self) { ids in
            let books = queue.items.filter { ids.contains($0.id) }
            if !books.isEmpty { BookCommands(state: state, books: books) }
        } primaryAction: { ids in
            let outputs = queue.items.filter { ids.contains($0.id) }.compactMap(\.finishedOutput)
            if !outputs.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
        }
        .onDeleteCommand {
            // Never one that the search hides.
            queue.remove(queue.selectedItems.filter { $0.has(queue.filter) }, state.undo)
        }
        .onCopyCommand {
            queue.selectedItems.compactMap(\.finishedOutput)
                .map { NSItemProvider(object: $0 as NSURL) }
        }
        .onKeyPress(.space) {
            guard state.listener.isPlaying else { return .ignored }
            state.listener.stop()
            return .handled
        }
        .accessibilityLabel("Books")
        // Otherwise the first button of the toolbar has the focus when the app opens.
        .focused($hasFocus)
        .onAppear { hasFocus = true }
    }

    private func finishedMenu(_ books: [BookItem]) -> some View {
        Menu("Finished", systemImage: "ellipsis.circle") {
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting(books.compactMap(\.finishedOutput))
            }
            Button("Remove Finished Books", systemImage: "minus.circle") {
                state.queue.removeDone(state.undo)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .labelStyle(.iconOnly)
        .fixedSize()
    }
}

private struct SaveWarning: View {
    var body: some View {
        Label {
            Text("The list could not be saved. Free some space on the disk.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.caution)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

private struct SidebarRow: View {
    let item: BookItem
    /// On the accent colour, where a colour of its own could not be seen. The list does not say so
    /// with `backgroundProminence`.
    let isEmphasized: Bool

    var body: some View {
        HStack(spacing: 12) {
            CoverView(item: item, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).lineLimit(1)
                if case .converting(let fraction, _) = item.phase {
                    ProgressView(value: fraction).controlSize(.small)
                        .tint(isEmphasized ? .white : nil)
                } else {
                    HStack(spacing: 4) {
                        // Most are ready, and a symbol in all of them would hide the exceptions.
                        if item.group != .ready {
                            Image(systemName: item.symbol)
                                .foregroundStyle(
                                    isEmphasized
                                        ? AnyShapeStyle(.primary) : AnyShapeStyle(item.tint)
                                )
                        }
                        status.lineLimit(1)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .help(Text("\(item.title)\n\(status)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(status)
    }

    /// With what will be done with a ready book.
    private var status: Text {
        guard item.group == .ready else { return Text(item.status) }
        return Text("\(Text(WorkLabel([item]).title)) · \(Text(item.status))")
    }
}

/// A finished book can be dragged out of the list, with the others that are selected, to copy it
/// to a player or a folder.
private struct FinishedFile: ViewModifier {
    let url: URL?

    func body(content: Content) -> some View {
        if let url { content.draggable(containerItemID: url) } else { content }
    }
}
