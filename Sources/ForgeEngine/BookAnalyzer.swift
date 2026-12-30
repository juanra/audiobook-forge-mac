import AVFoundation
import AudioToolbox
import Synchronization

/// Where the chapters of a new book come from, when its files have none inside.
public enum PreferredChapters: String, CaseIterable, Sendable {
    case automatic, fileNames, list, none
}

/// What the user can choose about reading a folder.
public struct ReadingOptions: Sendable, Equatable {
    /// Images in the folder that are the cover, the preferred one first. With or without
    /// extension, in any case.
    public var coverNames: [String]
    /// Take the picture inside the audio files when the folder has none.
    public var usesEmbeddedCover: Bool

    public var chapters: PreferredChapters

    public init(
        coverNames: [String] = ["cover", "folder"], usesEmbeddedCover: Bool = true,
        chapters: PreferredChapters = .automatic
    ) {
        self.chapters = chapters
        self.coverNames = coverNames
        self.usesEmbeddedCover = usesEmbeddedCover
    }
}

/// Turns a folder of audio files into an editable `BookPlan`, writing nothing.
public enum BookAnalyzer {
    /// Goes up when the same files would be read better than before.
    public static let version = 2

    /// `asOneBook` joins everything found in the folder and its subfolders, even if it
    /// does not look like a single book.
    ///
    /// `folder` may also be a single audio file. `onProgress` gets the files read so
    /// far and their total.
    public static func analyze(
        folder: URL, asOneBook: Bool = false, options reading: ReadingOptions = ReadingOptions(),
        onProgress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }
    ) async throws -> BookPlan {
        let found = try BookFolder(folder, asOneBook: asOneBook)
        let read = Mutex(0)
        let sources = try await concurrentMap(found.audio, limit: 8) { url in
            let (content, chapters) = await inspect(url)
            let tags = await SourceTags.read(url)
            let title =
                chapters.count == 1 ? chapters[0].title : tags.trackTitle
            read.withLock {
                $0 += 1
                onProgress($0, found.audio.count)
            }
            return (
                file: SourceFile(id: UUID(), url: url, title: title, content: content),
                chapters: chapters, tags: tags
            )
        }

        let files = sources.map(\.file)
        var options = Self.fileOptions(files)
        // One chapter per file, however it is named.
        let wholeFiles = Dictionary(
            uniqueKeysWithValues: options[0].chapters.map { ($0.pieces[0].file, $0) })
        if sources.contains(where: { $0.chapters.count > 1 }) {
            // Files with several chapters keep them. The rest are one chapter each.
            let single = sources.filter { $0.chapters.count < 2 }.map(\.file)
            let titleOf = Dictionary(
                uniqueKeysWithValues: zip(single.map(\.id), defaultTitles(single)))
            let chapters = sources.flatMap { source in
                if let title = titleOf[source.file.id], var chapter = wholeFiles[source.file.id] {
                    chapter.title = title
                    return [chapter]
                }
                return source.chapters.map {
                    PlannedChapter(file: source.file.id, range: $0.range, title: $0.title)
                }
            }
            options.insert(ChapterOption(source: .embedded, chapters: chapters), at: 0)
        }
        let initial = options[0]

        func first(_ field: KeyPath<BookTags, String?>) -> String? {
            sources.lazy.compactMap { $0.tags.tags[keyPath: field] }.first
        }
        let folderName = ASIN.remove(
            from: folder.isFolder
                ? folder.lastPathComponent : folder.deletingPathExtension().lastPathComponent)
        var name =
            BookName(underscored: folderName)
            ?? (sources.count == 1
                ? BookName(
                    underscored: ASIN.remove(
                        from: files[0].url.deletingPathExtension().lastPathComponent)) : nil)
            ?? BookName(author: nil, title: folderName)
        var tags = BookTags()
        // Discs often carry their number in the album: "Title (Disc 1)".
        let albums = Set(sources.compactMap(\.tags.tags.album))
        tags.album = found.isDiscSet && albums.count > 1 ? nil : first(\.album)
        // The title of a file that is a whole book is the book's.
        let whole = sources.count == 1 ? sources[0].tags.trackTitle : nil
        let own = whole.flatMap { GenericTitle.isNumber($0) ? nil : $0 }
        tags.title = own ?? tags.album
        if tags.title == nil {
            tags.title = name.title
            name.used.insert(.title)
        }
        if tags.album == nil {
            tags.album = tags.title
            name.used.insert(.album)
        }
        tags.artist = first(\.artist) ?? first(\.albumArtist)
        if tags.artist == nil, let author = name.author {
            tags.artist = author
            name.used.insert(.author)
        }
        tags.albumArtist = first(\.albumArtist) ?? tags.artist
        tags.composer = first(\.composer)
        tags.genre = first(\.genre)
        tags.year = first(\.year)
        tags.comment = first(\.comment)
        tags.description = first(\.description)
        tags.publisher = first(\.publisher)
        tags.asin = first(\.asin)
        tags.isbn = first(\.isbn)
        tags.series = first(\.series)
        tags.seriesPosition = first(\.seriesPosition)
        tags.asin = tags.asin ?? asin(folder, files)
        tags.title = tags.title.map(ASIN.remove(from:))
        tags.album = tags.album.map(ASIN.remove(from:))

        var lists: [ListFile] = []
        var unusableLists: [URL] = []
        for url in found.lists {
            do { lists.append(try ListFile(contentsOf: url)) } catch { unusableLists.append(url) }
        }

        var plan = BookPlan(
            folder: folder, files: files, chapters: initial.chapters, tags: tags,
            cover: folderCover(found.covers, reading.coverNames)
                ?? (reading.usesEmbeddedCover
                    ? sources.lazy.compactMap(\.tags.cover).first : nil),
            ignoredFolders: found.ignoredFolders, options: options, source: initial.source,
            unusableLists: unusableLists)
        plan.name = name
        plan.offer(lists)
        plan.prefer(reading.chapters, lists: lists)
        return plan
    }

    /// The two ways to name one chapter per file, the preferred one first.
    private static func fileOptions(_ files: [SourceFile]) -> [ChapterOption] {
        let names = fileNames(files.map(\.url))
        let ids = files.map { _ in UUID() }
        func option(_ source: ChapterSource, _ titles: [String]) -> ChapterOption {
            ChapterOption(
                source: source,
                chapters: files.indices.map {
                    PlannedChapter(
                        id: ids[$0], file: files[$0].id,
                        range: 0..<(files[$0].audio?.duration ?? 0), title: titles[$0])
                })
        }
        let byName = option(.fileNames, names)
        guard files.contains(where: { $0.title != nil }) else { return [byName] }
        // A file without a title of its own keeps its name.
        let byTitle = option(.fileTitles, zip(files, names).map { $0.title ?? $1 })
        return hasUsefulTitles(files) ? [byTitle, byName] : [byName, byTitle]
    }

    /// The books in a folder, to analyse one by one. See `BookFolder.books`.
    public static func findBooks(in folder: URL) throws -> [URL] {
        try BookFolder.books(in: folder)
    }

    /// File names, preceded by their folder when discs repeat them.
    static func fileNames(_ urls: [URL]) -> [String] {
        let names = urls.map {
            let name = ASIN.remove(from: $0.deletingPathExtension().lastPathComponent)
            return BookName(underscored: name)?.title ?? name
        }
        if Set(names).count == names.count { return names }
        return zip(urls, names).map {
            "\($0.deletingLastPathComponent().lastPathComponent) - \($1)"
        }
    }

    /// Track titles are used only when every file has one and no two are equal.
    /// Otherwise the file names are, for the whole book: many rips repeat the book
    /// title in every file, and mixing both sources reads badly.
    private static func hasUsefulTitles(_ files: [SourceFile]) -> Bool {
        Set(files.compactMap(\.title)).count == files.count
    }

    static func defaultTitles(_ files: [SourceFile]) -> [String] {
        hasUsefulTitles(files) ? files.compactMap(\.title) : fileNames(files.map(\.url))
    }

    /// In the name of the book, or else the only one in the names of its files.
    private static func asin(_ folder: URL, _ files: [SourceFile]) -> String? {
        if let found = ASIN.find(in: folder.lastPathComponent) { return found }
        let found = Set(files.compactMap { ASIN.find(in: $0.url.lastPathComponent) })
        if found.count == 1 { return found.first }
        // A finished book is often alone in a folder that has it.
        return folder.isFolder
            ? nil : ASIN.find(in: folder.deletingLastPathComponent().lastPathComponent)
    }

    private static func folderCover(_ files: [URL], _ names: [String]) -> CoverArt? {
        for name in names.map({ $0.lowercased() }) {
            for file in files
            where [file, file.deletingPathExtension()]
                .contains(where: { $0.lastPathComponent.lowercased() == name })
                && ["jpg", "jpeg", "png"].contains(file.pathExtension.lowercased())
            {
                if let data = try? Data(contentsOf: file), let cover = CoverArt(data: data) {
                    return cover
                }
            }
        }
        return nil
    }

    private static func inspect(
        _ url: URL
    ) async -> (SourceFile.Content, [EmbeddedChapter]) {
        do {
            let audio = try AVAudioFile(forReading: url)
            let packets = try PacketFile(url: url)
            let sampleRate = audio.fileFormat.sampleRate
            let duration = Double(audio.length) / sampleRate
            guard duration > 0, duration.isPlausibleLength else {
                return (.unreadable(reason: "it contains no audio"), [])
            }

            // Some files open but cannot be decoded, so try a little of each.
            if let probe = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4096)
            {
                try audio.read(into: probe)
            }

            let codec: AudioInfo.Codec =
                switch packets.bestFormatID {
                case kAudioFormatMPEG4AAC: .aacLC
                case kAudioFormatFLAC, kAudioFormatAppleLossless, kAudioFormatLinearPCM: .lossless
                default: .lossy
                }
            let chapters = try await EmbeddedChapter.read(
                AVURLAsset(url: url), duration: duration)
            let info = AudioInfo(
                codec: codec, duration: duration, sampleRate: sampleRate,
                channels: Int(audio.fileFormat.channelCount),
                bitRate: Int(min(Double(packets.byteCount) * 8 / duration, 1e9)))
            return (.readable(info), chapters)
        } catch let error as ForgeError {
            return (.unreadable(reason: error.localizedDescription), [])
        } catch {
            return (
                .unreadable(reason: "macOS cannot decode it, error \((error as NSError).code)"), []
            )
        }
    }
}

/// Run `transform` over `items` with at most `limit` at once, keeping their order.
func concurrentMap<Item: Sendable, Result: Sendable>(
    _ items: [Item], limit: Int, _ transform: @escaping @Sendable (Item) async throws -> Result
) async throws -> [Result] {
    try await withThrowingTaskGroup(of: (Int, Result).self) { group in
        var results = [Result?](repeating: nil, count: items.count)
        var pending = items.enumerated().makeIterator()
        func startNext() {
            guard let (index, item) = pending.next() else { return }
            group.addTask {
                try Task.checkCancellation()
                return (index, try await transform(item))
            }
        }
        for _ in 0..<max(1, limit) { startNext() }
        while let (index, result) = try await group.next() {
            results[index] = result
            startNext()
        }
        return results.map { $0! }
    }
}
