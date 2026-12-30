import Observation
import Sparkle

/// New versions, from the feed that comes with the latest release on GitHub. Sparkle checks the
/// signature, installs them and has its own windows.
@Observable
final class Updates: NSObject, @preconcurrency SPUStandardUserDriverDelegate {
    private(set) var canCheck = false
    private(set) var lastCheck: Date?
    /// Why it cannot update itself, if so.
    private(set) var failure: String?
    /// Off until the user answers the question that Sparkle asks the second time the app opens.
    var isAutomatic = false {
        didSet {
            guard let updater, updater.automaticallyChecksForUpdates != isAutomatic else { return }
            updater.automaticallyChecksForUpdates = isAutomatic
        }
    }
    @ObservationIgnored var showNotes: () -> Void = {}
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    private var updater: SPUUpdater? { controller?.updater }

    /// Not started by the controller, which shows an alert at launch when it fails.
    func start() {
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self)
        do { try controller.updater.start() } catch {
            failure = error.localizedDescription
            return
        }
        self.controller = controller
        let refresh: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        observations = [
            controller.updater.observe(\.canCheckForUpdates) { _, _ in refresh() },
            controller.updater.observe(\.automaticallyChecksForUpdates) { _, _ in refresh() },
        ]
        refresh()
    }

    func check() { updater?.checkForUpdates() }

    private func refresh() {
        guard let updater else { return }
        canCheck = updater.canCheckForUpdates
        lastCheck = updater.lastUpdateCheckDate
        isAutomatic = updater.automaticallyChecksForUpdates
    }

    /// "Version History", when there is nothing newer.
    func standardUserDriverShowVersionHistory(for item: SUAppcastItem) { showNotes() }
}
