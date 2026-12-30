import ForgeEngine
import ForgeModel
import SwiftUI

/// One search, or one for each of several books beside the list of them.
struct SearchSheet: View {
    @Bindable var session: SearchSession
    let undo: UndoManager?
    @Environment(\.dismiss) private var dismiss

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
        }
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

    private enum Focus { case query, results }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Search Online")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 14) {
                    LabeledContent("Title:") {
                        TextField("Title", text: $search.title, prompt: Text("Title or ASIN"))
                            .labelsHidden()
                            .focused($focus, equals: .query)
                    }
                    LabeledContent("Author:") {
                        TextField("Author", text: $search.author)
                            .labelsHidden()
                            .focused($focus, equals: .query)
                    }
                    Picker("Region:", selection: $search.region) {
                        ForEach(AudnexusSource.Region.allCases, id: \.self) {
                            Text($0.name).tag($0)
                        }
                    }
                    .fixedSize()
                    Button("Search") { search.search() }
                        .keyboardShortcut(focus == .query ? .defaultAction : nil)
                        .disabled(!search.canSearch)
                        .help("Only the title, the author or the ASIN is sent.")
                }
            }
            .padding(16)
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
                    .keyboardShortcut(focus == .query ? nil : .defaultAction)
                    .disabled(!search.hasChoice)
            }
            .padding(16)
        }
        // The list only exists once there are results.
        .onChange(of: search.candidates.isEmpty, initial: true) { _, isEmpty in
            if !isEmpty { focus = .results }
        }
        .frame(minWidth: 820, idealWidth: 980, minHeight: 500, idealHeight: 700)
    }

    @ViewBuilder private var results: some View {
        switch search.state {
        case .idle:
            ContentUnavailableView("Search for the book", systemImage: "magnifyingglass")
        case .searching:
            ProgressView("Searching…")
        case .failed(let error):
            ContentUnavailableView {
                Label(error.title, systemImage: "wifi.exclamationmark")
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
                    Text("The ASIN of this book is not in the catalogue of \(search.region.name).")
                } else {
                    Text("Try a shorter title, only the author, or another region.")
                }
            }
        case .results:
            VStack(spacing: 0) {
                if search.isASINMissing {
                    Text("The ASIN of this book is not in the catalogue of \(search.region.name).")
                        .foregroundStyle(.secondary)
                        .padding(8)
                }
                CandidateTable(search: search)
                    .focused($focus, equals: .results)
                    .frame(minHeight: 110, idealHeight: 170, maxHeight: 190)
                Divider()
                if let candidate = search.selected {
                    ChoiceView(search: search, book: candidate.book)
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
            .width(min: 150, ideal: 190)
            TableColumn("Length", value: \.distance) { LengthCell(candidate: $0) }
                .width(min: 110, ideal: 130)
            TableColumn("Narrator", value: \.narrator) { candidate in
                HStack(spacing: 4) {
                    if let agrees = candidate.hasSameNarrator { Verdict(agrees: agrees) }
                    Text(candidate.narrator).lineLimit(1)
                }
                .help(candidate.narrator)
            }
            .width(min: 90, ideal: 120)
            TableColumn("Edition", value: \.edition) { candidate in
                Text(candidate.editionName).lineLimit(1)
            }
            .width(min: 60, ideal: 70)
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
        if let duration = candidate.book.duration, let difference = candidate.durationDifference,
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

private struct ChoiceView: View {
    @Bindable var search: MetadataSearch
    let book: BookMetadata

    var body: some View {
        HStack(spacing: 0) {
            details.frame(minWidth: 350, idealWidth: 420, maxWidth: 460)
            Divider()
            ChapterChoiceView(search: search).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Details").font(.headline)
                    Spacer()
                    Button("Select All") { search.selectAllFields() }
                        .controlSize(.small)
                }
                cover
                ForEach(MetadataField.allCases, id: \.self) { field in
                    if let value = MetadataSearch.value(field, in: book) {
                        choice(field, value)
                    }
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder private var cover: some View {
        switch search.coverState {
        case .none: EmptyView()
        case .loading: ProgressView("Loading the cover…").controlSize(.small)
        case .failed: Text("The cover could not be loaded").foregroundStyle(.secondary)
        case .ready:
            Toggle(isOn: $search.takesCover) {
                HStack(spacing: 14) {
                    Text("Cover").frame(width: 104, alignment: .leading)
                    CoverSample(
                        name: "Now", cover: search.item.plan?.cover, source: search.item.coverSource,
                        item: search.item, size: 84)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    CoverSample(
                        name: "New", cover: search.cover, source: .audible, item: search.item, size: 84)
                }
            }
        }
    }

    private func choice(_ field: MetadataField, _ value: String) -> some View {
        let current = search.item.plan.flatMap { MetadataSearch.value(field, in: $0.tags) }
        return Toggle(
            isOn: Binding(
                get: { search.fields.contains(field) },
                set: { if $0 { search.fields.insert(field) } else { search.fields.remove(field) } })
        ) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(field.name).frame(width: 104, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(value).lineLimit(field == .description ? 4 : 2)
                    if let current, current != value {
                        Text("Now: \(current)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } else if current == value {
                        Text("Same as now").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
