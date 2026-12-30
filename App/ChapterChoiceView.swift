import ForgeEngine
import ForgeModel
import SwiftUI

/// The chapters of the book beside those of the catalogue, and what to do with them.
struct ChapterChoiceView: View {
    @Bindable var search: MetadataSearch

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chapters").font(.headline)
            switch search.chapterState {
            case .none: EmptyView()
            case .loading: ProgressView("Loading the chapters…").controlSize(.small)
            case .failed:
                Text("The catalogue has no chapters for this one.").foregroundStyle(.secondary)
            case .ready:
                if let proposal = search.proposal { choice(proposal) }
            }
        }
        .padding(16)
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
            comparison
        }
    }

    private var comparison: some View {
        Table(search.chapterRows) {
            TableColumn("No.") { Text($0.id, format: .number).foregroundStyle(.secondary) }
                .width(26)
                .alignment(.trailing)
            TableColumn("Now") { ChapterSide(side: $0.current).foregroundStyle(.secondary) }
            TableColumn("New") { ChapterSide(side: $0.proposed) }
        }
        .alternatingRowBackgrounds(.disabled)
        .monospacedDigit()
        .border(.separator)
        .accessibilityLabel("Chapters now and new")
    }
}

private struct ChapterSide: View {
    let side: MetadataSearch.ChapterRow.Side?

    var body: some View {
        if let side {
            HStack {
                Text(side.title).lineLimit(1).help(side.title)
                Spacer(minLength: 6)
                Text(side.start.asClock).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
