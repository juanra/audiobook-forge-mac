import AudioToolbox
import CoreMedia
import Foundation

/// Read access to the compressed packets of an audio file.
final class PacketFile {
    let url: URL
    let description: AudioStreamBasicDescription
    let packetCount: Int64
    private let file: AudioFileID

    init(url: URL) throws {
        var opened: AudioFileID?
        try check(AudioFileOpenURL(url as CFURL, .readPermission, 0, &opened), "open", url)
        guard let file = opened else { throw ForgeError.audio("open", file: url, status: -1) }
        do {
            description = try Self.property(
                kAudioFilePropertyDataFormat, of: file, url, AudioStreamBasicDescription())
            let count = try Self.property(
                kAudioFilePropertyAudioDataPacketCount, of: file, url, UInt64(0))
            // More would not fit in any disk: the file is damaged.
            guard count < 1 << 40 else { throw ForgeError.audio("inspect", file: url, status: -1) }
            packetCount = Int64(count)
        } catch {
            AudioFileClose(file)
            throw error
        }
        self.file = file
        self.url = url
    }

    deinit { AudioFileClose(file) }

    var framesPerPacket: Int64 { Int64(description.mFramesPerPacket) }

    /// Compressed audio size, without tags or cover.
    var byteCount: UInt64 {
        (try? Self.property(kAudioFilePropertyAudioDataByteCount, of: file, url, UInt64(0))) ?? 0
    }

    /// Silent frames the encoder put before the audio.
    var primingFrames: Int64 {
        let info = try? Self.property(
            kAudioFilePropertyPacketTableInfo, of: file, url, AudioFilePacketTableInfo())
        return Int64(max(0, info?.mPrimingFrames ?? 0))
    }

    /// The richest format in the file: HE-AAC declares an AAC-LC base layer as its
    /// data format and only shows up here.
    var bestFormatID: AudioFormatID {
        var size: UInt32 = 0
        guard AudioFileGetPropertyInfo(file, kAudioFilePropertyFormatList, &size, nil) == noErr
        else { return description.mFormatID }
        let count = Int(size) / MemoryLayout<AudioFormatListItem>.stride
        guard count > 0 else { return description.mFormatID }
        var items = [AudioFormatListItem](repeating: AudioFormatListItem(), count: count)
        guard AudioFileGetProperty(file, kAudioFilePropertyFormatList, &size, &items) == noErr
        else { return description.mFormatID }
        return items[0].mASBD.mFormatID
    }

    func formatDescription() throws -> CMAudioFormatDescription {
        var size: UInt32 = 0
        var cookie = Data()
        if AudioFileGetPropertyInfo(file, kAudioFilePropertyMagicCookieData, &size, nil) == noErr,
            size > 0
        {
            cookie = Data(count: Int(size))
            let status = cookie.withUnsafeMutableBytes {
                AudioFileGetProperty(
                    file, kAudioFilePropertyMagicCookieData, &size, $0.baseAddress!)
            }
            try check(status, "read the format of", url)
        }
        var description = description
        var result: CMAudioFormatDescription?
        let status = cookie.withUnsafeBytes {
            CMAudioFormatDescriptionCreate(
                allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                magicCookieSize: $0.count, magicCookie: $0.baseAddress, extensions: nil,
                formatDescriptionOut: &result)
        }
        try check(status, "read the format of", url)
        return result!
    }

    /// Read up to `limit` packets starting at `first`, timed at `time`.
    func samples(
        from first: Int64, limit: Int, at time: CMTime, format: CMAudioFormatDescription
    ) throws -> (buffer: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>, packets: Int64) {
        let largest = Int(
            try Self.property(kAudioFilePropertyPacketSizeUpperBound, of: file, url, UInt32(0)))
        // A packet takes a few kilobytes at most. A damaged file can say gigabytes.
        guard largest <= 1 << 20 else { throw ForgeError.audio("read", file: url, status: -1) }
        var byteCount = UInt32(limit * largest)
        var count = UInt32(limit)
        var packets = [AudioStreamPacketDescription](
            repeating: AudioStreamPacketDescription(), count: limit)

        var created: CMBlockBuffer?
        try check(
            CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: Int(byteCount), blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: Int(byteCount),
                flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &created),
            "read", url)
        let block = created!
        var bytes: UnsafeMutablePointer<CChar>?
        try check(
            CMBlockBufferGetDataPointer(
                block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil,
                dataPointerOut: &bytes),
            "read", url)
        try check(
            AudioFileReadPacketData(file, false, &byteCount, &packets, first, &count, bytes),
            "read", url)
        guard count > 0 else { throw ForgeError.audio("read", file: url, status: -39) }

        var sample: CMSampleBuffer?
        try check(
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: format,
                sampleCount: CMItemCount(count), presentationTimeStamp: time,
                packetDescriptions: packets, sampleBufferOut: &sample),
            "read", url)
        return (readySample(sample!), Int64(count))
    }

    private static func property<T: BitwiseCopyable>(
        _ id: AudioFilePropertyID, of file: AudioFileID, _ url: URL, _ initial: T
    ) throws -> T {
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        try check(AudioFileGetProperty(file, id, &size, &value), "inspect", url)
        return value
    }
}

/// Wrap a sample buffer that was just created and has no other reference, which
/// the compiler cannot see through the Core Media C functions.
func readySample(_ sample: CMSampleBuffer) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent> {
    nonisolated(unsafe) let sample = sample
    return CMReadySampleBuffer(unsafeBuffer: sample)
}
