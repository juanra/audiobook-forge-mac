import Accessibility
import AppKit
import ForgeModel
import UserNotifications

/// What changes on screen and VoiceOver would not notice.
enum Spoken {
    static func say(_ text: String) {
        var words = AttributedString(text)
        words.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(words).post()
    }
}

/// Says that a long job ended, only if the user wants it and is elsewhere.
@Observable
final class Notifier: NSObject {
    enum Permission { case unknown, notAsked, denied, allowed }

    private(set) var permission = Permission.unknown
    /// It may be closed or in the Dock.
    @ObservationIgnored var showWindow: () -> Void = {}
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let center = UNUserNotificationCenter.current()

    init(preferences: Preferences) {
        self.preferences = preferences
        super.init()
        center.delegate = self
    }

    private var isOn: Bool {
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "testSilently") { return false }
        #endif
        return preferences.notifies
    }

    /// Ask macOS while the user is in front of the app. It only shows its question once.
    func ask() {
        guard isOn else { return }
        Task {
            // A refusal is not an error here: Settings shows it.
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            await refresh()
        }
    }

    /// It can change at any time in System Settings.
    func refresh() async {
        permission =
            switch await center.notificationSettings().authorizationStatus {
            case .notDetermined: .notAsked
            case .denied: .denied
            default: .allowed
            }
    }

    func announce(_ summary: BookQueue.Summary) {
        let finished = summary.done + summary.withWarnings
        let title: LocalizedStringResource =
            if summary.failed == 0 {
                "Audiobooks finished"
            } else if finished == 0 {
                "No audiobook could be finished"
            } else {
                "Some audiobooks could not be finished"
            }
        send("batch", title, String(localized: summary.text))
    }

    func announce(_ session: ListeningSession) {
        // Each one may have names to review, need its language or have failed.
        let lines = session.books.map { "\($0.item.title): \(String(localized: $0.status))" }
        send(
            "listening", session.hasNames ? "Names ready to review" : "No names were heard",
            lines.joined(separator: "\n"))
    }

    private func send(_ id: String, _ title: LocalizedStringResource, _ text: String) {
        guard !NSApp.isActive else {
            // The window says it, but VoiceOver only reads what it is on.
            Spoken.say("\(String(localized: title)). \(text)")
            return
        }
        guard isOn else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: title)
        content.body = text
        content.sound = .default
        // Without permission it is lost, and the window says the same.
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// The user is already looking at what they say.
    func clear() { center.removeAllDeliveredNotifications() }

    func openSystemSettings() {
        let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        guard let url = URL(string: "\(pane)?id=\(Bundle.main.bundleIdentifier ?? "")")
        else { return }
        NSWorkspace.shared.open(url)
    }

}

extension Notifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            NSApp.activate()
            self.showWindow()
        }
        completionHandler()
    }
}
