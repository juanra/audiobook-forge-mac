import ForgeEngine
import ForgeModel
import Network
import SwiftUI

@main
struct AudiobookForgeApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Audiobook Forge", id: "main") {
            MainView(state: delegate.state)
                .frame(minWidth: 940, minHeight: 520)
        }
        .defaultSize(width: 1180, height: 740)
        .commands {
            SidebarCommands()
            InspectorCommands()
            AppCommands(state: delegate.state)
        }
        Window("What’s New", id: WhatsNewView.id) { WhatsNewView() }
            .windowResizability(.contentSize)
            .restorationBehavior(.disabled)
            .defaultLaunchBehavior(.suppressed)
            // It is in the Help menu.
            .commandsRemoved()
        Settings { SettingsView(state: delegate.state) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    private let dock = DockProgress()
    private let connection = NWPathMonitor()

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
            // Lets a test run beside someone who is using the Mac.
            if UserDefaults.standard.bool(forKey: "testSilently") {
                NSApp.setActivationPolicy(.prohibited)
            }
        #endif
        followAppearance()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        removeLeftovers()
        // It remembers the language that the app opened with.
        _ = LanguageSetting.app
        state.queue.preferences.cache.removeExpired()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main
        ) { [state] _ in
            MainActor.assumeIsolated {
                state.queue.lookAgain()
                state.library.lookIfMissing()
            }
        }
        connection.pathUpdateHandler = { [state] path in
            guard path.status == .satisfied else { return }
            MainActor.assumeIsolated { state.queue.retryLookups() }
        }
        connection.start(queue: .main)
        state.queue.onBatchStart = { [state] in state.notifier.ask() }
        state.queue.onBatchEnd = { [state] in state.notifier.announce($0) }
        followProgress()
        state.updates.start()
    }

    /// Folders dropped on the Dock icon or opened with the app.
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { await state.add(urls) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        state.notifier.clear()
        Task { await state.notifier.refresh() }
        // Files may have come and gone in the meantime.
        state.queue.lookAgain()
        state.queue.checkOutputs()
        state.queue.retryLookups()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // It may be converting.
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard state.queue.isConverting else { return confirmLosingEdits() }
        let alert = NSAlert()
        alert.messageText = String(localized: "Books are being processed")
        alert.informativeText = String(
            localized:
                "If you quit now, the book in progress is left as it was. Finished books are kept."
        )
        alert.addButton(withTitle: String(localized: "Keep Going"))
        alert.addButton(withTitle: String(localized: "Quit"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Task {
            await state.queue.stop()
            sender.reply(toApplicationShouldTerminate: confirmLosingEdits() == .terminateNow)
        }
        return .terminateLater
    }

    /// The list is saved, so this only asks when that was not possible.
    private func confirmLosingEdits() -> NSApplication.TerminateReply {
        if state.queue.save() { return .terminateNow }
        let books = state.queue.withUnconvertedEdits
        guard !books.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(
            localized: "Your changes to \(books.map(\.title).formatted()) will be lost")
        alert.informativeText = String(
            localized:
                "The list could not be saved. Free some space on the disk, or convert the book first."
        )
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Quit"))
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    /// Of the whole app, so that sheets, panels and menus change too.
    private func followAppearance() {
        withObservationTracking {
            NSApp.appearance = state.queue.preferences.appearance.name.flatMap(NSAppearance.init)
        } onChange: {
            Task { @MainActor in self.followAppearance() }
        }
    }

    private func followProgress() {
        withObservationTracking {
            dock.show(state.queue.isConverting ? state.queue.batchFraction : nil)
        } onChange: {
            Task { @MainActor in self.followProgress() }
        }
    }

    /// Encoded parts that a crash or a forced quit left behind.
    private func removeLeftovers() {
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: files.temporaryDirectory.path)) ?? []
        for name in names where name.hasPrefix("audiobook-forge-") {
            try? files.removeItem(at: files.temporaryDirectory.appending(path: name))
        }
    }
}

extension Appearance {
    /// Nil follows the Mac, also when it changes while the app is open.
    fileprivate var name: NSAppearance.Name? {
        switch self {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }
}

/// What the window shows, shared with the menus.
@Observable
final class AppState {
    let queue: BookQueue
    let library: LibraryFolder
    let listener = Listener()
    let notifier: Notifier
    let updates = Updates()
    var selectedChapters: Set<UUID> = []
    var search: SearchSession?
    var joining: JoinRequest?
    var chapterImport: ChapterImport?
    var listening: ListeningSession?
    var organizing: Organizing?
    var report: ReportFile?
    var reportError: (any Error)?
    var fileError: ListError?
    var isCoverRejected = false
    /// A book whose files the user is going to look for.
    var located: BookItem?
    /// A book that needs access to its folder.
    var folderless: BookItem?
    var isAdding = false
    var isChoosingList = false
    var isChoosingLibrary = false
    var isSearchingList = false
    var columns = NavigationSplitViewVisibility.all
    let epubs = EPUBFolder()
    /// The books of the library folder that are not converted.
    var isShowingLibrary = false
    /// A chapter whose name has to be edited, asked from the menu bar.
    var renamed: PlannedChapter.ID?
    @ObservationIgnored var undo: UndoManager?
    /// It may be closed, and what a menu opens would not be seen.
    @ObservationIgnored var showWindow: () -> Void = {}
    @ObservationIgnored private var restoring: Task<Void, Never>?

    init() {
        queue = BookQueue(store: .standard)
        library = LibraryFolder(queue: queue)
        notifier = Notifier(preferences: queue.preferences)
        BookItem.actionName = { String(localized: $0.name) }
        restoring = Task { [queue, library] in
            await queue.restore()
            library.look()
        }
        queue.onSelectionChange = { [weak self] in
            self?.selectedChapters = []
            self?.listener.stop()
        }
    }

    var item: BookItem? { queue.selected }

    /// Folders, books, lists and files with chapters, wherever they come from.
    func add(_ urls: [URL]) async {
        // A book that was already in the list must not come in twice.
        await restoring?.value
        // They would come in unseen.
        queue.filter = ""
        let chapters = urls.filter(ChapterFile.isChapterFile)
        let others = urls.filter { !ChapterFile.isChapterFile($0) }
        if !others.isEmpty { await queue.add(others, undo) }
        if let url = chapters.first { useFile(url) }
    }

    /// Take the chapters of the selected book from a file of any kind.
    func useFile(_ url: URL) {
        guard let item, item.isEditable, item.plan != nil else {
            queue.notice = .noBook(url.lastPathComponent)
            return
        }
        do {
            if ChapterFile.isChapterFile(url) {
                chapterImport = try ChapterImport(item: item, contentsOf: url)
            } else {
                try item.useList(url, undo)
            }
        } catch {
            fileError = error as? ListError ?? .unreadable(url)
        }
    }

    func canSearch(_ books: [BookItem]) -> Bool {
        books.contains { $0.isEditable && $0.plan != nil }
    }

    func startSearch(_ books: [BookItem]) {
        let books = books.filter { $0.isEditable && $0.plan != nil }
        guard !books.isEmpty else { return }
        showWindow()
        let session = SearchSession(books.map(queue.search))
        search = session
        session.start()
    }

    func canListen(_ books: [BookItem]) -> Bool {
        books.contains(where: ListeningSession.canListen)
    }

    func listenForNames(_ books: [BookItem]) {
        let books = books.filter(ListeningSession.canListen)
        guard !books.isEmpty else { return }
        showWindow()
        listener.stop()
        epubs.refresh()
        let session = ListeningSession(
            books.map { [epubs] in ChapterListening(item: $0) { await epubs.editions(of: $0) } })
        listening = session
        session.onEnd = { [notifier, unowned session] in notifier.announce(session) }
        notifier.ask()
        session.start(quietly: queue.isConverting)
    }

    func organize(_ library: URL) {
        let organizing = Organizing(root: library)
        organizing.onUndoFailure = { [weak self] in self?.organizing = $0 }
        self.organizing = organizing
        Task {
            // A book that is still coming back would not count as in use.
            await restoring?.value
            await organizing.look(queue)
        }
    }

    func pasteCover(into item: BookItem) {
        guard item.isEditable else { return }
        // It may not be the one on screen, and its new cover has to be seen.
        queue.selection = [item.id]
        isCoverRejected = !(Pasteboard.image.map { item.setCover($0, undo) } ?? false)
    }

    func toggleSelectedChapters() {
        item?.toggleIncluded(selectedChapters, undo)
    }

    func playSelectedChapter() {
        listener.playOrStop(
            item?.plan?.chapters.first { selectedChapters.contains($0.id) }?.id, in: item)
    }

    var canPlayOrStop: Bool { listener.isPlaying || !selectedChapters.isEmpty }

    /// A conversion or a question that is open would be lost.
    var canRelaunch: Bool {
        !queue.isConverting && search == nil && joining == nil && organizing == nil
            && chapterImport == nil && listening == nil
    }

    /// Opens the app again, only once the list is saved. False if it was not possible.
    func relaunch() async -> Bool {
        guard canRelaunch, queue.save() else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        #if DEBUG
            configuration.activates = !UserDefaults.standard.bool(forKey: "testSilently")
        #endif
        do {
            try await NSWorkspace.shared.openApplication(
                at: Bundle.main.bundleURL, configuration: configuration)
        } catch {
            return false
        }
        NSApp.terminate(nil)
        return true
    }

    func openInBooks(_ urls: [URL]) {
        let workspace = NSWorkspace.shared
        guard let books = workspace.urlForApplication(withBundleIdentifier: "com.apple.iBooksX")
        else { return }
        workspace.open(
            urls, withApplicationAt: books, configuration: NSWorkspace.OpenConfiguration())
    }
}
