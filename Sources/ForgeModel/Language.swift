import Foundation

public enum Appearance: String, CaseIterable, Sendable {
    case system, light, dark
}

/// The language of the interface, kept where System Settings keeps it for each app.
public struct LanguageSetting {
    private static let key = "AppleLanguages"
    private let defaults: UserDefaults
    private let domain: String
    private let supported: [String]
    /// What the settings said when this was made, which must be at launch.
    private var atLaunch: String?

    /// - Parameter domain: Where `defaults` writes. Reading it apart is what tells the
    ///   choice for this app from the languages of the Mac.
    public init(_ defaults: UserDefaults, domain: String, supported: [String]) {
        self.defaults = defaults
        self.domain = domain
        self.supported = supported
        atLaunch = next
    }

    /// One of the supported languages, or nil to follow the Mac.
    public var chosen: String? {
        get { best(for: defaults.persistentDomain(forName: domain)?[Self.key]) }
        nonmutating set {
            if let newValue {
                defaults.set([newValue], forKey: Self.key)
            } else {
                defaults.removeObject(forKey: Self.key)
            }
        }
    }

    /// What the app will use the next time it opens.
    public var next: String? {
        chosen
            ?? best(
                for: defaults.persistentDomain(forName: UserDefaults.globalDomain)?[Self.key])
            ?? supported.first
    }

    /// The app runs in a language and has been asked for another one.
    public var needsRelaunch: Bool { next != atLaunch }

    /// The Mac may ask for "es-PA" where the app has "es".
    private func best(for languages: Any?) -> String? {
        guard let languages = languages as? [String], !languages.isEmpty else { return nil }
        return Bundle.preferredLocalizations(from: supported, forPreferences: languages).first
    }

    /// Each language under its own name, as in System Settings.
    public static func name(_ language: String) -> String {
        let locale = Locale(identifier: language)
        let name = locale.localizedString(forIdentifier: language) ?? language
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }
}
