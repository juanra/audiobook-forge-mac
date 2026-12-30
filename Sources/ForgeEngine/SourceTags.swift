import AVFoundation

/// Tags and cover embedded in one source file.
struct SourceTags {
    var tags = BookTags()
    /// The file's own title, as opposed to the book's.
    var trackTitle: String?
    var cover: CoverArt?

    static func read(_ url: URL) async -> SourceTags {
        var result = SourceTags()
        // Files without readable tags are normal, not an error.
        let items = (try? await AVURLAsset(url: url).load(.metadata)) ?? []
        let id3 = url.pathExtension.lowercased() == "mp3" ? ID3Tag.read(url) : nil

        func text(_ identifiers: String...) async -> String? {
            for identifier in identifiers {
                for item in items where item.identifier?.rawValue == identifier {
                    let value = (try? await item.load(.stringValue)) ?? nil
                    let trimmed = value?.trimmingCharacters(
                        in: .whitespacesAndNewlines.union(["\0"]))
                    if let trimmed, !trimmed.isEmpty { return trimmed }
                }
            }
            return identifiers.lazy.compactMap { name in
                name.hasPrefix("id3/") ? id3?.text[String(name.dropFirst(4))] : nil
            }.first
        }

        result.trackTitle = await text("id3/TIT2", "itsk/%A9nam", "vorb/TITLE")
        result.tags.album = await text("id3/TALB", "itsk/%A9alb", "vorb/ALBUM")
        result.tags.artist = await text("id3/TPE1", "itsk/%A9ART", "vorb/ARTIST")
        result.tags.albumArtist = await text("id3/TPE2", "itsk/aART", "vorb/ALBUMARTIST")
        result.tags.composer = await text("id3/TCOM", "itsk/%A9wrt", "vorb/COMPOSER")
        result.tags.genre = await text("id3/TCON", "itsk/%A9gen", "itsk/gnre", "vorb/GENRE")
        result.tags.comment = await text(
            "id3/COMM", "itsk/%A9cmt", "vorb/COMMENT", "vorb/DESCRIPTION")
        result.tags.year = await text("id3/TYER", "id3/TDRC", "itsk/%A9day", "vorb/DATE")
            .map { String($0.prefix(4)) }

        result.tags.description = await text("itsk/ldes", "itsk/desc")
        result.tags.publisher = await text(
            "itlk/com.apple.iTunes.publisher", "id3/TPUB", "vorb/PUBLISHER")
        result.tags.asin = await text(
            "itlk/com.audible.asin", "itlk/com.apple.iTunes.ASIN",
            "itlk/com.apple.iTunes.AUDIBLE_ASIN", "vorb/ASIN")
        result.tags.isbn = await text(
            "itlk/com.apple.iTunes.ISBN", "itlk/com.apple.iTunes.isbn", "vorb/ISBN")

        result.tags.series = await text("itlk/com.apple.iTunes.series", "vorb/SERIES")
        result.tags.seriesPosition = await text(
            "itlk/com.apple.iTunes.series-part", "vorb/SERIES-PART")

        for item in items where item.commonKey == .commonKeyArtwork {
            if let data = (try? await item.load(.dataValue)) ?? nil,
                let cover = CoverArt(data: data)
            {
                result.cover = cover
                break
            }
        }
        result.cover = result.cover ?? id3?.cover
        if result.cover == nil, url.pathExtension.lowercased() == "flac" {
            result.cover = flacCover(url)
        }
        return result
    }

    /// The iTunes tags of a file that are not fields of a book, to pass them on as they are.
    static func others(_ url: URL) async -> [AVMetadataItem] {
        guard ["m4a", "m4b"].contains(url.pathExtension.lowercased()) else { return [] }
        let known: Set = [
            "itsk/%A9nam", "itsk/%A9alb", "itsk/%A9ART", "itsk/aART", "itsk/%A9wrt",
            "itsk/%A9gen", "itsk/gnre", "itsk/%A9cmt", "itsk/%A9day", "itsk/ldes", "itsk/desc",
            "itsk/covr", "itlk/com.apple.iTunes.publisher", "itlk/com.audible.asin",
            "itlk/com.apple.iTunes.ASIN", "itlk/com.apple.iTunes.AUDIBLE_ASIN",
            "itlk/com.apple.iTunes.ISBN", "itlk/com.apple.iTunes.isbn",
            "itlk/com.apple.iTunes.series",
            "itlk/com.apple.iTunes.series-part",
            // About the audio stream or the program that wrote the file, not the book.
            "itlk/com.apple.iTunes.iTunSMPB", "itsk/%A9too",
            // How to sort names that may have changed.
            "itsk/sonm", "itsk/soal", "itsk/soar", "itsk/soaa", "itsk/soco",
        ]
        let items = (try? await AVURLAsset(url: url).load(.metadata)) ?? []
        return items.filter { item in
            guard let name = item.identifier?.rawValue else { return false }
            return (name.hasPrefix("itsk/") || name.hasPrefix("itlk/")) && !known.contains(name)
        }
    }

    /// AVFoundation does not expose FLAC pictures, so read the metadata block.
    private static func flacCover(_ url: URL) -> CoverArt? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        func read(_ count: Int) -> Data? {
            guard let data = try? file.read(upToCount: count), data.count == count else {
                return nil
            }
            return data
        }
        func number(_ data: Data) -> Int { data.reduce(0) { $0 << 8 | Int($1) } }

        guard read(4) == Data("fLaC".utf8) else { return nil }
        while let header = read(4) {
            let length = number(header.dropFirst())
            if header[header.startIndex] & 0x7F == 6 {
                guard let block = read(length) else { return nil }
                // type, MIME, description, then four sizes before the picture.
                var offset = 4
                func skipText() -> Bool {
                    guard offset + 4 <= block.count else { return false }
                    offset +=
                        4 + number(block[block.startIndex + offset..<block.startIndex + offset + 4])
                    return offset <= block.count
                }
                guard skipText(), skipText(), offset + 20 <= block.count else { return nil }
                return CoverArt(data: Data(block.dropFirst(offset + 20)))
            }
            if header[header.startIndex] & 0x80 != 0 { return nil }
            guard let position = try? file.offset(),
                (try? file.seek(toOffset: position + UInt64(length))) != nil
            else { return nil }
        }
        return nil
    }
}
