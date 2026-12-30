import ForgeEngine
import ForgeModel
import SwiftUI

/// The tokens are saved in one language and shown in that of the user.
enum TokenNames {
    static func name(_ token: OutputNaming.Token) -> String {
        switch token {
        case .title: String(localized: "Title")
        case .fulltitle: String(localized: "Full title")
        case .author: String(localized: "Author")
        case .narrator: String(localized: "Narrator")
        case .series: String(localized: "Series")
        case .number: String(localized: "Number")
        case .year: String(localized: "Year")
        case .genre: String(localized: "Genre")
        case .publisher: String(localized: "Publisher")
        case .asin: "ASIN"
        case .isbn: "ISBN"
        }
    }

    static func localize(_ pattern: String) -> String {
        OutputNaming.Token.allCases.reduce(pattern) {
            $0.replacing("{\($1.rawValue)}", with: "{\(name($1))}")
        }
    }

    static func standard(_ pattern: String) -> String {
        OutputNaming.Token.allCases.reduce(pattern) {
            $0.replacingOccurrences(
                of: "{\(name($1))}", with: "{\($1.rawValue)}", options: .caseInsensitive)
        }
    }

    static func example(_ pattern: String) -> String {
        localize(pattern).replacing(/[{}]/, with: "")
    }

    /// Of the book, or of one that has everything.
    static func path(_ naming: OutputNaming, for item: BookItem?) -> [String] {
        if let item, let plan = item.plan { return naming.path(for: plan.tags, title: item.title) }
        var tags = BookTags()
        tags.album = "Foundation"
        tags.artist = "Isaac Asimov"
        tags.composer = "Scott Brick"
        tags.series = "Foundation"
        tags.seriesPosition = "1"
        tags.year = "1951"
        tags.title = "Foundation: The Foundation Novels, Book 1"
        tags.genre = "Science Fiction"
        tags.publisher = "Random House Audio"
        tags.asin = "B003B3Z6S4"
        tags.isbn = "9780307750716"
        return naming.path(for: tags, title: "")
    }
}

extension NameTemplate {
    var title: String { name.isEmpty ? TokenNames.example(pattern) : name }
}

/// The choices of a picker: the ones of the app and those of the user.
struct NamePatterns: View {
    let preferences: Preferences

    var body: some View {
        ForEach(OutputNaming.presets, id: \.self) {
            Text(verbatim: TokenNames.example($0)).tag($0)
        }
        if !preferences.templates.isEmpty {
            Divider()
            ForEach(preferences.templates) { Text(verbatim: $0.title).tag($0.pattern) }
        }
    }
}

/// How to name some books. Nothing is ticked when they differ.
struct TemplateMenu: View {
    let state: AppState
    let books: [BookItem]
    @AppStorage("settingsPane") private var pane = SettingsPane.general
    @Environment(\.openSettings) private var openSettings

    private var preferences: Preferences { state.queue.preferences }

    var body: some View {
        Menu("Name from Template", systemImage: "textformat") {
            choice(Text("As in Settings"), nil)
            Divider()
            ForEach(OutputNaming.presets, id: \.self) {
                choice(Text(verbatim: TokenNames.example($0)), $0)
            }
            if !preferences.templates.isEmpty {
                Divider()
                ForEach(preferences.templates) { choice(Text(verbatim: $0.title), $0.pattern) }
            }
            Divider()
            Button("Edit Templates…") {
                pane = .files
                openSettings()
            }
        }
        .disabled(!books.contains(where: \.isEditable))
    }

    private func choice(_ name: Text, _ pattern: String?) -> some View {
        Toggle(
            isOn: Binding(
                get: {
                    !books.isEmpty
                        && books.allSatisfy { $0.customName == nil && $0.namePattern == pattern }
                },
                // Choosing the one in use changes nothing, instead of leaving none.
                set: { if $0 { state.queue.name(books, pattern, state.undo) } })
        ) { name }
    }
}

struct TemplateEditor: View {
    let queue: BookQueue
    @State private var template: NameTemplate
    @State private var isLeaving = false
    private let original: NameTemplate
    @Environment(\.dismiss) private var dismiss

    init(queue: BookQueue, template: NameTemplate) {
        self.queue = queue
        original = template
        _template = State(initialValue: template)
    }

    private var isNew: Bool {
        !queue.preferences.templates.contains { $0.id == template.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "New Template" : "Edit Template")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding([.horizontal, .top], Sheet.margin)
            Form {
                TextField("Name", text: $template.name, prompt: Text("Optional"))
                LabeledContent {
                    HStack {
                        TextField("Pattern", text: pattern, prompt: Text(verbatim: prompt))
                            .labelsHidden()
                        Menu("Insert") {
                            ForEach(OutputNaming.Token.allCases, id: \.self) { token in
                                Button(TokenNames.name(token)) {
                                    template.pattern += "{\(token.rawValue)}"
                                }
                            }
                        }
                        .fixedSize()
                    }
                } label: {
                    Text("Pattern")
                    Text("Use / to make folders.")
                }
                LabeledContent("Example") {
                    if let problem {
                        Text(problem).foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: example)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                }
                .frame(minHeight: 34)
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    if template == original { dismiss() } else { isLeaving = true }
                }
                .keyboardShortcut(.cancelAction)
                .confirmationDialog("Discard the changes to the template?", isPresented: $isLeaving) {
                    Button("Discard Changes", role: .destructive) { dismiss() }
                    Button("Keep Editing", role: .cancel) {}
                }
                Button("Save") { if queue.preferences.save(template) { dismiss() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
            .padding([.horizontal, .bottom], Sheet.margin)
        }
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var prompt: String { TokenNames.localize("{author} - {title}") }

    private var problem: LocalizedStringResource? {
        if !OutputNaming.hasToken(template.pattern) {
            return "The name of the file needs at least one detail"
        }
        if let unknown = OutputNaming.unknownToken(template.pattern) {
            return "\(unknown) is not a detail of the book"
        }
        return queue.preferences.hasPattern(template.pattern, besides: template.id)
            ? "Another template already has this pattern" : nil
    }

    private var example: String {
        var naming = queue.preferences.naming
        naming.pattern = template.pattern
        return TokenNames.path(naming, for: queue.selected).joined(separator: "/")
    }

    private var pattern: Binding<String> {
        Binding(
            get: { TokenNames.localize(template.pattern) },
            set: { template.pattern = TokenNames.standard($0) })
    }
}

/// The name of the result, or of the file once it is finished.
struct FileNameField: View {
    let state: AppState
    let item: BookItem
    /// Of a finished file, which only changes with Return.
    @State private var newName = ""
    @FocusState private var isNaming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Group {
                        if let file = item.finishedOutput {
                            TextField("File name", text: $newName, axis: .vertical)
                                .onSubmit { rename(file) }
                                .onExitCommand { newName = stem(file.lastPathComponent) }
                                .onChange(of: file, initial: true) {
                                    newName = stem(file.lastPathComponent)
                                }
                        } else {
                            TextField(
                                "File name", text: name, prompt: Text(verbatim: item.defaultName),
                                axis: .vertical
                            )
                            .disabled(!item.isEditable)
                        }
                    }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    // The whole name matters, and it can be long.
                    .lineLimit(1...4)
                    .focused($isNaming)
                    .help(item.finishedOutput?.lastPathComponent ?? item.outputName)
                    Text(
                        verbatim: "."
                            + ((item.finishedOutput?.lastPathComponent ?? item.outputName)
                            as NSString).pathExtension
                    )
                    .foregroundStyle(.secondary)
                }
                if !item.hasEnded {
                    TemplateMenu(state: state, books: [item])
                        .labelStyle(.iconOnly)
                        .menuStyle(.button)
                        .fixedSize()
                        .help("Name from Template")
                }
            }
            Group {
                if item.hasEnded {
                    if isNaming { Text("Press Return to rename the file") }
                } else if item.savesInPlace, let current = item.finishedFile?.lastPathComponent,
                    current != item.outputName
                {
                    Text("Now: \(current)").lineLimit(1).truncationMode(.middle).help(current)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: isNaming) {
            item.endEditing()
            // What was typed and not confirmed is not its name.
            if !isNaming, let file = item.finishedOutput { newName = stem(file.lastPathComponent) }
        }
    }

    private func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }

    private func rename(_ file: URL) {
        state.queue.renameFinished(item, newName, state.undo)
        newName = stem((item.finishedOutput ?? file).lastPathComponent)
    }

    private var name: Binding<String> {
        Binding(
            get: { item.customName ?? "" },
            set: { if $0 != item.customName ?? "" { item.rename($0, state.undo) } })
    }
}
