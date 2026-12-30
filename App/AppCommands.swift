import ForgeModel
import SwiftUI

/// Everything that can be done by dragging or clicking is also here.
struct AppCommands: Commands {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow

    private var queue: BookQueue { state.queue }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…", systemImage: "arrow.down.circle") {
                state.updates.check()
            }
            .disabled(!state.updates.canCheck)
        }
        CommandGroup(replacing: .newItem) {
            Button("Add Folders…", systemImage: "plus") { state.isAdding = true }
                .keyboardShortcut("o")
            Button("Books in the Library…", systemImage: "books.vertical") {
                state.showWindow()
                state.isShowingLibrary = true
            }
            .disabled(state.library.name == nil)
            Button("Look in the Library Again", systemImage: "arrow.clockwise") {
                state.library.look()
            }
            .disabled(state.library.name == nil || state.library.isLooking)
            Divider()
            Button("Organize Library…", systemImage: "folder.badge.gearshape") {
                state.isChoosingLibrary = true
            }
        }
        CommandGroup(after: .textEditing) {
            Button("Find a Book", systemImage: "magnifyingglass") {
                state.showWindow()
                state.columns = .all
                state.isSearchingList = true
            }
            .keyboardShortcut("f")
            .disabled(queue.items.isEmpty)
        }
        CommandMenu("Book") {
            Button("Process Ready Books", systemImage: "checklist") { queue.convertReady() }
                .keyboardShortcut(.return)
                .disabled(queue.convertible.isEmpty)
            Button("Stop", systemImage: "stop.fill") { Task { await queue.stop() } }
                .keyboardShortcut(".")
                .disabled(!queue.isConverting)
            Button("Retry Failed Books", systemImage: "arrow.clockwise") { queue.retryFailed() }
                .disabled(queue.failed.isEmpty)
            Divider()
            BookCommands(state: state, books: queue.selectedItems, hasShortcuts: true)
            Button("Remove Finished Books", systemImage: "checkmark.circle") {
                queue.removeDone(state.undo)
            }
            .disabled(queue.items(in: .done).isEmpty)
        }
        CommandMenu("Chapters") {
            let chapters = state.selectedChapters
            let item = state.item
            Button(
                state.listener.isPlaying ? "Stop" : "Play",
                systemImage: state.listener.isPlaying ? "stop.fill" : "play.fill"
            ) { state.playSelectedChapter() }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(!state.canPlayOrStop)
            Divider()
            Button("Rename", systemImage: "pencil") {
                state.renamed = item?.plan?.chapters.first { chapters.contains($0.id) }?.id
            }
            .disabled(chapters.isEmpty || item?.isEditable != true)
            let includes = item?.includesAny(of: chapters) == false
            Button(
                includes ? "Include" : "Exclude",
                systemImage: includes ? "checkmark.circle" : "minus.circle"
            ) {
                state.toggleSelectedChapters()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(chapters.isEmpty || item?.isEditable != true)
            Button("Move Up", systemImage: "arrow.up") {
                item?.moveChapters(chapters, up: true, state.undo)
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(item?.canMoveChapters(chapters, up: true) != true)
            Button("Move Down", systemImage: "arrow.down") {
                item?.moveChapters(chapters, up: false, state.undo)
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(item?.canMoveChapters(chapters, up: false) != true)
            Divider()
            Menu("Chapters From", systemImage: "list.bullet") { ChapterSourceItems(state: state) }
                .disabled(item?.plan == nil)
        }
        CommandGroup(replacing: .help) {
            Link(destination: Links.guide) { Label("User Guide", systemImage: "book") }
            Button("What’s New", systemImage: "list.star") { openWindow(id: WhatsNewView.id) }
            Link(destination: Links.issues) {
                Label("Report a Problem", systemImage: "exclamationmark.bubble")
            }
            Divider()
            Link(destination: Links.support) {
                Label("Support Audiobook Forge", systemImage: "heart")
            }
        }
    }
}

enum Links {
    static let guide = URL(string: "https://github.com/juanra/audiobook-forge-mac/wiki")!
    static let issues = URL(string: "https://github.com/juanra/audiobook-forge-mac/issues")!
    static let releases = URL(string: "https://github.com/juanra/audiobook-forge-mac/releases")!
    static let support = URL(string: "https://github.com/sponsors/juanra")!
}
