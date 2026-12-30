import AVFoundation
import Foundation
import Testing

@testable import ForgeEngine

/// ffmpeg's `ebur128` is only the reference: the app never runs it.
@Suite struct LoudnessTests {
    private func reference(_ file: URL) throws -> (integrated: Double, peak: Double) {
        let log = try ffmpeg(
            ["-i", file.path, "-map", "0:a", "-af", "ebur128=peak=true", "-f", "null", "-"],
            level: "info")
        let summary = log.components(separatedBy: "Summary:").last ?? ""
        let level = try #require(summary.firstMatch(of: /I:\s+(-?[0-9.]+) LUFS/)?.1)
        let peak = try #require(summary.firstMatch(of: /Peak:\s+(-?[0-9.]+|-inf) dBFS/)?.1)
        return (Double(level)!, Double(peak) ?? -.infinity)
    }

    private func measure(_ file: URL) throws -> Loudness {
        let format = try AVAudioFile(forReading: file).processingFormat
        let length = try AVAudioFile(forReading: file).length
        let info = AudioInfo(
            codec: .lossless, duration: Double(length) / format.sampleRate,
            sampleRate: format.sampleRate, channels: Int(format.channelCount), bitRate: 128_000)
        return try PartEncoder.measure(
            file, ranges: [0..<info.duration], target: EncodingTarget(for: [info])
        ) { _ in }
    }

    /// Sound with loud, quiet and silent moments, as a voice has.
    private func voice(
        _ fixture: Fixture, _ name: String, decibels: Double = 0, seconds: Int = 12,
        rate: Int = 44_100, channels: Int = 1, _ options: [String] = []
    ) throws -> URL {
        let file = fixture.book.appending(path: name)
        let envelope = "volume='0.5+0.5*sin(2*PI*t*0.7)':eval=frame"
        try ffmpeg(
            ["-f", "lavfi", "-i"]
                + [
                    "anoisesrc=d=\(seconds):c=pink:r=\(rate):a=0.5:seed=7,highpass=f=120,\(envelope)"
                ]
                + ["-af", "volume=0:enable='between(t,5,6.5)',volume=\(decibels)dB"]
                + ["-ac", "\(channels)"] + options + [file.path])
        return file
    }

    @Test(arguments: [
        (22_050, 1), (32_000, 2), (44_100, 1), (44_100, 2), (48_000, 1), (48_000, 2),
    ])
    func agreesWithTheReference(rate: Int, channels: Int) throws {
        let fixture = try Fixture()
        for (index, decibels) in [0.0, -14, -31].enumerated() {
            let file = try voice(
                fixture, "\(index).flac", decibels: decibels, rate: rate, channels: channels)
            let (mine, theirs) = (try measure(file), try reference(file))
            #expect(abs(try #require(mine.integrated) - theirs.integrated) <= 0.15)
            #expect(abs(mine.peak - theirs.peak) <= 0.3)
        }
    }

    /// The first case of EBU Tech 3341: a tone of -23 dBFS in both channels.
    @Test func passesTheFirstTestOfTheStandard() throws {
        let fixture = try Fixture()
        let file = fixture.book.appending(path: "tone.flac")
        try ffmpeg(
            ["-f", "lavfi", "-i", "sine=f=1000:r=48000:d=20", "-af", "volume=-4.94dB,volume=0dB"]
                + ["-ac", "2", file.path])
        let mine = try measure(file)
        #expect(abs(try #require(mine.integrated) - reference(file).integrated) <= 0.1)
    }

    /// A tone at a quarter of the sample rate whose samples all miss the top of the wave.
    @Test func seesThePeakBetweenSamples() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = 48_000
        for index in 0..<48_000 {
            buffer.floatChannelData![0][index] = Float(
                0.5 * sin(.pi / 2 * Double(index) + .pi / 4))
        }
        var meter = LoudnessMeter(sampleRate: 48_000, channels: 1)
        meter.add(buffer)
        #expect(abs(meter.result.peak - 20 * log10(0.5)) < 0.35)
    }

    @Test func neverRaisesSilenceNorClips() {
        #expect(Loudness(integrated: nil, peak: -80).correction.gain == 0)
        #expect(Loudness(integrated: -55, peak: -40).correction.gain == 0)
        #expect(Loudness(integrated: -24, peak: -10).correction == (6, 0))
        #expect(Loudness(integrated: -12, peak: 0).correction == (-6, 0))
        #expect(Loudness(integrated: -24, peak: -3).correction == (2, 4))
        #expect(Loudness(integrated: -18, peak: 1).correction == (-2, 2))
    }

    // MARK: In a book

    private func convert(_ fixture: Fixture, evens: Bool = true) async throws -> ConversionResult {
        let plan = try await BookAnalyzer.analyze(folder: fixture.book)
        var converter = BookConverter()
        converter.evensVolume = evens
        return try await converter.convert(plan, to: fixture.output)
    }

    /// The finished book from `start`, for as long as the file it came from.
    private func piece(_ fixture: Fixture, _ start: Double, _ seconds: Double) throws -> URL {
        let file = fixture.root.appending(path: "\(UUID()).wav")
        try ffmpeg(
            ["-i", fixture.output.path, "-ss", "\(start)", "-t", "\(seconds)", "-map", "0:a"]
                + ["-c:a", "pcm_f32le", file.path])
        return file
    }

    @Test func evensFilesOfDifferentLevels() async throws {
        let fixture = try Fixture()
        _ = try voice(fixture, "1.mp3", decibels: 6, ["-b:a", "128k"])
        _ = try voice(fixture, "2.mp3", decibels: -5, channels: 2, ["-b:a", "128k"])
        _ = try voice(fixture, "3.m4a", decibels: -14, rate: 22_050)
        let plain = try await convert(fixture, evens: false)
        let plainChapters = try await fixture.chapters()
        try FileManager.default.removeItem(at: fixture.output)

        let before = try Fingerprints(fixture.book)
        let result = try await convert(fixture)
        #expect(try Fingerprints(fixture.book) == before)
        #expect(!result.keptOriginalAudio && result.quieter.isEmpty)
        // Nothing moves.
        #expect(abs(result.duration - plain.duration) < 0.001)
        let chapters = try await fixture.chapters()
        #expect(chapters.map(\.title) == plainChapters.map(\.title))
        #expect(chapters.map(\.start) == plainChapters.map(\.start))

        for (index, chapter) in chapters.enumerated() {
            let end = index + 1 < chapters.count ? chapters[index + 1].start : result.duration
            let part = try piece(fixture, chapter.start, end - chapter.start)
            let (level, peak) = try reference(part)
            #expect(abs(level - Loudness.target) <= 0.5, "chapter \(index + 1)")
            #expect(peak < 0)
        }
    }

    @Test func stopsAtThePeakAndSaysSo() async throws {
        let fixture = try Fixture()
        _ = try voice(fixture, "1.flac", decibels: -6)
        // A quiet voice with one loud click.
        let quiet = try voice(fixture, "2.flac", decibels: -24)
        let clicked = fixture.root.appending(path: "clicked.flac")
        try ffmpeg([
            "-i", quiet.path, "-af", "volume=20dB:enable='between(t,2,2.2)'", clicked.path,
        ])
        _ = try FileManager.default.replaceItemAt(quiet, withItemAt: clicked)
        let result = try await convert(fixture)
        #expect(result.quieter.map(\.lastPathComponent) == ["2.flac"])
        let chapters = try await fixture.chapters()
        let part = try piece(fixture, chapters[1].start, result.duration - chapters[1].start)
        #expect(try reference(part).peak < 0)
    }

    /// One gain for the whole file: the difference between its chapters stays.
    @Test func keepsTheDynamicsInsideAFile() async throws {
        let fixture = try Fixture()
        let quiet = try voice(fixture, "a.wav", decibels: -20)
        let loud = try voice(fixture, "b.wav", decibels: -12)
        try ffmpeg(
            ["-i", quiet.path, "-i", loud.path, "-filter_complex", "concat=n=2:v=0:a=1"]
                + [fixture.root.appending(path: "Whole.flac").path])
        try FileManager.default.removeItem(at: quiet)
        try FileManager.default.removeItem(at: loud)
        try FileManager.default.moveItem(
            at: fixture.root.appending(path: "Whole.flac"),
            to: fixture.book.appending(path: "Whole.flac"))
        var plan = try await BookAnalyzer.analyze(folder: fixture.book)
        let file = plan.files[0].id
        // In another order, so that the file is cut and joined again.
        plan.chapters = [
            PlannedChapter(file: file, range: 12..<24, title: "Loud"),
            PlannedChapter(file: file, range: 0..<12, title: "Quiet"),
        ]
        var converter = BookConverter()
        converter.evensVolume = true
        _ = try await converter.convert(plan, to: fixture.output)
        let first = try reference(piece(fixture, 0, 12)).integrated
        let second = try reference(piece(fixture, 12, 12)).integrated
        #expect(abs(first - second - 8) < 0.3)
    }

    @Test func leavesSilenceAndShortFilesAlone() async throws {
        let fixture = try Fixture()
        _ = try voice(fixture, "1.flac", decibels: -30)
        try fixture.track("2.flac", seconds: 2)
        try ffmpeg(
            ["-f", "lavfi", "-i", "anoisesrc=d=5:a=0.0005:r=44100", "-ac", "1"]
                + [fixture.book.appending(path: "3.flac").path])
        let source = try reference(fixture.book.appending(path: "3.flac"))
        let result = try await convert(fixture)
        #expect(result.quieter.isEmpty)
        let chapters = try await fixture.chapters()
        let last = try reference(piece(fixture, chapters[2].start, 5))
        #expect(abs(last.integrated - source.integrated) < 1)
    }

    @Test func copiesAsAlwaysWhenItIsOff() async throws {
        let fixture = try Fixture()
        _ = try voice(fixture, "1.m4a", decibels: -20)
        _ = try voice(fixture, "2.m4a", decibels: -6)
        #expect(try await convert(fixture, evens: false).keptOriginalAudio)
        try FileManager.default.removeItem(at: fixture.output)
        #expect(try await !convert(fixture).keptOriginalAudio)
    }
}

/// The bytes of every file in a folder.
private struct Fingerprints: Equatable {
    let files: [String: Data]

    init(_ folder: URL) throws {
        var files: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            files[name] = try Data(contentsOf: folder.appending(path: name))
        }
        self.files = files
    }
}
