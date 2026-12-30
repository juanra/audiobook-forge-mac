import Foundation

/// Audible's identifier for a book. People keep it in the names of folders and files.
public enum ASIN {
    /// As a word of its own: `Title [B00G3L6JMS]`, `B00G3L6JMS - Title`. It needs a digit,
    /// because a title in capitals can have a word of ten letters.
    public static func find(in text: String) -> String? {
        text.matches(of: /[A-Za-z0-9]+/).map(\.output)
            .first { $0.wholeMatch(of: /B[0-9A-Z]{9}/) != nil && $0.contains(where: \.isNumber) }
            .map(String.init)
    }

    public static func remove(from text: String) -> String {
        guard let id = find(in: text), let range = text.range(of: id) else { return text }
        let before = text[..<range.lowerBound].replacing(/[\[({]\s*$/, with: "")
        let after = text[range.upperBound...].replacing(/^\s*[\])}]/, with: "")
        let edges = CharacterSet(charactersIn: " -–_").union(.whitespaces)
        let parts = [String(before), String(after)].map { $0.trimmingCharacters(in: edges) }
            .filter { !$0.isEmpty }
        guard parts.count == 2 else { return parts.first ?? text }
        // It was between dashes, and one is still needed there.
        let wasSeparated = before.contains(/[-–_]\s*$/) || after.contains(/^\s*[-–_]/)
        return parts.joined(separator: wasSeparated ? " - " : " ")
    }

    /// What the user wrote to look for, when it is an identifier or the address of a book
    /// in Audible. The address also says the region.
    public static func read(_ text: String) -> (id: String, region: AudnexusSource.Region?)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Some books have the ten digits of their ISBN.
        if let match = text.wholeMatch(of: /(?i)B[0-9A-Z]{9}|[0-9]{9}[0-9X]/) {
            let id = String(match.output).uppercased()
            return id.contains(where: \.isNumber) ? (id, nil) : nil
        }
        guard text.contains("audible."),
            let url = URL(string: text.contains("://") ? text : "https://" + text),
            let host = url.host()?.lowercased(),
            let region = AudnexusSource.Region.allCases.first(where: {
                host == $0.shop || host.hasSuffix("." + $0.shop)
            }),
            let id = url.pathComponents.last(where: {
                $0.wholeMatch(of: /[0-9A-Z]{10}/) != nil && $0.contains(where: \.isNumber)
            })
        else { return nil }
        return (id, region)
    }
}
