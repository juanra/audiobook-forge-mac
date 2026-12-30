import AVFoundation
import Foundation
import Testing

@testable import ForgeEngine
@testable import ForgeModel

@MainActor @Suite struct VolumeTests {
    @Test func volumeIsOffUnlessItIsAsked() async throws {
        let library = try Library()
        try library.book("Dune")
        let queue = try await library.queue()
        #expect(!queue.preferences.evensVolume)
        #expect(!queue.items[0].evensVolume && queue.items[0].keepsAudio)
    }

    /// The setting is for books that are encoded anyway. In the others the user decides.
    @Test func theSettingNeverCostsTheOriginalAudio() async throws {
        let library = try Library()
        try library.book("Dune")
        library.defaults.set(true, forKey: "evensVolume")
        let queue = try await library.queue { job, _ in
            #expect(job.evensVolume)
            return ConversionResult(
                output: job.output, chapters: 2, duration: 2, keptOriginalAudio: false,
                quieter: [job.plan.files[1].url])
        }
        let item = queue.items[0]
        #expect(!item.evensVolume && item.keepsAudio)
        library.group { item.setEvensVolume(true, library.undo) }
        #expect(item.evensVolume && !item.keepsAudio && item.couldKeepAudio)
        library.undo.undo()
        #expect(!item.evensVolume && item.volumeChoice == nil)
        library.undo.redo()
        #expect(item.evensVolume)
        queue.setDestination(library.output)
        queue.convertReady()
        try await until { !queue.isConverting }
        #expect(item.finished?.quieter == ["2.m4a"])
        #expect(Report.text(for: [item], version: "1").contains("Quieter than the rest: 2.m4a"))
    }

    @Test func theSettingIsForBooksThatAreEncoded() async throws {
        let library = try Library()
        let folder = library.books.appending(path: "Dune")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = try AVAudioFile(
            forWriting: folder.appending(path: "1.flac"),
            settings: [
                AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100.0,
                AVNumberOfChannelsKey: 1,
            ])
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100)!
        buffer.frameLength = 44_100
        try file.write(from: buffer)
        file.close()
        library.defaults.set(true, forKey: "evensVolume")
        let queue = try await library.relaunch()
        await queue.add([library.books])
        try await until { queue.items(in: .analysing).isEmpty }
        #expect(queue.items[0].evensVolume)
        // It is of the moment when the book was added.
        queue.preferences.evensVolume = false
        #expect(queue.items[0].evensVolume)
        queue.items[0].setEvensVolume(false, nil)
        #expect(queue.save())
        let again = try await library.relaunch()
        #expect(!again.items[0].evensVolume && again.items[0].evensByDefault)
    }
}
