import Observation
import Sparkle

/// The only place that talks to Sparkle. Updates come from the GitHub Releases of this repository:
/// `SUFeedURL` in Info.plist, published by `scripts/release`.
@MainActor @Observable
final class Updater {
    @ObservationIgnored private let controller: SPUStandardUpdaterController
    /// False in a debug build: a build from Xcode must not replace itself with a release.
    private(set) var started = false
    var checksAutomatically: Bool { didSet { controller.updater.automaticallyChecksForUpdates = checksAutomatically } }

    init() {
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        checksAutomatically = controller.updater.automaticallyChecksForUpdates
        #if !DEBUG
        controller.startUpdater()
        started = true
        #endif
    }

    func check() { controller.checkForUpdates(nil) }
}
