import ForgeEngine
import ForgeModel
import SwiftUI

/// One search, or one for each of several books beside the list of them.
struct SearchSheet: View {
    @Bindable var session: SearchSession
    let undo: UndoManager?
    @Environment(\.dismiss) private var dismiss
    /// Most of the window it opens over, within what the content can use.
    @State private var size: CGSize = {
        // None is the main one while another app is in front.
        let main = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
        let window = main?.frame.size ?? CGSize(width: 1160, height: 800)
        return CGSize(
            width: min(max(window.width * 0.85, 930), 1240),
            height: min(max(window.height * 0.85, 500), 860))
    }()

    var body: some View {
        HStack(spacing: 0) {
            if session.isGroup {
                List(selection: selection) {
                    ForEach(session.searches, id: \.item.id) { row($0) }
                }
                .accessibilityLabel("Books")
                .frame(width: 210)
                Divider()
            }
            SearchView(session: session, search: session.current, undo: undo)
                .id(session.current.item.id)
                // Beside the list of books, it has to fit in the smallest window.
                .frame(minWidth: session.isGroup ? 720 : 820, minHeight: 500)
        }
        .frame(idealWidth: size.width, idealHeight: size.height)
        // The default opens it as narrow as it can be.
        .presentationSizing(.fitted)
        .onDisappear { session.stop() }
        .onChange(of: session.pending.isEmpty) { if session.pending.isEmpty { dismiss() } }
    }

    private var selection: Binding<BookItem.ID?> {
        Binding(
            get: { session.current.item.id },
            set: { id in
                if let search = session.searches.first(where: { $0.item.id == id }) {
                    session.current = search
                }
            })
    }

    private func row(_ search: MetadataSearch) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(search.item.title).lineLimit(1)
            Text(status(search)).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func status(_ search: MetadataSearch) -> LocalizedStringResource {
        if session.applied.contains(search.item.id) { return "Applied" }
        if session.skipped.contains(search.item.id) { return "Skipped" }
        switch search.state {
        case .idle: return "Waiting"
        case .searching: return "Searching…"
        case .failed(let error): return error.title
        case .results where search.candidates.isEmpty: return "No matches"
        case .results: return search.selected == nil ? "Choose a match" : "Match suggested"
        }
    }
}

/// What was found, and under it what to take from the chosen one.
struct SearchView: View {
    let session: SearchSession
    @Bindable var search: MetadataSearch
    let undo: UndoManager?
    @Environment(\.dismiss) private var dismiss
    /// Return belongs to the search while it is being written, and to Apply otherwise.
    @FocusState private var focus: Focus?

    private enum Focus { case title, author, results }

    private var isWriting: Bool { focus == .title || focus == .author }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Search Online")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if let plan = search.item.plan { reference(plan) }
                }
                HStack(spacing: 14) {
                    LabeledContent("Title:") {
                        TextField("Title", text: $search.title, prompt: Text("Title or ASIN"))
                            .labelsHidden()
                            .focused($focus, equals: .title)
                    }
                    LabeledContent("Author:") {
                        TextField("Author", text: $search.author)
                            .labelsHidden()
                            .focused($focus, equals: .author)
                            .frame(maxWidth: 200)
                    }
                    Picker(
                        "Region:",
                        selection: Binding(
                            get: { search.region }, set: { search.change(to: $0) })
                    ) {
                        ForEach(AudnexusSource.Region.allCases, id: \.self) {
                            Text($0.name).tag($0)
                        }
                    }
                    .fixedSize()
                    Button("Search") { search.search() }
                        .keyboardShortcut(isWriting ? .defaultAction : nil)
                        .disabled(!search.canSearch)
                        .help("Only the title, the author or the ASIN is sent, to Audible and Audnexus.")
                }
            }
            .padding(20)
            Divider()
            results.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                // What was applied to other books stays.
                Button(session.isGroup ? "Close" : "Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if session.isGroup { Button("Skip") { session.skip() } }
                Button("Apply") { session.apply(undo) }
                    .keyboardShortcut(isWriting ? nil : .defaultAction)
                    .disabled(!search.hasChoice)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        // The list only exists once there are results. Without them, Return tries again.
        .onChange(of: search.state, initial: true) { _, state in
            switch state {
            case .results:
                focus = search.candidates.isEmpty ? .title : .results
                if search.candidates.isEmpty { Spoken.say(String(localized: "No matches")) }
            case .failed(let error):
                focus = .title
                Spoken.say(String(localized: error.title))
            case .idle, .searching: break
            }
        }
    }

    /// What the results are compared with.
    private func reference(_ plan: BookPlan) -> some View {
        Group {
            if let narrator = plan.tags.composer, !narrator.isEmpty {
                Text("Your book: \(plan.duration.asLength) · Narrated by \(narrator)")
            } else {
                Text("Your book: \(plan.duration.asLength)")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    @ViewBuilder private var results: some View {
        switch search.state {
        case .idle:
            ContentUnavailableView("Search for the book", systemImage: "magnifyingglass")
        case .searching:
            ProgressView("Searching…")
        case .failed(let error):
            ContentUnavailableView {
                Label(
                    error.title,
                    systemImage: error == .offline
                        ? "wifi.exclamationmark" : "exclamationmark.triangle")
            } description: {
                Text(error.advice)
            } actions: {
                Button("Try Again") { search.search() }
            }
        case .results where search.candidates.isEmpty:
            ContentUnavailableView {
                Label("No matches", systemImage: "magnifyingglass")
            } description: {
                if search.isASINMissing {
                    Text("The ASIN of this book is not in the catalog of \(search.region.name).")
                } else {
                    Text("Try a shorter title, only the author, or another region.")
                }
            }
        case .results:
            VStack(spacing: 0) {
                if search.isASINMissing {
                    Text("The ASIN of this book is not in the catalog of \(search.region.name).")
                        .foregroundStyle(.secondary)
                        .padding(8)
                }
                CandidateTable(search: search)
                    .focused($focus, equals: .results)
                    .frame(
                        minHeight: CandidateTable.height(rows: 1),
                        maxHeight: CandidateTable.height(rows: search.candidates.count))
                Divider()
                if let candidate = search.selected {
                    ChoiceView(search: search).id(candidate.id)
                } else {
                    ContentUnavailableView(
                        "Choose a match", systemImage: "book.closed",
                        description: Text("Then you decide what to copy from it.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// The reasons to choose each one, in columns that can be sorted.
private struct CandidateTable: View {
    @Bindable var search: MetadataSearch

    /// As tall as its rows. With more than five, half of one says that there are more, and
    /// the rest is for the comparison.
    static func height(rows: Int) -> CGFloat { 40 + 39 * min(max(CGFloat(rows), 1), 5.5) }

    var body: some View {
        Table(
            search.candidates,
            selection: Binding(get: { search.selection }, set: { search.select($0) }),
            sortOrder: $search.order
        ) {
            TableColumn("Title", value: \.book.title) { candidate in
                VStack(alignment: .leading, spacing: 1) {
                    Text(candidate.book.title).lineLimit(1)
                    Text(candidate.book.authors.formatted())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .help(candidate.book.title)
            }
            .width(min: 140, ideal: 170)
            TableColumn("Length", value: \.distance) { LengthCell(candidate: $0) }
                .width(min: 110, ideal: 130)
            TableColumn("Narrator", value: \.narrator) { candidate in
                HStack(spacing: 4) {
                    if let agrees = candidate.hasSameNarrator { Verdict(agrees: agrees) }
                    if candidate.narrator.isEmpty {
                        Text("Unknown").foregroundStyle(.secondary)
                    } else {
                        Text(candidate.narrator).lineLimit(1)
                    }
                }
                .help(candidate.narrator)
            }
            .width(min: 90, ideal: 120)
            TableColumn("Edition", value: \.edition) { candidate in
                Text(candidate.editionName).lineLimit(1)
            }
            .width(min: 78, ideal: 78)
            TableColumn("Language", value: \.language) { candidate in
                Text(candidate.languageName).lineLimit(1)
            }
            .width(min: 50, ideal: 60)
            TableColumn("Year", value: \.year) { Text($0.year).monospacedDigit() }
                .width(54)
        }
        .alternatingRowBackgrounds(.disabled)
        .accessibilityLabel("Search results")
    }
}

private struct LengthCell: View {
    let candidate: MatchCandidate

    var body: some View {
        if let duration = candidate.duration, let difference = candidate.durationDifference,
            let agrees = candidate.hasSameDuration
        {
            HStack(spacing: 4) {
                Verdict(agrees: agrees)
                VStack(alignment: .leading, spacing: 1) {
                    Text(duration.asLength)
                    Group {
                        if agrees {
                            Text("Same length")
                        } else if difference > 0 {
                            Text("\(difference.asLength) longer")
                        } else {
                            Text("\((-difference).asLength) shorter")
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
        } else {
            Text("Unknown").foregroundStyle(.secondary)
        }
    }
}

private struct Verdict: View {
    let agrees: Bool
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Image(systemName: agrees ? "checkmark.circle.fill" : "xmark.circle")
            .foregroundStyle(
                prominence == .increased
                    ? AnyShapeStyle(.primary)
                    : agrees ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary)
            )
            .accessibilityLabel(agrees ? Text("Matches") : Text("Does not match"))
    }
}

/// What the book has beside what the catalogue has, and what to take from it.
private struct ChoiceView: View {
    @Bindable var search: MetadataSearch

    private var hasCoverChoice: Bool { search.coverState == .ready && !search.hasSameCover }

    var body: some View {
        HStack(spacing: 0) {
            details.frame(minWidth: 416, idealWidth: 600, maxWidth: 640)
            Divider()
            ChapterChoiceView(search: search)
                .frame(minWidth: 304, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minHeight: 220)
    }

    private var details: some View {
        let changes = search.changes
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Details").font(.headline).accessibilityAddTraits(.isHeader)
                if changes.isEmpty, search.coverState == .none || search.hasSameCover {
                    Text("Your book already has these details.").foregroundStyle(.secondary)
                } else {
                    selectAll(changes)
                    if search.coverState != .none, !search.hasSameCover { cover }
                    ForEach(changes) { choice($0) }
                }
                let same = sameNames
                if !same.isEmpty {
                    Text("Same as now: \(same.formatted(.list(type: .and, width: .narrow)))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var sameNames: [String] {
        (search.hasSameCover ? [String(localized: "Cover")] : [])
            + search.sameFields.map { String(localized: $0.name) }
    }

    private func selectAll(_ changes: [MetadataSearch.FieldRow]) -> some View {
        Toggle(
            sources: changes.map { isChosen($0.field) } + (hasCoverChoice ? [$search.takesCover] : []),
            isOn: \.self
        ) {
            ComparisonRow {
                Text("Select All").foregroundStyle(.primary)
            } current: {
                Text("Now").accessibilityHidden(true)
            } proposed: {
                Text("New").accessibilityHidden(true)
            }
            .foregroundStyle(.secondary)
        }
    }

    private var cover: some View {
        Toggle(isOn: $search.takesCover) {
            ComparisonRow {
                Text("Cover")
            } current: {
                let now = CoverSample(
                    name: nil, cover: search.item.plan?.cover, source: search.item.coverSource,
                    item: search.item, size: 96)
                now.accessibilityElement(children: .ignore)
                    .accessibilityLabel("Now: \(now.facts)")
            } proposed: {
                switch search.coverState {
                case .ready:
                    let new = CoverSample(
                        name: nil, cover: search.cover, source: .audible, item: search.item,
                        size: 96)
                    new.accessibilityElement(children: .ignore)
                        .accessibilityLabel("New: \(new.facts)")
                case .loading:
                    ProgressView().controlSize(.small).frame(width: 96, height: 96)
                        .accessibilityLabel("Loading the cover…")
                default:
                    Text("The cover could not be loaded").foregroundStyle(.secondary)
                }
            }
        }
        .disabled(!hasCoverChoice)
    }

    private func choice(_ row: MetadataSearch.FieldRow) -> some View {
        // The ISBN goes below the ASIN, and may need two lines.
        let lines = row.field == .description ? 4 : row.field == .asin ? 3 : 2
        return Toggle(isOn: isChosen(row.field)) {
            ComparisonRow {
                Text(row.field.name)
            } current: {
                Group {
                    if let current = row.current {
                        Text(current).help(current).accessibilityLabel("Now: \(current)")
                    } else {
                        Text("Empty")
                    }
                }
                .foregroundStyle(.secondary)
                .lineLimit(lines)
            } proposed: {
                Text(row.proposed)
                    .lineLimit(lines)
                    .help(row.proposed)
                    .accessibilityLabel("New: \(row.proposed)")
            }
        }
    }

    private func isChosen(_ field: MetadataField) -> Binding<Bool> {
        Binding(
            get: { search.fields.contains(field) },
            set: { if $0 { search.fields.insert(field) } else { search.fields.remove(field) } })
    }
}

/// A name and two columns as wide as each other, the same in every row.
private struct ComparisonRow<Name: View, Current: View, Proposed: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let current: Current
    @ViewBuilder let proposed: Proposed

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            name.frame(width: 112, alignment: .leading)
            current.frame(maxWidth: .infinity, alignment: .leading)
            proposed.frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
    }
}
