import Foundation

extension BookPlan {
    /// This plan, just read from the folder, with what the user had changed in the
    /// previous one. `original` is the previous one as it was read. `losesEdits` when some
    /// chapters cannot be placed in the new audio and go back to how the files give them.
    public func keepingEdits(
        of previous: BookPlan, original: BookPlan
    ) -> (plan: BookPlan, losesEdits: Bool) {
        var plan = self
        var losesEdits = false

        for field in BookTags.all
        where previous.tags[keyPath: field] != original.tags[keyPath: field] {
            plan.tags[keyPath: field] = previous.tags[keyPath: field]
        }
        if previous.cover != original.cover {
            plan.setCover(previous.cover, from: previous.coverSource)
        }

        let known = plan.options.map(\.source)
        // From the internet, or a list that was chosen from another place.
        for option in previous.options where !known.contains(option.source) {
            let isRead = [.fileTitles, .fileNames, .embedded].contains(option.source)
            if !isRead, let chapters = place(option.chapters, of: previous) {
                plan.options.append(
                    ChapterOption(source: option.source, chapters: chapters, list: option.list))
            }
        }
        for (source, chapters) in previous.edited {
            if plan.options.contains(where: { $0.source == source }),
                let placed = place(chapters, of: previous)
            {
                plan.edited[source] = placed
            } else {
                losesEdits = true
            }
        }

        let isChosen = previous.source != original.source || previous.hasChapterEdits
        guard isChosen else { return (plan, losesEdits) }
        guard let option = plan.options.first(where: { $0.source == previous.source }) else {
            return (plan, true)
        }
        if !previous.hasChapterEdits {
            plan.source = option.source
            plan.chapters = option.chapters
        } else if let placed = place(previous.chapters, of: previous) {
            plan.source = option.source
            plan.chapters = placed
        } else {
            losesEdits = true
        }
        return (plan, losesEdits)
    }

    /// The same chapters on the files of this plan. Files that are gone are dropped and new
    /// ones go after the one that precedes them. Nil when a file that was divided now has
    /// another length: there is no telling where its chapters begin.
    private func place(_ chapters: [PlannedChapter], of previous: BookPlan) -> [PlannedChapter]? {
        let old = Dictionary(uniqueKeysWithValues: previous.files.map { ($0.id, $0) })
        let new = Dictionary(files.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let known = Dictionary(
            options.flatMap(\.chapters).map { ($0.pieces, $0.id) },
            uniquingKeysWith: { first, _ in first })

        var placed: [PlannedChapter] = []
        for chapter in chapters {
            var pieces: [PlannedChapter.Piece] = []
            for piece in chapter.pieces {
                guard let before = old[piece.file], let now = new[before.url] else { continue }
                let length = before.audio?.duration ?? 0
                let newLength = now.audio?.duration ?? 0
                let isWhole = piece.range.lowerBound == 0 && piece.range.upperBound == length
                if isWhole {
                    pieces.append(.init(file: now.id, range: 0..<newLength))
                } else if abs(length - newLength) < 0.01 {
                    pieces.append(
                        .init(
                            file: now.id,
                            range: piece.range.lowerBound..<min(piece.range.upperBound, newLength)))
                } else {
                    return nil
                }
            }
            guard !pieces.isEmpty else { continue }
            placed.append(
                PlannedChapter(
                    id: known[pieces] ?? chapter.id, pieces: pieces, title: chapter.title,
                    isIncluded: chapter.isIncluded))
        }

        let urls = Set(previous.files.map(\.url))
        let names = options.first { $0.source == .fileNames }?.chapters ?? []
        for (index, file) in files.enumerated() where !urls.contains(file.url) {
            guard let chapter = names.first(where: { $0.pieces[0].file == file.id }) else {
                continue
            }
            let before = Set(files[..<index].map(\.id))
            let place = placed.lastIndex { $0.pieces.contains { before.contains($0.file) } }
            placed.insert(chapter, at: place.map { $0 + 1 } ?? 0)
        }
        return placed
    }
}

extension BookTags {
    static let all: [WritableKeyPath<BookTags, String?> & Sendable] = [
        \.title, \.artist, \.album, \.albumArtist, \.composer, \.genre, \.year, \.comment,
        \.description, \.publisher, \.asin, \.isbn, \.series,
        \.seriesPosition,
    ]
}
