import CryptoKit
import Foundation

/// Answers of the catalogue, kept for some time so that looking again at a book is immediate
/// and asks nothing of the service.
public struct ResponseCache: Sendable {
    let folder: URL
    let lifetime: TimeInterval

    public static let standard = ResponseCache(
        folder: URL.cachesDirectory.appending(
            path: "\(Bundle.main.bundleIdentifier ?? "audiobook-forge")/Catalogue",
            directoryHint: .isDirectory))

    public init(folder: URL, lifetime: TimeInterval = 7 * 86_400) {
        self.folder = folder
        self.lifetime = lifetime
    }

    public func lasting(_ lifetime: TimeInterval) -> ResponseCache {
        ResponseCache(folder: folder, lifetime: lifetime)
    }

    /// The name says nothing about what was searched.
    private func file(_ url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return folder.appending(path: digest.map { String(format: "%02x", $0) }.joined())
    }

    func data(for url: URL) -> Data? {
        let file = file(url)
        return isRecent(file) ? try? Data(contentsOf: file) : nil
    }

    private func isRecent(_ file: URL) -> Bool {
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        // A date in the future comes from a wrong clock.
        guard let date = values?.contentModificationDate else { return false }
        return (0..<lifetime).contains(Date.now.timeIntervalSince(date))
    }

    /// Without space for it, the only loss is having to ask again.
    func store(_ data: Data, for url: URL) {
        guard lifetime > 0 else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(url), options: .atomic)
    }

    func remove(_ url: URL) { try? FileManager.default.removeItem(at: file(url)) }

    private var files: [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]))
            ?? []
    }

    /// In bytes.
    public var size: Int {
        files.reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    public func removeExpired() {
        for file in files where !isRecent(file) { try? FileManager.default.removeItem(at: file) }
    }

    public func clear() throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }
}
