import Compression
import Foundation

/// Reads the table of contents of an EPUB: a ZIP archive with XML inside.
enum EPUB {
    /// The archive, and the file inside it that describes the book.
    private static func open(_ url: URL) -> (archive: Archive, package: String, manifest: Data)? {
        var package: String?
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
            let archive = Archive(data),
            let container = archive.read("META-INF/container.xml"),
            XMLReader.read(
                container,
                start: { name, attributes in
                    if name == "rootfile", package == nil { package = attributes["full-path"] }
                }),
            let package, let manifest = archive.read(package)
        else { return nil }
        return (archive, package, manifest)
    }

    /// Its title and its authors. Nil when it cannot be read or does not say the title.
    static func details(of url: URL) -> BookMetadata? {
        guard let (_, _, manifest) = open(url) else { return nil }
        var texts: [String: [String]] = [:]
        var current: (name: String, text: String)?
        let isRead = XMLReader.read(
            manifest,
            start: { name, _ in
                if ["title", "creator"].contains(name) { current = (name, "") }
            }, text: { current?.text += $0 },
            end: { name in
                if let done = current, done.name == name {
                    texts[name, default: []].append(
                        done.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    current = nil
                }
                return true
            })
        let titles = (texts["title"] ?? []).filter { !$0.isEmpty }
        guard isRead, let title = titles.first else { return nil }
        let authors = (texts["creator"] ?? []).flatMap { $0.split(separator: ";") }
            .flatMap { name -> [String] in
                // "Kotler, Philip" is the same person as "Philip Kotler".
                let parts = name.split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                return [String(name)] + (parts.count == 2 ? ["\(parts[1]) \(parts[0])"] : [])
            }
        return BookMetadata(
            id: url.path, title: title, subtitle: titles.dropFirst().first, authors: authors,
            narrators: [], series: [], genres: [])
    }

    static func contents(of url: URL) throws -> [ChapterFile.Entry] {
        guard let (archive, package, manifest) = open(url) else { throw ListError.unreadable(url) }

        // EPUB 3 has a page for it, and EPUB 2 a file of its own. Many have both.
        var page: String?
        var map: String?
        let isManifest = XMLReader.read(manifest) { name, attributes in
            guard name == "item", let path = attributes["href"] else { return }
            let properties = attributes["properties"]?.split(whereSeparator: \.isWhitespace) ?? []
            if properties.contains("nav"), page == nil { page = path }
            if attributes["media-type"] == "application/x-dtbncx+xml", map == nil { map = path }
        }
        guard isManifest else { throw ListError.unreadable(url) }

        let base = package.split(separator: "/").dropLast().map(String.init)
        for (path, isPage) in [(page, true), (map, false)] {
            guard let path = path?.removingPercentEncoding,
                let data = archive.read(resolve(path, from: base)),
                let entries = entries(in: data, isPage: isPage), !entries.isEmpty
            else { continue }
            return entries
        }
        return []
    }

    /// The titles in a page (`nav`, with `li` inside `li`) or in an NCX (`navMap`, with
    /// `navPoint` inside `navPoint`). Nil when it cannot be read or has too many.
    static func entries(in data: Data, isPage: Bool) -> [ChapterFile.Entry]? {
        let (list, item) = isPage ? ("nav", "li") : ("navMap", "navPoint")
        let labels: Set = isPage ? ["a", "span"] : ["navLabel"]
        var entries: [ChapterFile.Entry] = []
        /// Names of the open elements inside the list, which is the first of them.
        var open: [String] = []
        /// Whether each open item already has its title.
        var items: [Bool] = []
        /// The title being read, and how many elements were open around it.
        var title: (text: String, level: Int)?
        let isWhole = XMLReader.read(data) { name, attributes in
            if open.isEmpty {
                // A page has other lists, such as the one of its illustrations.
                guard name == list, entries.isEmpty,
                    !isPage || attributes["type"]?.contains("toc") == true
                else { return }
            } else if name == item {
                items.append(false)
            } else if title == nil, labels.contains(name), open.last == item, !items.last! {
                items[items.count - 1] = true
                title = ("", open.count)
            }
            open.append(name)
        } text: {
            title?.text += $0
        } end: { name in
            guard !open.isEmpty else { return true }
            open.removeLast()
            if let done = title, done.level == open.count {
                title = nil
                let text = done.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !text.isEmpty {
                    entries.append(
                        ChapterFile.Entry(title: text, start: nil, depth: items.count - 1))
                }
            } else if name == item, !open.isEmpty {
                items.removeLast()
            }
            return entries.count <= ListFile.maximumEntries
        }
        return isWhole ? entries : nil
    }

    private static func resolve(_ path: String, from base: [String]) -> String {
        var parts = base
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(String(part)) }
        }
        return parts.joined(separator: "/")
    }

    /// The parts of ZIP that EPUBs use: stored or deflated, without encryption.
    struct Archive {
        private let data: Data
        private var entries: [String: (method: Int, packed: Int, size: Int, header: Int)] = [:]
        /// A table of contents is a few hundred kilobytes at most. Only four entries are
        /// ever read, so this also bounds the total. Nothing is written to disk, and names
        /// are only looked up here, so one with `..` leads nowhere.
        private static let limit = 4 << 20

        init?(_ data: Data) {
            self.data = data
            // The directory is at the end, before a comment of up to 64 KB.
            let first = max(0, data.count - 65_557)
            guard data.count >= 22,
                let end = stride(from: data.count - 22, through: first, by: -1)
                    .first(where: { number($0, 4) == 0x0605_4B50 }),
                let count = number(end + 10, 2), var position = number(end + 16, 4)
            else { return nil }
            for _ in 0..<count {
                guard number(position, 4) == 0x0201_4B50, let method = number(position + 10, 2),
                    let packed = number(position + 20, 4), let size = number(position + 24, 4),
                    let name = number(position + 28, 2), let extra = number(position + 30, 2),
                    let comment = number(position + 32, 2), let header = number(position + 42, 4),
                    let text = bytes(position + 46, name)
                else { return nil }
                entries[String(decoding: text, as: UTF8.self)] = (method, packed, size, header)
                position += 46 + name + extra + comment
            }
        }

        private func bytes(_ position: Int, _ count: Int) -> Data? {
            guard position >= 0, count >= 0, position <= data.count - count else { return nil }
            let start = data.startIndex + position
            return data[start..<start + count]
        }

        private func number(_ position: Int, _ size: Int) -> Int? {
            bytes(position, size)?.reversed().reduce(0) { $0 << 8 | Int($1) }
        }

        func read(_ name: String) -> Data? {
            guard let entry = entries[name], entry.size <= Self.limit, entry.size > 0,
                number(entry.header, 4) == 0x0403_4B50,
                let nameLength = number(entry.header + 26, 2),
                let extraLength = number(entry.header + 28, 2),
                let packed = bytes(entry.header + 30 + nameLength + extraLength, entry.packed)
            else { return nil }
            if entry.method == 0 { return packed.count == entry.size ? Data(packed) : nil }
            guard entry.method == 8, !packed.isEmpty else { return nil }
            // One more byte than declared, to notice when there is more.
            var result = Data(count: entry.size + 1)
            let count = result.withUnsafeMutableBytes { output in
                packed.withUnsafeBytes { input in
                    compression_decode_buffer(
                        output.baseAddress!.assumingMemoryBound(to: UInt8.self), output.count,
                        input.baseAddress!.assumingMemoryBound(to: UInt8.self), packed.count, nil,
                        COMPRESSION_ZLIB)
                }
            }
            return count == entry.size ? result.prefix(count) : nil
        }
    }
}

/// Reads an XML file from anywhere in a single pass. It stops at the first entity that is
/// declared, which the parser tells before anything can use it, and at too many levels. It
/// does not tell about entities in other files, but those are never opened.
private final class XMLReader: NSObject, XMLParserDelegate {
    private let start: (String, [String: String]) -> Void
    private let text: (String) -> Void
    private let end: (String) -> Bool
    private var depth = 0
    private var isRefused = false

    /// Names come without their prefix. `end` returns whether to go on. The result is
    /// whether the whole document could be read.
    static func read(
        _ data: Data, start: @escaping (String, [String: String]) -> Void,
        text: @escaping (String) -> Void = { _ in }, end: @escaping (String) -> Bool = { _ in true }
    ) -> Bool {
        guard let data = normalised(data) else { return false }
        let reader = XMLReader(start: start, text: text, end: end)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        return parser.parse() && !reader.isRefused
    }

    private init(
        start: @escaping (String, [String: String]) -> Void, text: @escaping (String) -> Void,
        end: @escaping (String) -> Bool
    ) {
        self.start = start
        self.text = text
        self.end = end
    }

    /// The same document in UTF-8, under a declaration that says so. Its own could name an
    /// encoding in which the parser would read something else.
    static func normalised(_ data: Data) -> Data? {
        let encoding: String.Encoding =
            switch Array(data.prefix(2)) {
            case [0xFF, 0xFE], [0xFE, 0xFF]: .utf16
            case [0x3C, 0]: .utf16LittleEndian
            case [0, 0x3C]: .utf16BigEndian
            default: .utf8
            }
        guard var text = String(data: data, encoding: encoding), !text.contains("\0") else {
            return nil
        }
        if let own = text.prefixMatch(of: /\u{FEFF}?\s*<\?xml\s[^>]*>/) {
            text.removeSubrange(own.range)
        }
        guard text.firstMatch(of: /(?i)<\?xml[\s?]/) == nil else { return nil }
        // HTML has names for characters, such as `&nbsp;`, that XML does not know.
        text = text.replacing(/&(?!(?:amp|lt|gt|quot|apos);)\w+;/, with: " ")
        return Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>" + text).utf8)
    }

    private func refuse(_ parser: XMLParser) {
        isRefused = true
        parser.abortParsing()
    }

    private func local(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        depth += 1
        guard depth <= 200 else { return refuse(parser) }
        start(
            local(name),
            Dictionary(attributes.map { (local($0), $1) }, uniquingKeysWith: { first, _ in first }))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text(string) }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        text(String(decoding: block, as: UTF8.self))
    }

    func parser(
        _ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
        qualifiedName: String?
    ) {
        depth -= 1
        if !end(local(name)) { refuse(parser) }
    }

    func parser(
        _ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?
    ) { refuse(parser) }

    /// Default values would be repeated in every element.
    func parser(
        _ parser: XMLParser, foundAttributeDeclarationWithName attributeName: String,
        forElement elementName: String, type: String?, defaultValue: String?
    ) { refuse(parser) }
}
