import Foundation
import Testing

@testable import ForgeEngine

@Suite struct ChapterSourceTests {
    private func planWithList() -> BookPlan {
        var plan = fakePlan(["/b/a.mp3", "/b/b.mp3"].map { SourceFile.fake($0) })
        plan.offer([list("#EXTINF:100,B\nb.mp3\n#EXTINF:100,A\na.mp3")])
        return plan
    }

    @Test func keepsWhatWasEditedInEachSource() {
        var plan = planWithList()
        let source = plan.source
        plan.use(.fileNames)
        plan.chapters[0].title = "Mine"
        plan.use(source)
        #expect(plan.chapters.map(\.title) == ["B", "A"])
        #expect(plan.hasEdits(in: .fileNames))
        plan.use(.fileNames)
        #expect(plan.chapters.map(\.title) == ["Mine", "b"])
        plan.discardChapterEdits()
        #expect(plan.chapters.map(\.title) == ["a", "b"])
        #expect(!plan.hasChapterEdits)
    }

    @Test func leavesOutTheSameAudio() {
        var plan = planWithList()
        plan.chapters[0].isIncluded = false
        plan.use(.fileNames)
        #expect(plan.includedChapters.map(\.title) == ["a"])
    }
}

@Suite struct ChapterProposalTests {
    private func catalogue(
        _ lengths: Double..., intro: Double = 0, outro: Double = 0, isAccurate: Bool = true
    ) -> ChapterList {
        ChapterList(
            chapters: lengths.map { .init(title: "Name \($0)", duration: $0) },
            isAccurate: isAccurate, intro: intro, outro: outro)
    }

    @Test func proposesNamesWhenTheCountsFit() throws {
        var plan = fakePlan([
            .fake("/b/1.mp3", seconds: 60), .fake("/b/2.mp3", seconds: 90),
            .fake("/b/3.mp3", seconds: 30),
        ])
        plan.chapters[1].isIncluded = false
        let good = plan.propose(catalogue(63, 30))
        #expect(good.names?.differentLengths == nil)
        #expect(good.marks == nil)
        let off = plan.propose(catalogue(30, 60)).names?.differentLengths
        #expect(off?.chapters == 2 && off?.largest == 30)
        let short = plan.propose(catalogue(95))
        #expect(short.names == nil && short.marks == nil)
        #expect(short.bookCount == 2 && short.catalogueCount == 1)
        #expect(plan.chapters.map(\.title) == ["1", "2", "3"])
        plan.apply(try #require(good.names).chapters)
        #expect(plan.source == .internet)
        #expect(plan.chapters.map(\.title) == ["Name 63.0", "2", "Name 30.0"])
        #expect(plan.includedChapters.count == 2)
        plan.use(.fileNames)
        #expect(plan.chapters.map(\.title) == ["1", "2", "3"])
    }

    @Test func cutsOneFileAtTheTimesOfTheCatalogue() throws {
        let plan = fakePlan([.fake("/b/1.mp3")])
        let marks = try #require(plan.propose(catalogue(30, 50, 21)).marks)
        #expect(marks.map(\.pieces[0].range) == [0..<30, 30..<80, 80..<100])
    }

    @Test func allowsForAMissingIntroAndOutro() throws {
        let plan = fakePlan([.fake("/b/1.mp3")])
        let proposal = plan.propose(catalogue(34, 50, 25, intro: 4, outro: 5))
        #expect(proposal.difference == 0)
        #expect(
            try #require(proposal.marks).map(\.pieces[0].range) == [0..<30, 30..<80, 80..<100])
        let onlyOutro = plan.propose(catalogue(30, 50, 25, intro: 4, outro: 5))
        #expect(onlyOutro.marks?[1].pieces[0].range.lowerBound == 30)
    }

    @Test func doesNotCutWhenTheLengthIsOther() {
        let plan = fakePlan([.fake("/b/1.mp3")])
        let proposal = plan.propose(catalogue(50, 52))
        #expect(proposal.marks == nil)
        #expect(proposal.difference == -2)
        #expect(plan.propose(catalogue(50, 50, isAccurate: false)).marks == nil)
        #expect(plan.propose(catalogue()).marks == nil)
    }

    /// A chapter may begin in one file and end in the next.
    @Test func crossesFilesAndKeepsWhatWasLeftOut() throws {
        var plan = fakePlan([
            .fake("/b/1.mp3", seconds: 50), .fake("/b/ad.mp3", seconds: 9),
            .fake("/b/2.mp3", seconds: 50),
        ])
        plan.chapters[1].isIncluded = false
        let marks = try #require(plan.propose(catalogue(30, 40, 30)).marks)
        #expect(marks.map(\.pieces.count) == [1, 2, 1, 1])
        #expect(marks[1].pieces.map(\.range) == [30..<50, 0..<20])
        #expect(marks.map(\.isIncluded) == [true, true, true, false])
    }

    @Test func cutsBetweenFilesWhenTheTimeIsNear() throws {
        let plan = fakePlan([.fake("/b/1.mp3", seconds: 50), .fake("/b/2.mp3", seconds: 50)])
        let marks = try #require(plan.propose(catalogue(20, 29, 51)).marks)
        #expect(marks.map(\.pieces.count) == [1, 1, 1])
        #expect(marks[2].pieces[0].range == 0..<50)
    }

    @Test func convertsAChapterThatCrossesFiles() async throws {
        let fixture = try Fixture()
        for i in 1...3 { try fixture.track("\(i).m4a", seconds: 6) }
        try await fixture.convert { plan in
            plan.apply(plan.propose(catalogue(3, 11, 2, 2)).marks ?? [])
        }
        let chapters = try await fixture.chapters()
        #expect(chapters.map(\.title) == ["Name 3.0", "Name 11.0", "Name 2.0", "Name 2.0"])
        #expect(zip(chapters.map(\.start), [0, 3, 14, 16]).allSatisfy { abs($0 - $1) < 0.15 })
    }
}

@Suite struct RereadTests {
    @Test func keepsTheEditsOfFilesThatAreStillThere() {
        let original = fakePlan(["/b/a.mp3", "/b/b.mp3", "/b/c.mp3"].map { SourceFile.fake($0) })
        var edited = original
        edited.tags.title = "Mine"
        edited.chapters.swapAt(0, 2)
        edited.chapters[0].title = "Third"
        edited.chapters[2].isIncluded = false
        // One went away, another appeared, and one has been repaired.
        let read = fakePlan([
            .fake("/b/a.mp3"), .fake("/b/a2.mp3"), .fake("/b/c.mp3", seconds: 120),
        ])
        let (new, losesEdits) = read.keepingEdits(of: edited, original: original)
        #expect(!losesEdits)
        #expect(new.tags.title == "Mine")
        #expect(new.chapters.map(\.title) == ["Third", "a", "a2"])
        #expect(new.chapters.map(\.isIncluded) == [true, false, true])
        #expect(new.chapters[0].duration == 120)
    }

    @Test func takesWhatIsNewWhenNothingWasEdited() {
        let original = fakePlan([.fake("/b/a.mp3")])
        let read = fakePlan([.fake("/b/a.mp3"), .fake("/b/b.mp3")])
        let (new, losesEdits) = read.keepingEdits(of: original, original: original)
        #expect(!losesEdits)
        #expect(new.chapters == read.chapters)
    }

    @Test func saysWhenMarksCannotBeKept() {
        let original = fakePlan([.fake("/b/a.mp3")])
        var edited = original
        let file = original.files[0].id
        edited.apply([
            PlannedChapter(file: file, range: 0..<50, title: "x"),
            PlannedChapter(file: file, range: 50..<100, title: "y"),
        ])
        let same = fakePlan([.fake("/b/a.mp3")]).keepingEdits(of: edited, original: original)
        #expect(!same.losesEdits)
        #expect(same.plan.chapters.map(\.title) == ["x", "y"])
        let longer = fakePlan([.fake("/b/a.mp3", seconds: 200)])
        let (new, losesEdits) = longer.keepingEdits(of: edited, original: original)
        #expect(losesEdits)
        #expect(new.chapters == longer.chapters)
    }
}
