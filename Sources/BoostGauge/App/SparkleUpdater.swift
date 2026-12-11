import AppKit
import BoostGaugeKit
import Sparkle

/// Sparkle's standard updater: a daily check, and an alert where the user confirms each install.
@MainActor final class SparkleUpdater: UpdaterService {
    private let controller: SPUStandardUpdaterController

    /// Nil when the build has no public key (a fork, or before the key exists): Sparkle would refuse to start and
    /// show an error at launch. Render runs get an updater that never starts, so Settings still shows its toggle.
    static func makeIfConfigured(bundle: Bundle = .main, start: Bool) -> SparkleUpdater? {
        let key = (bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) ?? ""
        guard !key.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return SparkleUpdater(start: start)
    }

    private init(start: Bool) {
        controller = SPUStandardUpdaterController(startingUpdater: start, updaterDelegate: nil, userDriverDelegate: nil)
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() {
        // An accessory app's windows open behind the frontmost app unless it activates first.
        NSApp.activate()
        controller.checkForUpdates(nil)
    }
}
