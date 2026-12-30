import AVFoundation
import Foundation

@testable import ForgeEngine

/// A temporary book folder. The engine never runs ffmpeg; only these fixtures do.
final class Fixture: Sendable {
    let root = FileManager.default.temporaryDirectory.appending(path: "forge-test-\(UUID())")
    var book: URL { root.appending(path: "Book", directoryHint: .isDirectory) }
    var output: URL { root.appending(path: "out/Book.m4b") }

    init() throws {
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// 1 s of silence and then a tone, so the silences mark where tracks begin.
    func track(
        _ name: String, seconds: Double = 3, rate: Int = 44_100, channels: Int = 1,
        _ options: [String] = []
    ) throws {
        try ffmpeg(
            ["-f", "lavfi", "-i"]
                + ["sine=duration=\(seconds):sample_rate=\(rate),volume=0:enable='lt(t,1)'"]
                + ["-ac", "\(channels)"] + options + [book.appending(path: name).path])
    }

    /// A file with chapters of the given lengths, each starting with 1 s of silence.
    func chapteredTrack(
        _ name: String, _ chapters: [(title: String, seconds: Double)], rate: Int = 44_100,
        channels: Int = 1
    ) throws {
        var metadata = ";FFMETADATA1\ntitle=\(name)\n"
        var silences: [String] = []
        var start = 0.0
        for chapter in chapters {
            let end = start + chapter.seconds
            metadata += "[CHAPTER]\nTIMEBASE=1/1000\nSTART=\(Int(start * 1000))\n"
            metadata += "END=\(Int(end * 1000))\ntitle=\(chapter.title)\n"
            silences.append("between(t,\(start),\(start + 1))")
            start = end
        }
        let file = root.appending(path: "\(UUID()).txt")
        try Data(metadata.utf8).write(to: file)
        let silence = "volume=0:enable='\(silences.joined(separator: "+"))'"
        try ffmpeg(
            ["-f", "lavfi", "-i", "sine=duration=\(start):sample_rate=\(rate),\(silence)"]
                + ["-i", file.path, "-map", "0:a", "-map_metadata", "1", "-ac", "\(channels)"]
                + [book.appending(path: name).path])
    }

    /// Empty files, for tests that only look at names.
    func touch(_ paths: String...) throws {
        for path in paths {
            let url = book.appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
    }

    func image(_ name: String) throws {
        try ffmpeg(
            ["-f", "lavfi", "-i", "color=red:s=64x64", "-frames:v", "1"]
                + [root.appending(path: name).path])
    }

    @discardableResult
    func convert(
        _ edit: (inout BookPlan) -> Void = { _ in }, replacingExisting: Bool = false,
        onEvent: @escaping @Sendable (ConversionEvent) -> Void = { _ in }
    ) async throws -> ConversionResult {
        var plan = try await BookAnalyzer.analyze(folder: book)
        edit(&plan)
        return try await BookConverter().convert(
            plan, to: output, replacingExisting: replacingExisting, onEvent: onEvent)
    }

    /// Everything in the output folder, hidden files included.
    func outputContents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(
            atPath: output.deletingLastPathComponent().path)
    }

    func chapters() async throws -> [(title: String, start: Double)] {
        let asset = AVURLAsset(url: output)
        return try await EmbeddedChapter.read(
            asset, duration: try await asset.load(.duration).seconds
        )
        .map { ($0.title, $0.range.lowerBound) }
    }

    /// Where silence begins, decoding with ffmpeg. `ignoringEdits` mimics players
    /// that do not support edit lists.
    func silenceStarts(ignoringEdits: Bool = false) throws -> [Double] {
        let log = try ffmpeg(
            (ignoringEdits ? ["-ignore_editlist", "1"] : []) + ["-i", output.path, "-map", "0:a"]
                + ["-af", "silencedetect=n=-50dB:d=0.5", "-f", "null", "-"], level: "info")
        return log.matches(of: /silence_start: (-?[0-9.]+)/).compactMap { Double($0.1) }
    }
}

@discardableResult
func ffmpeg(_ arguments: [String], level: String = "error") throws -> String {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.arguments = ["ffmpeg", "-nostdin", "-hide_banner", "-y", "-v", level] + arguments
    let pipe = Pipe()
    process.standardError = pipe
    try process.run()
    let log = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw FixtureError(log: log) }
    return log
}

struct FixtureError: Error { let log: String }
