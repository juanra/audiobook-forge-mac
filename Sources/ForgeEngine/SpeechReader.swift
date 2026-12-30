import AVFoundation
import Speech

/// A word of a recording and when it is said, in seconds from the beginning of the stretch.
public struct HeardWord: Sendable, Equatable, Codable {
    /// With its punctuation.
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// What can write down what is said in a book.
public protocol SpeechReading: Sendable {
    /// The languages it knows. Empty when this Mac cannot do it at all.
    func languages() async -> [Locale]
    /// Of those, the one to use for a language.
    func language(for locale: Locale) async -> Locale?
    func availability(of language: Locale) async -> SpeechAvailability
    func download(
        _ language: Locale, progress: @escaping @Sendable (Double) -> Void) async throws
    /// What is said in a stretch of the book.
    func words(
        in range: Range<Double>, of plan: BookPlan, language: Locale
    ) async throws -> [HeardWord]
}

public enum SpeechAvailability: Equatable, Sendable {
    case ready
    /// The system can download the model for this language.
    case needsDownload
    /// This Mac cannot do it, or not in this language.
    case unavailable
}

/// Writes down what is said, with the model of the system. It runs on this Mac: the audio
/// goes nowhere, because `SpeechTranscriber`, unlike `SFSpeechRecognizer`, has no servers.
public struct SpeechReader: SpeechReading {
    public init() {}

    private func transcriber(_ language: Locale) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: language, transcriptionOptions: [], reportingOptions: [],
            attributeOptions: [.audioTimeRange])
    }

    public func languages() async -> [Locale] {
        SpeechTranscriber.isAvailable ? await SpeechTranscriber.supportedLocales : []
    }

    public func language(for locale: Locale) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        // Without a country, the system answers with any of them. The likeliest one is better.
        let likeliest = Locale(identifier: locale.language.maximalIdentifier)
        let full = locale.region == nil ? likeliest : locale
        return await SpeechTranscriber.supportedLocale(equivalentTo: full)
    }

    public func availability(of language: Locale) async -> SpeechAvailability {
        guard SpeechTranscriber.isAvailable else { return .unavailable }
        // The inventory only says "installed" of what this app has asked for. A model that
        // came with the system or with another app works too.
        let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
        if installed.contains(language.identifier(.bcp47)) { return .ready }
        return switch await AssetInventory.status(forModules: [transcriber(language)]) {
        case .installed: .ready
        case .supported, .downloading: .needsDownload
        case .unsupported: .unavailable
        @unknown default: .unavailable
        }
    }

    /// Ask the system for the model. It is kept by the system, for every app.
    public func download(
        _ language: Locale, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard
            let request = try await AssetInventory.assetInstallationRequest(
                supporting: [transcriber(language)])
        else { return }
        let watch = Task {
            while !Task.isCancelled {
                progress(request.progress.fractionCompleted)
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { watch.cancel() }
        try await request.downloadAndInstall()
    }

    @concurrent
    public func words(
        in range: Range<Double>, of plan: BookPlan, language: Locale
    ) async throws -> [HeardWord] {
        let samples = try BookAudio(plan).samples(range)
        guard !samples.isEmpty else { return [] }
        let transcriber = transcriber(language)
        guard
            let natural = AVAudioFormat(
                standardFormatWithSampleRate: BookAudio.sampleRate, channels: 1),
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [transcriber], considering: natural),
            let input = Self.buffer(samples, natural, as: format)
        else { throw ForgeError.audio("listen", file: plan.folder, status: -1) }

        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            options: .init(priority: Task.currentPriority, modelRetention: .lingering))
        return try await withTaskCancellationHandler {
            async let words = Self.collect(transcriber)
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            continuation.yield(input)
            continuation.finish()
            if let end = try await analyzer.analyzeSequence(stream) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await words
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func collect(_ transcriber: SpeechTranscriber) async throws -> [HeardWord] {
        var words: [HeardWord] = []
        for try await result in transcriber.results {
            for run in result.text.runs {
                let text = String(result.text[run.range].characters)
                guard let range = run.audioTimeRange else {
                    // Punctuation on its own belongs to the word before it.
                    if !words.isEmpty { words[words.count - 1].text += text }
                    continue
                }
                words.append(
                    HeardWord(
                        text: text, start: range.start.seconds, end: range.end.seconds))
            }
        }
        return words
    }

    private static func buffer(
        _ samples: [Float], _ natural: AVAudioFormat, as format: AVAudioFormat
    ) -> AnalyzerInput? {
        guard
            let input = AVAudioPCMBuffer(
                pcmFormat: natural, frameCapacity: AVAudioFrameCount(samples.count)),
            let data = input.floatChannelData
        else { return nil }
        input.frameLength = AVAudioFrameCount(samples.count)
        data[0].update(from: samples, count: samples.count)
        guard format != natural else { return AnalyzerInput(buffer: input) }
        let ratio = format.sampleRate / natural.sampleRate
        guard let converter = AVAudioConverter(from: natural, to: format),
            let output = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(Double(samples.count) * ratio) + 1024)
        else { return nil }
        nonisolated(unsafe) var remaining: AVAudioPCMBuffer? = input
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, state in
            guard let next = remaining else {
                state.pointee = .endOfStream
                return nil
            }
            remaining = nil
            state.pointee = .haveData
            return next
        }
        return failure == nil ? AnalyzerInput(buffer: output) : nil
    }
}
