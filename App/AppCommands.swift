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
            Button("Add Folders…", systemImage: "plus") { state.addFolders() }
                .keyboardShortcut("o")
                .disabled(state.hasSheet)
            Button("Books in the Library…", systemImage: "books.vertical") {
                state.showWindow()
                state.isShowingLibrary = true
            }
            .disabled(state.library.name == nil || state.hasSheet)
            Button("Look in the Library Again", systemImage: "arrow.clockwise") {
                state.library.look()
            }
            .disabled(state.library.name == nil || state.library.isLooking)
            Divider()
            Button("Organize Library…", systemImage: "folder.badge.gearshape") {
                state.showWindow()
                state.isChoosingLibrary = true
            }
            .disabled(state.hasSheet)
        }
        CommandGroup(after: .textEditing) {
            Button("Find a Book", systemImage: "magnifyingglass") {
                state.findBook()
            }
            .keyboardShortcut("f")
            .disabled(queue.items.isEmpty || state.hasSheet)
        }
        CommandMenu("Book") {
            Button("Process Ready Books", systemImage: "checklist") {
                state.process(queue.convertible)
            }
            .keyboardShortcut(.return)
            .disabled(queue.convertible.isEmpty || state.hasSheet)
            Button("Stop", systemImage: "stop.fill") { Task { await queue.stop() } }
                .keyboardShortcut(".")
                .disabled(!queue.isConverting || state.hasSheet)
            Button("Retry Failed Books", systemImage: "arrow.clockwise") { queue.retryFailed() }
                .disabled(queue.failed.isEmpty || state.hasSheet)
            Divider()
            BookCommands(state: state, books: queue.selectedItems, hasShortcuts: true)
            Button("Remove Finished Books", systemImage: "minus.circle") {
                queue.removeDone(state.undo)
            }
            .disabled(queue.found(in: .done).isEmpty || state.hasSheet)
        }
        CommandMenu("Chapters") {
            let chapters = state.selectedChapters
            let item = state.item
            let canEdit = item?.isEditable == true && !state.hasSheet
            Button(
                state.listener.isPlaying ? "Stop" : "Play",
                systemImage: state.listener.isPlaying ? "stop.fill" : "play.fill"
            ) { state.playSelectedChapter() }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(!state.canPlayOrStop || state.hasSheet)
            Divider()
            Button("Rename", systemImage: "pencil") {
                state.renamed = item?.plan?.chapters.first { chapters.contains($0.id) }?.id
            }
            .disabled(chapters.isEmpty || !canEdit)
            let includes = item?.includesAny(of: chapters) == false
            Button(
                includes ? "Include" : "Exclude",
                systemImage: includes ? "checkmark.circle" : "minus.circle"
            ) {
                state.toggleSelectedChapters()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(chapters.isEmpty || !canEdit)
            Button("Move Up", systemImage: "arrow.up") {
                item?.moveChapters(chapters, up: true, state.undo)
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(item?.canMoveChapters(chapters, up: true) != true || state.hasSheet)
            Button("Move Down", systemImage: "arrow.down") {
                item?.moveChapters(chapters, up: false, state.undo)
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(item?.canMoveChapters(chapters, up: false) != true || state.hasSheet)
            Divider()
            Menu("Chapters From", systemImage: "list.bullet") { ChapterSourceItems(state: state) }
                .disabled(item?.plan == nil || state.hasSheet)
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
