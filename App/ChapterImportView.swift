import ForgeModel
import SwiftUI

/// What a text or an EPUB would do to the chapters, before using it.
struct ChapterImportView: View {
    @Bindable var file: ChapterImport
    let undo: UndoManager?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let fit = file.fit
        VStack(alignment: .leading, spacing: 12) {
            Text("Chapters from “\(file.file.url.lastPathComponent)”")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(file.explanation(fit))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if file.file.hasTimes {
                Picker("Use", selection: $file.takesTimes) {
                    Text("Use the names").tag(false)
                    Text("Use the names and times").tag(true)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
            Toggle("Select All", sources: file.rows.map { isUsed($0.id) }, isOn: \.self)
                .padding(.leading, 16)
            Table(file.rows) {
                TableColumn(
                    Text(Image(systemName: "checkmark")).accessibilityLabel("Included")
                ) { row in
                    Toggle("Include \(row.entry.title)", isOn: isUsed(row.id)).labelsHidden()
                }
                .width(22)
                TableColumn("New") { row in
                    Text(row.entry.title)
                        .lineLimit(1)
                        .padding(.leading, CGFloat(row.entry.depth) * 14)
                        .foregroundStyle(file.used.contains(row.id) ? .primary : .secondary)
                }
                TableColumn(file.takesTimes ? "Start" : "Now") { row in
                    Text(file.takesTimes ? row.entry.start?.asClock ?? "–" : row.current ?? "")
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
            .alternatingRowBackgrounds(.disabled)
            .monospacedDigit()
            .border(.separator)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    file.apply(undo)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(file.chapters == nil || !file.item.isEditable)
            }
        }
        .padding(Sheet.margin)
        .frame(minWidth: 560, minHeight: 440)
    }

    private func isUsed(_ id: Int) -> Binding<Bool> {
        Binding(
            get: { file.used.contains(id) },
            set: { if $0 { file.used.insert(id) } else { file.used.remove(id) } })
    }
}
