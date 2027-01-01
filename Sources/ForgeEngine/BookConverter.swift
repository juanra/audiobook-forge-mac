import Foundation
import Synchronization

public enum ConversionEvent: Sendable, Equatable {
    case stage(Stage)
    /// Overall progress, from 0 to 1. Never goes backwards.
    case progress(Double)
    case encoded([PlannedChapter.ID])

    public enum Stage: Sendable, Equatable { case encoding, assembling, verifying }
}

public enum ConversionQuality: String, Sendable, CaseIterable, Codable {
    /// As good as the sources, untouched when they allow it.
    case original
    /// The fixed levels of the CLI. Sources in AAC that are already smaller are copied,
    /// because encoding them again could only make them worse.
    case mono64, stereo96, stereo128, stereo192, stereo256

    /// Nil when it depends on the sources.
    public var bitRate: Int? { level?.bitRate }

    struct Level {
        var bitRate: Int
        var channels: Int
        /// At most: going above the source adds nothing.
        var sampleRate: Double
    }

    var level: Level? {
        switch self {
        case .original: nil
        case .mono64: Level(bitRate: 64_000, channels: 1, sampleRate: 22_050)
        case .stereo96: Level(bitRate: 96_000, channels: 2, sampleRate: 44_100)
        case .stereo128: Level(bitRate: 128_000, channels: 2, sampleRate: 48_000)
        case .stereo192: Level(bitRate: 192_000, channels: 2, sampleRate: 48_000)
        case .stereo256: Level(bitRate: 256_000, channels: 2, sampleRate: 48_000)
        }
    }
}

public struct ConversionResult: Sendable {
    public let output: URL
    public let chapters: Int
    public let duration: Double
    /// Whether the original audio was kept instead of being encoded again.
    public let keptOriginalAudio: Bool
    /// Files that stay quieter than the others, because raising them more would clip.
    public var quieter: [URL] = []
}

/// Executes a `BookPlan`. Cancel the surrounding task to stop it.
public struct BookConverter: Sendable {
    public var maxConcurrentEncodes: Int
    public var quality = ConversionQuality.original
    /// Make every file equally loud, with one gain for each so that nothing changes inside
    /// it. The audio is always encoded again.
    public var evensVolume = false

    public init(maxConcurrentEncodes: Int = min(8, ProcessInfo.processInfo.activeProcessorCount)) {
        self.maxConcurrentEncodes = maxConcurrentEncodes
    }

    /// Build the book in a hidden folder next to `output` and move it into place
    /// once it is complete and verified. On any error, or if cancelled, whatever
    /// was at `output` stays as it was.
    ///
    /// `onEvent` is called from several threads.
    public func convert(
        _ plan: BookPlan, to output: URL, replacingExisting: Bool = false,
        onEvent: @escaping @Sendable (ConversionEvent) -> Void = { _ in }
    ) async throws -> ConversionResult {
        let files = FileManager.default
        let runs = try Self.runs(plan)
        if !replacingExisting, files.fileExists(atPath: output.path) {
            throw ForgeError.outputExists(output)
        }

        // Same volume as the output, so the final move is a rename.
        let staging = try Self.stagingFolder(for: output, replacing: replacingExisting)
        let parts = files.temporaryDirectory.appending(path: "audiobook-forge-\(UUID().uuidString)")
        defer {
            try? files.removeItem(at: staging)
            try? files.removeItem(at: parts)
        }
        try files.createDirectory(at: parts, withIntermediateDirectories: false)

        let keepsAudio = !evensVolume && Self.canKeepAudio(runs.map(\.audio), quality)
        let encodingShare = keepsAudio ? 0 : 0.9
        let progress = ProgressReporter(onEvent)
        var quieter: [URL] = []

        var bookParts = runs.map { run in
            BookWriter.Part(
                url: run.url, range: run.isWholeFile ? nil : run.range,
                chapters: run.marks)
        }
        if !keepsAudio {
            onEvent(.stage(.encoding))
            let target = EncodingTarget(for: runs.map(\.audio), quality: quality)
            let total = plan.duration
            // Decoding takes about a third of the time of encoding.
            let measuringShare = evensVolume ? 0.25 : 0
            var gains: [URL: Double] = [:]
            if evensVolume {
                let files = Dictionary(grouping: runs, by: \.url).map {
                    (id: UUID(), url: $0, ranges: $1.map(\.range))
                }
                let measured = try await concurrentMap(files, limit: maxConcurrentEncodes) { file in
                    let loudness = try PartEncoder.measure(
                        file.url, ranges: file.ranges, target: target
                    ) { progress.update(file.id, $0 / total * measuringShare) }
                    return (url: file.url, correction: loudness.correction)
                }
                for file in measured {
                    gains[file.url] = file.correction.gain
                    if file.correction.missing > 0.5 { quieter.append(file.url) }
                }
            }
            let jobs = runs.enumerated().map { index, run in
                (id: UUID(), run: run, output: parts.appending(path: "\(index).m4a"))
            }
            bookParts = try await concurrentMap(jobs, limit: maxConcurrentEncodes) {
                [gains] job in
                let run = job.run
                try PartEncoder.encode(
                    run.url, range: run.range, to: job.output, target: target,
                    gain: gains[run.url] ?? 0
                ) { progress.update(job.id, $0 / total * (encodingShare - measuringShare)) }
                onEvent(.encoded(run.chapters))
                return BookWriter.Part(
                    url: job.output, range: nil,
                    chapters: run.marks.map { ($0.title, $0.start - run.range.lowerBound) })
            }
        }

        onEvent(.stage(.assembling))
        let book = staging.appending(path: output.lastPathComponent)
        // The writer refuses chapters in a file called `.m4a`, although it is the same format.
        let draft = book.deletingPathExtension().appendingPathExtension("m4b")
        let assembly = UUID()
        let chapters = try await BookWriter.write(
            parts: bookParts, tags: plan.tags, cover: plan.cover,
            // A finished book can have tags that this app does not know.
            others: plan.files.count == 1 ? await SourceTags.others(plan.files[0].url) : [],
            to: draft
        ) { done in
            progress.update(assembly, done * (1 - encodingShare))
        }

        if draft != book { try files.moveItem(at: draft, to: book) }

        onEvent(.stage(.verifying))
        try await BookWriter.verify(book, chapters: chapters, tags: plan.tags, cover: plan.cover)
        try Task.checkCancellation()
        let made = try Self.makeFolders(for: output)
        do {
            try Self.move(book, to: output, replacingExisting: replacingExisting)
        } catch {
            for folder in made { rmdir(folder.path) }
            throw error
        }
        onEvent(.progress(1))

        return ConversionResult(
            output: output, chapters: chapters.count, duration: chapters.last?.end.seconds ?? 0,
            keptOriginalAudio: keepsAudio,
            quieter: plan.files.map(\.url).filter(quieter.contains))
    }

    private static func stagingFolder(for output: URL, replacing: Bool) throws -> URL {
        let files = FileManager.default
        // The folders of the book are only made once it is ready.
        var folder = output.deletingLastPathComponent()
        while !files.fileExists(atPath: folder.path), folder.pathComponents.count > 1 {
            folder.deleteLastPathComponent()
        }
        let staging = folder.appending(path: ".audiobook-forge-\(UUID().uuidString)")
        do {
            try files.createDirectory(at: staging, withIntermediateDirectories: false)
            return staging
        } catch {
            // With access to the file alone, not to its folder, the system gives a place.
            guard replacing,
                let place = try? files.url(
                    for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: output,
                    create: true)
            else { throw error }
            return place
        }
    }

    /// The folders that were missing, the deepest first. None is left if one fails.
    private static func makeFolders(for output: URL) throws -> [URL] {
        var missing: [URL] = []
        var folder = output.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1
        {
            missing.append(folder)
            folder.deleteLastPathComponent()
        }
        var made: [URL] = []
        for folder in missing.reversed() {
            if mkdir(folder.path, 0o777) == 0 {
                made.insert(folder, at: 0)
            } else if errno != EEXIST {
                // Another book can make the same one at the same time.
                let status = errno
                for folder in made { rmdir(folder.path) }
                throw ForgeError.audio("write", file: folder, status: status)
            }
        }
        return made
    }

    /// Whether the result will have the original audio, without encoding it again.
    public static func keepsAudio(_ plan: BookPlan, _ quality: ConversionQuality) -> Bool {
        (try? runs(plan)).map { canKeepAudio($0.map(\.audio), quality) } ?? false
    }

    /// The few files that keep the audio of the rest from being copied as it is. Empty if it
    /// is copied, or if most of the book has to be encoded anyway.
    public static func filesNotLikeTheRest(_ plan: BookPlan) -> [URL] {
        guard let runs = try? runs(plan) else { return [] }
        let used = Set(runs.map(\.url))
        let files = plan.files.filter { used.contains($0.url) }
        func copies(_ file: SourceFile) -> [Double]? {
            guard let audio = file.audio, audio.codec == .aacLC, audio.channels <= 2 else {
                return nil
            }
            return [audio.sampleRate, Double(audio.channels)]
        }
        let formats = files.compactMap(copies)
        let counts = Dictionary(formats.map { ($0, 1) }, uniquingKeysWith: +)
        // With a tie, the first format in the book.
        guard let most = counts.values.max(), most * 2 >= files.count,
            let usual = formats.first(where: { counts[$0] == most })
        else { return [] }
        return files.filter { copies($0) != usual }.map(\.url)
    }

    /// Checks and moves in one step, so that a file that appeared meanwhile is safe.
    static func move(_ book: URL, to output: URL, replacingExisting: Bool) throws {
        if !replacingExisting {
            if renamex_np(book.path, output.path, UInt32(RENAME_EXCL)) == 0 { return }
            if errno == EEXIST { throw ForgeError.outputExists(output) }
            // shortcut: some network disks cannot do both at once, which leaves an instant between
            // them, until there is a way to lock the name there.
            guard errno == ENOTSUP || errno == EINVAL else {
                throw ForgeError.audio("write", file: output, status: errno)
            }
            if FileManager.default.fileExists(atPath: output.path) {
                throw ForgeError.outputExists(output)
            }
        }
        if rename(book.path, output.path) == 0 { return }
        let status = errno
        guard replacingExisting, status == EPERM || status == EACCES else {
            throw ForgeError.audio("write", file: output, status: status)
        }
        _ = try FileManager.default.replaceItemAt(output, withItemAt: book)
    }

    /// Consecutive pieces that are also consecutive in their file, so that the file
    /// is only cut where the plan departs from it.
    struct Run {
        var url: URL
        var audio: AudioInfo
        /// The chapters that begin here, and where in the file. None when the whole run
        /// belongs to a chapter that began in the previous one.
        var marks: [(title: String, start: Double)]
        var chapters: [PlannedChapter.ID]
        var range: Range<Double>
        var isWholeFile: Bool {
            range.lowerBound < 0.01 && range.upperBound > audio.duration - 0.01
        }
    }

    static func runs(_ plan: BookPlan) throws -> [Run] {
        let chapters = plan.includedChapters
        guard !chapters.isEmpty else { throw ForgeError.nothingToConvert }
        let used = Set(chapters.flatMap(\.pieces).map(\.file))
        let unreadable = plan.files.compactMap { file in
            if used.contains(file.id), case .unreadable(let reason) = file.content {
                ForgeError.UnreadableTrack(url: file.url, reason: reason)
            } else {
                nil
            }
        }
        guard unreadable.isEmpty else { throw ForgeError.unreadableTracks(unreadable) }

        var runs: [Run] = []
        for chapter in chapters {
            for (index, piece) in chapter.pieces.enumerated() {
                guard let file = plan.files.first(where: { $0.id == piece.file }),
                    let audio = file.audio, piece.range.lowerBound >= 0,
                    piece.range.upperBound <= audio.duration + 0.01, piece.duration > 0.01
                else { throw ForgeError.invalidChapter(title: chapter.title) }
                if let last = runs.last, last.url == file.url,
                    abs(last.range.upperBound - piece.range.lowerBound) < 0.001
                {
                    runs[runs.count - 1].range =
                        last.range.lowerBound..<piece.range.upperBound
                } else {
                    runs.append(
                        Run(
                            url: file.url, audio: audio, marks: [], chapters: [], range: piece.range
                        ))
                }
                if index == 0 {
                    runs[runs.count - 1].marks.append((chapter.title, piece.range.lowerBound))
                    runs[runs.count - 1].chapters.append(chapter.id)
                }
            }
        }
        return runs
    }

    /// AAC sources in one format can be joined as they are, with no quality loss.
    static func canKeepAudio(
        _ sources: [AudioInfo], _ quality: ConversionQuality = .original
    ) -> Bool {
        guard let first = sources.first, first.channels <= 2 else { return false }
        if let level = quality.level {
            // Average rates come out slightly above nominal.
            let limit = Double(level.bitRate) * 1.1
            guard first.channels <= level.channels,
                sources.allSatisfy({ Double($0.bitRate) <= limit })
            else { return false }
        }
        return sources.allSatisfy {
            $0.codec == .aacLC && $0.sampleRate == first.sampleRate
                && $0.channels == first.channels
        }
    }
}

/// Adds up the share of each job and reports every half percent.
private final class ProgressReporter: Sendable {
    private let state = Mutex((shares: [UUID: Double](), reported: 0.0))
    private let onEvent: @Sendable (ConversionEvent) -> Void

    init(_ onEvent: @escaping @Sendable (ConversionEvent) -> Void) { self.onEvent = onEvent }

    func update(_ id: UUID, _ share: Double) {
        state.withLock { state in
            state.shares[id] = share
            let total = min(1, state.shares.values.reduce(0, +))
            if total >= state.reported + 0.005 {
                state.reported = total
                // Inside the lock, so that events arrive in order.
                onEvent(.progress(total))
            }
        }
    }
}
