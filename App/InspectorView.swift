import ForgeEngine
import ForgeModel
import SwiftUI
import UniformTypeIdentifiers

/// The cover, the details and where the book will be saved.
struct InspectorView: View {
    let state: AppState
    let item: BookItem
    @FocusState private var focused: Focus?

    /// With the book, so that what is typed next cannot go to another one.
    private struct Focus: Hashable {
        let book: BookItem.ID
        let field: String
    }
    @AppStorage("showsOutput") private var showsOutput = true

    var body: some View {
        ScrollView {
            // Fields that go together are closer to each other than to the rest.
            VStack(alignment: .leading, spacing: 28) {
                CoverEditor(state: state, item: item).id(item.id)
                if item.plan != nil {
                    Field("File name") { FileNameField(state: state, item: item).id(item.id) }
                }
                VStack(alignment: .leading, spacing: 14) {
                    field("Title", \.title)
                    field("Short title", \.album)
                        .help("Players that only show one line use it. It also names the file.")
                    field("Author", \.artist)
                    field("Narrator", \.composer)
                }
                VStack(alignment: .leading, spacing: 14) {
                    if item.isEditable || item.plan?.tags.series?.isEmpty == false {
                        HStack(alignment: .top, spacing: 12) {
                            field("Series", \.series)
                            field("Number", \.seriesPosition).frame(width: 80)
                        }
                    }
                    HStack(alignment: .top, spacing: 12) {
                        field("Genre", \.genre, prompt: "Separate with ;")
                        field("Year", \.year).frame(width: 80)
                    }
                    field("Publisher", \.publisher)
                    HStack(alignment: .top, spacing: 12) {
                        field("ASIN", \.asin)
                        field("ISBN", \.isbn)
                    }
                }
                description
                // The file has it all once it is finished, and the message says which one it is.
                if !item.hasEnded {
                    DisclosureGroup(isExpanded: $showsOutput) {
                        OutputFields(state: state, item: item).padding(.top, 14)
                    } label: {
                        Text("Output").font(.headline)
                    }
                }
            }
            .padding(20)
        }
        .onChange(of: focused) { item.endEditing() }
    }

    /// To read and copy while it cannot be edited, and then only what there is.
    @ViewBuilder private func field(
        _ name: LocalizedStringKey,
        _ tag: WritableKeyPath<BookTags, String?> & Sendable, prompt: LocalizedStringKey? = nil
    ) -> some View {
        if item.isEditable {
            Field(name) {
                TextField(name, text: binding(tag), prompt: prompt.map { Text($0) } ?? Text(verbatim: ""))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .focused($focused, equals: Focus(book: item.id, field: "\(tag)"))
                    .help(item.plan?.tags[keyPath: tag] ?? "")
            }
        } else {
            reading(name, tag)
        }
    }

    @ViewBuilder private var description: some View {
        if item.isEditable {
            Field("Description") {
                TextField(
                    "Description", text: binding(\.description), prompt: Text(verbatim: ""),
                    axis: .vertical
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .lineLimit(3...6)
                .focused($focused, equals: Focus(book: item.id, field: "description"))
            }
        } else {
            reading("Description", \.description)
        }
    }

    @ViewBuilder private func reading(
        _ name: LocalizedStringKey,
        _ tag: WritableKeyPath<BookTags, String?> & Sendable
    ) -> some View {
        if let value = item.plan?.tags[keyPath: tag], !value.isEmpty {
            Field(name) {
                Text(verbatim: value)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Text(name))
                    .accessibilityValue(value)
            }
        }
    }

    private func binding(_ tag: WritableKeyPath<BookTags, String?> & Sendable) -> Binding<String> {
        Binding(
            get: { item.plan?.tags[keyPath: tag] ?? "" },
            set: {
                guard $0 != item.plan?.tags[keyPath: tag] ?? "",
                    focused == nil || focused?.book == item.id
                else { return }
                item.setTag(tag, $0, state.undo)
            })
    }
}

/// A plain title over its control.
private struct Field<Control: View>: View {
    let name: LocalizedStringKey
    /// VoiceOver needs it where the control does not say it.
    let isSpoken: Bool
    let control: Control

    init(
        _ name: LocalizedStringKey, isSpoken: Bool = false, @ViewBuilder control: () -> Control
    ) {
        self.name = name
        self.isSpoken = isSpoken
        self.control = control()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name)
                .lineLimit(1)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityHidden(!isSpoken)
            control
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CoverEditor: View {
    let state: AppState
    let item: BookItem
    @State private var isChoosing = false
    @State private var isTargeted = false
    @State private var isImproving = false

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 10) {
            CoverView(item: item, size: 168)
                .overlay {
                    if isTargeted {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 3)
                    }
                }
                .help(item.isEditable ? Text("Drop or paste an image here") : Text("Cover"))
                .contextMenu {
                    if let cover = item.plan?.cover {
                        Button("Copy Cover", systemImage: "doc.on.doc") { Pasteboard.copy(cover) }
                    }
                    if item.isEditable {
                        Button("Paste Cover", systemImage: "photo") { state.pasteCover(into: item) }
                        if item.plan?.cover != nil {
                            Button("Remove Cover", systemImage: "trash") {
                                item.removeCover(state.undo)
                            }
                        }
                    }
                }
                .focusable(item.isEditable || item.plan?.cover != nil)
                .onCopyCommand {
                    item.plan?.cover.flatMap { NSImage(data: $0.data) }
                        .map { [NSItemProvider(object: $0)] } ?? []
                }
                .onDeleteCommand {
                    if item.isEditable, item.plan?.cover != nil { item.removeCover(state.undo) }
                }
                .onPasteCommand(of: [.image, .fileURL]) { _ in state.pasteCover(into: item) }
            if let size = item.plan?.cover?.pixels {
                VStack(spacing: 2) {
                    Text("\(size.width) × \(size.height) pixels").foregroundStyle(.secondary)
                    if min(size.width, size.height) < 1000 {
                        Label("Low resolution", systemImage: "exclamationmark.triangle")
                    }
                }
                .font(.subheadline)
            }
            if item.isEditable {
                VStack {
                    HStack {
                        Button(
                            item.plan?.cover == nil ? "Choose…" : "Change…", systemImage: "photo"
                        ) { isChoosing = true }
                        .accessibilityLabel(
                            item.plan?.cover == nil ? "Choose Cover…" : "Change Cover…")
                        if item.plan?.cover != nil {
                            Button("Remove", systemImage: "trash") { item.removeCover(state.undo) }
                                .accessibilityLabel("Remove Cover")
                        }
                    }
                    .controlSize(.small)
                    Button("Find a Better Cover…", systemImage: "sparkle.magnifyingglass") {
                        // Without a title the book has to be found first, which also brings the cover.
                        if state.queue.coverSources(for: item).isEmpty {
                            state.startSearch([item])
                        } else {
                            isImproving = true
                        }
                    }
                    .controlSize(.small)
                    .disabled(
                        !state.canSearch([item]) || !state.queue.preferences.hasCoverSources
                    )
                    .popover(isPresented: $isImproving, arrowEdge: .leading) {
                        BetterCover(state: state, item: item)
                            .onAppear { state.improving = item }
                            .onDisappear { state.improving = nil }
                    }
                }
                .buttonSizing(.flexible)
            }
        }
        .labelStyle(.button)
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .dropDestination(for: DroppedImage.self) { images, _ in
            guard let image = images.first, item.isEditable else { return false }
            switch image {
            case .file(let url): use(url)
            case .data(let data): use(data)
            }
            return true
        } isTargeted: {
            isTargeted = $0 && item.isEditable
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.jpeg, .png]) {
            if case .success(let url) = $0 { use(url) }
        }
        .alert("That image cannot be used", isPresented: $state.isCoverRejected) {
        } message: {
            Text("Choose a JPEG or PNG image.")
        }
    }

    private func use(_ url: URL) { state.isCoverRejected = !item.setCover(from: url, state.undo) }

    private func use(_ data: Data) {
        state.isCoverRejected =
            !(item.setCover(data, state.undo)
            || Pasteboard.png(data).map { item.setCover($0, state.undo) } ?? false)
    }
}

/// From Finder or from a page of the web, which gives the picture itself.
private nonisolated enum DroppedImage: Transferable {
    case file(URL)
    case data(Data)

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { .data($0) }
        ProxyRepresentation(importing: { (url: URL) in .file(url) })
    }
}

private struct OutputFields: View {
    let state: AppState
    let item: BookItem
    @AppStorage("settingsPane") private var pane = SettingsPane.general
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if item.canSaveInPlace {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Update the original file", isOn: inPlace)
                    if item.savesInPlace {
                        Text(
                            state.queue.preferences.placement == .original
                                ? "It gets the new details and name in its folder. Its audio stays the same."
                                : "It moves to this folder with the new details and name. Its audio stays the same."
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(!item.isEditable)
            }
            Field("Folder", isSpoken: true) { folder }
            Field("Quality") {
                QualityPicker(quality: quality).buttonSizing(.flexible)
                if let plan = item.plan {
                    Text(item.quality.effect(on: plan, evensVolume: item.evensVolume))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(!item.isEditable)
            if !item.savesInPlace {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Even volume", isOn: evensVolume)
                    Text(
                        item.couldKeepAudio
                            ? "Every file sounds equally loud. The audio is encoded again instead of copied."
                            : "Every file sounds equally loud."
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!item.isEditable)
            }
            if item.outputExists, item.replacesExisting {
                Field("Existing file", isSpoken: true) {
                    HStack {
                        Text("It will be replaced")
                        Spacer(minLength: 6)
                        if item.isReplacementApproved {
                            Button("Do Not Replace") {
                                item.setReplacesExisting(false, state.undo)
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .disabled(!item.isEditable)
            }
        }
    }

    /// After what it does to the original, which can be moving it here.
    private var folder: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                FolderName(url: item.base)
                Spacer(minLength: 6)
                Button("Settings…") {
                    pane = .files
                    openSettings()
                }
                .controlSize(.small)
            }
            if !item.outputFolders.isEmpty {
                Text(verbatim: item.outputFolders.joined(separator: "/"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var inPlace: Binding<Bool> {
        Binding(get: { item.savesInPlace }, set: { item.setSavesInPlace($0, state.undo) })
    }

    private var evensVolume: Binding<Bool> {
        Binding(get: { item.evensVolume }, set: { item.setEvensVolume($0, state.undo) })
    }

    private var quality: Binding<ConversionQuality> {
        Binding(get: { item.quality }, set: { item.setQuality($0, state.undo) })
    }
}
