import AVFoundation

/// Chapters stored inside an audio file.
struct EmbeddedChapter: Equatable {
    var title: String
    var range: Range<Double>

    /// Split `duration` at the chapter marks of the file, so that no audio is left
    /// out: the first chapter starts at zero and each one ends where the next begins.
    static func read(_ asset: AVURLAsset, duration: Double) async throws -> [EmbeddedChapter] {
        var marks = try await marks(of: asset)
        if marks.isEmpty { marks = try await neroMarks(of: asset) }
        if marks.isEmpty, asset.url.pathExtension.lowercased() == "mp3" {
            marks = ID3Tag.read(asset.url)?.chapters ?? []
        }
        marks = marks.filter { $0.start.isPlausibleLength && $0.start < duration - 0.01 }.sorted {
            $0.start < $1.start
        }

        var result: [EmbeddedChapter] = []
        for (index, mark) in marks.enumerated() {
            let start = result.last?.range.upperBound ?? 0
            let end = index + 1 < marks.count ? marks[index + 1].start : duration
            // Two marks at one point: the first covers no audio.
            guard end - start > 0.01 else { continue }
            let title = mark.title.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(
                EmbeddedChapter(
                    title: title.isEmpty ? "Chapter \(index + 1)" : title, range: start..<end))
        }
        return result
    }

    private static func marks(
        of asset: AVURLAsset
    ) async throws -> [(title: String, start: Double)] {
        // Whatever language they are labelled with.
        guard let locale = try await asset.load(.availableChapterLocales).first else { return [] }
        var marks: [(String, Double)] = []
        for group in try await asset.loadChapterMetadataGroups(withTitleLocale: locale) {
            let title = try await group.items.first { $0.commonKey == .commonKeyTitle }?
                .load(.stringValue)
            marks.append((title ?? "", group.timeRange.start.seconds))
        }
        return marks
    }

    /// Nero's `chpl` list, the only one in some older M4B files. AVFoundation hands
    /// it over as raw data.
    private static func neroMarks(
        of asset: AVURLAsset
    ) async throws -> [(title: String, start: Double)] {
        let items = try await asset.load(.metadata)
        guard let item = items.first(where: { $0.identifier?.rawValue == "uiso/chpl" }),
            let data = try await item.load(.dataValue)
        else { return [] }
        return parseNero([UInt8](data))
    }

    /// Version and flags (4 bytes), 4 reserved bytes in version 1, a one byte count,
    /// and then for each chapter its start in 100 ns units and its title.
    static func parseNero(_ bytes: [UInt8]) -> [(title: String, start: Double)] {
        guard let version = bytes.first else { return [] }
        var position = version == 1 ? 9 : 5
        var marks: [(String, Double)] = []
        while position + 9 <= bytes.count {
            let start = bytes[position..<position + 8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            let title = position + 9
            position = title + Int(bytes[position + 8])
            guard position <= bytes.count else { break }
            marks.append(
                (String(decoding: bytes[title..<position], as: UTF8.self), Double(start) / 1e7))
        }
        return marks
    }
}
