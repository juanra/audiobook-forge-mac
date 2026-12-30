import ForgeEngine
import ForgeModel
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case general, files, conversion, chapters, search

    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .conversion: "Conversion"
        case .search: "Search Online"
        case .chapters: "Chapters and Covers"
        case .files: "Files"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .conversion: "waveform"
        case .search: "globe"
        case .chapters: "text.book.closed.fill"
        case .files: "folder.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .conversion: .pink
        case .search: .green
        case .chapters: .orange
        case .files: .blue
        }
    }
}

/// Every setting, to find it by the words in it.
enum Setting: CaseIterable {
    case appearance, language, notifications, updates
    case originals, placement, folder, subfolders, existingFile, fileName, templates
    case format, library
    case quality, volume, booksAtOnce, filesAtOnce
    case chapters, epubs, coverNames, embeddedCovers
    case region, onlineDetails, onlineChapters, audibleCovers, appleCovers, libroCovers
    case cacheDays, cache

    var pane: SettingsPane {
        switch self {
        case .appearance, .language, .notifications, .updates: .general
        case .originals, .placement, .folder, .subfolders, .existingFile, .fileName, .templates,
            .format, .library:
            .files
        case .quality, .volume, .booksAtOnce, .filesAtOnce: .conversion
        case .chapters, .epubs, .coverNames, .embeddedCovers: .chapters
        case .region, .onlineDetails, .onlineChapters, .audibleCovers, .appleCovers,
            .libroCovers, .cacheDays, .cache:
            .search
        }
    }

    var title: LocalizedStringResource { words[0] }

    /// Its name and what else is said in it.
    private var words: [LocalizedStringResource] {
        switch self {
        case .appearance: ["Appearance", "Light", "Dark"]
        case .language: ["Language"]
        case .notifications: ["Notify me when it finishes", "Notifications"]
        case .updates: ["Check for updates automatically", "Version"]
        case .originals: ["When it is already an M4B", "Update the Original", "Save a Copy"]
        case .placement: ["Save in", "Next to the original", "The chosen folder"]
        case .folder: ["Folder"]
        case .subfolders: ["Subfolders", "Author", "Series"]
        case .existingFile: ["If the file exists", "Skip the Book", "Keep Both", "Always Replace"]
        case .fileName: ["File name", "Pattern"]
        case .templates: ["Your templates", "New Template…"]
        case .format: ["Format"]
        case .library: ["Library folder"]
        case .quality: ["Quality for new books"]
        case .volume: ["Even volume in new books"]
        case .booksAtOnce: ["Books at once"]
        case .filesAtOnce: ["Files of each book at once"]
        case .chapters: ["Chapters of new books", "Playlist or Cue Sheet"]
        case .epubs: ["EPUB folder", "Listen for the Names"]
        case .coverNames: ["Cover image names"]
        case .embeddedCovers: ["Use the cover in the audio files"]
        case .region: ["Region"]
        case .onlineDetails: ["Details", "When Added", "On Demand"]
        case .onlineChapters: ["Chapters", "When Added", "On Demand"]
        case .audibleCovers: ["Audible", "Covers", "When Added", "On Demand"]
        case .appleCovers: ["Apple Books", "Covers", "When Added", "On Demand"]
        case .libroCovers: ["Libro.fm", "Covers", "When Added", "On Demand"]
        case .cacheDays: ["Keep results"]
        case .cache: ["Saved results"]
        }
    }

    func has(_ query: String) -> Bool {
        let text = words.map { String(localized: $0) }.joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            text.localizedStandardContains($0)
        }
    }
}

extension EnvironmentValues {
    /// The one that was chosen among those found.
    @Entry fileprivate var foundSetting: Setting?
}

/// Where a search can go to.
private struct FoundSetting: ViewModifier {
    let setting: Setting
    @Environment(\.foundSetting) private var found
    @AccessibilityFocusState private var isHeard: Bool

    func body(content: Content) -> some View {
        content
            .id(setting)
            // The grouped form of the Mac ignores `listRowBackground`.
            .background {
                if found == setting {
                    RoundedRectangle(cornerRadius: 8).fill(.tint.opacity(0.25))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.tint) }
                        .padding(.horizontal, -7).padding(.vertical, -5)
                }
            }
            .accessibilityFocused($isHeard)
            .onChange(of: found, initial: true) { if found == setting { isHeard = true } }
    }
}

extension View {
    fileprivate func setting(_ setting: Setting) -> some View {
        modifier(FoundSetting(setting: setting))
    }
}

/// What stays the same from book to book.
struct SettingsView: View {
    let state: AppState
    @AppStorage("settingsPane") private var pane = SettingsPane.general
    @State private var query = ""
    @State private var found: Setting?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isSearching: Bool { !query.allSatisfy(\.isWhitespace) }

    var body: some View {
        NavigationSplitView {
            sidebar
                .searchable(text: $query, placement: .sidebar, prompt: "Search")
                .onSubmit(of: .search) { found = Setting.allCases.first { $0.has(query) } }
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(210)
        } detail: {
            ScrollViewReader { scroll in
                Form {
                    switch pane {
                    case .general: GeneralPane(state: state)
                    case .conversion: ConversionPane(queue: state.queue)
                    case .search: SearchPane(preferences: state.queue.preferences)
                    case .chapters:
                        ChaptersPane(preferences: state.queue.preferences, epubs: state.epubs)
                    case .files: FilesPane(state: state)
                    }
                }
                .formStyle(.grouped)
                .environment(\.foundSetting, found)
                .onChange(of: found) {
                    guard let found else { return }
                    pane = found.pane
                    // Once its pane is there.
                    Task {
                        withAnimation(reduceMotion ? nil : .default) {
                            scroll.scrollTo(found, anchor: .center)
                        }
                    }
                }
            }
            .navigationTitle(pane.title)
        }
        .frame(width: 740, height: 480)
        .onChange(of: query) { found = nil }
    }

    @ViewBuilder private var sidebar: some View {
        if isSearching {
            let results = Setting.allCases.filter { $0.has(query) }
            List(selection: $found) {
                ForEach(SettingsPane.allCases, id: \.self) { pane in
                    let settings = results.filter { $0.pane == pane }
                    if !settings.isEmpty {
                        Section(pane.title) {
                            ForEach(settings, id: \.self) { setting in
                                Label {
                                    Text(setting.title).lineLimit(2)
                                } icon: {
                                    PaneIcon(pane: pane)
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if results.isEmpty { ContentUnavailableView.search(text: query) }
            }
        } else {
            List(selection: Binding(get: { pane }, set: { if let new = $0 { pane = new } })) {
                ForEach(SettingsPane.allCases, id: \.self) { pane in
                    Label {
                        Text(pane.title)
                    } icon: {
                        PaneIcon(pane: pane)
                    }
                }
            }
        }
    }
}

/// The symbol in its colour on a small tile, with air around it.
private struct PaneIcon: View {
    let pane: SettingsPane
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let isDark = scheme == .dark
        Image(systemName: pane.symbol)
            .resizable()
            .scaledToFit()
            .fontWeight(.medium)
            .foregroundStyle(pane.tint.gradient)
            .frame(width: 12, height: 12)
            .frame(width: 22, height: 22)
            .background(Color(white: isDark ? 0.1 : 1).gradient, in: .rect(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.primary.opacity(isDark ? 0.08 : 0.12), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

private struct GeneralPane: View {
    let state: AppState
    @State private var language = LanguageSetting.app.chosen
    @State private var cannotRelaunch = false

    var body: some View {
        Section {
            LabeledContent("Appearance") {
                AppearancePicker(preferences: state.queue.preferences)
            }
            .setting(.appearance)
        }
        Section {
            Picker("Language", selection: $language) {
                Text("System").tag(String?.none)
                Divider()
                ForEach(LanguageSetting.supported, id: \.self) {
                    Text(verbatim: LanguageSetting.name($0)).tag(Optional($0))
                }
            }
            .setting(.language)
            if LanguageSetting.app.needsRelaunch {
                LabeledContent {
                    Button("Relaunch Now") {
                        Task { cannotRelaunch = await !state.relaunch() }
                    }
                    .disabled(!state.canRelaunch)
                } label: {
                    Text("The language changes when you open Audiobook Forge again.")
                }
            }
        }
        Section {
            Toggle(isOn: Bindable(state.queue.preferences).notifies) {
                Text("Notify me when it finishes")
                Text("Processing books or listening for the names, while you are in another app.")
            }
            .setting(.notifications)
            if state.queue.preferences.notifies { permission }
        }
        Section { updates }
        .task { await state.notifier.refresh() }
        .onChange(of: state.queue.preferences.notifies) { state.notifier.ask() }
        .onChange(of: language) { LanguageSetting.app.chosen = language }
        .alert("Audiobook Forge could not be relaunched", isPresented: $cannotRelaunch) {
        } message: {
            Text("Quit it and open it again.")
        }
    }

    @ViewBuilder private var updates: some View {
        Toggle(isOn: Bindable(state.updates).isAutomatic) {
            Text("Check for updates automatically")
            if let failure = state.updates.failure {
                Text("Updates do not work in this copy: \(failure)")
            } else {
                Text("Asks GitHub once a day.")
            }
        }
        .disabled(state.updates.failure != nil)
        .setting(.updates)
        LabeledContent {
            Button("Check Now") { state.updates.check() }.disabled(!state.updates.canCheck)
        } label: {
            if let date = state.updates.lastCheck {
                Text("Last checked: \(date.formatted(date: .abbreviated, time: .shortened))")
            } else {
                Text("Not checked yet")
            }
        }
    }

    @ViewBuilder private var permission: some View {
        switch state.notifier.permission {
        case .notAsked:
            LabeledContent("macOS needs your permission.") {
                Button("Continue…") { state.notifier.ask() }
            }
        case .denied:
            LabeledContent("Notifications are turned off in System Settings.") {
                Button("Open System Settings…") { state.notifier.openSystemSettings() }
            }
        case .unknown, .allowed: EmptyView()
        }
    }
}

extension LanguageSetting {
    /// In the order of their own names.
    fileprivate static let supported = Bundle.main.localizations.filter { $0 != "Base" }
        .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }

    static let app = LanguageSetting(
        .standard, domain: Bundle.main.bundleIdentifier ?? "", supported: supported)
}

/// Three small windows, as in System Settings.
private struct AppearancePicker: View {
    @Bindable var preferences: Preferences

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(Appearance.allCases, id: \.self) { appearance in
                let isChosen = preferences.appearance == appearance
                Button {
                    preferences.appearance = appearance
                } label: {
                    VStack(spacing: 6) {
                        AppearancePreview(appearance: appearance)
                            .padding(3)
                            .overlay {
                                if isChosen {
                                    RoundedRectangle(cornerRadius: 9)
                                        .strokeBorder(.tint, lineWidth: 3)
                                }
                            }
                        Text(appearance.name)
                            .fontWeight(isChosen ? .semibold : .regular)
                            .foregroundStyle(.primary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(appearance.name)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
    }
}

extension Appearance {
    fileprivate var name: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

private struct AppearancePreview: View {
    let appearance: Appearance

    var body: some View {
        ZStack {
            if appearance != .dark { MiniWindow().environment(\.colorScheme, .light) }
            if appearance == .dark { MiniWindow().environment(\.colorScheme, .dark) }
            if appearance == .system {
                MiniWindow().environment(\.colorScheme, .dark)
                    .mask(alignment: .trailing) { Rectangle().frame(width: 36) }
            }
        }
        .frame(width: 72, height: 48)
        .clipShape(.rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
        .accessibilityHidden(true)
    }
}

/// The main window: the list, the chapters and the details.
private struct MiniWindow: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let isDark = scheme == .dark
        HStack(spacing: 0) {
            lines(3).frame(width: 20).background(Color(white: isDark ? 0.24 : 0.87))
            lines(5).background(Color(white: isDark ? 0.13 : 1))
        }
        .foregroundStyle(Color(white: isDark ? 0.55 : 0.68))
    }

    private func lines(_ count: Int) -> some View {
        VStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { _ in Capsule().frame(height: 3) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FilesPane: View {
    let state: AppState
    @State private var isChoosing = false
    @State private var edited: NameTemplate?
    @State private var deleted: NameTemplate?
    @State private var isChoosingLibrary = false
    @State private var cannotKeepLibrary = false

    private var queue: BookQueue { state.queue }

    var body: some View {
        @Bindable var preferences = queue.preferences
        Section {
            Picker(selection: $preferences.updatesOriginals) {
                Text("Update the Original").tag(true)
                Text("Save a Copy").tag(false)
            } label: {
                Text("When it is already an M4B")
                if preferences.updatesOriginals {
                    Text(
                        preferences.placement == .original
                            ? "It gets the new details and name in its folder. Its audio stays the same."
                            : "It moves to the chosen folder with the new details and name. Its audio stays the same."
                    )
                }
            }
            .setting(.originals)
        }
        Section {
            Picker(selection: $preferences.placement) {
                Text("The chosen folder").tag(Placement.folder)
                Text("Next to the original").tag(Placement.original)
            } label: {
                Text("Save in")
                if preferences.placement == .original {
                    Text("Where the app has no access, the chosen folder is used.")
                }
            }
            .setting(.placement)
            LabeledContent("Folder") {
                HStack {
                    FolderName(url: queue.destination)
                    Button("Choose…") { isChoosing = true }.spoken("Choose…", "Folder")
                }
            }
            .setting(.folder)
            Picker(selection: $preferences.subfolders) {
                ForEach(Subfolders.allCases, id: \.self) { Text(verbatim: $0.name).tag($0) }
            } label: {
                Text("Subfolders")
                if OutputNaming.hasFolders(preferences.namePattern) {
                    Text("The template of the file name already says the folders.")
                }
            }
            .disabled(OutputNaming.hasFolders(preferences.namePattern))
            .setting(.subfolders)
            Picker(selection: $preferences.existingFile) {
                Text("Replace the Same Book").tag(ExistingFile.sameBook)
                Text("Ask").tag(ExistingFile.ask)
                Text("Skip the Book").tag(ExistingFile.skip)
                Text("Keep Both").tag(ExistingFile.keepBoth)
                Text("Always Replace").tag(ExistingFile.replace)
            } label: {
                Text("If the file exists")
                if preferences.existingFile == .sameBook {
                    Text("Another book, or one that is not certain, is kept and the new one gets a number.")
                }
            }
            .setting(.existingFile)
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) {
            if case .success(let url) = $0 { queue.setDestination(url) }
        }
        Section {
            Picker("File name", selection: $preferences.namePattern) {
                NamePatterns(preferences: preferences)
            }
            .setting(.fileName)
            LabeledContent {
                Button("New Template…") { edited = NameTemplate(name: "", pattern: "") }
            } label: {
                Text("Your templates")
                Text("They are also in the menu next to the file name of each book.")
            }
            .setting(.templates)
            ForEach(preferences.templates) { template in
                LabeledContent {
                    HStack {
                        Button("Edit…") { edited = template }
                            .spoken("Edit…", template.title)
                        Button("Delete…") { deleted = template }
                            .spoken("Delete…", template.title)
                    }
                } label: {
                    Text(verbatim: template.title)
                    if !template.name.isEmpty {
                        Text(verbatim: TokenNames.localize(template.pattern))
                    }
                }
            }
            Picker("Format", selection: $preferences.format) {
                ForEach(OutputFormat.allCases, id: \.self) {
                    Text(verbatim: $0.rawValue.uppercased()).tag($0)
                }
            }
            .setting(.format)
            LabeledContent("Example") {
                Text(verbatim: example.joined(separator: "/"))
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }
        }
        Section {
            LabeledContent {
                HStack {
                    if let name = state.library.name {
                        if let url = state.library.url {
                            FolderName(url: url)
                        } else {
                            Text(verbatim: name).lineLimit(1)
                        }
                        Button("Do Not Use") { state.library.turnOff() }
                            .spoken("Do Not Use", "Library folder")
                    } else {
                        Text("None").foregroundStyle(.secondary)
                    }
                    Button("Choose…") { isChoosingLibrary = true }
                        .spoken("Choose…", "Library folder")
                }
            } label: {
                Text("Library folder")
                Text("Its books that are not converted are offered when the app opens.")
            }
            .setting(.library)
        }
        .fileImporter(isPresented: $isChoosingLibrary, allowedContentTypes: [.folder]) {
            if case .success(let url) = $0 { cannotKeepLibrary = !state.library.choose(url) }
        }
        .alert("This folder cannot be used", isPresented: $cannotKeepLibrary) {
        } message: {
            FolderAdvice()
        }
        .sheet(item: $edited) { TemplateEditor(queue: queue, template: $0) }
        .confirmationDialog(
            "Delete the template “\(deleted?.title ?? "")”?",
            isPresented: Binding(get: { deleted != nil }, set: { if !$0 { deleted = nil } }),
            presenting: deleted
        ) { template in
            Button("Delete", role: .destructive) { preferences.remove(template) }
        } message: { _ in
            Text("The books that already use it keep their names.")
        }
    }

    private var example: [String] {
        TokenNames.path(queue.preferences.naming, for: queue.selected)
    }
}

extension Subfolders {
    fileprivate var name: String {
        switch self {
        case .none: String(localized: "None")
        case .author: TokenNames.example("{author}")
        case .authorTitle: TokenNames.example("{author}/{title}")
        case .authorSeriesTitle: TokenNames.example("{author}/{series}/{title}")
        }
    }
}

private struct ConversionPane: View {
    let queue: BookQueue

    var body: some View {
        @Bindable var preferences = queue.preferences
        Section {
            LabeledContent("Quality for new books") {
                QualityPicker(quality: $preferences.quality).fixedSize()
            }
            .setting(.quality)
            Toggle(isOn: $preferences.evensVolume) {
                Text("Even volume in new books")
                Text("Not in books whose audio is copied. In those you turn it on in the book.")
            }
            .setting(.volume)
        }
        Section {
            if queue.isConverting {
                Text("These two can change when the books in progress are finished.")
                    .foregroundStyle(.secondary)
            }
            Picker("Books at once", selection: $preferences.booksAtOnce) {
                ForEach(Preferences.booksAtOnceRange, id: \.self) {
                    Text($0, format: .number).tag($0)
                }
            }
            .setting(.booksAtOnce)
            .disabled(queue.isConverting)
            Picker("Files of each book at once", selection: $preferences.filesAtOnce) {
                Text("Automatic").tag(Int?.none)
                Divider()
                ForEach(Preferences.filesAtOnceRange, id: \.self) {
                    Text($0, format: .number).tag(Optional($0))
                }
            }
            .setting(.filesAtOnce)
            .disabled(queue.isConverting)
        }
    }
}

private struct SearchPane: View {
    @Bindable var preferences: Preferences
    @State private var cacheSize = 0
    @State private var clearError: (any Error)?

    var body: some View {
        Section {
            Picker("Region", selection: $preferences.region) {
                ForEach(AudnexusSource.Region.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .setting(.region)
        }
        Section {
            Picker(selection: $preferences.searchesNewBooks) {
                Text("When Added").tag(true)
                Text("On Demand").tag(false)
            } label: {
                Text("Details")
                Text(
                    "Sends its title and author, or its ASIN, to Audible and Audnexus. A certain match fills in what is missing. You review the rest."
                )
            }
            .setting(.onlineDetails)
            Picker(
                selection: Binding(
                    get: { preferences.searchesNewBooks && preferences.takesOnlineChapters },
                    set: { preferences.takesOnlineChapters = $0 })
            ) {
                Text("When Added").tag(true)
                Text("On Demand").tag(false)
            } label: {
                Text("Chapters")
                Text("They come with the details.")
            }
            .disabled(!preferences.searchesNewBooks)
            .setting(.onlineChapters)
        }
        Section {
            CoverFetchPicker(
                source: .audible, sends: "Sends its ASIN.", fetch: $preferences.audibleCovers
            )
            .setting(.audibleCovers)
            CoverFetchPicker(
                source: .apple, sends: "Sends its title and author.",
                fetch: $preferences.appleCovers
            )
            .setting(.appleCovers)
            CoverFetchPicker(
                source: .libro, sends: "Sends its ISBN.", fetch: $preferences.libroCovers
            )
            .setting(.libroCovers)
        } header: {
            Text("Covers")
        } footer: {
            Text(
                "When a book is added, it takes the largest one if it has none or a smaller one. On demand, they are asked with Find a Better Cover…"
            )
        }
        Section {
            Picker("Keep results", selection: $preferences.cacheDays) {
                ForEach(Preferences.cacheDaysChoices, id: \.self) { days in
                    if days == 0 {
                        Text("Never").tag(days)
                    } else {
                        Text(
                            Duration.seconds(days * 86_400)
                                .formatted(.units(allowed: [.days], width: .wide))
                        ).tag(days)
                    }
                }
            }
            .setting(.cacheDays)
            LabeledContent {
                Button("Clear") { clear() }.disabled(cacheSize == 0)
            } label: {
                Text("Saved results")
                Text(Int64(cacheSize).formatted(.byteCount(style: .file)))
            }
            .setting(.cache)
        }
        .onAppear { cacheSize = preferences.cache.size }
        .onChange(of: preferences.cacheDays) {
            preferences.cache.removeExpired()
            cacheSize = preferences.cache.size
        }
        .alert(
            "The saved results could not be deleted",
            isPresented: Binding(get: { clearError != nil }, set: { if !$0 { clearError = nil } }),
            presenting: clearError
        ) { _ in
        } message: {
            Text($0.localizedDescription)
        }
    }

    private func clear() {
        do { try preferences.cache.clear() } catch { clearError = error }
        cacheSize = preferences.cache.size
    }
}

private struct CoverFetchPicker: View {
    let source: CoverSource
    let sends: LocalizedStringKey
    @Binding var fetch: CoverFetch

    var body: some View {
        Picker(selection: $fetch) {
            Text("When Added").tag(CoverFetch.whenAdded)
            Text("On Demand").tag(CoverFetch.onDemand)
            Text("Off").tag(CoverFetch.never)
        } label: {
            Text(source.name)
            Text(sends)
        }
    }
}

private struct ChaptersPane: View {
    @Bindable var preferences: Preferences
    let epubs: EPUBFolder
    @State private var isChoosing = false
    @State private var cannotKeep = false

    var body: some View {
        Section {
            Picker(selection: $preferences.chapters) {
                Text("Automatic").tag(PreferredChapters.automatic)
                Text("File Names").tag(PreferredChapters.fileNames)
                Text("Playlist or Cue Sheet").tag(PreferredChapters.list)
                Text("One Chapter").tag(PreferredChapters.none)
            } label: {
                Text("Chapters of new books")
                Text("Files that already have chapters keep them.")
            }
            .setting(.chapters)
        }
        Section {
            LabeledContent {
                HStack {
                    if let name = epubs.name {
                        Text(verbatim: name).lineLimit(1)
                        Button("Do Not Use") { epubs.turnOff() }
                            .spoken("Do Not Use", "EPUB folder")
                    } else {
                        Text("None").foregroundStyle(.secondary)
                    }
                    Button("Choose…") { isChoosing = true }.spoken("Choose…", "EPUB folder")
                }
            } label: {
                Text("EPUB folder")
                Text(
                    "Listen for the Names writes them as in the EPUB with the same title and author. An EPUB next to the audio is used first."
                )
            }
            .setting(.epubs)
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) {
            if case .success(let url) = $0 { cannotKeep = !epubs.choose(url) }
        }
        .alert("This folder cannot be used", isPresented: $cannotKeep) {
        } message: {
            FolderAdvice()
        }
        Section {
            TextField(text: $preferences.coverNames) {
                Text("Cover image names")
                Text("Separated by commas, the preferred one first.")
            }
            .setting(.coverNames)
            Toggle("Use the cover in the audio files", isOn: $preferences.usesEmbeddedCovers)
                .setting(.embeddedCovers)
        }
    }
}

struct QualityPicker: View {
    @Binding var quality: ConversionQuality

    var body: some View {
        Picker("Quality", selection: $quality) {
            ForEach(ConversionQuality.allCases, id: \.self) { Text($0.name).tag($0) }
        }
        .labelsHidden()
    }
}

private struct FolderAdvice: View {
    var body: some View {
        Text(
            "The app could not keep access to it. Choose another folder, or check its permissions in Finder."
        )
    }
}

extension View {
    /// Several buttons with the same title sound alike. It starts with the title, which is what is
    /// said to Voice Control.
    fileprivate func spoken(_ title: LocalizedStringResource, _ subject: LocalizedStringResource)
        -> some View
    {
        spoken(title, String(localized: subject))
    }

    fileprivate func spoken(_ title: LocalizedStringResource, _ subject: String) -> some View {
        accessibilityLabel(Text(verbatim: "\(String(localized: title)) \(subject)"))
    }
}

struct FolderName: View {
    let url: URL?

    var body: some View {
        if let url {
            HStack(spacing: 6) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
                Text(FileManager.default.displayName(atPath: url.path))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(url.path(percentEncoded: false))
            }
        } else {
            Text("Asked when converting").foregroundStyle(.secondary)
        }
    }
}
