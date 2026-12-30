import ForgeModel
import SwiftUI

/// What changed in the version that is running. The notes are only in English, as on GitHub.
struct WhatsNewView: View {
    static let id = "whats-new"

    @Environment(\.dismissWindow) private var dismissWindow
    private let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private var notes: ReleaseNotes? {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else { return nil }
        return ReleaseNotes(version: version, in: text)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                Text("What’s New").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("Version \(version)").foregroundStyle(.secondary)
            }
            .padding(.vertical, 20)
            Divider()
            if let notes {
                ScrollView { list(notes).padding(24) }
            } else {
                ContentUnavailableView(
                    "There are no notes for this version", systemImage: "doc.text")
            }
            Divider()
            HStack {
                Link("All Versions", destination: Links.releases)
                Spacer()
                Button("Done") { dismissWindow(id: Self.id) }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .frame(width: 520, height: 580)
    }

    private func list(_ notes: ReleaseNotes) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(notes.sections) { section in
                VStack(alignment: .leading, spacing: 10) {
                    if let title = section.title {
                        Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
                    }
                    ForEach(section.paragraphs, id: \.self) { Text(markdown($0)) }
                    ForEach(section.changes, id: \.self) { change in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: "•").foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(markdown(change)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}
