import ForgeEngine
import Foundation

/// What tells one recording from another one with the same title.
struct BookIdentity: Equatable, Sendable {
    var asin: String
    var title: String
    var author: String
    var narrator: String
    var duration: Double

    init(_ plan: BookPlan) { self.init(plan.tags, duration: plan.duration) }

    init(_ tags: BookTags, duration: Double) {
        func key(_ text: String?) -> String {
            (text ?? "").folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil
            )
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        asin = key(tags.asin)
        title = key(tags.title ?? tags.album)
        author = key(tags.artist)
        narrator = key(tags.composer)
        self.duration = duration
    }

    /// Only when it is certain, because the other file may be lost. A length that differs says
    /// that a part is missing, even with the same ASIN.
    func isSameBook(as other: BookIdentity) -> Bool {
        guard min(duration, other.duration) > 0,
            abs(duration - other.duration) <= max(duration, other.duration) * 0.02
        else { return false }
        if !asin.isEmpty, !other.asin.isEmpty { return asin == other.asin }
        return ![title, author, narrator].contains("") && title == other.title
            && author == other.author && narrator == other.narrator
    }
}
