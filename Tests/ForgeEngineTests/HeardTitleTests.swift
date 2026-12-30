import Foundation
import Testing

@testable import ForgeEngine

/// With transcripts of real books, so that the speech model is not needed.
@Suite struct HeardTitleTests {
    /// "<1.5>" is a pause in seconds. Words last 0.3 s.
    private func words(_ text: String) -> [HeardWord] {
        var time = 0.0
        var words: [HeardWord] = []
        for part in text.split(separator: " ") {
            if let pause = part.wholeMatch(of: /<([0-9.]+)>/) {
                time += Double(pause.1)!
            } else {
                words.append(HeardWord(text: " " + part, start: time, end: time + 0.3))
                time += 0.3
            }
        }
        return words
    }

    /// "?" in front of the ones that are not certain.
    private func titles(
        _ texts: [String], whole: Set<Int> = [], in locale: String = "en-US"
    ) -> [String?] {
        HeardTitle.titles(
            texts.enumerated().map { (words($1), whole.contains($0)) },
            in: Locale(identifier: locale)
        ).map { $0.map { ($0.isCertain ? "" : "?") + $0.text } }
    }

    @Test func findsWhereTheNameEnds() {
        // The quote after the name, a part that opens with its chapter, and credits.
        let found = titles([
            "W. F. Howes, presents Speak up. <0.4> How to use your voice by Hayley <0.5> Read",
            "Introduction. <0.5> People die, voices don't. <1.4> By silencing your fears, you win. <0.9> She said. <1.8> If",
            "Part one. <0.5> The psychology behind speaking. <1.3> Chapter one. <0.6> Speaking is spiritual. <1.7> Death and life are in the tongue. <1.5> Proverbs",
            "Chapter 2. Real models over role models. <1.6> Integrity is doing the right thing. <0.8> C. S. Lewis. <1.7> People",
            "Chapter 3. <1.0> You are not an imposter. <1.9> You can be the most qualified <0.6> and",
            "Part 2 The Art of Speaking. <3.2> Chapter 4. <0.8> The heart of speaking. <1.4> Don't speak to ears. <0.3> Speak",
            "Chapter 5 The Power of Storytelling. <0.8> The most powerful person is the storyteller, Steve Jobs. <1.1> Tell",
            "Chapter 6. Speaking to the right people. <0.5> Your customer versus your audience. <2.6> I'm not",
            "Chapter 14. <2.0> A new record. <2.4> Don't aspire to make a living. <0.5> Aspire",
            "Thank you for listening to this production of Speak Up <0.6> by Hayley",
        ])
        #expect(
            found.dropFirst().dropLast() == [
                "Introduction",
                "Part 1: The psychology behind speaking. Chapter 1: Speaking is spiritual",
                "Chapter 2: Real models over role models",
                "Chapter 3: You are not an imposter",
                "Part 2: The Art of Speaking. Chapter 4: The heart of speaking",
                // The pause after the name is too short to tell.
                "?Chapter 5: The Power of Storytelling. The most powerful person is the storyteller, Steve Jobs",
                "Chapter 6: Speaking to the right people. Your customer versus your audience",
                "Chapter 14: A new record",
            ])
        #expect(found.first??.first == "?" && found.last??.first == "?")
    }

    @Test func keepsTheSubtitle() {
        let found = titles(
            [
                "Chapter one. <1.6> The path to marketing 7.0. <0.8> Why social media unlocks the mind. <3.7> Technology",
                "Part 2 The keys to unlocking the human mind.",
                "Chapter 5. <1.1> The mind centric marketing. <0.4> A guide for thinking marketers. <3.1> Coca-Cola",
                "Chapter 6. <1.1> The Cognitive Mapping. <1.7> Observing the human mind. <3.1> The",
                "Appendix. <1.4> Key elements of marketing. <1.1> The relevant frameworks. <3.1> Marketing",
            ], whole: [1])
        #expect(
            found == [
                "Chapter 1: The path to marketing 7.0. Why social media unlocks the mind",
                "Part 2: The keys to unlocking the human mind",
                "Chapter 5: The mind centric marketing. A guide for thinking marketers",
                "Chapter 6: The Cognitive Mapping. Observing the human mind",
                "Appendix: Key elements of marketing. The relevant frameworks",
            ])
    }

    @Test func namesWithoutANumber() {
        let found = titles([
            "Hachette presents <0.5> a memoir <1.0> written",
            "The Better Ward. <2.3> One. <1.4> I spend my time doing puzzles",
            "Enough. <2.6> 54. In the last book that I read",
            "Author's note. <1.2> This is a work of nonfiction. <0.9> While",
            "",
            "Two. <0.5> Trust yourself. Trust your child. <2.5> Being",
            "Acknowledgments. <2.5> This would not exist <0.4> without",
            "Conclusion. <2.3> It was a winter afternoon <0.4> and",
        ])
        #expect(
            found.dropFirst() == [
                "The Better Ward", "Enough", "?Author's note", nil,
                "2. Trust yourself. Trust your child", "Acknowledgments", "Conclusion",
            ])
    }

    @Test func aBookWithOnlyNumbers() {
        let found = titles([
            "Chapter one. <2.0> It was a dark and stormy night. <0.6> The rain",
            "Chapter two. <2.0> She woke up <0.4> late.",
            "Chapter twenty one. <2.0> Nothing. <1.5> Nobody came. <0.4> And",
        ])
        #expect(found[0...1] == ["Chapter 1", "Chapter 2"])
        #expect(found[2]?.first == "?" && found[2]?.contains("Chapter 21") == true)
    }

    @Test func aNumberWhereTheOthersHaveANameIsNotOne() {
        let found = titles([
            "16. Initial conditions. <0.9> The virus",
            "17. Day zero. Friday, 6th of March. It was",
            "18. Estimates. <1.3> War is",
            "19. Closing the gap. <1.0> All",
        ])
        #expect(
            found == ["16. Initial conditions", "?17.", "18. Estimates", "19. Closing the gap"])
    }

    @Test func otherLanguages() {
        #expect(
            titles(
                [
                    "Capítulo uno. <0.8> El principio. <1.9> Era",
                    "Capítulo 2 La casa. <1.8> Cuando",
                    "Prólogo. <1.9> Nunca",
                ], in: "es-ES")
                == ["Capítulo 1: El principio", "Capítulo 2: La casa", "Prólogo"])
        #expect(
            titles(["Kapitel zwei. <0.5> Das Haus. <2.0> Es", "Kapitel 3 <2.0> Er"], in: "de-DE")
                == ["Kapitel 2: Das Haus", "Kapitel 3"])
        #expect(titles(["第一章 <0.5> 家 <2.0> 私"], in: "ja-JP") == ["第一章: 家"])
    }
}
