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
        state.showWindow()
        Task { await state.add(urls) }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: LocalizedStringResource, _ action: Selector, _ isEnabled: Bool) {
            let item = menu.addItem(
                withTitle: String(localized: title), action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = isEnabled && !state.hasSheet
        }
        add("Add Folders…", #selector(addFolders), true)
        if state.queue.isConverting {
            add("Stop", #selector(stop), true)
        } else {
            add("Process Ready Books", #selector(process), !state.queue.convertible.isEmpty)
        }
        return menu
    }

    @objc private func addFolders() {
        NSApp.activate()
        state.addFolders()
    }

    @objc private func process() { state.process(state.queue.convertible) }

    @objc private func stop() { Task { await state.queue.stop() } }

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
        if state.listening?.hasNames == true {
            guard
                confirmQuitting(
                    "The names that were heard will be lost",
                    "The names and your corrections have not been used in the book.",
                    isLosing: true)
            else { return .terminateCancel }
        }
        guard state.queue.isConverting else { return confirmLosingEdits() }
        guard
            confirmQuitting(
                "Books are being processed",
                "If you quit now, the book in progress is left as it was. Finished books are kept.")
        else { return .terminateCancel }
        Task {
            await state.queue.stop()
            sender.reply(toApplicationShouldTerminate: confirmLosingEdits() == .terminateNow)
        }
        return .terminateLater
    }

    private func confirmQuitting(
        _ title: LocalizedStringResource, _ text: LocalizedStringResource, isLosing: Bool = false
    ) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: title)
        alert.informativeText = String(localized: text)
        let quit = alert.addButton(withTitle: String(localized: "Quit"))
        quit.hasDestructiveAction = isLosing
        // Return must not do it by accident.
        quit.keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// The list is saved, so this only asks when that was not possible.
    private func confirmLosingEdits() -> NSApplication.TerminateReply {
        if state.queue.save() { return .terminateNow }
        let books = state.queue.withUnconvertedEdits
        guard !books.isEmpty else { return .terminateNow }
        return confirmQuitting(
            "Your changes to \(books.map(\.title).formatted()) will be lost",
            "The list could not be saved. Free some space on the disk, or convert the book first.",
            isLosing: true) ? .terminateNow : .terminateCancel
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
    /// It goes on while its sheet is hidden.
    private(set) var listening: ListeningSession?
    var isShowingListening = false
    /// The one with the panel of better covers open.
    @ObservationIgnored weak var improving: BookItem?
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
    /// Grows each time that the search of the list is asked for, also when it is already open.
    private(set) var findRequests = 0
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
            guard let self else { return }
            selectedChapters = []
            listener.stop()
            // The next edit of each book is another step, even in the same field.
            for item in queue.items { item.endEditing() }
        }
        queue.isUnderReview = { [weak self] item in
            guard let self else { return false }
            return search?.pending.contains { $0.item === item } == true
                || listening?.books.contains { $0.item === item } == true
                || chapterImport?.item === item || improving === item
        }
    }

    var item: BookItem? { queue.selected }

    /// Something is open over the window, and the commands of the window have to wait.
    var hasSheet: Bool {
        isShowingLibrary || isShowingListening || isAdding || isChoosingList || isChoosingLibrary
            || search != nil || joining != nil || organizing != nil || chapterImport != nil
            || report != nil || located != nil || folderless != nil || queue.isChoosingDestination
    }

    func addFolders() {
        showWindow()
        isAdding = true
    }

    func process(_ books: [BookItem]) {
        queue.convert(books)
        // It asks for the folder there.
        if queue.isChoosingDestination { showWindow() }
    }

    func findBook() {
        showWindow()
        columns = .all
        isSearchingList = true
        findRequests += 1
    }

    /// Whether any of what is being dragged could be added.
    func canTake(_ urls: [URL]) -> Bool {
        let results = Set(queue.items.compactMap { $0.finishedOutput?.path })
        return urls.isEmpty
            || urls.contains {
                !results.contains($0.path)
                    && ($0.hasDirectoryPath || $0.pathExtension.lowercased() == "m4b"
                        || ListFile.isList($0) || ChapterFile.isChapterFile($0))
            }
    }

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
        isShowingListening = true
        // One at a time. The one that was hidden comes back.
        guard listening == nil else { return }
        listener.stop()
        epubs.refresh()
        let session = ListeningSession(
            books.map { [epubs] in ChapterListening(item: $0) { await epubs.editions(of: $0) } })
        listening = session
        session.onEnd = { [notifier, unowned session] in notifier.announce(session) }
        notifier.ask()
        session.start(quietly: queue.isConverting)
    }

    func endListening() {
        isShowingListening = false
        listening?.stop()
        listening = nil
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

    var canPlayOrStop: Bool {
        listener.isPlaying || item?.canPlay(selectedChapters) == true
    }

    /// A conversion or a question that is open would be lost.
    var canRelaunch: Bool {
        !queue.isConverting && !hasSheet && listening == nil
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
