import Foundation
import Testing

@testable import ForgeEngine

@Suite struct HeardContentsTests {
    private func names(_ contents: [String], _ heard: [String]) -> [String?] {
        HeardTitle.names(
            in: contents.map { .init(title: $0, start: nil, depth: 0) },
            for: heard.map {
                $0.split(separator: " ").enumerated().map {
                    HeardWord(
                        text: " " + $1, start: Double($0), end: Double($0) + 0.5)
                }
            }, in: Locale(identifier: "en_US"))
    }

    @Test func putsEachNameInItsChapter() {
        #expect(
            names(
                [
                    "Cover", "Copyright", "PART 1: The Sea", "CHAPTER 1: The Quiet Harbour",
                    "CHAPTER 2: Essential Knots for Sailors", "CHAPTER 3: Storms", "Index",
                ],
                [
                    "Some Audio presents the book of the sea.",
                    "Part one. The sea. Chapter one. The quiet harbor. Why boats sleep. It was",
                    "Chapter 2. A central knots for sailors. When I",
                    "This has been a production of Some Audio.",
                ]) == [
                    nil, "Part 1: The Sea. Chapter 1: The Quiet Harbour",
                    "Chapter 2: Essential Knots for Sailors", nil,
                ])
    }

    @Test func leavesOutWhatIsInsideAChapter() {
        #expect(
            names(
                ["Part 1: the sea", "1. What is a boat?", "2. What is a sail?", "Part 2: the land"],
                [
                    "Part 1. The sea. 1. What is a boat? A boat is",
                    "Part 2. The land. 3. What is a road? A road is",
                ]) == ["Part 1: the sea", "Part 2: the land"])
    }

    @Test func numbersAreTheSameInLettersAndFigures() {
        #expect(
            names(["Three Ways to Sail", "The First Frontier"], ["3 ways to sail. We", "The 1st frontier. It"])
                == ["Three Ways to Sail", "The First Frontier"])
        // The contents have no numbers, and the reader says them.
        #expect(names(["The Quiet Harbour"], ["Chapter four. The quiet harbour. It was"])
            == ["Chapter 4: The Quiet Harbour"])
    }

    @Test func doesNotInvent() {
        #expect(names(["Chapter 5: Storms at Sea"], ["Chapter 6. Storms at sea. It"]) == [nil])
        #expect(names(["Chapter 5", "Storms"], ["Chapter 5. He looked at the sky"]) == [nil])
        #expect(names([], ["Hello"]) == [nil] && names(["Home"], []).isEmpty)
        #expect(names(["Home"], [""]) == [nil])
    }
}
