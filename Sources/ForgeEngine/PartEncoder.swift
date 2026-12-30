import AVFoundation
import Accelerate

/// The single format every part of a book is encoded to, so they can be joined.
struct EncodingTarget: Equatable {
    var sampleRate: Double
    var channels: Int
    var bitRate: Int

    /// Keep what the best source offers. Lossless sources get a bit rate that is
    /// transparent for AAC, and surround is mixed down to stereo.
    init(for sources: [AudioInfo], quality: ConversionQuality = .original) {
        if let level = quality.level {
            channels = level.channels
            sampleRate = min(level.sampleRate, sources.map(\.sampleRate).max() ?? level.sampleRate)
            bitRate = Self.supportedBitRate(
                level.bitRate, sampleRate: sampleRate, channels: channels)
            return
        }
        channels = min(2, sources.map(\.channels).max() ?? 2)
        sampleRate = min(48_000, sources.map(\.sampleRate).max() ?? 44_100)
        let channels = channels
        let wanted =
            sources.map { source in
                source.codec == .lossless
                    ? (channels == 1 ? 128_000 : 192_000)
                    : source.bitRate * channels / max(channels, source.channels)
            }.max() ?? 128_000
        bitRate = Self.supportedBitRate(wanted, sampleRate: sampleRate, channels: channels)
    }

    /// The lowest rate the encoder accepts that does not go below `wanted`.
    private static func supportedBitRate(_ wanted: Int, sampleRate: Double, channels: Int) -> Int {
        guard
            let pcm = AVAudioFormat(
                standardFormatWithSampleRate: sampleRate,
                channels: AVAudioChannelCount(channels)),
            let aac = AVAudioFormat(settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels,
            ]),
            let rates = AVAudioConverter(from: pcm, to: aac)?.applicableEncodeBitRates?
                .map(\.intValue).sorted(),
            let highest = rates.last
        else { return wanted }
        // Average rates come out slightly above nominal, so allow 2 % before
        // stepping up to the next one.
        return rates.first { Double($0) * 1.02 >= Double(wanted) } ?? highest
    }

    var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitRate,
            // The variable strategies land about 13 % under the requested rate.
            AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant,
        ]
    }
}

enum PartEncoder {
    /// Decode `range` of `source`, in seconds, and encode it as AAC into `output`, `gain`
    /// decibels louder, reporting the seconds done.
    static func encode(
        _ source: URL, range: Range<Double>, to output: URL, target: EncodingTarget,
        gain: Double = 0, progress: (Double) -> Void
    ) throws {
        let part = try AVAudioFile(forWriting: output, settings: target.settings)
        defer { part.close() }
        let factor = Float(pow(10, gain / 20))
        try decode(source, range: range, as: part.processingFormat, progress: progress) { buffer in
            if gain != 0, let data = buffer.floatChannelData {
                for channel in 0..<Int(buffer.format.channelCount) {
                    var samples = UnsafeMutableBufferPointer(
                        start: data[channel], count: Int(buffer.frameLength))
                    vDSP.multiply(factor, samples, result: &samples)
                }
            }
            try part.write(from: buffer)
        }
    }

    /// Measured as it will be encoded: mixing two channels into one changes how loud it is.
    static func measure(
        _ source: URL, ranges: [Range<Double>], target: EncodingTarget, progress: (Double) -> Void
    ) throws -> Loudness {
        guard
            let format = AVAudioFormat(
                standardFormatWithSampleRate: target.sampleRate,
                channels: AVAudioChannelCount(target.channels))
        else { throw ForgeError.audio("measure", file: source, status: -1) }
        var meter = LoudnessMeter(sampleRate: target.sampleRate, channels: target.channels)
        var done = 0.0
        for range in ranges {
            try decode(source, range: range, as: format, progress: { progress(done + $0) }) {
                meter.add($0)
            }
            done += range.upperBound - range.lowerBound
        }
        return meter.result
    }

    static func decode(
        _ source: URL, range: Range<Double>, as format: AVAudioFormat,
        progress: (Double) -> Void, use: (AVAudioPCMBuffer) throws -> Void
    ) throws {
        let input = try AVAudioFile(forReading: source)
        let inputFormat = input.processingFormat
        let sampleRate = inputFormat.sampleRate
        let converter =
            inputFormat == format ? nil : AVAudioConverter(from: inputFormat, to: format)
        converter?.downmix = true

        guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 65_536) else {
            throw ForgeError.audio("decode", file: source, status: -1)
        }
        let start = Int64(range.lowerBound * sampleRate)
        let wanted = min(input.length, Int64((range.upperBound * sampleRate).rounded())) - start
        // `framePosition` raises an uncatchable exception on files the system cannot
        // decode. Analysis has already discarded those; whole files never touch it.
        if start > 0 { input.framePosition = start }
        var frames: Int64 = 0
        while frames < wanted {
            try Task.checkCancellation()
            do {
                try input.read(
                    into: buffer,
                    frameCount: AVAudioFrameCount(min(Int64(buffer.frameCapacity), wanted - frames))
                )
            } catch {
                throw ForgeError.audio(
                    "decode", file: source,
                    status: OSStatus(truncatingIfNeeded: (error as NSError).code))
            }
            if buffer.frameLength == 0 { break }
            frames += Int64(buffer.frameLength)
            if let converter {
                try convert(buffer, with: converter, source, use)
            } else {
                try use(buffer)
            }
            progress(Double(frames) / sampleRate)
        }
        if let converter { try convert(nil, with: converter, source, use) }

        let actual = Double(frames) / sampleRate
        let duration = range.upperBound - range.lowerBound
        guard actual > duration - min(1, duration / 2) else {
            throw ForgeError.truncatedTrack(source, expected: duration, actual: actual)
        }
    }

    /// Convert one buffer, or drain the converter when there is no more input.
    private static func convert(
        _ input: AVAudioPCMBuffer?, with converter: AVAudioConverter, _ source: URL,
        _ use: (AVAudioPCMBuffer) throws -> Void
    ) throws {
        // The converter calls back synchronously, on this thread.
        nonisolated(unsafe) var remaining = input
        let isLast = input == nil
        while true {
            guard
                let output = AVAudioPCMBuffer(
                    pcmFormat: converter.outputFormat, frameCapacity: 65_536)
            else { throw ForgeError.audio("convert", file: source, status: -1) }
            var failure: NSError?
            let status = converter.convert(to: output, error: &failure) { _, state in
                if let next = remaining {
                    remaining = nil
                    state.pointee = .haveData
                    return next
                }
                state.pointee = isLast ? .endOfStream : .noDataNow
                return nil
            }
            if let failure { throw failure }
            if output.frameLength > 0 { try use(output) }
            if status != .haveData { return }
        }
    }
}
