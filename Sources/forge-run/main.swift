import ForgeEngine
import Foundation

// Exercises the engine by hand.
let usage = """
    Usage: forge-run <book folder> [<output folder>] [options]

    Without an output folder it only shows the plan.
      --force          replace an existing book
      --jobs N         encode N files at once
      --even-volume    make every file equally loud, encoding again
      --one-book       join everything in the folder, even if it looks like several books
      --library        only list the books in the folder that are not converted
      --search         list matching books from the online catalogue
      --asin ID        take the tags and cover of that book
      --chapter-names  with --asin, also take its chapter names, or its times, if they fit
      --contents F     hear the names and look for them in an EPUB, or a folder of them
      --region R       catalogue region (us, uk, es...)
    """

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

var arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func flag(_ name: String) -> Bool {
    let isPresent = arguments.contains(name)
    arguments.removeAll { $0 == name }
    return isPresent
}
@MainActor func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name) else { return nil }
    guard index + 1 < arguments.count else { fail(usage, code: 64) }
    defer { arguments.removeSubrange(index...index + 1) }
    return arguments[index + 1]
}

let force = flag("--force")
let asOneBook = flag("--one-book")
let search = flag("--search")
let library = flag("--library")
let takeChapterNames = flag("--chapter-names")
let asin = option("--asin")
let contents = option("--contents")
var converter = BookConverter()
converter.evensVolume = flag("--even-volume")
if let jobs = option("--jobs") {
    guard let jobs = Int(jobs), jobs > 0 else { fail(usage, code: 64) }
    converter.maxConcurrentEncodes = jobs
}
guard let region = AudnexusSource.Region(rawValue: option("--region") ?? "us"),
    (1...2).contains(arguments.count), !arguments.contains(where: { $0.hasPrefix("--") })
else { fail(usage, code: 64) }

func show(_ candidate: MatchCandidate) {
    let book = candidate.book
    print("\(book.id)  \(book.title)\(book.subtitle.map { ": \($0)" } ?? "")")
    print("    by \(book.authors.joined(separator: ", "))")
    let narrator =
        switch candidate.hasSameNarrator {
        case true?: "same"
        case false?: "different"
        case nil: "unknown here"
        }
    print("    read by \(book.narrators.joined(separator: ", ")) (\(narrator))")
    let difference = candidate.durationDifference.map { String(format: "%+.1f min", $0 / 60) }
    print(
        "    length \(difference ?? "unknown"), \(book.edition ?? "edition unknown"),",
        "\(book.language ?? "language unknown"), \(book.year ?? "-"), \(book.publisher ?? "-")")
}

do {
    let clock = ContinuousClock()
    let folder = URL(filePath: arguments[0], directoryHint: .isDirectory).standardizedFileURL
    if library {
        let start = clock.now
        let scan = try LibraryScan(folder)
        for book in scan.books { print("\(book.fileCount) files  \(book.path)") }
        print(
            "\(scan.books.count) books, \(scan.unreadable.count) unreadable folders,",
            "\(clock.now - start)")
        exit(0)
    }
    var plan = try await BookAnalyzer.analyze(folder: folder, asOneBook: asOneBook)
    let source = AudnexusSource(region: region)

    if search {
        let query = plan.suggestedQuery
        print("Searching for \"\(query.title ?? "")\" by \"\(query.author ?? "")\"")
        let results = try await source.search(query)
        results.books.forEach { show(plan.compare(with: $0)) }
        if results.books.isEmpty { print("No matches") }
        if !results.unavailable.isEmpty { print("Without details: \(results.unavailable)") }
        exit(0)
    }
    if let asin {
        let book = try await source.book(id: asin)
        show(plan.compare(with: book))
        plan.apply(
            book, fields: Set(MetadataField.allCases), cover: try await source.cover(of: book))
        let list = try await source.chapters(id: asin)
        let proposal = plan.propose(list, fit: try await plan.silenceFit(for: list))
        print(
            "Catalogue chapters: \(proposal.catalogueCount), here \(proposal.bookCount),",
            String(format: "length %+.1f s,", proposal.difference),
            proposal.fit.map { "\($0.matched) of \($0.cuts.count) cuts in a pause," } ?? "",
            proposal.marks != nil ? "can be cut at its times" : "cannot be cut at its times")
        if takeChapterNames {
            if let names = proposal.names, names.differentLengths == nil {
                plan.apply(names.chapters)
            } else if let marks = proposal.marks {
                plan.apply(marks)
            }
        }
    }

    if let contents {
        var url = URL(filePath: contents)
        if url.hasDirectoryPath || url.pathExtension != "epub" {
            let editions = await BookShelf.read(url).editions(of: plan.tags)
            print("EPUBs of the book: \(editions.map(\.lastPathComponent))")
            guard let first = editions.first else { exit(1) }
            url = first
        }
        let language = Locale(identifier: "en_US")
        let heard = await SpeechReader().openings(of: plan, language: language) { _, _ in }
        if let failure = heard.failure { throw failure }
        let titles = HeardOpening.titles(heard.openings, in: language)
        let names = HeardOpening.names(
            in: try ChapterFile(contentsOf: url).entries, for: heard.openings, in: language)
        for (index, title) in titles.enumerated() {
            print("\(index + 1)  heard: \(title?.text ?? "-")\n    book:  \(names[index] ?? "-")")
        }
        exit(0)
    }

    print("\(plan.tags.title ?? "-") | \(plan.tags.artist ?? "-") | \(plan.files.count) files")
    print("Chapters from: \(plan.source)")
    for option in plan.options {
        if let list = option.list {
            print("Found \(list.urls[0].lastPathComponent): \(list.issues)")
        }
    }
    print("Cover: \(plan.cover.map { "\($0.data.count) bytes" } ?? "none")")
    for chapter in plan.chapters {
        if case .unreadable(let reason) = plan.files(of: chapter).first?.content {
            print("  UNREADABLE  \(chapter.title): \(reason)")
        } else {
            print(String(format: "  %8.1f s  ", chapter.duration) + chapter.title)
        }
    }
    for folder in plan.ignoredFolders { print("Not included: \(folder.lastPathComponent)") }
    guard arguments.count == 2 else { exit(0) }

    let start = clock.now
    let output = URL(filePath: arguments[1], directoryHint: .isDirectory)
        .appending(path: "\(folder.lastPathComponent).m4b")
    let result = try await converter.convert(plan, to: output, replacingExisting: force) { event in
        if case .stage(let stage) = event { print("\(stage)...") }
    }
    print(
        "\(result.output.path)\n\(result.chapters) chapters, \(Int(result.duration)) s,",
        result.keptOriginalAudio ? "original audio kept," : "encoded,",
        "conversion \(clock.now - start)")
    for file in result.quieter { print("Quieter than the rest: \(file.lastPathComponent)") }
} catch {
    fail("Error: \(error.localizedDescription)")
}
