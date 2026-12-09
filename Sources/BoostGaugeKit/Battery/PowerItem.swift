import SwiftUI

@MainActor @Observable final class PowerModel {
    var snapshot: BatterySnapshot?
    var fans: [FanReading] = []
    /// Render samples carry their own chart history; nil draws the live one.
    var charts: ChartHistory?
    init(snapshot: BatterySnapshot? = nil, fans: [FanReading] = [], charts: ChartHistory? = nil) {
        self.snapshot = snapshot
        self.fans = fans
        self.charts = charts
    }
}

/// System power draw as a stacked "POWER / 102W" label, for people who watch watts rather than charge.
@MainActor public final class PowerItem: BoostGaugeItem {
    public let id = ItemID.power
    let model = PowerModel()
    private let settings: AppSettings
    private let charts: ChartHistory
    private let readBattery: @MainActor (_ fresh: Bool) -> BatterySnapshot?
    private let readFans: () -> [FanReading]
    private var panelOpen = false
    /// The last tick's source, "—" when every one was missing, so only a switch is logged at notice level.
    private var lastSource: String?
    private var loggedNoSource = false

    public convenience init(_ ctx: AppContext) {
        let source = FanSource()
        self.init(ctx, readFans: { source.read() })
    }

    init(_ ctx: AppContext, readBattery: @escaping @MainActor (_ fresh: Bool) -> BatterySnapshot? = { BatteryReader.read(fresh: $0) },
         readFans: @escaping () -> [FanReading]) {
        settings = ctx.settings
        charts = ctx.charts
        self.readBattery = readBattery
        self.readFans = readFans
    }

    var menuBarValue: String { PowerRows.menuBarValue(model.snapshot) }

    public var label: AnyView { AnyView(PowerLabel(model: model)) }
    public var panel: AnyView { AnyView(PowerPanel(model: model, settings: settings, charts: charts)) }

    public func tick(now: Date) {
        BatteryReader.beat = TimeInterval(settings.refreshSeconds)
        read(now: now, fresh: false)
        if panelOpen { readFansIfShown() }
    }

    /// The loop's overdue beat can land just before the wake notification and read the DarkWake's figures, so wake
    /// re-reads past the shared snapshot. Not a delta reader, so a second read moments later costs nothing.
    public func refreshAfterWake(now: Date) {
        read(now: now, fresh: true)
    }

    private func read(now: Date, fresh: Bool) {
        if let s = readBattery(fresh) {
            model.snapshot = s
            charts.recordPower(s, at: now)
            log(s)
        } else if lastSource != nil || !loggedNoSource {
            // A Mac with no battery lands here every beat, so say it once.
            loggedNoSource = true
            lastSource = nil
            Log.power.notice("tick: no internal battery source; keeping \(self.menuBarValue, privacy: .public)")
        }
    }

    /// Every beat at debug, with its source; a change of source (or to "—") at notice, so `log show` keeps it.
    private func log(_ s: BatterySnapshot) {
        let value = menuBarValue
        let source = Self.sourceDescription(s)
        let changed = source != lastSource
        lastSource = source
        if changed {
            Log.power.notice("tick: \(value, privacy: .public) (\(source, privacy: .public))")
        } else {
            Log.power.debug("tick: \(value, privacy: .public) (\(source, privacy: .public))")
        }
    }

    static func sourceDescription(_ s: BatterySnapshot) -> String {
        if let source = s.systemLoadSource { return source.rawValue }
        return s.hasTelemetry ? "every source missing; PSTR and SystemLoad not positive" : "every source missing; no PowerTelemetryData"
    }

    public func panelDidOpen() {
        panelOpen = true
        readFansIfShown()
    }

    /// Fans sit in the Power section, so they aren't read while it's hidden.
    private func readFansIfShown() {
        let fans = settings.isSectionShown(.powerPower) ? readFans() : []
        if model.fans != fans { model.fans = fans }
    }

    public func panelDidClose() {
        panelOpen = false
        model.fans = []
    }

    public func renderVariants() async -> [RenderVariant] {
        var variants = [RenderVariant("live", label: label, panel: panel)]
        for sample in BatterySamples.all {
            let m = PowerModel(snapshot: sample.snapshot, fans: BatterySamples.fans, charts: BatterySamples.powerHistory(sample.snapshot, now: ChartSamples.now))
            let panel = PowerPanel(model: m, settings: settings, charts: charts)
            // Every range for every state would triple the renders; one state shows the ranges.
            variants += sample.name == BatterySamples.all[0].name
                ? RenderVariant.eachRange(sample.name, label: AnyView(PowerLabel(model: m)), panel: panel)
                : [RenderVariant(sample.name, label: AnyView(PowerLabel(model: m)), panel: AnyView(panel.chartRender(.tenMinutes)))]
        }
        return variants
    }
}

struct PowerLabel: View {
    let model: PowerModel
    var body: some View {
        let value = PowerRows.menuBarValue(model.snapshot)
        // Whether the menu bar redrew after a tick: a tick line with no matching label line means a stuck label.
        let _ = Log.menuBar.debug("power label: \(value, privacy: .public)")
        StackedLabel(caption: "POWER", value: value, widest: "188W")
    }
}

struct PowerPanel: View {
    let model: PowerModel
    let settings: AppSettings
    let charts: ChartHistory
    var body: some View {
        PanelChrome(footer: .batterySettings) {
            PowerSection(snapshot: model.snapshot, fans: model.fans, charts: model.charts ?? charts, settings: settings,
                         showsRows: settings.isSectionShown(.powerPower), showsChart: settings.isSectionShown(.powerChart))
        }
    }
}
