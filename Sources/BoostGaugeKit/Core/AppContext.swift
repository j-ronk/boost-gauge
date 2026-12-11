import AppKit
import Foundation
import Observation
import SwiftUI

/// Shared state each track plugs into from `Registry`. Optional features stay nil until their slot is filled.
@MainActor @Observable public final class AppContext {
    public let settings: AppSettings
    public let scheduler: Scheduler
    public let powerSource: PowerSourceMonitor
    public let slots: MenuBarSlots
    public let panels = PanelPresence()
    /// Every panel chart's recorded history.
    public let charts = ChartHistory()
    public var energyMode: (any EnergyModeService)?
    /// Nil when the build has no update key, which hides every update control.
    public var updater: (any UpdaterService)?
    public var settingsView: AnyView = AnyView(Text("Boost Gauge").padding())
    public var onLaunch: (() -> Void)?
    public var onReopen: (() -> Void)?
    /// Every menu bar label takes this as its identity, so bumping it rebuilds them all. After a wake a label could
    /// keep showing what it drew in a DarkWake.
    public private(set) var labelEpoch = 0
    @ObservationIgnored private var wakeObservers: [NSObjectProtocol] = []

    public init(settings: AppSettings, powerSource: PowerSourceMonitor) {
        self.settings = settings
        self.scheduler = Scheduler(settings: settings)
        self.powerSource = powerSource
        self.slots = MenuBarSlots(settings: settings)
    }

    public convenience init() {
        self.init(settings: AppSettings(), powerSource: PowerSourceMonitor())
    }

    /// Re-ticks the shown items and rebuilds every label on system and display wake.
    public func watchWake(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        for observer in wakeObservers { center.removeObserver(observer) }
        wakeObservers = [(NSWorkspace.didWakeNotification, "system wake"), (NSWorkspace.screensDidWakeNotification, "display wake")]
            .map { name, reason in
                // NSWorkspace posts on the main thread, so handle it in the same turn rather than a queue hop later.
                center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    if Thread.isMainThread {
                        MainActor.assumeIsolated { self?.refreshAfterWake(now: .now, reason: reason) }
                    } else {
                        Task { @MainActor in self?.refreshAfterWake(now: .now, reason: reason) }
                    }
                }
            }
    }

    func refreshAfterWake(now: Date, reason: String) {
        let ticked = scheduler.fireOnWake(now: now)
        labelEpoch &+= 1
        let what = ticked ? "ticked true" : "ticked false (beat just ran), opt-in items re-read"
        Log.menuBar.notice("\(reason, privacy: .public): \(what, privacy: .public), labels rebuilt (epoch \(self.labelEpoch, privacy: .public))")
    }
}
