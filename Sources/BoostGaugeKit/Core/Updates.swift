import SwiftUI

/// The app's updater (Sparkle), kept behind a protocol so the kit and its tests never link it.
@MainActor public protocol UpdaterService: AnyObject {
    var automaticallyChecksForUpdates: Bool { get set }
    func checkForUpdates()
}

public extension EnvironmentValues {
    /// Set on every panel when updates are on; the footer shows its Check for Updates button only then.
    @Entry var updater: (any UpdaterService)? = nil
}
