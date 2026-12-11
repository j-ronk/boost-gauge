import Foundation
import Observation
import SwiftUI

/// The picker's model. It never trusts its own writes: after every attempt it re-reads what macOS reports.
@MainActor @Observable public final class EnergyModeController: EnergyModeService {
    @ObservationIgnored private let monitor: PowerSourceMonitor
    @ObservationIgnored private let client: HelperClient
    @ObservationIgnored private let daemon: DaemonService
    @ObservationIgnored private let reader: ModeReader

    private var modes: [PowerSource: EnergyMode] = [:]
    /// Each source's modes as pmset last offered them. A source not read yet borrows the newest read.
    private var support: [PowerSource: [EnergyMode]] = [:]
    private var latestSupport: [EnergyMode] = []
    /// The segment the user just picked, shown only while the helper works on it and only for that source.
    private var pending: (source: PowerSource, mode: EnergyMode)?
    /// Reads can overlap (panel open, source change, after a set); only the newest may land.
    @ObservationIgnored private var readGeneration = 0
    /// Bumped when a pick is refused, so the view can rebuild the control back onto the real mode.
    private(set) var refusals = 0

    init(source: PowerSourceMonitor, client: HelperClient, daemon: DaemonService, reader: ModeReader,
         supportRetry: Duration = .seconds(2)) {
        monitor = source
        self.client = client
        self.daemon = daemon
        self.reader = reader
        observeSource()
        // The section and its Settings rows stay hidden until this says there's something to choose, and a hidden
        // section never opens to read again, so a failed launch read tries a few more times.
        Task { [weak self] in
            for _ in 0..<3 {
                guard let self, await !self.refreshSupport() else { return }
                try? await Task.sleep(for: supportRetry)
            }
        }
    }

    public convenience init(_ ctx: AppContext) {
        self.init(source: ctx.powerSource, client: XPCHelperClient(), daemon: SMDaemonService(), reader: PmsetModeReader())
    }

    var source: PowerSource { monitor.current }

    var sourceTitle: String { source == .battery ? "Battery" : "Power Adapter" }

    public var displayedMode: EnergyMode? { modes[source] }

    /// The picker's segments, in System Settings order. Empty until the first read, and on a Mac without the feature.
    var supportedModes: [EnergyMode] { support[source] ?? latestSupport }

    public var isSupported: Bool { !supportedModes.isEmpty }

    var pickerSelection: EnergyMode? {
        if let pending, pending.source == source { return pending.mode }
        return displayedMode
    }

    public var helperStatus: HelperStatus { daemon.status }

    public func openLoginItems() {
        daemon.openLoginItems()
    }

    public func makeSection() -> AnyView {
        AnyView(EnergyModeSection(controller: self))
    }

    public func select(_ mode: EnergyMode) async {
        // A second pick while one is in flight is dropped, and the control rebuilt so it doesn't show it.
        if pending != nil {
            refusals += 1
            return
        }
        // Nothing read yet means nothing to compare against; the view disables the picker then too.
        // Only this source's own read counts: just after a plug or unplug the picker may still show the other's.
        guard let current = displayedMode, mode != current, support[source]?.contains(mode) == true else { return }
        let source = self.source
        let status = daemon.status
        guard status == .enabled else {
            // macOS 27 reports a daemon that was never registered as .notFound (.unavailable), not .notRegistered.
            if status == .notRegistered || status == .unavailable {
                do { try daemon.register() } catch {
                    energyModeLog.error("register failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            daemon.openLoginItems()
            refusals += 1
            return
        }
        pending = (source, mode)
        let ok = await client.setPowerMode(PowerModeCommand(source: source, mode: mode))
        if !ok { energyModeLog.error("helper refused \(PowerModeCommand(source: source, mode: mode).arguments, privacy: .public)") }
        await refresh()
        pending = nil
    }

    public func refresh() async {
        readGeneration += 1
        let generation = readGeneration
        let read = await reader.read()
        // An empty read means pmset failed; the last known modes are closer to the truth than nothing.
        if generation == readGeneration, !read.isEmpty { modes = read }
        await refreshSupport()
    }

    /// A failed pmset keeps what was known, so a hiccup never hides the section. False when pmset failed.
    @discardableResult func refreshSupport() async -> Bool {
        let fallback = source
        guard let read = await reader.support() else { return false }
        support[read.source ?? fallback] = read.modes
        latestSupport = read.modes
        return true
    }

    /// A plug or unplug can land with the panel closed, so re-read then rather than on the menu bar tick.
    private func observeSource() {
        withObservationTracking {
            _ = monitor.current
        } onChange: { [weak self] in
            // onChange fires before the new value is stored; hop so refresh sees it.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeSource()
                await self.refresh()
            }
        }
    }
}

/// A fixed Mac for `--render`: it reads no pmset and never reaches the helper.
public extension EnergyModeController {
    static func sample(offering offered: [EnergyMode], current: EnergyMode = .automatic) -> EnergyModeController {
        let reader = SampleModeReader(offered: offered, current: current)
        let controller = EnergyModeController(source: PowerSourceMonitor(initial: .adapter), client: SampleHelper(),
                                              daemon: SampleDaemon(), reader: reader)
        controller.modes = [.adapter: current]
        controller.support = [.adapter: offered]
        controller.latestSupport = offered
        return controller
    }
}

private struct SampleModeReader: ModeReader {
    let offered: [EnergyMode]
    let current: EnergyMode
    func read() async -> [PowerSource: EnergyMode] { [.adapter: current] }
    func support() async -> (source: PowerSource?, modes: [EnergyMode])? { (.adapter, offered) }
}

private struct SampleHelper: HelperClient {
    func setPowerMode(_ command: PowerModeCommand) async -> Bool { false }
}

private struct SampleDaemon: DaemonService {
    var status: HelperStatus { .enabled }
    func register() throws {}
    func openLoginItems() {}
}
