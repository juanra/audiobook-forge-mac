import Foundation

/// What is said at the beginning of a chapter, without the credits that the first and the last
/// one of a book can have.
public struct HeardOpening: Sendable {
    /// From where its name is, if there are credits before.
    public internal(set) var words: [HeardWord]
    /// They reach the end of the chapter.
    var isWhole: Bool
    /// How to call the credits in the language of the book, when they are worth saying.
    var credits: String?
    /// There is nothing else in the chapter.
    public internal(set) var isOnlyCredits = false

    /// How much is listened to when there are credits: a dedication and legal notices can come
    /// before the introduction.
    static let creditsStretch = 180.0
    /// At once. In longer stretches the transcript can lose its beginning.
    static let piece = 60.0
    /// Longer chapters have something else besides the credits.
    static let longestCredits = 300.0

    public static func titles(_ openings: [HeardOpening], in locale: Locale) -> [HeardTitle?] {
        let titles = HeardTitle.titles(openings.map { ($0.words, $0.isWhole) }, in: locale)
        return zip(openings, titles).map { opening, title in
            guard let credits = opening.credits else { return title }
            if opening.isOnlyCredits { return HeardTitle(text: credits, isCertain: true) }
            return title.map {
                HeardTitle(text: "\(credits). \($0.text)", isCertain: $0.isCertain)
            }
        }
    }

    public static func names(
        in contents: [ChapterFile.Entry], for openings: [HeardOpening], in locale: Locale
    ) -> [String?] {
        let heard = openings.map { $0.isOnlyCredits ? [] : $0.words }
        return zip(openings, HeardTitle.names(in: contents, for: heard, in: locale)).map {
            guard let name = $1, let credits = $0.credits else { return $1 }
            return "\(credits). \(name)"
        }
    }
}

extension SpeechReading {
    /// Listen to the beginning of each chapter of the book. The ones that cannot be read are
    /// empty, and the last error is returned.
    public func openings(
        of plan: BookPlan, language: Locale,
        progress: @MainActor (_ done: Int, _ total: Int) -> Void
    ) async -> (openings: [HeardOpening], failure: (any Error)?) {
        let chapters = plan.includedChapters
        let credits = Credits(language)
        var openings: [HeardOpening] = []
        var failure: (any Error)?
        var start = 0.0
        for (index, chapter) in chapters.enumerated() {
            guard !Task.isCancelled else { break }
            await progress(index, chapters.count)
            let length = min(chapter.duration, HeardTitle.stretch)
            var opening = HeardOpening(words: [], isWhole: length == chapter.duration)
            do {
                opening.words = try await words(
                    in: start..<start + length, of: plan, language: language)
                if chapters.count > 1, index == 0 || index == chapters.count - 1,
                    credits.areIn(opening.words)
                {
                    if index == 0, length < chapter.duration {
                        try await listenFurther(
                            &opening, from: start, chapter.duration, plan, language)
                    }
                    credits.separate(&opening, chapter.duration, isFirst: index == 0)
                }
            } catch {
                // The others may be fine.
                failure = error
            }
            openings.append(opening)
            start += chapter.duration
        }
        return (openings, failure)
    }

    private func listenFurther(
        _ opening: inout HeardOpening, from start: Double, _ duration: Double, _ plan: BookPlan,
        _ language: Locale
    ) async throws {
        let end = min(duration, HeardOpening.creditsStretch)
        // The pieces overlap, because a word can be cut at the end of each one.
        let overlap = 6.0
        var from = 0.0
        opening.words = []
        while true {
            let to = min(end, from + HeardOpening.piece)
            let piece = try await words(
                in: start + from..<start + to, of: plan, language: language
            ).map { HeardWord(text: $0.text, start: $0.start + from, end: $0.end + from) }
            let seam = from == 0 ? 0 : from + overlap / 2
            opening.words.removeAll { $0.start >= seam }
            opening.words += piece.filter { $0.start >= seam }
            guard to < end else { break }
            from = to - overlap
        }
        opening.isWhole = end == duration
    }
}

/// Tells the credits of a book from its text.
private struct Credits {
    private let reader: TitleReader
    private let language: String

    init(_ locale: Locale) {
        reader = TitleReader(locale: locale)
        language = locale.language.languageCode?.identifier ?? "en"
    }

    private static let phrases = [
        "presents", "production of", "audio production", "read by", "narrated by",
        "thank you for listening", "presenta", "produccion de", "leido por", "narrado por",
        "gracias por escuchar", "presente", "production de", "lu par", "narre par", "prasentiert",
        "gelesen von", "produktion von", "letto da", "narrato da", "produzione di", "apresenta",
        "producao de", "lido por",
    ]
    private static let names = [
        "en": ("Opening Credits", "Closing Credits"),
        "es": ("Créditos iniciales", "Créditos finales"),
        "fr": ("Générique de début", "Générique de fin"),
        "de": ("Vorspann", "Abspann"),
        "it": ("Titoli di testa", "Titoli di coda"),
        "pt": ("Créditos iniciais", "Créditos finais"),
    ]

    private func words(_ heard: [HeardWord]) -> [TitleReader.Word] {
        heard.enumerated().map { index, word in
            TitleReader.Word(
                text: word.text.trimmingCharacters(in: .whitespacesAndNewlines),
                pause: index + 1 < heard.count ? max(0, heard[index + 1].start - word.end) : 0)
        }
    }

    /// Not when the chapter begins with a heading.
    func areIn(_ heard: [HeardWord]) -> Bool {
        let words = words(heard)
        guard reader.heading(words[...], of: TitleReader.parts) == nil,
            reader.heading(words[...], of: TitleReader.chapters) == nil
        else { return false }
        let text = " " + words.map(\.plain).joined(separator: " ") + " "
        return Self.phrases.contains { text.contains(" \($0) ") }
    }

    /// Find where the text begins after the credits.
    func separate(_ opening: inout HeardOpening, _ duration: Double, isFirst: Bool) {
        let names = Self.names[language] ?? Self.names["en"]!
        let name = isFirst ? names.0 : names.1
        if isFirst, let index = heading(words(opening.words)) {
            // In the second half, the chapter is the credits, and what it announces goes on in
            // the next one.
            if opening.words[index].start > duration / 2 { opening.credits = name }
            opening.words.removeFirst(index)
        } else if duration <= HeardOpening.longestCredits {
            opening.credits = name
            opening.isOnlyCredits = true
        }
    }

    /// "Introduction" or "Part 1" said on its own, with a pause before and after.
    private func heading(_ words: [TitleReader.Word]) -> Int? {
        let pause = 0.7
        return words.indices.dropFirst().first { index in
            // "Book 1" is the place in a series, and a dedication belongs with the credits.
            guard words[index - 1].pause >= pause,
                !["book", "libro", "livre", "buch", "livro", "volume", "dedication", "dedicatoria"]
                    .contains(words[index].plain),
                TitleReader.isHeading(words[index].plain)
            else { return false }
            let found = [TitleReader.parts, TitleReader.chapters].lazy
                .compactMap { reader.heading(words[index...], of: $0) }.first
            return found.map { $0.pause >= pause } ?? false
        }
    }
}
