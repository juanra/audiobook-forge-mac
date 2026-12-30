import AVFoundation
import ForgeEngine
import Foundation

/// Why a book could not be read or converted, sorted by what the user can do about it.
public struct Failure: Sendable, Equatable, Codable {
    public enum Kind: Sendable, Equatable, Codable {
        case noAudio
        case severalBooks([String])
        case emptyDisc(String)
        case unreadable([String])
        case cutShort(String)
        case sourceMissing(String)
        case destinationMissing(String)
        case destinationNotWritable(String)
        case diskFull(String)
        case outputExists(String)
        case damagedResult
        case other
    }

    public let kind: Kind
    /// For a bug report, not for the main message.
    public let detail: String

    public init(kind: Kind, detail: String) {
        self.kind = kind
        self.detail = detail
    }

    init(_ error: any Error, destination: URL? = nil) {
        if let failure = error as? Failure {
            self = failure
            return
        }
        detail = "\(error.localizedDescription)\n\(String(reflecting: error))"
        let folder = destination?.lastPathComponent ?? ""
        switch error {
        case ForgeError.noAudioFiles: kind = .noAudio
        case ForgeError.notOneBook(_, let parts):
            kind = .severalBooks(parts.map(\.lastPathComponent))
        case ForgeError.emptyDisc(let disc): kind = .emptyDisc(disc.lastPathComponent)
        case ForgeError.unreadableTracks(let tracks):
            kind = .unreadable(tracks.map(\.url.lastPathComponent))
        case ForgeError.truncatedTrack(let url, _, _): kind = .cutShort(url.lastPathComponent)
        case ForgeError.outputExists(let url): kind = .outputExists(url.lastPathComponent)
        case ForgeError.verification: kind = .damagedResult
        case ForgeError.audio(_, _, let status) where status == ENOSPC:
            kind = .diskFull(folder)
        default: kind = Self.kind(of: error as NSError, folder: folder)
        }
    }

    /// The system reports a full or read-only disk in several ways, often nested.
    private static func kind(of error: NSError, folder: String) -> Kind {
        switch (error.domain, error.code) {
        case (NSPOSIXErrorDomain, Int(ENOSPC)), (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError),
            (AVFoundationErrorDomain, AVError.diskFull.rawValue),
            (NSOSStatusErrorDomain, Int(dskFulErr)):
            return .diskFull(folder)
        case (NSPOSIXErrorDomain, Int(EROFS)), (NSPOSIXErrorDomain, Int(EACCES)),
            (NSPOSIXErrorDomain, Int(EPERM)), (NSCocoaErrorDomain, NSFileWriteNoPermissionError),
            (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError):
            return .destinationNotWritable(folder)
        default:
            return (error.userInfo[NSUnderlyingErrorKey] as? NSError)
                .map { kind(of: $0, folder: folder) } ?? .other
        }
    }
}
