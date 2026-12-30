import ForgeModel
import SwiftUI
import UniformTypeIdentifiers

/// The report of some books, on its way to a file.
struct ReportFile: FileDocument {
    static let readableContentTypes = [UTType.plainText]
    let text: String

    @MainActor init(_ books: [BookItem]) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
        text = Report.text(for: books, version: version as? String ?? "?")
    }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
