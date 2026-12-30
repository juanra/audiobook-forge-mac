import AVFoundation

/// The audio of a plan in the order it will be heard, to look at short stretches of it.
struct BookAudio: Sendable {
    /// Enough for speech, and light.
    static let sampleRate = 16_000.0

    private struct Stretch {
        let start: Double
        let url: URL
        let range: Range<Double>
    }

    private let stretches: [Stretch]
    let duration: Double

    init(_ plan: BookPlan) {
        self.init(plan.includedChapters.flatMap(\.pieces), files: plan.files)
    }

    init(_ pieces: [PlannedChapter.Piece], files: [SourceFile]) {
        let urls = Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0.url) })
        var time = 0.0
        var stretches: [Stretch] = []
        for piece in pieces where piece.duration > 0 {
            if let url = urls[piece.file] {
                stretches.append(Stretch(start: time, url: url, range: piece.range))
            }
            time += piece.duration
        }
        self.stretches = stretches
        duration = time
    }

    /// The samples of a range of the book, in one channel. What is beyond its ends is left out.
    func samples(_ range: Range<Double>) throws -> [Float] {
        guard
            let format = AVAudioFormat(
                standardFormatWithSampleRate: Self.sampleRate, channels: 1)
        else { return [] }
        var samples: [Float] = []
        for stretch in stretches {
            let from = max(range.lowerBound, stretch.start) - stretch.start
            let to = min(range.upperBound, stretch.start + stretch.range.length) - stretch.start
            guard to > from else { continue }
            let origin = stretch.range.lowerBound
            try PartEncoder.decode(
                stretch.url, range: origin + from..<origin + to, as: format, progress: { _ in }
            ) { buffer in
                guard let data = buffer.floatChannelData else { return }
                samples.append(
                    contentsOf: UnsafeBufferPointer(
                        start: data[0], count: Int(buffer.frameLength)))
            }
        }
        return samples
    }
}

extension Range<Double> {
    var length: Double { upperBound - lowerBound }
}
