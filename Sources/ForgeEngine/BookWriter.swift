import AVFoundation
import CoreMedia

/// Writes the finished M4B: one audio stream, a chapter track, tags and cover.
enum BookWriter {
    struct Chapter: Equatable {
        var title: String
        var start: CMTime
        var duration: CMTime
        var end: CMTime { start + duration }
    }

    /// A stretch of an AAC file that goes into the book.
    struct Part {
        var url: URL
        /// In seconds, or nil for the whole file. Cuts fall on whole AAC packets, so
        /// up to one packet (23 ms at 44.1 kHz) of what is around it comes along.
        var range: Range<Double>?
        /// Titles and where they start, in seconds from the beginning of the file.
        var chapters: [(title: String, start: Double)]
    }

    /// Join `parts`, which must share one AAC format, without re-encoding.
    ///
    /// Packets are laid end to end on a single timeline instead of using one edit
    /// per part: players that ignore edit lists would otherwise drift a little
    /// further with every chapter. Each chapter starts at its first real sample,
    /// after the encoder's priming.
    static func write(
        parts: [Part], tags: BookTags, cover: CoverArt?, others: [AVMetadataItem] = [],
        to output: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [Chapter] {
        let format = try PacketFile(url: parts[0].url).formatDescription()
        let (chapters, stretches) = try layOut(parts)

        // `.m4a` rejects the chapter track. The container is the same.
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        writer.metadata = metadata(tags, cover) + others

        let textFormat = try chapterTextFormat()
        let audio = AVAssetWriterInput(
            mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
        let text = AVAssetWriterInput(
            mediaType: .text, outputSettings: nil, sourceFormatHint: textFormat)
        text.marksOutputTrackAsEnabled = false
        audio.addTrackAssociation(
            withTrackOf: text, type: AVAssetTrack.AssociationType.chapterList.rawValue)

        let audioReceiver = writer.inputReceiver(for: audio)
        let textReceiver = writer.inputReceiver(for: text)
        try writer.start()
        writer.startSession(atSourceTime: .zero)

        do {
            // Both at once: the writer interleaves them and stalls if one is late.
            async let audioDone: Void = append(
                stretches, format, to: audioReceiver, progress: progress)
            async let textDone: Void = append(chapters, textFormat, to: textReceiver)
            _ = try await (audioDone, textDone)
        } catch {
            writer.cancelWriting()
            throw error
        }
        await writer.finishWriting()
        if let error = writer.error { throw error }
        return chapters
    }

    private typealias Stretch = (url: URL, packets: Range<Int64>)

    private static func layOut(
        _ parts: [Part]
    ) throws -> (chapters: [Chapter], stretches: [Stretch]) {
        var marks: [(title: String, start: CMTime)] = []
        var stretches: [Stretch] = []
        var frames: Int64 = 0
        var rate: CMTimeScale = 0
        for part in parts {
            let file = try PacketFile(url: part.url)
            rate = CMTimeScale(file.description.mSampleRate)
            func frame(at seconds: Double) -> Int64 {
                file.primingFrames + Int64((seconds * Double(rate)).rounded())
            }
            var packets = 0..<file.packetCount
            if let range = part.range {
                let size = file.framesPerPacket
                let end = (frame(at: range.upperBound) + size - 1) / size
                packets = frame(at: range.lowerBound) / size..<min(file.packetCount, end)
            }
            let origin = frames - packets.lowerBound * file.framesPerPacket
            for chapter in part.chapters {
                // The book starts with a chapter, not with the encoder's priming.
                let start = marks.isEmpty ? 0 : origin + frame(at: chapter.start)
                marks.append((chapter.title, CMTime(value: start, timescale: rate)))
            }
            stretches.append((part.url, packets))
            frames += Int64(packets.count) * file.framesPerPacket
        }
        let ends = marks.dropFirst().map(\.start) + [CMTime(value: frames, timescale: rate)]
        let chapters = zip(marks, ends).map { mark, end in
            Chapter(title: mark.title, start: mark.start, duration: end - mark.start)
        }
        return (chapters, stretches)
    }

    private static func append(
        _ stretches: [Stretch], _ format: CMAudioFormatDescription,
        to receiver: sending AVAssetWriterInput.SampleBufferReceiver,
        progress: @Sendable (Double) -> Void
    ) async throws {
        let total = stretches.reduce(0) { $0 + $1.packets.count }
        var time = CMTime.zero
        var written: Int64 = 0
        for (url, packets) in stretches {
            let file = try PacketFile(url: url)
            var next = packets.lowerBound
            while next < packets.upperBound {
                try Task.checkCancellation()
                let (samples, count) = try file.samples(
                    from: next, limit: min(512, Int(packets.upperBound - next)), at: time,
                    format: format)
                try await receiver.append(samples)
                next += count
                written += count
                time =
                    time
                    + CMTime(
                        value: count * file.framesPerPacket,
                        timescale: CMTimeScale(file.description.mSampleRate))
                progress(Double(written) / Double(total))
            }
        }
        receiver.finish()
    }

    private static func append(
        _ chapters: [Chapter], _ format: CMFormatDescription,
        to receiver: sending AVAssetWriterInput.SampleBufferReceiver
    ) async throws {
        for chapter in chapters {
            try await receiver.append(try chapterSample(chapter, format))
        }
        receiver.finish()
    }

    // MARK: Chapter track

    /// A QuickTime `text` sample description with default styling.
    private static func chapterTextFormat() throws -> CMFormatDescription {
        var description = Data(count: 60)
        description[3] = 60  // size
        description.replaceSubrange(4..<8, with: Data("text".utf8))
        description[15] = 1  // data reference index
        description[19] = 1  // display flags
        description[23] = 1  // centred
        var format: CMFormatDescription?
        let status = description.withUnsafeBytes {
            CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(
                allocator: nil,
                bigEndianTextDescriptionData: $0.bindMemory(to: UInt8.self).baseAddress!,
                size: $0.count, flavor: nil, mediaType: kCMMediaType_Text,
                formatDescriptionOut: &format)
        }
        try check(status, "create the chapter track")
        return format!
    }

    private static func chapterSample(
        _ chapter: Chapter, _ format: CMFormatDescription
    ) throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent> {
        // Length-prefixed text; the `encd` atom marks it as UTF-8.
        var title = chapter.title
        while title.utf8.count > Int(UInt16.max) { title.removeLast() }
        let text = Array(title.utf8)
        var bytes = [UInt8(text.count >> 8), UInt8(text.count & 0xFF)] + text
        bytes += [0, 0, 0, 12] + Array("encd".utf8) + [0, 0, 1, 0]

        var block: CMBlockBuffer?
        try check(
            CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: bytes.count,
                flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block),
            "write a chapter")
        try check(
            CMBlockBufferReplaceDataBytes(
                with: bytes, blockBuffer: block!, offsetIntoDestination: 0,
                dataLength: bytes.count),
            "write a chapter")
        var timing = CMSampleTimingInfo(
            duration: chapter.duration, presentationTimeStamp: chapter.start,
            decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        try check(
            CMSampleBufferCreateReady(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                sampleSizeArray: &size, sampleBufferOut: &sample),
            "write a chapter")
        return readySample(sample!)
    }

    // MARK: Tags

    private static func metadata(_ tags: BookTags, _ cover: CoverArt?) -> [AVMetadataItem] {
        func item(
            _ identifier: AVMetadataIdentifier, _ value: any NSCopying & NSObjectProtocol,
            type: CFString? = nil
        ) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            item.extendedLanguageTag = "und"
            if let type { item.dataType = type as String }
            return item
        }
        let texts: [(AVMetadataIdentifier, String?)] = [
            (.iTunesMetadataSongName, tags.title),
            (.iTunesMetadataArtist, tags.artist),
            (.iTunesMetadataAlbum, tags.album),
            (.iTunesMetadataAlbumArtist, tags.albumArtist),
            (.iTunesMetadataComposer, tags.composer),
            (.iTunesMetadataUserGenre, tags.genre),
            (.iTunesMetadataReleaseDate, tags.year),
            (.iTunesMetadataUserComment, tags.comment),
            // Players read one or the other. Not `iTunesMetadataDescription`, which
            // writes an atom that none of them reads.
            (AVMetadataIdentifier("itsk/desc"), tags.description),
            (AVMetadataIdentifier("itsk/ldes"), tags.description),
            (AVMetadataIdentifier("itlk/com.apple.iTunes.publisher"), tags.publisher),
            (AVMetadataIdentifier("itlk/com.audible.asin"), tags.asin),
            // The names Audiobookshelf looks for first (server/utils/prober.js).
            (AVMetadataIdentifier("itlk/com.apple.iTunes.ISBN"), tags.isbn),
            (AVMetadataIdentifier("itlk/com.apple.iTunes.series"), tags.series),
            (AVMetadataIdentifier("itlk/com.apple.iTunes.series-part"), tags.seriesPosition),
        ]
        var items = texts.compactMap { identifier, text in
            text.map { item(identifier, $0 as NSString) }
        }
        if let cover {
            items.append(
                item(
                    .iTunesMetadataCoverArt, cover.data as NSData,
                    type: cover.format == .png
                        ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG))
        }
        return items
    }

    // MARK: Check

    /// Read the finished file back rather than trusting that it was written well.
    static func verify(_ url: URL, chapters: [Chapter], tags: BookTags, cover: CoverArt?)
        async throws
    {
        let asset = AVURLAsset(url: url)
        let actual = try await asset.load(.duration).seconds
        let found = try await EmbeddedChapter.read(asset, duration: actual)
        guard found.count == chapters.count else {
            throw ForgeError.verification(
                "it has \(found.count) chapters instead of \(chapters.count)")
        }
        for (written, read) in zip(chapters, found)
        where abs(written.start.seconds - read.range.lowerBound) > 0.01 {
            throw ForgeError.verification("chapter \"\(written.title)\" is misplaced")
        }
        let expected = chapters.last?.end.seconds ?? 0
        guard abs(actual - expected) < 0.1 else {
            throw ForgeError.verification("it lasts \(actual) s instead of \(expected) s")
        }
        let written = await SourceTags.read(url)
        guard written.trackTitle == tags.title, written.tags.artist == tags.artist else {
            throw ForgeError.verification("its title or author is missing")
        }
        guard cover == nil || written.cover != nil else {
            throw ForgeError.verification("its cover is missing")
        }
    }
}
