import Foundation

extension BookPlan {
    /// One book with the audio of several, in order, and what was edited in each. The
    /// details and the cover are those of the first.
    public static func joined(_ plans: [BookPlan]) -> BookPlan {
        guard plans.count > 1 else { return plans[0] }
        let read: [ChapterSource] = [.embedded, .fileTitles, .fileNames]
        let options = read.filter { source in
            plans.contains { $0.options.contains { $0.source == source } }
        }.map { source in
            ChapterOption(
                source: source,
                chapters: plans.flatMap { plan in
                    let own = plan.options.first { $0.source == source }
                    // Without chapters or titles of its own, it is named after its files.
                    return (own ?? plan.options.first { $0.source == .fileNames })?.chapters ?? []
                })
        }
        let used = plans.map(\.source)
        var plan = BookPlan(
            folder: plans[0].folder, files: plans.flatMap(\.files),
            chapters: plans.flatMap(\.chapters), tags: plans[0].tags, cover: plans[0].cover,
            ignoredFolders: plans.flatMap(\.ignoredFolders), options: options,
            source: read.first(where: used.contains) ?? .fileNames)
        plan.setCover(plans[0].cover, from: plans[0].coverSource)
        plan.name = plans[0].name
        // A list in use in one of them is only seen as a change in the names.
        if !plan.options.contains(where: { $0.source == plan.source }) {
            plan.source = options[0].source
        }
        return plan
    }

    /// Of the best of its files, in bits per second.
    public var sourceBitRate: Int { files.compactMap(\.audio?.bitRate).max() ?? 0 }

    /// The same plan after its folder was moved or renamed.
    public func moved(from old: URL, to new: URL) -> BookPlan {
        let (old, new) = (old.path, new.path)
        guard old != new else { return self }
        func move(_ url: URL) -> URL {
            let path = url.path
            guard let rest = path.path(below: old) else { return url }
            return URL(
                filePath: new + rest,
                directoryHint: url.hasDirectoryPath ? .isDirectory : .notDirectory)
        }
        func move(_ source: ChapterSource) -> ChapterSource {
            if case .list(let url) = source { .list(move(url)) } else { source }
        }
        var plan = BookPlan(
            folder: move(folder),
            files: files.map {
                SourceFile(id: $0.id, url: move($0.url), title: $0.title, content: $0.content)
            },
            chapters: chapters, tags: tags, cover: cover, ignoredFolders: ignoredFolders.map(move),
            options: options.map { option in
                ChapterOption(
                    source: move(option.source), chapters: option.chapters,
                    list: option.list.map {
                        .init(
                            kind: $0.kind, urls: $0.urls.map(move), hasTitles: $0.hasTitles,
                            issues: $0.issues)
                    })
            }, source: move(source), unusableLists: unusableLists.map(move))
        plan.coverSource = coverSource
        plan.automaticSource = automaticSource.map(move)
        plan.name = name
        plan.edited = Dictionary(
            edited.map { (move($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        return plan
    }

    /// Whether the parts of a plan that was saved agree. The rest of the program relies on it.
    public var isConsistent: Bool {
        func isUnique<Item: Hashable>(_ items: [Item]) -> Bool { Set(items).count == items.count }
        let known = Set(files.map(\.id))
        let lists = [chapters] + options.map(\.chapters) + Array(edited.values)
        return isUnique(files.map(\.id)) && isUnique(options.map(\.source))
            && options.contains { $0.source == source }
            && lists.allSatisfy { list in
                isUnique(list.map(\.id))
                    && list.flatMap(\.pieces).allSatisfy {
                        known.contains($0.file) && $0.range.lowerBound.isPlausibleLength
                            && $0.range.upperBound.isPlausibleLength
                    }
            }
    }
}
