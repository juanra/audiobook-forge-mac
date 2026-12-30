import ForgeEngine
import ForgeModel
import SwiftUI
import UniformTypeIdentifiers

/// What the chapters can come from, for the control of the book and for the menu bar.
struct ChapterSourceItems: View {
    let state: AppState

    var body: some View {
        let item = state.item
        let plan = item?.plan
        Picker("Chapters From", selection: source) {
            ForEach(plan?.options ?? [], id: \.source) { option in
                Label {
                    Text(name(of: option.source, in: plan))
                } icon: {
                    Image(systemName: option.source.symbol)
                }
                .tag(Optional(option.source))
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        .disabled(item?.isEditable != true)
        ForEach(plan?.unusableLists ?? [], id: \.self) { url in
            Button("\(url.lastPathComponent) (not for this book)") {}.disabled(true)
        }
        Divider()
        Button("From a File…", systemImage: "doc.badge.plus") { state.isChoosingList = true }
            .disabled(item?.isEditable != true || plan == nil)
        Button("Listen for the Names…", systemImage: "ear") {
            state.listenForNames([item].compactMap(\.self))
        }
        .disabled(!state.canListen([item].compactMap(\.self)))
        Button("Discard Changes to Chapters", systemImage: "arrow.uturn.backward") {
            item?.discardChapterEdits(state.undo)
        }
        .disabled(item?.isEditable != true || plan?.hasChapterEdits != true)
    }

    private var source: Binding<ChapterSource?> {
        Binding(
            get: { state.item?.plan?.source },
            set: { if let source = $0 { state.item?.use(source, state.undo) } })
    }

    private func name(of source: ChapterSource, in plan: BookPlan?) -> LocalizedStringResource {
        plan?.hasEdits(in: source) == true
            ? "\(String(localized: source.name)) (edited)" : source.name
    }
}

/// Always says where the chapters in the table come from.
struct ChapterSourceControl: View {
    let state: AppState
    let item: BookItem

    var body: some View {
        if let plan = item.plan {
            HStack(spacing: 6) {
                Text("Chapters from:").foregroundStyle(.secondary).fixedSize()
                if item.isEditable {
                    Menu {
                        ChapterSourceItems(state: state)
                    } label: {
                        source(plan)
                    }
                    .accessibilityLabel("Chapters from")
                    .accessibilityValue(Text(plan.source.name))
                } else {
                    source(plan)
                }
            }
        }
    }

    private func source(_ plan: BookPlan) -> some View {
        Label {
            if plan.hasChapterEdits {
                Text("\(String(localized: plan.source.name)) (edited)")
            } else {
                Text(plan.source.name)
            }
        } icon: {
            Image(systemName: plan.source.symbol)
        }
        .labelStyle(.button)
    }
}

extension UTType {
    /// Playlists, cue sheets, texts and electronic books.
    static let chapterFiles =
        [.plainText, .epub] + ["m3u", "m3u8", "cue"].compactMap { UTType(filenameExtension: $0) }
}
