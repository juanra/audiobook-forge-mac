import ForgeEngine
import ForgeModel
import SwiftUI

/// The cover of the book and those of the places that have one, to choose with all in sight.
struct BetterCover: View {
    let state: AppState
    let item: BookItem
    @State private var places: [Place] = []
    @State private var chosen: CoverSource?
    @State private var attempt = 0
    @Environment(\.dismiss) private var dismiss

    private struct Place: Identifiable {
        enum Answer {
            case waiting, none
            case found(CoverArt)
            case failed(LocalizedStringResource)
        }
        let id: CoverSource
        var answer = Answer.waiting

        var cover: CoverArt? { if case .found(let cover) = answer { cover } else { nil } }
        var isWaiting: Bool { if case .waiting = answer { true } else { false } }
        var hasFailed: Bool { if case .failed = answer { true } else { false } }
    }

    private var current: CoverArt? { item.plan?.cover }
    private var isWaiting: Bool { places.contains(where: \.isWaiting) }
    private var cover: CoverArt? { places.first { $0.id == chosen }?.cover }

    var body: some View {
        VStack(spacing: 14) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(162), alignment: .top), count: 2),
                spacing: 12
            ) {
                CoverSample(
                    name: "Now", cover: current, source: item.coverSource, item: item, size: 150
                )
                .padding(6)
                ForEach(places) { cell($0) }
            }
            Text(advice).foregroundStyle(.secondary).multilineTextAlignment(.center)
            // On its own line: the three do not fit in some languages.
            if !isWaiting, places.contains(where: \.hasFailed) {
                Button("Try Again") { attempt += 1 }
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use This Cover") {
                    guard let cover, let chosen else { return }
                    _ = item.setCover(cover.data, from: chosen, state.undo)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!item.isEditable || cover == nil || cover == current)
            }
        }
        .padding(16)
        .frame(width: 366)
        .task(id: attempt) { await load() }
    }

    private var advice: LocalizedStringResource {
        if isWaiting { return "Looking for covers…" }
        if places.allSatisfy({ $0.cover == nil }) { return "No other cover was found." }
        if best == nil { return "None is larger than the one of the book." }
        return "Click the one you want."
    }

    /// The largest one, if it is larger than the one of the book.
    private var best: Place? {
        func area(_ cover: CoverArt?) -> Int { cover?.pixels.map { $0.width * $0.height } ?? 0 }
        return places.filter { area($0.cover) > area(current) }
            .max { area($0.cover) < area($1.cover) }
    }

    @ViewBuilder private func cell(_ place: Place) -> some View {
        if let cover = place.cover {
            Button {
                chosen = place.id
            } label: {
                CoverSample(name: nil, cover: cover, source: place.id, item: item, size: 150)
                    .padding(6)
                    .background {
                        if chosen == place.id {
                            RoundedRectangle(cornerRadius: 12).fill(.selection.opacity(0.25))
                            RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 2)
                        }
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(chosen == place.id ? .isSelected : [])
        } else {
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                    .frame(width: 150, height: 150)
                    .overlay {
                        switch place.answer {
                        case .waiting: ProgressView().controlSize(.small)
                        case .failed(let problem): note(problem)
                        default: note("It does not have this book")
                        }
                    }
                Text(place.id.name).font(.caption)
            }
            .padding(6)
            .accessibilityElement(children: .combine)
        }
    }

    private func note(_ text: LocalizedStringResource) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .padding(10)
    }

    /// All at once, so that a slow or broken one does not hold the others.
    private func load() async {
        // Those that answered stay as they are when the others are tried again.
        let known = places.filter { !$0.hasFailed && !$0.isWaiting }
        places = state.queue.coverSources(for: item).map { source in
            known.first { $0.id == source } ?? Place(id: source)
        }
        await withTaskGroup { group in
            for place in places where place.isWaiting {
                group.addTask { (place.id, await answer(of: place.id)) }
            }
            for await (id, answer) in group {
                guard !Task.isCancelled, let index = places.firstIndex(where: { $0.id == id })
                else { return }
                places[index].answer = answer
            }
        }
        guard !Task.isCancelled else { return }
        if chosen == nil { chosen = best?.id }
        let name = places.first { $0.id == chosen }.map { String(localized: $0.id.name) }
        Spoken.say(
            [String(localized: advice), name.map { String(localized: "Chosen: \($0)") }]
                .compactMap(\.self).joined(separator: " "))
    }

    private func answer(of source: CoverSource) async -> Place.Answer {
        do {
            let cover = try await state.queue.onlineCover(from: source, for: item)
            return cover.map { .found($0) } ?? .none
        } catch MetadataError.notFound, MetadataError.invalidID {
            return .none
        } catch {
            return .failed((error as? MetadataError)?.title ?? "The cover could not be loaded")
        }
    }
}
