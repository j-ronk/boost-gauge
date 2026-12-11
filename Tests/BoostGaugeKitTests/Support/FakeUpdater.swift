@testable import BoostGaugeKit

@MainActor final class FakeUpdater: UpdaterService {
    var automaticallyChecksForUpdates: Bool
    private(set) var checks = 0

    init(automatic: Bool = true) { automaticallyChecksForUpdates = automatic }

    func checkForUpdates() { checks += 1 }
}
