import Accelerate
import Foundation

/// How loud a stretch of audio is, in steps of 10 ms.
struct Levels {
    static let step = 0.01
    /// Digital silence has no level at all.
    static let lowest: Float = -90

    /// In decibels.
    let values: [Float]

    init(values: [Float]) { self.values = values }

    init(samples: [Float], sampleRate: Double = BookAudio.sampleRate) {
        let size = Int(sampleRate * Self.step)
        values = stride(from: 0, to: samples.count - size + 1, by: size).map { start in
            let power = samples.withUnsafeBufferPointer {
                vDSP.meanSquare(UnsafeBufferPointer(rebasing: $0[start..<start + size]))
            }
            return max(Self.lowest, 10 * log10(max(power, 1e-12)))
        }
    }
}

extension Levels {
    /// The pauses of at least `shortest` seconds, in seconds from the beginning.
    ///
    /// The limit is relative, because recordings go from digital silence to a room with a
    /// fan: over the noise floor, a third of the way up to the voice.
    func pauses(shortest: Double) -> [Range<Double>] {
        guard !values.isEmpty else { return [] }
        let sorted = values.sorted()
        // Under this, silence is silence, and what sounds a little is a pause too.
        let floor = max(sorted[sorted.count / 50], -70)
        let voice = sorted[sorted.count * 4 / 5]
        guard voice - floor > 12 else { return [] }
        let limit = floor + (voice - floor) * 0.35

        // A click of up to 50 ms does not end a pause.
        let click = 5
        var pauses: [Range<Int>] = []
        for (index, value) in values.enumerated() where value <= limit {
            if let last = pauses.last, index - last.upperBound <= click {
                pauses[pauses.count - 1] = last.lowerBound..<index + 1
            } else {
                pauses.append(index..<index + 1)
            }
        }
        return pauses.map { Double($0.lowerBound) * Self.step..<Double($0.upperBound) * Self.step }
            .filter { $0.length >= shortest }
    }
}

/// Where the chapters of the catalogue begin in this recording, according to its pauses.
///
/// The parts of a book lose or gain a little each time they are encoded and joined, so
/// the times of the catalogue drift: by the same amount in each chapter, in the nine real
/// books that this was made for. One straight line has to go through a pause at every cut.
public struct SilenceFit: Sendable, Equatable {
    /// Where every chapter after the first begins, in seconds of the book. Without a pause
    /// that agrees it is a guess: the nearest one, so as not to cut a word, or a calculation.
    public let cuts: [Double]
    /// How many of them are in a pause.
    public let matched: Int
    /// The most that the middle of a pause is away from the line, in seconds.
    public let largestResidual: Double
    /// Other pauses fit as well as these.
    public let isAmbiguous: Bool

    /// Raise it when more chapters can be found, so that the books of the list that still
    /// have one are looked at again.
    public static let version = 1
    /// With less than this, any pauses are on some line.
    static let fewestCuts = 4
    /// Pauses between sentences are shorter, in seconds.
    static let shortestPause = 1.5
    /// The most that the lengths of the book and the catalogue may differ, in seconds.
    /// The worst of the nine books was 3.6 s off.
    static let largestDifference = 10.0
    /// What is left before the voice, in seconds: a breath or a soft consonant is under
    /// the limit of the pause.
    static let lead = 0.5
    /// How far from the line a pause can be to be a better guess than the line, in seconds.
    static let nearest = 3.0

    /// Every cut is in a pause, and no other pauses could be the ones.
    public var isCertain: Bool {
        matched == cuts.count && cuts.count >= Self.fewestCuts && !isAmbiguous
    }

    private struct Line {
        var start: Double
        var slope: Double
        func at(_ index: Int) -> Double { start + slope * Double(index) }
    }

    /// `pauses` has the ones around each of the `expected` times. `reach` is how far from
    /// there they may be. Nil when less than half of the cuts are in a pause.
    init?(expected: [Double], pauses: [[Range<Double>]], reach: Double) {
        guard expected.count > 1, expected.count == pauses.count else { return nil }
        // From here on, everything is relative to the expected time.
        let offsets = zip(expected, pauses).map { time, pauses in
            pauses.map { $0.lowerBound - time..<$0.upperBound - time }
        }
        guard let best = Self.best(offsets, reach) else { return nil }
        let chosen = Self.matches(best, offsets)

        var cuts: [Double] = []
        var residual = 0.0
        for (index, time) in expected.enumerated() {
            let middle = best.at(index)
            if let pause = chosen[index] { residual = max(residual, abs(pause.middle - middle)) }
            func distance(_ pause: Range<Double>) -> Double {
                max(pause.lowerBound - middle, middle - pause.upperBound)
            }
            let pause =
                chosen[index]
                ?? offsets[index].filter { distance($0) <= Self.nearest }
                .min { distance($0) < distance($1) }
            let cut = pause.map { max($0.middle, $0.upperBound - Self.lead) } ?? middle
            cuts.append(time + cut)
        }
        matched = chosen.count { $0 != nil }
        guard matched * 2 >= cuts.count, zip(cuts, cuts.dropFirst()).allSatisfy({ $0 < $1 })
        else { return nil }
        self.cuts = cuts
        largestResidual = residual

        // The pauses after the titles can be in line too, but they are shorter.
        let others = zip(offsets, chosen).map { pauses, chosen in
            pauses.filter { $0 != chosen }
        }
        let rival = Self.best(others, reach).map { Self.matches($0, others) } ?? []
        isAmbiguous =
            rival.count { $0 != nil } * 4 >= cuts.count * 3
            && Self.typicalLength(rival) >= Self.typicalLength(chosen) * 0.75
    }

    /// The line through the longest pauses, as the sum of all of them.
    private static func best(_ offsets: [[Range<Double>]], _ reach: Double) -> Line? {
        let count = offsets.count
        // Lines through two pauses that are far apart. Close ones would say little.
        let ends = max(2, count / 3)
        var best: (line: Line, score: Double)?
        for first in 0..<min(ends, count) {
            for last in max(first + 1, count - ends)..<count {
                for a in offsets[first] {
                    for b in offsets[last] {
                        let slope = (b.middle - a.middle) / Double(last - first)
                        let line = Line(start: a.middle - slope * Double(first), slope: slope)
                        guard abs(line.start) <= reach, abs(line.at(count - 1)) <= reach
                        else { continue }
                        let score = matches(line, offsets).reduce(0) { $0 + ($1?.length ?? 0) }
                        if score > best?.score ?? 0 { best = (line, score) }
                    }
                }
            }
        }
        guard let line = best?.line else { return nil }

        // Of all the pauses it goes through, not only of two.
        let points = matches(line, offsets).enumerated().compactMap { index, pause in
            pause.map { (x: Double(index), y: $0.middle) }
        }
        let x = points.reduce(0) { $0 + $1.x } / Double(points.count)
        let y = points.reduce(0) { $0 + $1.y } / Double(points.count)
        let spread = points.reduce(0) { $0 + ($1.x - x) * ($1.x - x) }
        guard spread > 0 else { return line }
        let slope = points.reduce(0) { $0 + ($1.x - x) * ($1.y - y) } / spread
        let refined = Line(start: y - slope * x, slope: slope)
        let before = matches(line, offsets).count { $0 != nil }
        return matches(refined, offsets).count { $0 != nil } >= before ? refined : line
    }

    /// The pause that the line goes through at each cut.
    private static func matches(
        _ line: Line, _ offsets: [[Range<Double>]]
    ) -> [Range<Double>?] {
        offsets.enumerated().map { index, pauses in
            pauses.first { $0.contains(line.at(index)) }
        }
    }

    private static func typicalLength(_ pauses: [Range<Double>?]) -> Double {
        let lengths = pauses.compactMap { $0?.length }.sorted()
        return lengths.isEmpty ? 0 : lengths[lengths.count / 2]
    }
}

extension Range<Double> {
    var middle: Double { (lowerBound + upperBound) / 2 }
}

extension BookPlan {
    /// Look for the chapters of the catalogue in the pauses of the audio. Only a few seconds
    /// around each one are read. Nil when they are not there or cannot be looked for.
    @concurrent
    public func silenceFit(for list: ChapterList) async throws -> SilenceFit? {
        let (shift, difference) = list.alignment(with: duration)
        let names = propose(list).names
        guard list.isAccurate, list.chapters.count > 2,
            // The cuts that the book has are already those of the catalogue.
            names == nil || names?.differentLengths != nil,
            abs(difference) <= SilenceFit.largestDifference
        else { return nil }
        let audio = BookAudio(self)
        // The drift adds up to the difference. The rest is for silence added at the ends.
        let reach = abs(difference) + 3
        let radius = max(10, reach + 3)
        var expected: [Double] = []
        var pauses: [[Range<Double>]] = []
        var time = -shift
        for chapter in list.chapters.dropLast() {
            try Task.checkCancellation()
            time += chapter.duration
            // The catalogue can say anything, and a range that ends before it begins is a crash.
            guard time.isFinite, time > 0, time < duration else { return nil }
            let window = max(0, time - radius)..<min(duration, time + radius)
            expected.append(time)
            pauses.append(
                Levels(samples: try audio.samples(window))
                    .pauses(shortest: SilenceFit.shortestPause)
                    .map { window.lowerBound + $0.lowerBound..<window.lowerBound + $0.upperBound })
        }
        return SilenceFit(expected: expected, pauses: pauses, reach: reach)
    }
}
