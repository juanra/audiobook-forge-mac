import Foundation

/// The ID3v2.3 or 2.4 tag at the beginning of a file, for what AVFoundation does not give:
/// it has no `CHAP` chapters, cuts some pictures in the wrong place, and with some chapter
/// lists returns nothing at all.
///
/// The bytes are not to be trusted, so every size is checked against what there is.
struct ID3Tag {
    /// The first value of each text frame, by identifier. Comments too.
    private(set) var text: [String: String] = [:]
    private(set) var cover: CoverArt?
    private(set) var chapters: [(title: String, start: Double)] = []

    /// A cover of the largest size in use fits several times.
    static let maxSize = 32 << 20
    static let maxFrames = 20_000
    /// In bytes. Longer texts are cut.
    static let maxText = 64 << 10

    static func read(_ url: URL) -> ID3Tag? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 10), let size = size(header: [UInt8](header)),
            let body = try? file.read(upToCount: size)
        else { return nil }
        return ID3Tag([UInt8](header + body))
    }

    /// Of what follows the header. Nil when it is not a tag that can be read.
    private static func size(header: [UInt8]) -> Int? {
        guard header.count == 10, header.starts(with: Array("ID3".utf8)),
            header[3] == 3 || header[3] == 4, let size = number(header[6..<10], bits: 7),
            size <= maxSize
        else { return nil }
        return size
    }

    init?(_ bytes: [UInt8]) {
        guard let size = Self.size(header: Array(bytes.prefix(10))) else { return nil }
        let version = bytes[3]
        let flags = bytes[5]
        // A file cut short still has its first frames.
        var body = bytes[10..<min(bytes.count, 10 + size)]
        let isUnsynchronised = flags & 0x80 != 0
        if isUnsynchronised, version == 3 { body = Self.synchronised(body) }
        if flags & 0x40 != 0 {
            guard
                let length = Self.number(body.prefix(4), bits: version == 4 ? 7 : 8)
                    .map({ version == 4 ? $0 : $0 + 4 }), length >= 6, length <= body.count
            else { return nil }
            body = body.dropFirst(length)
        }

        var count = 0
        var marks: [(title: String, start: Double)] = []
        Self.frames(body, version, isUnsynchronised, &count) { id, data, count in
            switch id {
            case "CHAP":
                if let mark = Self.chapter(data, version, &count) { marks.append(mark) }
            case "APIC":
                if cover == nil { cover = Self.picture(data) }
            case "COMM":
                // Language, then a description that ends in zero.
                guard text[id] == nil, let encoding = data.first,
                    let (_, rest) = Self.terminated(data.dropFirst(4), encoding)
                else { return }
                text[id] = Self.string(rest, encoding)
            case _ where id.hasPrefix("T") && id != "TXXX":
                if text[id] == nil, let encoding = data.first {
                    text[id] = Self.string(data.dropFirst(), encoding)
                }
            default: break
            }
        }
        chapters = marks
    }

    // MARK: Frames

    private static func frames(
        _ bytes: ArraySlice<UInt8>, _ version: UInt8, _ isUnsynchronised: Bool,
        _ count: inout Int, _ body: (String, ArraySlice<UInt8>, inout Int) -> Void
    ) {
        var rest = bytes
        while rest.count > 10, let id = identifier(rest), count < maxFrames {
            count += 1
            let field = rest.dropFirst(4).prefix(4)
            guard let size = size(field, version, in: rest), size <= rest.count - 10 else { return }
            let flags = rest[rest.startIndex + 9]
            let data = rest.dropFirst(10).prefix(size)
            rest = rest.dropFirst(10 + size)
            if let data = content(data, flags, version, isUnsynchronised) { body(id, data, &count) }
        }
    }

    /// Nil in the padding, and in anything that is not a frame.
    private static func identifier(_ bytes: ArraySlice<UInt8>) -> String? {
        let name = bytes.prefix(4)
        let isName = name.allSatisfy {
            (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
        }
        return name.count == 4 && isName ? String(decoding: name, as: UTF8.self) : nil
    }

    private static func size(
        _ field: ArraySlice<UInt8>, _ version: UInt8, in frame: ArraySlice<UInt8>
    ) -> Int? {
        let plain = number(field, bits: 8)
        guard version == 4 else { return plain }
        let safe = number(field, bits: 7)
        // Some programs write plain numbers in 2.4 too. What follows tells which one it is.
        func leadsToFrame(_ size: Int?) -> Bool {
            size.map { $0 <= frame.count - 10 && identifier(frame.dropFirst(10 + $0)) != nil }
                ?? false
        }
        return safe != plain && !leadsToFrame(safe) && leadsToFrame(plain) ? plain : safe
    }

    /// Without what the flags add. Nil when it is compressed or encrypted.
    private static func content(
        _ data: ArraySlice<UInt8>, _ flags: UInt8, _ version: UInt8, _ isUnsynchronised: Bool
    ) -> ArraySlice<UInt8>? {
        if version == 3 {
            return flags & 0xC0 != 0 ? nil : data.dropFirst(flags & 0x20 != 0 ? 1 : 0)
        }
        guard flags & 0x0C == 0 else { return nil }
        let extra = (flags & 0x40 != 0 ? 1 : 0) + (flags & 0x01 != 0 ? 4 : 0)
        let data = data.dropFirst(extra)
        return isUnsynchronised || flags & 0x02 != 0 ? synchronised(data) : data
    }

    /// Without the zero that was put after each 0xFF.
    private static func synchronised(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var follows = false
        for byte in bytes {
            if !(follows && byte == 0) { result.append(byte) }
            follows = byte == 0xFF
        }
        return result[...]
    }

    /// Nil when it is not four bytes, or it has bits where a size of 7 bits per byte cannot.
    private static func number(_ bytes: ArraySlice<UInt8>, bits: Int) -> Int? {
        guard bytes.count == 4, bits == 8 || bytes.allSatisfy({ $0 < 0x80 }) else { return nil }
        return bytes.reduce(0) { $0 << bits | Int($1) }
    }

    // MARK: Contents

    private static func chapter(
        _ data: ArraySlice<UInt8>, _ version: UInt8, _ count: inout Int
    ) -> (title: String, start: Double)? {
        guard let end = data.firstIndex(of: 0) else { return nil }
        let rest = data[(end + 1)...]
        guard rest.count >= 16, let from = number(rest.prefix(4), bits: 8),
            let to = number(rest.dropFirst(4).prefix(4), bits: 8),
            // All ones is how a time is left unsaid.
            from != 0xFFFF_FFFF, to >= from
        else { return nil }
        var title = ""
        frames(rest.dropFirst(16), version, false, &count) { id, data, _ in
            if id == "TIT2", title.isEmpty, let encoding = data.first {
                title = string(data.dropFirst(), encoding) ?? ""
            }
        }
        return (title, Double(from) / 1000)
    }

    private static func picture(_ data: ArraySlice<UInt8>) -> CoverArt? {
        // Kind of image and what it shows, then a description.
        guard let encoding = data.first, let end = data.dropFirst().firstIndex(of: 0),
            let (_, image) = terminated(data[(end + 1)...].dropFirst(), encoding)
        else { return nil }
        return CoverArt(data: Data(image))
    }

    /// The text before the first zero, which takes two bytes in UTF-16, and what follows.
    private static func terminated(
        _ data: ArraySlice<UInt8>, _ encoding: UInt8
    ) -> (ArraySlice<UInt8>, ArraySlice<UInt8>)? {
        let width = encoding == 1 || encoding == 2 ? 2 : 1
        var index = data.startIndex
        while index + width <= data.endIndex {
            if data[index..<index + width].allSatisfy({ $0 == 0 }) {
                return (data[..<index], data[(index + width)...])
            }
            index += width
        }
        return nil
    }

    /// Up to the first zero: the ones after it are other values.
    private static func string(_ data: ArraySlice<UInt8>, _ encoding: UInt8) -> String? {
        // An even number, not to cut a character of UTF-16.
        let data = data.prefix(maxText)
        let bytes = terminated(data, encoding)?.0 ?? data
        let text: String? =
            switch encoding {
            case 0: String(bytes: bytes, encoding: .isoLatin1)
            // Without a mark that says otherwise, the high byte goes first.
            case 1: String(bytes: bytes, encoding: .utf16)
            case 2: String(bytes: bytes, encoding: .utf16BigEndian)
            case 3: String(decoding: bytes, as: UTF8.self)
            default: nil
            }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}
