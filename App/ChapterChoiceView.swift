import ForgeEngine
import ForgeModel
import SwiftUI

/// The chapters of the book beside those of the catalogue, and what to do with them.
struct ChapterChoiceView: View {
    @Bindable var search: MetadataSearch
    @State private var width = CGFloat.infinity

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Chapters").font(.headline).accessibilityAddTraits(.isHeader)
            switch search.chapterState {
            case .none: EmptyView()
            case .loading: ProgressView("Loading the chapters…").controlSize(.small)
            case .failed:
                Text("The chapters could not be loaded.").foregroundStyle(.secondary)
            case .missing:
                Text("The catalogue has no chapters for this one.").foregroundStyle(.secondary)
            case .ready:
                if let proposal = search.proposal { choice(proposal) }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func choice(_ proposal: ChapterProposal) -> some View {
        Text(proposal.explanation)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if search.chapterChoices.count > 1 {
            Picker("Chapters", selection: $search.chapterChoice) {
                ForEach(search.chapterChoices, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
        } else if search.hasSameNames {
            Text("The chapters already have these names.")
        }
        if !search.chapterRows.isEmpty { comparison }
    }

    private var comparison: some View {
        let rows = search.chapterRows
        // With only new names, both sides start at the same time.
        let hasSameTimes = rows.allSatisfy { $0.current?.start == $0.proposed?.start }
        return Table(rows) {
            TableColumn("No.") { Text($0.id, format: .number).foregroundStyle(.secondary) }
                .width(26)
                .alignment(.trailing)
            if search.hasSameNames, hasSameTimes {
                TableColumn("Chapter") { ChapterSide(side: $0.proposed, showsStart: false) }
                    .width(min: 60, ideal: 60)
            } else {
                TableColumn("Now") {
                    ChapterSide(side: $0.current, showsStart: !hasSameTimes)
                        .foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 60)
                TableColumn("New") { ChapterSide(side: $0.proposed, showsStart: !hasSameTimes) }
                    .width(min: 60, ideal: 60)
            }
            // The names need the space more.
            if hasSameTimes, search.hasSameNames || width > 340 {
                TableColumn("Start") { row in
                    if let start = row.proposed?.start {
                        Text(start.asClock).foregroundStyle(.secondary)
                    }
                }
                .width(56)
                .alignment(.trailing)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .alternatingRowBackgrounds(.disabled)
        .monospacedDigit()
        .border(.separator)
        .accessibilityLabel(search.hasSameNames ? "Chapters" : "Chapters now and new")
    }
}

private struct ChapterSide: View {
    let side: MetadataSearch.ChapterRow.Side?
    let showsStart: Bool

    var body: some View {
        if let side {
            HStack {
                Text(side.title).lineLimit(1).help(side.title)
                if showsStart {
                    Spacer(minLength: 6)
                    Text(side.start.asClock).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}
