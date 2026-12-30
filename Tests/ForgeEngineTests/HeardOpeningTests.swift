import Foundation
import Testing

@testable import ForgeEngine

/// With transcripts like those of real books.
@Suite struct HeardOpeningTests {
    /// Each chapter lasts 100 s, and says its words one after another from its beginning.
    private struct Narrator: SpeechReading {
        let texts: [String]
        func languages() async -> [Locale] { [] }
        func language(for locale: Locale) async -> Locale? { locale }
        func availability(of language: Locale) async -> SpeechAvailability { .ready }
        func download(_ language: Locale, progress: @escaping @Sendable (Double) -> Void) {}

        func words(
            in range: Range<Double>, of plan: BookPlan, language: Locale
        ) async throws -> [HeardWord] {
            let chapter = Int((range.lowerBound / 100).rounded(.down))
            let from = range.lowerBound - Double(chapter) * 100
            let to = range.upperBound - Double(chapter) * 100
            var time = 0.0
            var words: [HeardWord] = []
            for part in texts[chapter].split(separator: " ") {
                if let pause = part.wholeMatch(of: /<([0-9.]+)>/) {
                    time += Double(pause.1)!
                } else {
                    if time >= from, time + 0.3 <= to {
                        words.append(
                            HeardWord(text: " " + part, start: time - from, end: time + 0.3 - from))
                    }
                    time += 0.3
                }
            }
            return words
        }
    }

    private func names(
        _ texts: [String], _ contents: [String] = [], in language: String = "en_US"
    ) async -> [String?] {
        let locale = Locale(identifier: language)
        let plan = fakePlan(texts.indices.map { .fake("/b/\($0).mp3") })
        let (openings, failure) = await Narrator(texts: texts)
            .openings(of: plan, language: locale) { _, _ in }
        #expect(failure == nil && openings.count == texts.count)
        let titles = HeardOpening.titles(openings, in: locale)
        let entries = contents.map { ChapterFile.Entry(title: $0, start: nil, depth: 0) }
        let names = HeardOpening.names(in: entries, for: openings, in: locale)
        return zip(titles, names).map { $1 ?? $0.map { ($0.isCertain ? "" : "?") + $0.text } }
    }

    private let credits = "Some Audio presents the long road. <1.0> Read by Jane Doe. <2.0> "
    private let first = "Chapter one. <1.0> The quiet harbour. <2.0> It was a cold day"
    private let end = "We hope you have enjoyed this production of the long road. <1.0> Copyright"

    @Test func creditsAreNotAChapter() async {
        #expect(
            await names([credits + "All rights reserved. <1.0> For my mother", first, end])
                == ["Opening Credits", "Chapter 1: The quiet harbour", "Closing Credits"])
        #expect(
            await names(
                ["Audio Libre presenta el camino.", "Capítulo uno. <1.0> El puerto. <2.0> Era", "Gracias por escuchar"],
                in: "es_ES") == ["Créditos iniciales", "Capítulo 1: El puerto", "Créditos finales"])
    }

    @Test func findsTheIntroductionAfterTheCredits() async {
        let opening = credits + "For my mother. <25> Dedication. <1.0> To all. <2.0> Introduction. <2.0> "
        let text = "I had been walking for years. <0.5> Then <20> I stopped"
        #expect(await names([opening + text, first, end])[0] == "Introduction")
        #expect(
            await names(
                [opening + "Why we walk. <2.0> " + text, first, end],
                ["Cover", "Introduction: Why We Walk", "Chapter 1: Harbour"])[0]
                == "Introduction: Why We Walk")
    }

    @Test func keepsThePartAnnouncedAtTheEndOfTheCredits() async {
        let opening = credits + "No liability. <70> Part one. <1.5> The sea."
        #expect(
            await names([opening, first, end], ["PART 1: The Sea", "CHAPTER 1: The Quiet Harbour"])
                == [
                    "Opening Credits. Part 1: The Sea", "Chapter 1: The Quiet Harbour",
                    "Closing Credits",
                ])
        #expect(await names([opening, first, end])[0] == "Opening Credits. Part 1: The sea")
    }

    @Test func doesNotTakeTheTextForCredits() async {
        // A chapter that begins with its heading, a book of a series, and one in the middle.
        #expect(
            await names([
                "Chapter one. <1.0> The gift. <2.0> He presents it to her", first, end,
            ])[0] == "Chapter 1: The gift")
        #expect(
            await names([credits + "The roads. <1.0> Book one. <1.0> Copyright", first, end])[0]
                == "Opening Credits")
        #expect(await names([credits, credits + "a", end])[1] != "Opening Credits")
    }
}
