import ForgeEngine
import ForgeModel
import ImageIO
import SwiftUI

/// The cover, or a bound book with the initials of the title.
struct CoverView: View {
    let cover: CoverArt?
    let title: String
    let initials: String
    let size: CGFloat
    @State private var image: CGImage?

    init(item: BookItem, size: CGFloat) {
        self.init(
            cover: item.plan?.cover, title: item.title, initials: item.initials, size: size)
    }

    init(cover: CoverArt?, title: String, initials: String, size: CGFloat) {
        self.cover = cover
        self.title = title
        self.initials = initials
        self.size = size
    }

    var body: some View {
        Group {
            if cover == nil {
                BoundBook(title: title, initials: initials)
            } else if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .clipShape(.rect(cornerRadius: min(size / 10, 8)))
        .frame(width: size, height: size)
        .task(id: cover?.data) {
            let thumbnail = await Self.thumbnail(cover?.data, side: size * 2)
            // A large one can end after that of the book that was chosen next.
            if !Task.isCancelled { image = thumbnail }
        }
        .accessibilityElement()
        .accessibilityLabel(cover == nil ? Text("No cover") : Text("Cover"))
    }

    /// Covers can be thousands of pixels wide, too many to scale down in every row.
    @concurrent private static func thumbnail(_ data: Data?, side: CGFloat) async -> CGImage? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// A cover with its size in pixels, to compare it with another.
struct CoverSample: View {
    /// What it is, when its source does not say it.
    let name: LocalizedStringKey?
    let cover: CoverArt?
    let source: CoverSource?
    let item: BookItem
    let size: CGFloat

    /// What only its place says, for VoiceOver.
    var facts: String {
        let pixels = cover?.pixels.map { "\($0.width.formatted()) × \($0.height.formatted())" }
        let facts = [source.map { String(localized: $0.name) }, pixels].compactMap(\.self)
        return facts.isEmpty ? String(localized: "No cover") : facts.formatted()
    }

    var body: some View {
        VStack(spacing: 3) {
            CoverView(cover: cover, title: item.title, initials: item.initials, size: size)
            if let name { Text(name).font(.caption) }
            if let source {
                Text(source.name).font(.caption)
                    .foregroundStyle(name == nil ? .primary : .secondary)
            }
            if let size = cover?.pixels {
                Text(verbatim: "\(size.width.formatted()) × \(size.height.formatted())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct BoundBook: View {
    let title: String
    let initials: String

    private static let bindings = [
        Color(red: 0.22, green: 0.18, blue: 0.42), Color(red: 0.43, green: 0.12, blue: 0.22),
        Color(red: 0.16, green: 0.24, blue: 0.43),
    ]

    var body: some View {
        // The same title always gets the same binding.
        let index = title.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.bindings.count
        GeometryReader { geometry in
            let side = geometry.size.width
            ZStack {
                Self.bindings[index]
                Cover()
                    .stroke(.white.opacity(0.95), lineWidth: side * 0.045)
                Text(verbatim: initials)
                    .font(.system(size: side * 0.3, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: side * 0.06)
            }
        }
    }

    /// The outline of the icon: rounded at the spine and open where the pages are.
    private nonisolated struct Cover: Shape {
        func path(in rect: CGRect) -> Path {
            let side = rect.width
            let (left, top, radius) = (side * 0.13, side * 0.13, side * 0.2)
            var path = Path()
            path.move(to: CGPoint(x: side, y: top))
            path.addArc(
                tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: left, y: side),
                radius: radius)
            path.addArc(
                tangent1End: CGPoint(x: left, y: side - top),
                tangent2End: CGPoint(x: side, y: side - top), radius: radius)
            path.addLine(to: CGPoint(x: side, y: side - top))
            return path
        }
    }
}
