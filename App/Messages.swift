import ForgeEngine
import ForgeModel
import SwiftUI

/// What has to be settled or is worth knowing, with what can be done about it.
struct MessageList: View {
    let state: AppState
    let item: BookItem
    @AppStorage("settingsPane") private var pane = SettingsPane.general
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        switch item.phase {
        case .analysing(let read, let total):
            if total > 0 {
                ProgressView(value: Double(read), total: Double(total)) {
                    Text("Reading files: \(read) of \(total)")
                }
                .frame(maxWidth: 420)
                .strip()
            } else {
                Text("Waiting to be read").foregroundStyle(.secondary).strip()
            }
        case .converting(let fraction, let timeLeft):
            ConversionProgress(progress: item.progress(fraction), timeLeft: timeLeft).strip()
        case .done(let outcome):
            OutcomeMessage(state: state, item: item, outcome: outcome)
        case .failed(let failure):
            FailureMessage(item: item, failure: failure) {
                Button("Try Again") {
                    state.queue.reopen(item, state.undo)
                    state.queue.convert([item])
                }
                if failure.kind.isAboutDestination {
                    Button("Change Folder…") { state.queue.isChoosingDestination = true }
                }
                Button("Edit Again") { state.queue.reopen(item, state.undo) }
            }
        case .editing, .waiting:
            ForEach(Array(item.problems.enumerated()), id: \.offset) { _, problem in
                message(for: problem)
            }
            ForEach(Array(item.notes.enumerated()), id: \.offset) { _, note in
                line(for: note)
            }
        }
    }

    /// The one that a note offers, unless it is already in use.
    private var onlyList: ChapterOption? {
        let lists = item.plan?.options.filter { $0.list != nil } ?? []
        return lists.count == 1 && lists[0].source != item.plan?.source ? lists[0] : nil
    }

    private func line(for note: BookItem.Note) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(note.text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                // With several, the choice is in the control above.
                if let option = onlyList, note.isOffer {
                    Button("Use It") { item.use(option.source, state.undo) }.controlSize(.small)
                }
                switch note {
                case .suggestion:
                    Button("Review…") { state.startSearch([item]) }.controlSize(.small)
                case .completed:
                    Button("Review…") { state.startSearch([item]) }.controlSize(.small)
                    Button("Revert") { item.revertCompletion(state.undo) }.controlSize(.small)
                        .help("Go back to what the files say, keeping your changes")
                case .nothingCertain:
                    Button("Search Online…") { state.startSearch([item]) }.controlSize(.small)
                default: EmptyView()
                }
            }
            .fixedSize()
        }
        .font(.callout)
        .strip(verticalPadding: 0)
        .padding(.bottom, 12)
    }

    @ViewBuilder private func message(for problem: BookItem.Problem) -> some View {
        switch problem {
        case .analysis(let failure):
            FailureMessage(item: item, failure: failure) {
                if case .severalBooks = failure.kind {
                    Button("Join as One Book") { state.queue.joinAsOneBook(item, state.undo) }
                } else if case .emptyDisc = failure.kind {
                    Button("Continue Without It") {
                        state.queue.joinAsOneBook(item, state.undo)
                    }
                }
                Button("Read Again") { state.queue.analyseAgain(item, state.undo) }
            }
        case .unreadable(let names):
            Message(
                .warning, Text("Cannot read \(names.formatted())"),
                detail: Text(
                    "That part would be missing from the book. Continue without it, or replace the file and read the book again."
                )
            ) {
                Button("Continue Without This Part") { item.excludeUnreadable(state.undo) }
                Button("Read Again") { state.queue.analyseAgain(item, state.undo) }
            }
        case .missing(let name):
            Message(
                .warning, Text("“\(name)” cannot be found"),
                detail: Text(
                    "It was moved or deleted, or its disk is not connected. Your changes are kept.")
            ) {
                Button("Look Again") { state.queue.lookAgain() }
                Button("Locate…") { state.located = item }
            }
        case .replacesOriginal(let name):
            Message(
                .warning, Text("The original, “\(name)”, would be replaced"),
                detail: Text("Its audio stays the same. The details, cover and chapters change.")
            ) {
                Button("Save a Copy") { item.setSavesInPlace(false, state.undo) }
                Button("Replace It") { item.setSavesInPlace(true, state.undo) }
            }
        case .needsFolder(let name):
            Message(
                .warning, Text("“\(name)” needs access to its folder"),
                detail: Text("macOS only lets the app rename a file when you choose its folder.")
            ) {
                Button("Choose…") { state.folderless = item }
            }
        case .nothingIncluded:
            Message(
                .warning, Text("Every chapter is excluded"),
                detail: Text("Include at least one chapter to convert the book.")
            ) {}
        case .outputExists(let name):
            Message(.warning, Text("“\(name)” already exists")) {
                Button("Use Another Name") { state.queue.chooseFreeName(item, state.undo) }
                Button("Replace It") { item.setReplacesExisting(true, state.undo) }
            }
        case .skipped(let name):
            Message(
                .note, Text("“\(name)” already exists"),
                detail: Text("It is skipped, as chosen in Settings.")
            ) {
                Button("Use Another Name") { state.queue.chooseFreeName(item, state.undo) }
                Button("Replace It") { item.setReplacesExisting(true, state.undo) }
            }
        case .unusableName(let name):
            Message(
                .warning, Text("“\(name)” cannot be used as a file name"),
                detail: Text("Write another name, or change how files are named in Settings.")
            ) {
                Button("Settings…") {
                    pane = .files
                    openSettings()
                }
            }
        case .sameNameAsAnother(let name):
            Message(
                .warning, Text("Another book in the list is also “\(name)”"),
                detail: Text("One would overwrite the other.")
            ) {
                Button("Use Another Name") { state.queue.chooseFreeName(item, state.undo) }
            }
        }
    }
}

private struct ConversionProgress: View {
    let progress: LocalizedStringResource
    let timeLeft: TimeInterval?

    var body: some View {
        HStack(spacing: 6) {
            Text(progress)
            if let timeLeft { Text("About \(timeLeft.roughly) left") }
        }
        .monospacedDigit()
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

private struct OutcomeMessage: View {
    let state: AppState
    let item: BookItem
    let outcome: BookItem.Outcome

    var body: some View {
        content
            .labelStyle(.button)
            .draggable(outcome.output)
            .help(
                Text(
                    "\(outcome.output.lastPathComponent)\n\(Text("Drag it to copy the audiobook elsewhere"))"
                ))
    }

    @ViewBuilder private var content: some View {
        if outcome.hasWarnings {
            Message(
                .warning, Text("Finished, but parts of the book are missing"),
                detail: Text(
                    "These files could not be read and were left out: \(outcome.missing.formatted())"
                )
            ) {
                editAgain
            }
        } else {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.wasUpdated ? .updated : .finished).font(.headline)
                    Group {
                        facts
                        quieter
                        if outcome.leftOriginal == true {
                            Text("The original could not be removed. It is still in its folder.")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                editAgain.fixedSize()
            }
            .strip(verticalPadding: 16)
            .accessibilityElement(children: .contain)
        }
    }

    private var editAgain: some View {
        Button("Edit Again", systemImage: "pencil") { state.queue.reopen(item, state.undo) }
    }

    private var quieter: Text? {
        guard let files = outcome.quieter else { return nil }
        // The report names them all.
        return files.count > 3
            ? Text("\(files.count) files are quieter than the rest, so that they do not distort.")
            : Text("Quieter than the rest, so that it does not distort: \(files.formatted())")
    }

    private var facts: Text {
        let size = Int64(outcome.byteCount).formatted(.byteCount(style: .file))
        return Text(
            "\(size) · \(outcome.keptOriginalAudio ? Text("Original audio") : Text("Encoded as AAC"))"
        )
    }
}

/// A flat strip across the window.
struct Message<Actions: View, Footer: View>: View {
    enum Kind {
        case note, warning, failure

        var symbol: String {
            switch self {
            case .note: "info.circle"
            case .warning: "exclamationmark.triangle.fill"
            case .failure: "xmark.octagon.fill"
            }
        }

        var tint: Color {
            switch self {
            case .note: .secondary
            case .warning: .caution
            case .failure: .red
            }
        }
    }

    let kind: Kind
    let title: Text
    let detail: Text?
    let actions: Actions
    let footer: Footer

    init(
        _ kind: Kind, _ title: Text, detail: Text? = nil,
        @ViewBuilder actions: () -> Actions, @ViewBuilder footer: () -> Footer
    ) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.actions = actions()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The buttons go under the text when they do not fit beside it.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    text.frame(minWidth: 220, alignment: .leading)
                    Spacer(minLength: 0)
                    HStack { actions }.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    text
                    ViewThatFits(in: .horizontal) {
                        HStack { actions }.fixedSize()
                        VStack(alignment: .leading) { actions }
                    }
                    .padding(.leading, 26)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer.padding(.leading, 26)
        }
        .strip(isHighlighted: kind == .warning || kind == .failure)
        .accessibilityElement(children: .contain)
    }

    private var text: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: kind.symbol)
                .foregroundStyle(kind.tint)
                .frame(width: 18, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title.fontWeight(.medium)
                detail?.foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension Message where Footer == EmptyView {
    init(
        _ kind: Kind, _ title: Text, detail: Text? = nil, @ViewBuilder actions: () -> Actions
    ) {
        self.init(kind, title, detail: detail, actions: actions) { EmptyView() }
    }
}

extension View {
    /// From side to side of the pane, like the bars of other Mac apps.
    fileprivate func strip(
        isHighlighted: Bool = false, verticalPadding: CGFloat = 8
    ) -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if isHighlighted { Rectangle().fill(.quinary) } }
            .overlay(alignment: .top) { if isHighlighted { Divider() } }
    }
}

/// What happened, what is intact, what to do, and the details for whoever wants them.
struct FailureMessage<Actions: View>: View {
    let item: BookItem
    let failure: Failure
    @ViewBuilder let actions: Actions
    @State private var showsDetail = false

    var body: some View {
        Message(
            .failure, Text(failure.kind.title),
            detail: Text("\(Text(failure.kind.advice)) \(Text("Your original files are intact."))")
        ) {
            actions
        } footer: {
            DisclosureGroup("Technical Details", isExpanded: $showsDetail) {
                VStack(alignment: .leading) {
                    Text(failure.detail)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Button("Copy Report") { Pasteboard.copy(ReportFile([item]).text) }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(.secondary)
        }
    }
}
