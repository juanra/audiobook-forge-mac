import Foundation
import Testing

@testable import ForgeModel

@Suite struct ReleaseNotesTests {
    private let text = """
        # Changelog

        ## 1.10 (2027-02-01)

        Faster.

        ### New

        - One change
          that goes on
        - **Another**

        ### Empty

        ## 1.1

        - Old

        ## 1.0
        """

    @Test func readsOneVersion() throws {
        let notes = try #require(ReleaseNotes(version: "1.10", in: text))
        #expect(notes.sections.map(\.title) == [nil, "New"])
        #expect(notes.sections[0].paragraphs == ["Faster."])
        #expect(notes.sections[1].changes == ["One change that goes on", "**Another**"])
        #expect(ReleaseNotes(version: "1.1", in: text)?.sections.first?.changes == ["Old"])
        #expect(ReleaseNotes(version: "1.0", in: text) == nil)
        #expect(ReleaseNotes(version: "2.0", in: text) == nil)
    }

    /// The window would be empty.
    @Test func theVersionOfTheAppHasNotes() throws {
        let root = URL(filePath: #filePath).appending(path: "../../..").standardized
        let project = try String(contentsOf: root.appending(path: "project.yml"), encoding: .utf8)
        let version = try #require(project.firstMatch(of: /MARKETING_VERSION: (\S+)/)?.1)
        let changelog = try String(
            contentsOf: root.appending(path: "CHANGELOG.md"), encoding: .utf8)
        #expect(ReleaseNotes(version: String(version), in: changelog) != nil)
    }
}
