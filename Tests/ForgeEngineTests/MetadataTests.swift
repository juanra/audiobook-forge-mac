import AVFoundation
import Foundation
import Synchronization
import Testing

@testable import ForgeEngine

/// Answers from memory and remembers what it was asked.
final class FakeService: Sendable {
    private let state: Mutex<(answers: [String: [(Int, String)]], requests: [URLRequest])>
    let failure: URLError.Code?
    let pauses = Mutex<[Duration]>([])

    init(_ answers: [String: [(Int, String)]] = [:], failure: URLError.Code? = nil) {
        state = Mutex((answers, []))
        self.failure = failure
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    var source: AudnexusSource { source() }

    /// It never really waits.
    func source(cache: ResponseCache? = nil) -> AudnexusSource {
        AudnexusSource(web: web(cache: cache))
    }

    var covers: CoverCatalogue { CoverCatalogue(region: .uk, web: web()) }

    private func web(cache: ResponseCache? = nil) -> WebClient {
        WebClient(cache: cache, pause: { wait in self.pauses.withLock { $0.append(wait) } }) {
            request in
            let url = request.url!
            self.state.withLock { $0.requests.append(request) }
            if let failure = self.failure { throw URLError(failure) }
            let (status, body) = self.state.withLock { state in
                let answers = state.answers[url.path] ?? [(404, "{}")]
                if answers.count > 1 { state.answers[url.path]?.removeFirst() }
                return answers[0]
            }
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil,
                headerFields: status == 429 ? ["Retry-After": body] : nil)!
            return (Data(body.utf8), response)
        }
    }
}

private let bookJSON = """
    {"asin":"B000000001","title":"The Book","subtitle":"A Story","language":"english",
    "authors":[{"asin":"B0A","name":"Ann Author"},{"name":"Bob Writer"}],
    "narrators":[{"name":"Zoë Reader"}],"publisherName":"House","formatType":"unabridged",
    "releaseDate":"2023-08-15T00:00:00.000Z","runtimeLengthMin":2,"rating":"4.7",
    "genres":[{"name":"Fiction","type":"genre"},{"name":"Drama","type":"tag"}],
    "seriesPrimary":{"name":"Saga","position":"Book 1.5"},
    "summary":"<b>One</b> &amp; two.<br /><br />Three","image":"https://example.com/c.jpg",
    "isbn":"9780000000002"}
    """

private func plan(chapters: [Double], narrator: String? = nil) -> BookPlan {
    let file = SourceFile(
        id: UUID(), url: URL(filePath: "/a.m4b"), title: nil, content: .unreadable(reason: ""))
    var start = 0.0
    var tags = BookTags()
    tags.title = "Local: Title (Unabridged)"
    tags.artist = "Local Author"
    tags.composer = narrator
    return BookPlan(
        folder: URL(filePath: "/"), files: [file],
        chapters: chapters.enumerated().map { index, length in
            defer { start += length }
            return PlannedChapter(
                file: file.id, range: start..<start + length, title: "\(index + 1)")
        }, tags: tags, cover: nil, ignoredFolders: [])
}

@Suite struct CoverCatalogueTests {
    private func book(_ title: String, _ author: String?) -> BookPlan {
        var book = plan(chapters: [1])
        (book.tags.title, book.tags.artist) = (title, author)
        return book
    }

    /// Images are not text, so the answer that is not one shows which was asked for.
    private func asked(_ title: String, _ author: String?) async -> String? {
        let service = FakeService([
            "/search": [
                (
                    200,
                    """
                    {"results":[
                    {"collectionName":"Philip Kotler","artistName":"Philip Kotler",
                    "artworkUrl100":"https://is1.mzstatic.com/a/100x100bb.jpg"},
                    {"collectionName":"Marketing 7.0 : A Guide","artistName":"Ann & Philip Kotler",
                    "artworkUrl100":"https://is1.mzstatic.com/b/100x100bb.jpg"},
                    {"collectionName":"Elsewhere","artistName":"Kotler",
                    "artworkUrl100":"https://example.com/c/100x100bb.jpg"}]}
                    """
                )
            ],
            "/a/3000x3000bb.jpg": [(200, "a")], "/b/3000x3000bb.jpg": [(200, "b")],
        ])
        _ = try? await service.covers.apple(book(title, author))
        let first = service.requests.first?.url?.query() ?? ""
        #expect(first.contains("country=gb") && first.contains("media=audiobook"))
        return service.requests.dropFirst().first?.url?.path()
    }

    @Test func takesOnlyTheSameBookFromApple() async {
        #expect(await asked("Marketing 7.0: Another Subtitle", "P. Kotler") == "/b/3000x3000bb.jpg")
        #expect(await asked("Marketing 7.0", nil) == "/b/3000x3000bb.jpg")
        #expect(await asked("Marketing 7.0", "Someone Else") == nil)
        #expect(await asked("Marketing", "Philip Kotler") == nil)
        // An image from another place is not opened.
        #expect(await asked("Elsewhere", "Kotler") == nil)
    }

    @Test func asksLibroOnlyWithAnISBN() async throws {
        let service = FakeService(["/9780000000002_1120.jpg": [(403, "")]])
        #expect(try await service.covers.libro(isbn: "978-0000000002") == nil)
        #expect(try await service.covers.libro(isbn: "../978") == nil)
        #expect(service.requests.count == 1)
        await #expect(throws: MetadataError.offline) {
            try await FakeService(failure: .notConnectedToInternet).covers
                .libro(isbn: "9780000000002")
        }
    }
}

@Suite struct AudnexusTests {
    @Test func readsABook() async throws {
        let service = FakeService(["/books/B000000001": [(200, bookJSON)]])
        let book = try await service.source.book(id: "B000000001")
        #expect(book.authors == ["Ann Author", "Bob Writer"])
        #expect(book.narrators == ["Zoë Reader"])
        #expect(book.year == "2023")
        #expect(book.duration == 120)
        #expect(book.edition == "unabridged")
        #expect(book.genres == ["Fiction"])
        #expect(book.series == [.init(name: "Saga", position: "1.5")])
        #expect(book.description == "One & two.\n\nThree")
    }

    @Test func searchesAndSendsNothingElse() async throws {
        let service = FakeService([
            "/1.0/catalog/products": [
                (
                    200,
                    #"{"products":[{"asin":"B000000009","content_type":"Podcast"},{"asin":"B000000001","content_type":"Product"},{"asin":"B000000002"},{"asin":"B000000003"}]}"#
                )
            ],
            "/books/B000000001": [(200, bookJSON)], "/books/B000000003": [(400, "{}")],
        ])
        let results = try await service.source.search(
            MetadataQuery(title: "C++ & más", author: "Ann"))
        #expect(results.books.map(\.id) == ["B000000001"])
        #expect(results.unavailable == ["B000000002", "B000000003"])

        let search = try #require(service.requests.first)
        #expect(search.url?.host() == "api.audible.com")
        #expect(
            search.url?.query()
                == "num_results=50&response_groups=product_attrs&products_sort_by=Relevance&title=C%2B%2B%20%26%20m%C3%A1s&author=Ann"
        )
        for request in service.requests {
            #expect(
                request.allHTTPHeaderFields
                    == ["User-Agent": "audiobook-forge", "Accept-Language": "en"])
        }
    }

    @Test func tellsFailuresApart() async throws {
        await #expect(throws: MetadataError.offline) {
            try await FakeService(failure: .notConnectedToInternet).source.book(id: "B000000001")
        }
        await #expect(throws: MetadataError.unavailable(status: nil)) {
            try await FakeService(failure: .timedOut).source.book(id: "B000000001")
        }
        await #expect(throws: CancellationError.self) {
            try await FakeService(failure: .cancelled).source.book(id: "B000000001")
        }
        await #expect(throws: MetadataError.notFound(id: "B000000001")) {
            try await FakeService().source.book(id: "B000000001")
        }
        await #expect(throws: MetadataError.invalidID("../x")) {
            try await FakeService().source.book(id: "../x")
        }
        await #expect(throws: MetadataError.emptyQuery) {
            try await FakeService().source.search(MetadataQuery(title: "", author: nil))
        }
        func answer(_ status: Int, _ body: String) -> AudnexusSource {
            FakeService(["/books/B000000001": [(status, body)]]).source
        }
        await #expect(throws: MetadataError.unavailable(status: 503)) {
            try await answer(503, "").book(id: "B000000001")
        }
        await #expect(throws: MetadataError.unexpectedResponse) {
            try await answer(200, "<html>").book(id: "B000000001")
        }
        await #expect(throws: MetadataError.rateLimited(retryAfter: .seconds(60))) {
            try await answer(429, "60").book(id: "B000000001")
        }
    }

    @Test func triesAgainWithLongerWaits() async throws {
        let recovers = FakeService([
            "/books/B000000001": [(503, ""), (429, "5"), (200, bookJSON)]
        ])
        #expect(try await recovers.source.book(id: "B000000001").title == "The Book")
        #expect(recovers.pauses.withLock(\.self) == [.seconds(1), .seconds(5)])
        let insists = FakeService(["/books/B000000001": [(500, "")]])
        await #expect(throws: MetadataError.unavailable(status: 500)) {
            try await insists.source.book(id: "B000000001")
        }
        #expect(insists.requests.count == 4)
        #expect(insists.pauses.withLock(\.self) == [.seconds(1), .seconds(2), .seconds(4)])
        // These would give the same answer again.
        for service in [
            FakeService(), FakeService(failure: .notConnectedToInternet),
            FakeService(["/books/B000000001": [(403, "")]]),
        ] {
            await #expect(throws: MetadataError.self) {
                try await service.source.book(id: "B000000001")
            }
            #expect(service.requests.count == 1)
        }
    }

    @Test func keepsAnswersForAWeek() async throws {
        let fixture = try Fixture()
        let folder = fixture.root.appending(path: "cache")
        let cache = ResponseCache(folder: folder)
        let service = FakeService(["/books/B000000001": [(200, bookJSON)]])
        for _ in 1...2 {
            #expect(
                try await service.source(cache: cache).book(id: "B000000001").title == "The Book")
        }
        #expect(service.requests.count == 1)
        #expect(cache.size > 0)

        let file = try #require(
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .first)
        #expect(!file.lastPathComponent.contains("B000000001"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-8 * 86_400)],
            ofItemAtPath: file.path)
        _ = try await service.source(cache: cache).book(id: "B000000001")
        #expect(service.requests.count == 2)

        // A damaged one is asked for again, not kept for a week.
        try Data("<html>".utf8).write(to: file)
        await #expect(throws: MetadataError.unexpectedResponse) {
            try await service.source(cache: cache).book(id: "B000000001")
        }
        #expect(
            try await service.source(cache: cache).book(id: "B000000001").title == "The Book")
        try cache.clear()
        try cache.clear()
        #expect(cache.size == 0)
        // Failures are never kept.
        let missing = FakeService()
        for _ in 1...2 { _ = try? await missing.source(cache: cache).book(id: "B000000001") }
        #expect(missing.requests.count == 2)
    }
}

@Suite struct MatchTests {
    private func book() async throws -> BookMetadata {
        try await FakeService(["/books/B000000001": [(200, bookJSON)]]).source
            .book(id: "B000000001")
    }

    @Test func givesReasonsToChoose() async throws {
        let book = try await book()
        let same = plan(chapters: [60, 50], narrator: "Zoe Reader, Another").compare(with: book)
        #expect(same.durationDifference == 10)
        #expect(same.hasSameNarrator == true)
        #expect(plan(chapters: [1], narrator: "Other").compare(with: book).hasSameNarrator == false)
        #expect(plan(chapters: [1]).compare(with: book).hasSameNarrator == nil)
        #expect(plan(chapters: [1]).suggestedQuery.title == "Local")
    }

    @Test func appliesOnlyTheChosenFields() async throws {
        let book = try await book()
        var plan = plan(chapters: [60], narrator: "Local")
        plan.apply(book, fields: [.author, .description])
        #expect(plan.tags.asin == nil && plan.tags.isbn == nil)
        plan.apply(book, fields: [.asin])
        #expect(plan.tags.artist == "Ann Author, Bob Writer")
        #expect(plan.tags.title == "Local: Title (Unabridged)")
        #expect(plan.tags.composer == "Local")
        #expect(plan.tags.asin == "B000000001")
        plan.apply(book, fields: [.title])
        #expect(plan.tags.title == "The Book: A Story")
        #expect(plan.tags.album == "The Book")
        #expect(plan.tags.isbn == "9780000000002")

        // Without one, the same book keeps it and another edition does not.
        var other = book
        other.isbn = nil
        plan.apply(other, fields: [.asin])
        #expect(plan.tags.isbn == "9780000000002")
        other.id = "B000000002"
        plan.apply(other, fields: [.asin])
        #expect(plan.tags.asin == "B000000002" && plan.tags.isbn == nil)
    }

    @Test func anEmptyISBNIsNone() async throws {
        let json = bookJSON.replacing("9780000000002", with: "")
        let book = try await FakeService(["/books/B000000001": [(200, json)]]).source
            .book(id: "B000000001")
        #expect(book.isbn == nil)
    }

    @Test func readsTheIdentifiersOfOtherPrograms() async throws {
        let fixture = try Fixture()
        let file = fixture.output.deletingLastPathComponent().appending(path: "other.m4a")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plain = file.deletingLastPathComponent().appending(path: "plain.m4a")
        _ = try ffmpeg(["-f", "lavfi", "-i", "sine=duration=1", plain.path])
        let export = try #require(
            AVAssetExportSession(
                asset: AVURLAsset(url: plain), presetName: AVAssetExportPresetPassthrough))
        export.metadata = [
            ("itlk/com.apple.iTunes.AUDIBLE_ASIN", "B000000007"),
            ("itlk/com.apple.iTunes.isbn", "9780000000009"),
        ].map { name, value in
            let item = AVMutableMetadataItem()
            item.identifier = AVMetadataIdentifier(name)
            item.value = value as NSString
            return item
        }
        try await export.export(to: file, as: .m4a)
        let tags = await SourceTags.read(file).tags
        #expect(tags.asin == "B000000007" && tags.isbn == "9780000000009")
        // Or an old one would be next to the new one.
        #expect(await SourceTags.others(file).isEmpty)
    }

    @Test func leavesOnlyAuthorsAsAuthors() {
        #expect(onlyAuthors(["Cixin Liu", "Ken Liu - translator"]) == ["Cixin Liu"])
        #expect(
            onlyAuthors(["Ann Author - introduction", "Bob – editor"]) == ["Ann Author", "Bob"])
        #expect(onlyAuthors(["Jean-Paul Sartre"]) == ["Jean-Paul Sartre"])
        #expect(onlyAuthors([]).isEmpty)
    }

    @Test func writesTheCatalogueTags() async throws {
        let fixture = try Fixture()
        try fixture.track("1.mp3")
        let book = try await book()
        try await fixture.convert { $0.apply(book, fields: Set(MetadataField.allCases)) }
        let tags = await SourceTags.read(fixture.output).tags
        #expect(tags.description == book.description)
        #expect(tags.comment == book.description)
        // Checked with another reader: a wrong atom goes unnoticed otherwise.
        let seen = try ffmpeg(["-i", fixture.output.path, "-f", "null", "-"], level: "info")
        #expect(seen.contains(/\n\s+description\s+: One & two/))
        #expect(tags.publisher == "House")
        #expect(tags.asin == "B000000001")
        #expect(tags.isbn == "9780000000002")
        #expect(seen.contains(/\n\s+ISBN\s+: 9780000000002/))
        #expect(tags.composer == "Zoë Reader")
        #expect(tags.series == "Saga")
        #expect(tags.seriesPosition == "1.5")
        #expect(seen.contains(/\n\s+series\s+: Saga/))
        #expect(seen.contains(/\n\s+series-part\s+: 1.5/))
    }
}
