import AVFoundation
import ForgeEngine
import Observation

/// Plays the book from a chapter, following the order of the plan.
@MainActor @Observable
public final class Listener {
    public private(set) var chapter: PlannedChapter.ID?
    /// Why the last one could not be heard.
    public var failure: String?
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var item: BookItem?
    @ObservationIgnored private var ending: Task<Void, Never>?
    /// Only a part of the chapter was asked for.
    @ObservationIgnored private var isStretch = false

    /// Muted for tests.
    public init(isMuted: Bool = false) { player.isMuted = isMuted }

    public var isPlaying: Bool { chapter != nil }

    /// `seconds` is how much to play from the start of the chapter, instead of going on.
    public func toggle(_ id: PlannedChapter.ID, in item: BookItem, seconds: Double? = nil) {
        if chapter == id { stop() } else { play(id, in: item, seconds: seconds) }
    }

    /// Stop whatever is playing, wherever it has got to, or else play the chapter.
    public func playOrStop(_ id: PlannedChapter.ID?, in item: BookItem?) {
        if isPlaying { stop() } else if let id, let item { play(id, in: item) }
    }

    public func play(_ id: PlannedChapter.ID, in item: BookItem, seconds: Double? = nil) {
        stop()
        guard let plan = item.plan, let planned = plan.chapters.first(where: { $0.id == id })
        else { return }
        // The files are looked up now, because the plan can change while it plays.
        var left = seconds ?? .infinity
        let pieces = planned.pieces.compactMap { piece -> (url: URL, range: Range<Double>)? in
            let length = min(piece.duration, left)
            left -= length
            guard length > 0 else { return nil }
            return plan.files.first { $0.id == piece.file && $0.audio != nil }
                .map {
                    (
                        url: $0.url,
                        range: piece.range.lowerBound..<piece.range.lowerBound + length
                    )
                }
        }
        guard !pieces.isEmpty else { return }
        self.item = item
        chapter = id
        isStretch = seconds != nil
        play(pieces[...])
    }

    private func play(_ pieces: ArraySlice<(url: URL, range: Range<Double>)>) {
        guard let piece = pieces.first else { return playNext() }
        let asset = AVURLAsset(
            url: piece.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.forwardPlaybackEndTime = CMTime(
            seconds: piece.range.upperBound, preferredTimescale: 44_100)
        player.replaceCurrentItem(with: playerItem)
        if piece.range.lowerBound > 0 {
            player.seek(
                to: CMTime(seconds: piece.range.lowerBound, preferredTimescale: 44_100),
                toleranceBefore: .zero, toleranceAfter: .zero)
        }
        status = playerItem.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let reason = item.error?.localizedDescription ?? ""
            Task { @MainActor in
                // Another may be playing by now.
                guard let self, self.player.currentItem === item else { return }
                self.stop()
                self.failure = reason
            }
        }
        player.play()
        ending = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(
                named: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem
            ).map({ _ in () }) {
                self?.play(pieces.dropFirst())
                return
            }
        }
    }

    private func playNext() {
        guard !isStretch, let item, let included = item.plan?.includedChapters,
            let index = included.firstIndex(where: { $0.id == chapter }),
            index + 1 < included.count
        else { return stop() }
        play(included[index + 1].id, in: item)
    }

    public func stop() {
        ending?.cancel()
        status = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        chapter = nil
        item = nil
    }
}
