import ForgeEngine
import ForgeModel
import SwiftUI

/// The names heard at the beginning of each chapter, to correct and choose before using
/// them. With several books, beside the list of them.
struct ListeningSheet: View {
    let state: AppState
    @Bindable var session: ListeningSession
    @Environment(\.dismiss) private var dismiss
    @State private var isLeaving = false
    @State private var isStopping = false
    /// Return belongs to the name while it is being corrected.
    @FocusState private var isNaming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Listen for the Names")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(
                    "The beginning of each chapter is transcribed on this Mac. The audio is not sent anywhere."
                )
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Sheet.margin)
            Divider()
            HStack(spacing: 0) {
                if session.isGroup {
                    List(selection: selection) {
                        ForEach(session.books, id: \.item.id) { row($0) }
                    }
                    .accessibilityLabel("Books")
                    .frame(width: 210)
                    Divider()
                }
                ListeningView(state: state, book: session.current, isNaming: $isNaming)
                    .id(session.current.item.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if session.isWorking {
                    Button("Continue in Background") { dismiss() }
                        .help("Go on working in the window. The names wait in the toolbar.")
                }
                Spacer()
                Button("Cancel", role: .cancel) {
                    if session.hasNames { isLeaving = true } else { state.endListening() }
                }
                .keyboardShortcut(.cancelAction)
                .confirmationDialog("Discard the names that were heard?", isPresented: $isLeaving) {
                    Button("Discard Names", role: .destructive) { state.endListening() }
                    Button("Keep Reviewing", role: .cancel) {}
                } message: {
                    Text("The names and your corrections have not been used in the book.")
                }
                Button("Use \(session.chosenCount) Names") {
                    if session.isWorking { isStopping = true } else { use() }
                }
                .keyboardShortcut(isNaming ? nil : .defaultAction)
                .disabled(session.chosenCount == 0)
                .confirmationDialog(
                    "Stop listening to the other books?", isPresented: $isStopping
                ) {
                    Button("Stop and Use Names") { use() }
                    Button("Keep Listening", role: .cancel) {}
                } message: {
                    Text("Only the names heard until now would be used.")
                }
            }
            .padding(Sheet.margin)
        }
        .frame(
            minWidth: session.isGroup ? 880 : 780, idealWidth: session.isGroup ? 960 : 860,
            minHeight: 460, idealHeight: 600
        )
        .onDisappear { state.listener.stop() }
    }

    private func use() {
        session.apply(state.undo)
        state.endListening()
    }

    private var selection: Binding<BookItem.ID?> {
        Binding(
            get: { session.current.item.id },
            set: { id in
                if let book = session.books.first(where: { $0.item.id == id }) {
                    session.current = book
                    state.listener.stop()
                }
            })
    }

    private func row(_ book: ChapterListening) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(book.item.title).lineLimit(1)
            Text(book.status).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct ListeningView: View {
    let state: AppState
    @Bindable var book: ChapterListening
    let isNaming: FocusState<Bool>.Binding
    @State private var languages: [Locale] = []
    @State private var isChoosing = false
    @State private var isUseless = false
    @State private var error: ListError?
    /// The one that waits for an answer, because the corrections would be lost.
    @State private var otherLanguage: Locale?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if book.state != .unavailable || book.language != nil {
                Picker("Language of the book:", selection: language) {
                    if book.language == nil { Text("Choose").tag(String?.none) }
                    ForEach(languages, id: \.identifier) { language in
                        Text(language.displayName).tag(Optional(language.identifier))
                    }
                }
                .fixedSize()
                .confirmationDialog(
                    "Listen again in another language?",
                    isPresented: Binding(
                        get: { otherLanguage != nil }, set: { if !$0 { otherLanguage = nil } }),
                    presenting: otherLanguage
                ) { language in
                    Button("Listen Again", role: .destructive) { book.use(language) }
                } message: { _ in
                    Text("Your corrections to the names will be lost.")
                }
            }
            if book.state == .ready { contentsMenu }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(Sheet.margin)
        .task {
            languages = await SpeechReader().languages()
                .sorted {
                    $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
                }
        }
    }

    /// Where the names are written as they should be.
    private var contentsMenu: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Names written as in:")
                Menu {
                    Picker("Names written as in:", selection: contents) {
                        Text("What was heard").tag(UUID?.none)
                        ForEach(book.contents) { Text(name(of: $0)).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Divider()
                    Button("From a File…") { isChoosing = true }
                    Button("Paste Contents") {
                        let text = NSPasteboard.general.string(forType: .string) ?? ""
                        Task { isUseless = await !book.paste(text) }
                    }
                } label: {
                    if let used = book.contents.first(where: { $0.id == book.usedContents }) {
                        Text(name(of: used)).lineLimit(1).truncationMode(.middle)
                    } else {
                        Text("What was heard")
                    }
                }
                .frame(maxWidth: 420, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            if book.hasDoubts {
                Label(
                    "Several EPUBs are of this book and their names differ. Choose one.",
                    systemImage: "questionmark.circle"
                )
                .foregroundStyle(.secondary)
            } else if state.epubs.isMissing {
                Label("The EPUB folder could not be opened", systemImage: "folder.badge.questionmark")
                    .foregroundStyle(.secondary)
            }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.epub, .plainText]) {
            guard case .success(let url) = $0 else { return }
            Task {
                do {
                    isUseless = try await !book.add(contentsOf: url)
                } catch {
                    self.error = error as? ListError ?? .unreadable(url)
                }
            }
        }
        .alert("None of these names was heard in the book", isPresented: $isUseless) {
        } message: {
            Text("Copy the table of contents, with one name in each line, or choose its EPUB.")
        }
        .alert(
            error?.title ?? "",
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } }),
            presenting: error
        ) { _ in
        } message: {
            Text($0.advice)
        }
    }

    private var contents: Binding<UUID?> {
        Binding(get: { book.usedContents }, set: { book.use($0) })
    }

    private func name(of contents: ChapterListening.Contents) -> String {
        switch contents.origin {
        case .file(let url): url.lastPathComponent
        case .pasted: String(localized: "Pasted contents")
        }
    }

    private var language: Binding<String?> {
        Binding(
            get: { book.language?.identifier },
            set: { id in
                if let language = languages.first(where: { $0.identifier == id }) {
                    if book.hasCorrections, language != book.language {
                        otherLanguage = language
                    } else {
                        book.use(language)
                    }
                }
            })
    }

    @ViewBuilder private var content: some View {
        switch book.state {
        case .waiting: ProgressView().controlSize(.small)
        case .needsLanguage:
            ContentUnavailableView(
                "Choose the language of the book", systemImage: "character.bubble",
                description: Text("Its details do not say which one it is."))
        case .needsDownload:
            ContentUnavailableView {
                Label("This language is not on this Mac", systemImage: "arrow.down.circle")
            } description: {
                Text(
                    "macOS can download the speech model from Apple. It stays on this Mac for every app."
                )
            } actions: {
                Button("Download") { book.download() }
            }
        case .downloading(let fraction):
            ProgressView("Downloading the speech model…", value: fraction).frame(width: 260)
        case .listening(let done, let total):
            ProgressView(value: Double(done), total: Double(max(1, total))) {
                Text("Listening to chapter \(done + 1) of \(total)…")
            }
            .frame(width: 260)
        case .unavailable:
            ContentUnavailableView(
                "This Mac cannot transcribe this language", systemImage: "waveform.slash")
        case .failed(let reason):
            failure("The book could not be transcribed", reason)
        case .notDownloaded(let reason):
            failure("The speech model could not be downloaded", reason)
        case .ready:
            VStack(alignment: .leading, spacing: 8) {
                Toggle(
                    "Select All", sources: $book.rows.filter { !$0.wrappedValue.heard.isEmpty },
                    isOn: \.isUsed
                )
                .disabled(book.rows.allSatisfy(\.heard.isEmpty))
                .padding(.leading, 16)
                table
            }
        }
    }

    private func failure(_ title: LocalizedStringKey, _ reason: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "waveform.slash")
        } description: {
            Text(verbatim: reason)
        } actions: {
            Button("Try Again") { book.tryAgain() }
        }
    }

    private var table: some View {
        Table($book.rows) {
            TableColumn(Text(Image(systemName: "checkmark")).accessibilityLabel("Use the name")) {
                $row in
                Toggle("Use “\(row.heard)”", isOn: $row.isUsed)
                    .labelsHidden()
                    .disabled(row.heard.isEmpty)
            }
            .width(22)
            TableColumn("No.") { $row in
                Text(row.number, format: .number).foregroundStyle(.secondary)
            }
            .width(26)
            .alignment(.trailing)
            TableColumn(Text("").accessibilityLabel("Play")) { $row in play(row) }.width(22)
            TableColumn("Now") { $row in
                Text(row.current).lineLimit(1).foregroundStyle(.secondary).help(row.current)
            }
            .width(min: 70, ideal: 110)
            TableColumn("New Name") { $row in
                HStack(spacing: 6) {
                    if !row.isCertain {
                        let why =
                            row.heard.isEmpty
                            ? Text("Nothing was heard")
                            : book.usedContents == nil ? Text("Not sure") : Text("Not in the contents")
                        Label { why } icon: { Image(systemName: "questionmark.circle") }
                            .foregroundStyle(.caution)
                            .fixedSize()
                    }
                    if let transcript = row.transcript {
                        Image(systemName: "book")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("From the contents")
                            .help(Text("Heard: “\(transcript)”"))
                    }
                    TextField(
                        "Chapter title",
                        text: Binding(
                            get: { row.heard },
                            set: {
                                guard $0 != row.heard else { return }
                                row.heard = $0
                                // What is being corrected is wanted.
                                row.isUsed = !$0.isEmpty
                            })
                    )
                    .textFieldStyle(.plain)
                    .focused(isNaming)
                    .help(row.heard)
                }
            }
            .width(min: 200, ideal: 420)
        }
        .alternatingRowBackgrounds(.disabled)
        .monospacedDigit()
        .border(.separator)
        .accessibilityLabel("Names heard")
    }

    private func play(_ row: ChapterListening.Row) -> some View {
        let isPlaying = state.listener.chapter == row.id
        return Button {
            state.listener.toggle(row.id, in: book.item, seconds: HeardTitle.stretch)
        } label: {
            Image(systemName: isPlaying ? "stop.fill" : "play.fill")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(isPlaying ? Text("Stop") : Text("Play from \(row.current)"))
        .help(isPlaying ? Text("Stop") : Text("Play from here"))
    }
}

extension Locale {
    fileprivate var displayName: String {
        (Locale.current.localizedString(forIdentifier: identifier) ?? identifier)
            .capitalized(with: .current)
    }
}
