import Foundation
import Testing

@testable import ForgeModel

@MainActor
@Suite struct SettingsTests {
    /// A path keeps them out of ~/Library/Preferences.
    private let domain = FileManager.default.temporaryDirectory
        .appending(path: "forge-tests-\(UUID())/settings").path
    private var defaults: UserDefaults { UserDefaults(suiteName: domain)! }
    private let supported = ["en", "es", "pt-BR", "zh-Hans"]

    private func removeSettings() {
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(
            at: URL(filePath: domain).deletingLastPathComponent())
    }

    private var language: LanguageSetting {
        LanguageSetting(defaults, domain: domain, supported: supported)
    }

    @Test func appearanceIsKept() {
        defer { removeSettings() }
        #expect(Preferences(defaults).appearance == .system)
        Preferences(defaults).appearance = .dark
        #expect(Preferences(defaults).appearance == .dark)
        defaults.set("sepia", forKey: "appearance")
        #expect(Preferences(defaults).appearance == .system)
    }

    /// Reading the preference the usual way would give the languages of the Mac.
    @Test func withoutAChoiceItFollowsTheMac() {
        #expect(defaults.object(forKey: "AppleLanguages") != nil)
        #expect(language.chosen == nil)
        #expect(language.next.map(supported.contains) == true)
    }

    @Test func choosesALanguageAndGoesBack() {
        defer { removeSettings() }
        language.chosen = "zh-Hans"
        #expect(language.chosen == "zh-Hans")
        #expect(language.next == "zh-Hans")
        #expect(defaults.stringArray(forKey: "AppleLanguages") == ["zh-Hans"])
        language.chosen = nil
        #expect(language.chosen == nil)
        #expect(defaults.persistentDomain(forName: domain)?["AppleLanguages"] == nil)
    }

    @Test func relaunchesOnlyForAnotherLanguage() {
        defer { removeSettings() }
        let atLaunch = language
        #expect(!atLaunch.needsRelaunch)
        // The one that it already has, chosen by its name.
        atLaunch.chosen = atLaunch.next
        #expect(!atLaunch.needsRelaunch)
        atLaunch.chosen = atLaunch.next == "zh-Hans" ? "es" : "zh-Hans"
        #expect(atLaunch.needsRelaunch)
        #expect(!language.needsRelaunch)
        atLaunch.chosen = nil
        #expect(!atLaunch.needsRelaunch)
    }

    /// System Settings writes the region too.
    @Test(arguments: [
        ("es-PA", "es"), ("pt-BR", "pt-BR"), ("zh-Hans-CN", "zh-Hans"), ("en-GB", "en"),
    ])
    func understandsSystemSettings(written: String, expected: String) {
        defer { removeSettings() }
        defaults.set([written], forKey: "AppleLanguages")
        #expect(language.chosen == expected)
    }

    @Test func languagesHaveTheirOwnNames() {
        #expect(LanguageSetting.name("fr") == "Français")
        #expect(LanguageSetting.name("ja") == "日本語")
        #expect(LanguageSetting.name("pt-BR") == "Português (Brasil)")
    }
}
