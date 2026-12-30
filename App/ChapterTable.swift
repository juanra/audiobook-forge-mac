import CoreTransferable
import ForgeEngine
import ForgeModel
import SwiftUI
import UniformTypeIdentifiers

struct ChapterTable: View {
    @Bindable var state: AppState
    let item: BookItem
    @FocusState private var focused: PlannedChapter.ID?
    /// The file and then the start are hidden when there is little room, instead of having
    /// to scroll sideways.
    /// They start hidden: a table that begins too wide does not get narrower.
    @State private var columns = {
        var columns = TableColumnCustomization<Row>()
        columns[visibility: "file"] = .hidden
        columns[visibility: "start"] = .hidden
        return columns
    }()

    private struct Row: Identifiable {
        let id: Int
        let line: BookItem.Line
    }

    /// Another book uses the rows that are already there: making and measuring them takes a second
    /// in one with hundreds of chapters. Within a book each chapter keeps its row wherever it
    /// goes, and with it the field where its name is being typed.
    @MainActor private final class Rows {
        private var book: BookItem.ID?
        private var ids: [PlannedChapter.ID: Int] = [:]

        func rows(of item: BookItem) -> [Row] {
            if book != item.id { (book, ids) = (item.id, [:]) }
            return item.lines.map { line in
                let id = ids[line.id] ?? ids.count
                ids[line.id] = id
                return Row(id: id, line: line)
            }
        }
    }

    @State private var rows = Rows()

    private nonisolated enum Room { case all, noFile, noStart }

    var body: some View {
        ScrollViewReader { proxy in
            table.onChange(of: item.id) {
                focused = nil
                proxy.scrollTo(0, anchor: .top)
            }
        }
    }

    @ViewBuilder private var table: some View {
        let rows = rows.rows(of: item)
        let lines = rows.map(\.line)
        Table(
            of: Row.self, selection: selection(rows),
            columnCustomization: $columns
        ) {
            TableColumn(Text(Image(systemName: "checkmark")).accessibilityLabel("Included")) {
                row in
                let line = row.line
                Toggle("Include \(line.chapter.title)", isOn: isIncluded(line))
                    .labelsHidden()
                    .disabled(!item.isEditable)
                    .help(line.chapter.isIncluded ? "In the book" : "Left out of the book")
            }
            .width(18)
            .customizationID("included")
            .disabledCustomizationBehavior([.reorder, .visibility])
            TableColumn("No.") { row in
                Text(row.line.number.map(String.init) ?? "–")
                    .foregroundStyle(.secondary)
            }
            .width(26)
            .alignment(.trailing)
            TableColumn(Text("").accessibilityLabel("Play")) { row in
                PlayButton(state: state, item: item, line: row.line)
            }
            .width(18)
            TableColumn("Chapter") { row in
                let line = row.line
                HStack(spacing: 6) {
                    if !line.isReadable {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(
                                state.selectedChapters.contains(line.id)
                                    ? AnyShapeStyle(.primary) : AnyShapeStyle(.caution))
                            .accessibilityLabel("Cannot be read")
                            .help("Cannot be read")
                    }
                    Group {
                        if item.isEditable {
                            TextField("Chapter title", text: title(line))
                                .textFieldStyle(.plain)
                                .focused($focused, equals: line.id)
                                .onSubmit { focusNext(after: line.id, lines) }
                        } else {
                            Text(line.chapter.title).lineLimit(1)
                        }
                    }
                    .foregroundStyle(line.chapter.isIncluded ? .primary : .secondary)
                    .help(line.chapter.title)
                }
            }
            .width(min: 100, ideal: 150)
            TableColumn("File") { row in
                let name = row.line.fileNames.formatted(.list(type: .and, width: .narrow))
                Text(name)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(name)
            }
            .width(min: 60, ideal: 90)
            .customizationID("file")
            .disabledCustomizationBehavior([.reorder, .visibility])
            TableColumn("Start") { row in
                Text(row.line.start?.asClock ?? "–").foregroundStyle(.secondary)
            }
            .width(58)
            .alignment(.trailing)
            .customizationID("start")
            .disabledCustomizationBehavior([.reorder, .visibility])
            TableColumn("Length") { row in
                Text(row.line.duration?.asClock ?? "–").foregroundStyle(.secondary)
            }
            .width(58)
            .alignment(.trailing)
        } rows: {
            ForEach(rows) { row in
                TableRow(row)
                    .draggable(DraggedChapter(id: row.line.id))
            }
            .dropDestination(for: DraggedChapter.self) { offset, dropped in
                item.moveChapters(Set(dropped.map(\.id)), to: offset, state.undo)
            }
        }
        .alternatingRowBackgrounds(.disabled)
        .monospacedDigit()
        .onGeometryChange(for: Room.self) {
            $0.size.width > 580 ? .all : $0.size.width > 460 ? .noFile : .noStart
        } action: { room in
            columns[visibility: "file"] = room == .all ? .visible : .hidden
            columns[visibility: "start"] = room == .noStart ? .hidden : .visible
        }
        // With nothing to choose and nothing left out, the ticks say nothing.
        .onChange(of: !item.isEditable && lines.allSatisfy(\.chapter.isIncluded), initial: true) {
            columns[visibility: "included"] = $1 ? .hidden : .visible
        }
        .onCopyCommand {
            [NSItemProvider(object: item.chapterText(state.selectedChapters) as NSString)]
        }
        .contextMenu(forSelectionType: Row.ID.self) { menu(ids($0, rows), lines) }
        .onKeyPress(.space) {
            guard focused == nil, state.canPlayOrStop else { return .ignored }
            state.playSelectedChapter()
            return .handled
        }
        .onKeyPress(.return) {
            guard focused == nil, item.isEditable,
                let first = lines.first(where: { state.selectedChapters.contains($0.id) })
            else { return .ignored }
            focused = first.id
            return .handled
        }
        .onChange(of: focused) { item.endEditing() }
        .onChange(of: state.renamed) {
            guard let id = state.renamed else { return }
            focused = id
            state.renamed = nil
        }
        .accessibilityLabel("Chapters")
    }

    private func ids(_ chosen: Set<Row.ID>, _ rows: [Row]) -> Set<PlannedChapter.ID> {
        Set(rows.filter { chosen.contains($0.id) }.map(\.line.id))
    }

    private func selection(_ rows: [Row]) -> Binding<Set<Row.ID>> {
        Binding(
            get: { Set(rows.filter { state.selectedChapters.contains($0.line.id) }.map(\.id)) },
            set: { state.selectedChapters = ids($0, rows) })
    }

    private func title(_ line: BookItem.Line) -> Binding<String> {
        Binding(
            get: { line.chapter.title },
            set: { if $0 != line.chapter.title { item.renameChapter(line.id, $0, state.undo) } })
    }

    private func isIncluded(_ line: BookItem.Line) -> Binding<Bool> {
        Binding(
            get: { line.chapter.isIncluded },
            set: { item.setIncluded($0, [line.id], state.undo) })
    }

    private func focusNext(after id: PlannedChapter.ID, _ lines: [BookItem.Line]) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        focused = index + 1 < lines.count ? lines[index + 1].id : nil
    }

    @ViewBuilder private func menu(
        _ ids: Set<PlannedChapter.ID>, _ lines: [BookItem.Line]
    ) -> some View {
        if !ids.isEmpty {
            Button(
                state.listener.isPlaying ? "Stop" : "Play",
                systemImage: state.listener.isPlaying ? "stop.fill" : "play.fill"
            ) {
                state.listener.playOrStop(lines.first { ids.contains($0.id) }?.id, in: item)
            }
            Divider()
            Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copy(item.chapterText(ids)) }
            if item.isEditable {
                Button("Rename", systemImage: "pencil") {
                    focused = lines.first { ids.contains($0.id) }?.id
                }
                let excludes = item.includesAny(of: ids)
                Button(
                    excludes ? "Exclude" : "Include",
                    systemImage: excludes ? "minus.circle" : "checkmark.circle"
                ) {
                    item.toggleIncluded(ids, state.undo)
                }
            }
            Section {
                if item.canMoveChapters(ids, up: true) {
                    Button("Move Up", systemImage: "arrow.up") {
                        item.moveChapters(ids, up: true, state.undo)
                    }
                }
                if item.canMoveChapters(ids, up: false) {
                    Button("Move Down", systemImage: "arrow.down") {
                        item.moveChapters(ids, up: false, state.undo)
                    }
                }
            }
        }
    }
}

private struct PlayButton: View {
    let state: AppState
    let item: BookItem
    let line: BookItem.Line

    var body: some View {
        let isPlaying = state.listener.chapter == line.id
        Button {
            state.listener.toggle(line.id, in: item)
        } label: {
            Image(systemName: isPlaying ? "stop.fill" : "play.fill")
        }
        .buttonStyle(.borderless)
        .disabled(!line.isReadable)
        .accessibilityLabel(isPlaying ? Text("Stop") : Text("Play from \(line.chapter.title)"))
        .help(isPlaying ? Text("Stop") : Text("Play from here"))
    }
}

/// Of its own type, so that the table only takes chapters and folders reach the window.
private nonisolated struct DraggedChapter: Codable, Transferable {
    let id: PlannedChapter.ID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "cc.nunez.AudiobookForge.chapter"))
    }
}
