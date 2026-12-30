import Foundation
import Testing

/// The texts of the app, read from its sources.
@Suite struct CatalogTests {
    /// The categories that Unicode gives to each language.
    private static let categories: [String: Set<String>] = [
        "en": ["one", "other"], "de": ["one", "other"],
        "es": ["one", "many", "other"], "fr": ["one", "many", "other"],
        "it": ["one", "many", "other"], "pt-BR": ["one", "many", "other"],
        "ja": ["other"], "zh-Hans": ["other"], "ko": ["other"],
    ]
    private static let languages = categories.keys.filter { $0 != "en" }.sorted()

    private typealias Object = [String: Any]

    private func strings(_ name: String) throws -> [String: Object] {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(
            path: "../../App/\(name).xcstrings")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object
        return try #require(catalog?["strings"] as? [String: Object]).filter {
            $0.value["shouldTranslate"] as? Bool != false
        }
    }

    private func localizations(_ entry: Object) -> [String: Object] {
        entry["localizations"] as? [String: Object] ?? [:]
    }

    /// Every complete text that can come out, and the plurals on the way.
    private func texts(_ node: Object, _ plurals: inout [Set<String>]) -> [String] {
        if let forms = (node["variations"] as? Object)?["plural"] as? [String: Object] {
            plurals.append(Set(forms.keys))
            return forms.values.flatMap { texts($0, &plurals) }
        }
        guard let unit = node["stringUnit"] as? Object, unit["state"] as? String == "translated",
            let value = unit["value"] as? String
        else { return [] }
        var results = [value]
        for (name, part) in node["substitutions"] as? [String: Object] ?? [:] {
            let number = part["argNum"] as? Int ?? 1
            let specifier = part["formatSpecifier"] as? String ?? ""
            let forms = texts(part, &plurals).map {
                $0.replacing("%arg", with: "%\(number)$\(specifier)")
            }
            results = results.flatMap { result in
                forms.map { result.replacing("%#@\(name)@", with: $0) }
            }
        }
        return results
    }

    /// Position and kind of each one.
    private func placeholders(_ text: String) -> [String] {
        var next = 0
        return text.matches(of: /%(?:(\d+)\$)?(#@\w+@|lld|@|arg|[a-zA-Z])/).map { match in
            next += 1
            return "\(match.1.map(String.init) ?? String(next)) \(match.2)"
        }.sorted()
    }

    @Test(arguments: ["Localizable", "InfoPlist"]) func everyLanguageIsComplete(name: String) throws
    {
        for (key, entry) in try strings(name) {
            let found = localizations(entry)
            #expect(Set(found.keys).union(["en"]) == Set(Self.categories.keys), "\(key)")
            for (language, node) in found {
                var plurals: [Set<String>] = []
                let texts = texts(node, &plurals)
                #expect(!texts.isEmpty, "\(language): \(key)")
                for text in texts {
                    #expect(!text.trimmingCharacters(in: .whitespaces).isEmpty)
                    #expect(placeholders(text) == placeholders(key), "\(language): \(text)")
                }
                #expect(
                    plurals.allSatisfy { $0 == Self.categories[language] }, "\(language): \(key)")
            }
            // What has plurals in English needs them wherever the language has them.
            var inEnglish: [Set<String>] = []
            _ = found["en"].map { texts($0, &inEnglish) }
            for (language, node) in found where Self.categories[language] != ["other"] {
                var plurals: [Set<String>] = []
                _ = texts(node, &plurals)
                #expect(inEnglish.isEmpty || !plurals.isEmpty, "\(language): \(key)")
            }
        }
    }

    @Test func theProjectDeclaresTheSameLanguages() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(
            path: "../../App/Info.plist")
        let plist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: file), format: nil)
        let declared = (plist as? Object)?["CFBundleLocalizations"] as? [String]
        #expect(declared?.sorted() == Self.categories.keys.sorted())
    }

    @Test func readyIsNotFinished() throws {
        let strings = try strings("Localizable")
        func text(_ key: String, _ language: String) -> String? {
            var plurals: [Set<String>] = []
            return strings[key].flatMap { localizations($0)[language] }
                .flatMap { texts($0, &plurals).first }
        }
        for language in Self.languages {
            let ready = try #require(text("Ready", language))
            #expect(ready != text("Finished", language), "\(language)")
            #expect(ready != text("Finished (book)", language), "\(language)")
        }
    }

    /// They are names of folders that the CLI uses too.
    @Test func theFoldersOfTheCLIKeepTheirNames() throws {
        let entry = try #require(try strings("Localizable").first { $0.key.contains("To_Convert") })
        for (language, node) in localizations(entry.value) {
            var plurals: [Set<String>] = []
            for text in texts(node, &plurals) {
                #expect(text.contains("To_Convert") && text.contains("M4B"), "\(language)")
            }
        }
        #expect(Self.languages.count == 8)
    }
}
