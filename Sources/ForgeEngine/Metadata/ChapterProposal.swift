import Foundation

/// The chapters of the catalogue on this book, for the user to accept or not.
public struct ChapterProposal: Sendable {
    /// Only the names, on the chapters the book already has. Nil when their numbers
    /// differ, because there is no telling which name goes where.
    public let names: Names?
    /// The catalogue's own chapters, cut at the pauses of the audio near its times. Nil when
    /// they are not there and the audio is not as long as the catalogue says, because the
    /// times would fall in the middle of a sentence.
    public let marks: [PlannedChapter]?
    /// How many the book has now, without those left out.
    public let bookCount: Int
    public let catalogueCount: Int
    /// Local minus catalogue, in seconds, after allowing for the publisher's intro and outro.
    public let difference: Double
    /// Whether the catalogue vouches for its times.
    public let isAccurate: Bool
    /// The pauses that the cuts of `marks` are in. Nil when they are only the times of the
    /// catalogue.
    public let fit: SilenceFit?

    public struct Names: Sendable {
        /// The chapters of the book with their new names, those left out included.
        public let chapters: [PlannedChapter]
        /// How many have another length, and by how much at most, in seconds. The names may
        /// be shifted or belong to another edition.
        public let differentLengths: (chapters: Int, largest: Double)?
    }

    /// For one chapter, in seconds. Audible's own intro and outro count in its first and
    /// last chapters but are often missing from the local files, which was up to 6.05 s
    /// in practice.
    static let chapterTolerance = 8.0
    /// For the whole book, in seconds. In 15 real books below this, 57 of 60 times fell in
    /// a silence, two within 0.35 s of one, and one 1.2 s away. Above it, misses were
    /// more common.
    static let totalTolerance = 1.5
    /// A time this close to the end of a file means the end of the file, in seconds.
    static let snap = totalTolerance
}

extension BookPlan {
    /// `fit` is what `silenceFit` found for this list.
    public func propose(_ list: ChapterList, fit: SilenceFit? = nil) -> ChapterProposal {
        let local = includedChapters
        let best = list.alignment(with: duration)
        let names = local.count == list.chapters.count ? self.names(from: list) : nil
        let canCut =
            list.isAccurate && !list.chapters.isEmpty
            && abs(best.difference) <= ChapterProposal.totalTolerance
        return ChapterProposal(
            names: names,
            // The book's own cuts are better than calculated ones.
            marks: names != nil && names?.differentLengths == nil
                ? nil
                : fit.map { marks(list.chapters.map(\.title), at: [0] + $0.cuts, snap: 1) }
                    ?? (canCut ? marks(from: list, shift: best.shift) : nil),
            bookCount: local.count, catalogueCount: list.chapters.count,
            difference: best.difference, isAccurate: list.isAccurate, fit: fit)
    }

    /// Use the chapters of a proposal as they were shown.
    public mutating func apply(_ chapters: [PlannedChapter]) {
        adopt(ChapterOption(source: .internet, chapters: chapters))
    }

    private func names(from list: ChapterList) -> ChapterProposal.Names {
        var renamed = chapters
        var off: [Double] = []
        var proposed = list.chapters.makeIterator()
        for index in renamed.indices where renamed[index].isIncluded {
            guard let chapter = proposed.next() else { break }
            renamed[index].title = chapter.title
            let difference = abs(chapter.duration - renamed[index].duration)
            if difference > ChapterProposal.chapterTolerance { off.append(difference) }
        }
        return ChapterProposal.Names(
            chapters: renamed, differentLengths: off.max().map { (off.count, $0) })
    }

    /// Cut the audio in the order it will be heard at the times of the catalogue.
    func marks(
        from list: ChapterList, shift: Double, snap: Double = ChapterProposal.snap
    ) -> [PlannedChapter] {
        var time = -shift
        let starts = list.chapters.map { chapter in
            defer { time += chapter.duration }
            return time
        }
        return marks(list.chapters.map(\.title), at: starts, snap: snap)
    }

    private func marks(_ titles: [String], at starts: [Double], snap: Double) -> [PlannedChapter] {
        // Where each stretch of audio begins in the book.
        var stretches: [(start: Double, piece: PlannedChapter.Piece)] = []
        var length = 0.0
        for piece in includedChapters.flatMap(\.pieces) where piece.duration > 0 {
            if let last = stretches.last, last.piece.file == piece.file,
                abs(last.piece.range.upperBound - piece.range.lowerBound) < 0.001
            {
                stretches[stretches.count - 1].piece.range =
                    last.piece.range.lowerBound..<piece.range.upperBound
            } else {
                stretches.append((length, piece))
            }
            length += piece.duration
        }
        let ends = stretches.dropFirst().map(\.start)

        var cuts: [(time: Double, title: String)] = []
        for (title, time) in zip(titles, starts) {
            let near = ends.min { abs($0 - time) < abs($1 - time) }
            var cut = near.flatMap { abs($0 - time) <= snap ? $0 : nil } ?? time
            // Two near the same change of file: the second one stays where it was.
            if let last = cuts.last, cut <= last.time + 0.05 { cut = time }
            // The first one takes everything before the second.
            if cuts.isEmpty {
                cuts.append((0, title))
            } else if cut > cuts[cuts.count - 1].time + 0.05, cut < length - 0.05 {
                cuts.append((cut, title))
            }
        }

        let marked = cuts.enumerated().map { index, cut in
            let end = index + 1 < cuts.count ? cuts[index + 1].time : length
            let pieces = stretches.compactMap { start, piece -> PlannedChapter.Piece? in
                let from = max(cut.time, start) - start
                let to = min(end, start + piece.duration) - start
                guard to - from > 0.02 else { return nil }
                let origin = piece.range.lowerBound
                // Its own end, without the rounding of adding it up.
                let last = to >= piece.duration ? piece.range.upperBound : origin + to
                return PlannedChapter.Piece(file: piece.file, range: (origin + from)..<last)
            }
            return PlannedChapter(pieces: pieces, title: cut.title)
        }.filter { !$0.pieces.isEmpty }
        return marked + chapters.filter { !$0.isIncluded }
    }
}

extension ChapterList {
    /// Audible adds its own intro and outro to the publisher's recording. A local copy may
    /// lack either, so take the combination closest to its length. `shift` is what the
    /// local audio lacks at the beginning.
    func alignment(with length: Double) -> (shift: Double, difference: Double) {
        let total = chapters.reduce(0) { $0 + $1.duration }
        return [(0, 0), (intro, 0), (0, outro), (intro, outro)]
            .map { (shift: $0.0, difference: length - (total - $0.0 - $0.1)) }
            .min { abs($0.difference) < abs($1.difference) }!
    }
}
