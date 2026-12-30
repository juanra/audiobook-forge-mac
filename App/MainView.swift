import ForgeModel
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @Bindable var state: AppState
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @State private var isTargeted = false
    @AppStorage("showsInspector") private var showsInspector = true

    private var queue: BookQueue { state.queue }

    var body: some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                Task { await state.add(urls) }
                return true
            } isTargeted: {
                isTargeted = $0 && state.canTake(Self.dragged)
            }
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(.tint, lineWidth: 3)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .toolbar {
                ToolbarItem {
                    Button("Add Folders…", systemImage: "plus") { state.addFolders() }
                        .help("Add folders with audio")
                }
            }
            .navigationTitle(title)
            .navigationSubtitle(subtitle)
            .fileImporter(
                isPresented: $state.isAdding,
                allowedContentTypes: [.folder, .m4b] + UTType.chapterFiles,
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    Task { await state.add(urls) }
                }
            }
            .background { DestinationPicker(queue: queue) }
            .background { ReportSaver(state: state) }
            .sheet(isPresented: $state.isShowingLibrary) { LibraryView(state: state) }
            .sheet(item: $state.search) { SearchSheet(session: $0, undo: state.undo) }
            .sheet(item: $state.joining) { JoinView(state: state, request: $0) }
            .sheet(item: $state.organizing) { OrganizeView(library: $0, undo: state.undo) }
            .background {
                // A view shows only one of these panels.
                Color.clear.fileImporter(
                    isPresented: $state.isChoosingLibrary, allowedContentTypes: [.folder]
                ) { result in
                    if case .success(let url) = result { state.organize(url) }
                }
            }
            .sheet(isPresented: $state.isShowingListening) {
                if let session = state.listening {
                    ListeningSheet(state: state, session: session)
                        .modifier(PlaybackAlert(listener: state.listener))
                }
            }
            .modifier(PlaybackAlert(listener: state.listener, isOn: !state.isShowingListening))
            .frame(minWidth: minimumWidth, minHeight: 520)
            .onDisappear { state.listener.stop() }
            .sheet(item: $state.chapterImport) { ChapterImportView(file: $0, undo: state.undo) }
            .alert(
                queue.notice?.title ?? "",
                isPresented: Binding(
                    get: { queue.notice != nil }, set: { if !$0 { queue.notice = nil } }),
                presenting: queue.notice
            ) { _ in
            } message: {
                Text($0.message)
            }
            .onAppear {
                state.showWindow = { openWindow(id: "main") }
                state.notifier.showWindow = { openWindow(id: "main") }
                state.updates.showNotes = { openWindow(id: WhatsNewView.id) }
            }
            .onChange(of: undoManager, initial: true) {
                state.undo = undoManager
                state.queue.undo = undoManager
            }
    }

    /// What each visible column needs, so that hiding them leaves room for another window.
    private var minimumWidth: CGFloat {
        guard !queue.items.isEmpty else { return 560 }
        return max(560, 420 + (state.columns == .detailOnly ? 0 : 230) + (showsInspector ? 290 : 0))
    }

    /// Before they are dropped only the pasteboard of the drag knows them.
    private static var dragged: [URL] {
        NSPasteboard(name: .drag).readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private var title: Text {
        if let item = queue.selected { return Text(verbatim: item.title) }
        return queue.selection.count > 1
            ? Text("\(queue.selection.count) books selected") : Text("Audiobook Forge")
    }

    @ViewBuilder private var content: some View {
        if queue.items.isEmpty {
            EmptyQueueView { state.addFolders() }
                .safeAreaBar(edge: .bottom, spacing: 0) { LibraryStrip(state: state) }
        } else {
            NavigationSplitView(columnVisibility: $state.columns) {
                SidebarView(state: state)
                    .navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 360)
            } detail: {
                detail
                    .toolbar { workToolbar }
                    .inspector(isPresented: $showsInspector) {
                        inspector.inspectorColumnWidth(min: 290, ideal: 300, max: 400)
                    }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let item = queue.selected {
            // Without an identity of its own: making it again for each book takes three times longer.
            BookView(state: state, item: item)
        } else if queue.selection.count > 1 {
            GroupView(state: state)
        } else {
            ContentUnavailableView("Choose a book", systemImage: "book.closed")
        }
    }

    @ViewBuilder private var inspector: some View {
        if let item = queue.selected, item.plan != nil {
            InspectorView(state: state, item: item)
        } else if queue.selection.count > 1 {
            ContentUnavailableView(
                "Choose one book to see its details", systemImage: "books.vertical")
        } else {
            ContentUnavailableView("No details yet", systemImage: "book.closed")
        }
    }

    @ToolbarContentBuilder private var workToolbar: some ToolbarContent {
        let books = queue.selectedItems
        let outputs = books.compactMap(\.finishedOutput)
        // Symbols in groups by what they are for, and a single button with a name.
        ToolbarSpacer(.fixed)
        // A finished book is taken elsewhere, and the others are worked on.
        if outputs.isEmpty || state.canSearch(books) {
            ToolbarItemGroup {
                Button("Search Online…", systemImage: "globe") { state.startSearch(books) }
                    .disabled(!state.canSearch(books))
                    .help("Search online for the details, cover and chapters")
                // The one that is under way has its own button.
                if state.listening == nil || state.isShowingListening {
                    Button("Listen for the Names…", systemImage: "ear") {
                        state.listenForNames(books)
                    }
                    .disabled(!state.canListen(books))
                    .help("Listen for the names of the chapters")
                }
            }
        } else {
            ToolbarItemGroup {
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting(outputs)
                }
                .help("Show in Finder")
                Button("Open in Books", systemImage: "book") { state.openInBooks(outputs) }
                    .help("Open in Books")
            }
        }
        if !queue.failed.isEmpty {
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button("Retry Failed Books", systemImage: "arrow.clockwise") { queue.retryFailed() }
                    .help("Retry Failed Books")
            }
        }
        if let session = state.listening, !state.isShowingListening {
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button {
                    state.isShowingListening = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "ear")
                        if session.isWorking {
                            ProgressView(value: session.fraction).frame(width: 60)
                        } else {
                            Text("Review Names")
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .accessibilityLabel(
                    session.isWorking ? Text("Listening for the names") : Text("Review Names"))
                .help("Show the names heard until now")
            }
        }
        ToolbarSpacer(.fixed)
        if queue.isConverting {
            ToolbarItem {
                ProgressView(value: queue.batchFraction)
                    .frame(width: 90)
                    .padding(.horizontal, 10)
                    .accessibilityLabel("Progress of all the books")
                    .help(subtitle)
            }
            essential(
                ToolbarItem {
                    Button("Stop", systemImage: "stop.fill") { Task { await queue.stop() } }
                        .help("Stop. Finished books are kept.")
                })
        } else {
            essential(
                ToolbarItem {
                    WorkButton(state: state, books: queue.convertible, isForAll: true)
                        .buttonStyle(.borderedProminent)
                })
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            Button("Inspector", systemImage: "sidebar.trailing") { showsInspector.toggle() }
                .help("Show or hide the inspector")
        }
    }

    /// The last ones to go to the overflow menu of a narrow window.
    @ToolbarContentBuilder private func essential(
        _ item: some ToolbarContent
    ) -> some ToolbarContent {
        if #available(macOS 26.1, *) { item.visibilityPriority(.high) } else { item }
    }

    private var subtitle: Text {
        if queue.isWaitingForReview { return Text("Waiting for the book that you are reviewing") }
        if queue.isConverting {
            let position = Text("Processing book \(max(1, queue.batchPosition)) of \(queue.batch.count)")
            guard let left = queue.batchTimeLeft else { return position }
            return Text("\(position) · about \(left.roughly) left")
        }
        guard let plan = queue.selected?.plan else { return Text(verbatim: "") }
        let facts = Text("\(plan.includedChapters.count) chapters, \(plan.duration.asLength)")
        guard let author = plan.tags.artist, !author.isEmpty else { return facts }
        return Text("\(author) · \(facts)")
    }
}

/// Says why a chapter could not be heard, in the window or in the sheet over it.
struct PlaybackAlert: ViewModifier {
    @Bindable var listener: Listener
    var isOn = true

    func body(content: Content) -> some View {
        content.alert(
            "The chapter could not be played",
            isPresented: Binding(
                get: { isOn && listener.failure != nil },
                set: { if !$0 { listener.failure = nil } }),
            presenting: listener.failure
        ) { _ in
        } message: {
            Text(verbatim: $0)
        }
    }
}

/// Kept apart because a view can only present one file dialog.
private struct DestinationPicker: View {
    @Bindable var queue: BookQueue

    var body: some View {
        Color.clear
            .fileImporter(
                isPresented: $queue.isChoosingDestination, allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    queue.setDestination(url)
                }
            } onCancellation: {
                queue.cancelDestination()
            }
            .fileDialogMessage("Choose the folder for finished audiobooks")
            .fileDialogConfirmationLabel("Save Here")
            .fileDialogDefaultDirectory(suggestion)
    }

    private var suggestion: URL? {
        #if DEBUG
            if let path = UserDefaults.standard.string(forKey: "testDestination") {
                return URL(filePath: path, directoryHint: .isDirectory)
            }
        #endif
        return queue.destination
    }
}

private struct ReportSaver: View {
    @Bindable var state: AppState

    var body: some View {
        Color.clear
            .fileExporter(
                isPresented: Binding(
                    get: { state.report != nil }, set: { if !$0 { state.report = nil } }),
                document: state.report, contentType: .plainText,
                defaultFilename: String(localized: "Audiobook Forge Report")
            ) { result in
                if case .failure(let error) = result { state.reportError = error }
            }
            .alert(
                "The report could not be saved",
                isPresented: Binding(
                    get: { state.reportError != nil }, set: { if !$0 { state.reportError = nil } }),
                presenting: state.reportError
            ) { _ in
            } message: {
                Text($0.localizedDescription)
            }
    }
}

private struct EmptyQueueView: View {
    let add: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Drop audio folders here", systemImage: "books.vertical")
        } description: {
            Text(
                "Each folder becomes an audiobook with chapters. It can have MP3, M4A, FLAC or M4B files."
            )
        } actions: {
            Button("Add Folders…", action: add)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension UTType {
    static let m4b = UTType(filenameExtension: "m4b") ?? .mpeg4Audio
}
