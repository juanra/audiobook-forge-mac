import Foundation

/// What changed in one version, as written in `CHANGELOG.md`: "## 1.0" for the version, "### New"
/// for a section if there are any, and "- " for each change, which can go on in the next lines.
public struct ReleaseNotes: Equatable, Sendable {
    public struct Section: Equatable, Sendable, Identifiable {
        public let id: Int
        public let title: String?
        public fileprivate(set) var paragraphs: [String] = []
        public fileprivate(set) var changes: [String] = []
    }

    public private(set) var sections: [Section] = []

    /// Nil when the version is not there or says nothing.
    public init?(version: String, in changelog: String) {
        let lines = changelog.split(separator: "\n", omittingEmptySubsequences: false)
        guard
            let start = lines.firstIndex(where: {
                // Compared as text, because 1.1 and 1.10 are not the same.
                $0.hasPrefix("## ") && $0.dropFirst(3).split(separator: " ").first == version[...]
            })
        else { return nil }
        var isAfterChange = false
        sections = [Section(id: 0, title: nil)]
        for line in lines[(start + 1)...].prefix(while: { !$0.hasPrefix("## ") }) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let last = sections.count - 1
            if text.isEmpty {
                isAfterChange = false
            } else if line.hasPrefix("### ") {
                sections.append(Section(id: last + 1, title: String(line.dropFirst(4))))
                isAfterChange = false
            } else if line.hasPrefix("- ") {
                sections[last].changes.append(String(text.dropFirst(2)))
                isAfterChange = true
            } else if isAfterChange {
                sections[last].changes[sections[last].changes.count - 1] += " " + text
            } else {
                sections[last].paragraphs.append(text)
            }
        }
        sections.removeAll { $0.paragraphs.isEmpty && $0.changes.isEmpty }
        if sections.isEmpty { return nil }
    }
}
