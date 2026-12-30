import AVFoundation
import Foundation
import Testing

@testable import ForgeEngine

@Suite struct SilenceTests {
    private let expected = (1...12).map { Double($0) * 600 }

    /// Pauses of 3 s that end 0.5 s after the voice should begin, with a drift.
    private func pauses(
        drift: Double = -0.2, start: Double = 1, length: Double = 3
    ) -> [[Range<Double>]] {
        expected.enumerated().map { index, time in
            let end = time + start + drift * Double(index)
            return [end - length..<end]
        }
    }

    private func fit(_ pauses: [[Range<Double>]], reach: Double = 6) -> SilenceFit? {
        SilenceFit(expected: expected, pauses: pauses, reach: reach)
    }

    @Test func followsTheDrift() throws {
        let fit = try #require(fit(pauses()))
        #expect(fit.isCertain && fit.matched == 12 && fit.largestResidual < 0.01)
        // Half a second before the voice, whatever the drift.
        for (index, cut) in fit.cuts.enumerated() {
            #expect(abs(cut - (expected[index] + 0.5 - 0.2 * Double(index))) < 0.001)
        }
    }

    @Test func takesThePauseThatAgreesAndNotTheLongest() throws {
        var pauses = pauses()
        pauses[4].insert(expected[4] + 5..<expected[4] + 10, at: 0)
        pauses[9].append(expected[9] - 9..<expected[9] - 4)
        let fit = try #require(fit(pauses))
        #expect(fit.isCertain && abs(fit.cuts[4] - (expected[4] - 0.3)) < 0.01)
        #expect(abs(fit.cuts[9] - (expected[9] - 1.3)) < 0.01)
    }

    @Test func aMissingPauseIsForTheUser() throws {
        var pauses = pauses()
        pauses[5] = [expected[5] + 5..<expected[5] + 7]
        let fit = try #require(fit(pauses))
        #expect(fit.matched == 11 && !fit.isCertain && fit.cuts.count == 12)
        // Calculated from the others: the middle of where the pause would be.
        #expect(abs(fit.cuts[5] - (expected[5] - 1.5)) < 0.01)

        // Or the nearest pause, so as not to cut a word.
        pauses[5] = [expected[5] + 0.2..<expected[5] + 2.8]
        let near = try #require(self.fit(pauses))
        #expect(near.matched == 11 && abs(near.cuts[5] - (expected[5] + 2.3)) < 0.01)

        for index in 0..<8 { pauses[index] = [] }
        #expect(self.fit(pauses) == nil)
    }

    @Test func doesNotChooseBetweenTwoThatFit() throws {
        // A name of constant length, and another pause as long after it.
        let twice = zip(pauses(), pauses(start: 5.5)).map { $0 + $1 }
        #expect(try #require(fit(twice)).isAmbiguous)
        // The one after the name is shorter, as in real books.
        let short = zip(pauses(length: 4), pauses(start: 5, length: 2)).map { $0 + $1 }
        let good = try #require(fit(short))
        #expect(good.isCertain && abs(good.cuts[0] - expected[0] - 0.5) < 0.01)
    }

    @Test func aFewCutsProveNothing() throws {
        let fit = try #require(
            SilenceFit(
                expected: Array(expected.prefix(3)), pauses: Array(pauses().prefix(3)), reach: 6))
        #expect(fit.matched == 3 && !fit.isCertain)
        #expect(self.fit(pauses(start: 12), reach: 6) == nil)
    }

    @Test func thePauseIsRelativeToTheRecording() {
        func pauses(_ quiet: Float, _ voice: Float) -> [Range<Double>] {
            let values = (0..<1000).map { index -> Float in
                // A click in the middle of the pause.
                (300..<600).contains(index) && index != 400 ? quiet : voice
            }
            return Levels(values: values).pauses(shortest: 1.5)
        }
        for (quiet, voice) in [(-90, -18), (-62, -20), (-45, -15), (-60, -35)] as [(Float, Float)] {
            #expect(pauses(quiet, voice) == [3.0..<6.0])
        }
        // Music all along, or nothing at all.
        #expect(pauses(-22, -18).isEmpty && pauses(-90, -90).isEmpty)
    }

    // MARK: With audio

    /// One file with a noisy floor, chapters of 40 s and 2.5 s of pause between them.
    private func book(_ fixture: Fixture, isMissing: Int? = nil) async throws -> BookPlan {
        let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
        let count = AVAudioFrameCount(6 * 40 * 22_050)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        buffer.frameLength = count
        let data = buffer.floatChannelData![0]
        for frame in 0..<Int(count) {
            let time = Double(frame) / 22_050
            let chapter = Int(time / 40)
            let place = time - Double(chapter) * 40
            let isQuiet = chapter > 0 && chapter != isMissing && place < 2.5
            let hiss = Float.random(in: -0.002...0.002)
            data[frame] = hiss + (isQuiet ? 0 : 0.2 * Float(sin(time * 2 * .pi * 220)))
        }
        let file = try AVAudioFile(
            forWriting: fixture.book.appending(path: "Book.m4a"),
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22_050.0,
                AVNumberOfChannelsKey: 1,
            ])
        try file.write(from: buffer)
        file.close()
        return try await BookAnalyzer.analyze(folder: fixture.book)
    }

    /// Each chapter 0.4 s longer than in the book.
    private var list: ChapterList {
        ChapterList(
            chapters: (1...6).map { .init(title: "Chapter \($0)", duration: 40.4) },
            isAccurate: true)
    }

    private func match(_ list: ChapterList, _ plan: BookPlan) -> MatchCandidate {
        var match = plan.compare(
            with:
                BookMetadata(
                    id: "A", title: "Book", authors: [], narrators: [], series: [], genres: []))
        match.add(list, for: plan)
        return match
    }

    @Test func cutsASingleChapterEvenWithNumbers() async throws {
        let fixture = try Fixture()
        let original = try await book(fixture)
        let fit = try #require(try await original.silenceFit(for: list))
        #expect(fit.isCertain && fit.matched == 5)
        for (index, cut) in fit.cuts.enumerated() {
            #expect(abs(cut - (Double(index + 1) * 40 + 2)) < 0.1)
        }

        // 2.4 s of difference, which is too much without the pauses.
        #expect(original.propose(list).marks == nil)
        var plan = original
        plan.complete(with: match(list, plan), cover: nil, original: original)
        #expect(plan.chapters.count == 1)
        plan.complete(with: match(list, plan), cover: nil, original: original, fit: fit)
        #expect(plan.source == .internet && plan.chapters.count == 6)
        #expect(plan.chapters.last?.title == "Chapter 6")
        #expect(abs(plan.duration - original.duration) < 0.01)
    }

    @Test func aBookWithoutOneOfThePausesWaits() async throws {
        let fixture = try Fixture()
        let original = try await book(fixture, isMissing: 3)
        let fit = try #require(try await original.silenceFit(for: list))
        #expect(fit.matched == 4 && !fit.isCertain)
        var plan = original
        plan.complete(with: match(list, plan), cover: nil, original: original, fit: fit)
        #expect(plan.chapters.count == 1)
        // By hand it can be used.
        #expect(original.propose(list, fit: fit).marks?.count == 6)

        var far = list
        far.chapters[0].duration += 20
        #expect(try await original.silenceFit(for: far) == nil)
        var unsure = list
        unsure.isAccurate = false
        #expect(try await original.silenceFit(for: unsure) == nil)
    }

    /// The catalogue is not to be trusted: the lengths agree and the cuts are outside.
    @Test func timesOutsideTheBookAreNoFit() async throws {
        let fixture = try Fixture()
        let plan = try await book(fixture)
        func list(_ lengths: [Double], intro: Double = 0, outro: Double = 0) -> ChapterList {
            ChapterList(
                chapters: lengths.map { .init(title: "A", duration: $0) }, isAccurate: true,
                intro: intro, outro: outro)
        }
        let pastTheEnd = list([40, 1000, 10], outro: 810)
        let beforeTheStart = list([10, 40, 1000], intro: 810)
        for list in [pastTheEnd, beforeTheStart, list([240, 0, 0]), list([0, 120, 120])] {
            #expect(abs(list.alignment(with: plan.duration).difference) < 1)
            #expect(try await plan.silenceFit(for: list) == nil)
        }
    }

    @Test func readsAcrossFiles() async throws {
        let fixture = try Fixture()
        try fixture.track("1.m4a", seconds: 4)
        try fixture.track("2.m4a", seconds: 4)
        let audio = BookAudio(try await BookAnalyzer.analyze(folder: fixture.book))
        let levels = Levels(samples: try audio.samples(3..<6)).values
        #expect(abs(levels.count - 300) <= 2)
        // Tone, the second of silence of the second file, and tone.
        #expect(levels[50] > -30 && levels[150] < -60 && levels[250] > -30)
        #expect(try audio.samples(7..<20).count <= 16_100)
    }
}
