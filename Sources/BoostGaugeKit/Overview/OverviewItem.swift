import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One menu bar item for the whole Mac: a mini-bars glyph (one live bar per chosen stat) that opens a condensed panel of every
/// other item's headline figures. It reads nothing itself; the figures are the other items' own models.
@MainActor public final class OverviewItem: BoostGaugeItem, OverviewHost {
    public let id = ItemID.overview
    let model = OverviewModel()

    /// The panel's figures, needed only while it's open.
    static let panelSources: [ItemID] = [.cpu, .gpu, .memory, .temps, .network, .disk]

    /// The items the glyph's bars copy, needed on every beat. Battery charge comes from Overview's own read.
    static func sources(for metrics: [OverviewMetric]) -> [ItemID] {
        var seen = Set<ItemID>()
        return metrics.compactMap(\.source).filter { seen.insert($0).inserted }
    }

    private let ctx: AppContext
    private let readBattery: (_ fresh: Bool) -> BatterySnapshot?
    private var panelOpen = false
    private var battery: BatterySnapshot?
    private var watcher: ShownWatcher?
    /// Items whose panel stands in for the Overview's, counted per open panel.
    private var details: [ItemID: Int] = [:]
    private var processesShown = 0
    /// How long a source that started a fresh baseline (CPU) takes to settle its first value.
    private let settleDelay: Duration
    private var settleTask: Task<Void, Never>?
    private var glyphSourcesFed: [ItemID] = []

    public convenience init(_ ctx: AppContext) {
        self.init(ctx, readBattery: { BatteryReader.read(fresh: $0) })
    }

    init(_ ctx: AppContext, readBattery: @escaping (_ fresh: Bool) -> BatterySnapshot?,
         settleDelay: Duration = .milliseconds(650)) {
        self.ctx = ctx
        self.readBattery = readBattery
        self.settleDelay = settleDelay
        model.powerHistory = ctx.charts(.powerSystem)
        watcher = ShownWatcher(settings: ctx.settings, id: .overview) { [weak self] in self?.model.clearSparks() }
        glyphSourcesFed = glyphSources
        watchGlyph()
    }

    /// A newly chosen bar fills now rather than a beat later.
    private func watchGlyph() {
        withObservationTracking {
            _ = settings.overviewGlyphMetrics
        } onChange: { [weak self] in
            // onChange fires before the new value is stored, so read it on the next main-actor turn.
            Task { @MainActor in
                guard let self else { return }
                self.glyphDidChange()
                self.watchGlyph()
            }
        }
    }

    func glyphDidChange() {
        let before = glyphSourcesFed
        glyphSourcesFed = glyphSources
        guard settings.isShown(.overview) else { return }
        // Only sources nothing ticked this beat; the rest already have a fresh value to copy.
        let alreadyFed = Set(before + (panelOpen ? Self.panelSources : []) + ItemID.allCases.filter { details[$0, default: 0] > 0 })
        feed(glyphSourcesFed.filter { !alreadyFed.contains($0) }, now: .now)
        collect(now: .now)
        settleIfNeeded()
    }

    private var settings: AppSettings { ctx.settings }

    public var label: AnyView { AnyView(OverviewLiveLabel(model: model, settings: settings)) }

    private var glyphSources: [ItemID] { Self.sources(for: settings.overviewGlyphMetrics) }

    public var panel: AnyView {
        AnyView(OverviewLivePanel(model: model, settings: settings, host: self))
    }

    /// What `tick` feeds: the glyph's sources always; the panel's figures and any drilled-in item while it's open.
    private var fedSources: [ItemID] {
        var ids = glyphSources
        if panelOpen { ids += Self.panelSources }
        ids += ItemID.allCases.filter { details[$0, default: 0] > 0 }
        var seen = Set<ItemID>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// The scheduler ticks items in registration order and Overview registers last, so the sources in the menu bar
    /// have already ticked this beat. The rest are ticked here; a source out of the menu bar otherwise never updates.
    public func tick(now: Date) {
        glyphSourcesFed = glyphSources
        feed(fedSources, now: now)
        collect(now: now)
        settleIfNeeded()
        model.recordSparks(OverviewStyle.list.metrics.filter(isFresh))
    }

    public func panelDidOpen() {
        panelOpen = true
        // The glyph's sources ticked moments ago; a second tick now would measure a sliver of a second.
        let glyph = glyphSources
        feed(Self.panelSources.filter { !glyph.contains($0) }, now: .now)
        collect(now: .now, freshBattery: true)
        settleIfNeeded()
    }

    /// CPU's first read after a fresh baseline lands a moment after its tick (its settle read). Copy it then rather
    /// than showing "—" until the next beat. Only the copy is repeated: no source is read and no spark is added.
    private func settleIfNeeded() {
        guard model.reading.cpu == nil, ctx.scheduler.item(.cpu) is CPUItem, isFresh(.cpu) else { return }
        settleTask?.cancel()
        settleTask = Task { [weak self, settleDelay] in
            try? await Task.sleep(for: settleDelay)
            guard !Task.isCancelled, let self else { return }
            self.collect(now: .now, readsBatteryAgain: false)
        }
    }

    public func panelDidClose() {
        panelOpen = false
        model.topProcesses = nil
    }

    func panel(for id: ItemID) -> AnyView? {
        id == .overview ? nil : ctx.scheduler.item(id)?.panel
    }

    /// The item's panel is on screen in Overview's place: it hears panelDidOpen as if opened from its own slot, and
    /// Overview ticks it while it's out of the menu bar.
    func detailOpened(_ id: ItemID) {
        guard let item = ctx.scheduler.item(id) else { return }
        // Read now, rather than a beat later, unless it was ticked this beat. Delta readers would measure a sliver.
        let fed = fedSources
        details[id, default: 0] += 1
        if !fed.contains(id) && !settings.isShown(id) { item.tick(now: .now) }
        ctx.panels.opened(item)
    }

    func detailClosed(_ id: ItemID) {
        guard let count = details[id], count > 0, let item = ctx.scheduler.item(id) else { return }
        details[id] = count == 1 ? nil : count - 1
        ctx.panels.closed(item)
    }

    /// CPU's process baseline belongs to whichever panel shows the rows; start it fresh, as the CPU panel does.
    func processesShown(_ shown: Bool) {
        guard let cpu = ctx.scheduler.item(.cpu) else { return }
        if shown {
            processesShown += 1
            ctx.panels.opened(cpu)
        } else if processesShown > 0 {
            processesShown -= 1
            ctx.panels.closed(cpu)
            if processesShown == 0 { model.topProcesses = nil }
        }
    }

    /// Every three seconds while the List's open CPU row shows its processes.
    func sampleProcesses() async {
        guard processesShown > 0, let cpu = ctx.scheduler.item(.cpu) as? CPUItem else { return }
        await cpu.refreshTop()
        guard !Task.isCancelled, processesShown > 0 else { return }
        model.topProcesses = cpu.model.topProcesses
    }

    private func feed(_ ids: [ItemID], now: Date) {
        for id in ids where !settings.isShown(id) {
            ctx.scheduler.item(id)?.tick(now: now)
        }
    }

    /// Whether a row's figure was read this beat, so its sparkline only gets real samples.
    private func isFresh(_ metric: OverviewMetric) -> Bool {
        guard let source = metric.source else { return readsBattery }
        return panelOpen || settings.isShown(source) || glyphSources.contains(source)
    }

    /// Battery and Power share one reading per beat, so while either is in the menu bar this costs nothing.
    private var readsBattery: Bool {
        panelOpen || settings.isShown(.battery) || settings.isShown(.power)
            || settings.overviewGlyphMetrics.contains(.battery) || showsPowerGraph
    }

    /// Tiles' and Bars' Power graph is ten minutes deep the moment the panel opens, so its history records while
    /// closed. The List has no Power row.
    private var showsPowerGraph: Bool {
        let style = settings.overviewStyle
        return style != .list && settings.overviewMetrics(for: style).contains(.systemPower)
    }

    private func collect(now: Date, freshBattery: Bool = false, readsBatteryAgain: Bool = true) {
        if readsBattery && readsBatteryAgain {
            battery = readBattery(freshBattery)
            // Battery and Power record the same beat too; the repeat is dropped.
            if let battery { ctx.charts.recordPower(battery, at: now) }
        }
        let cpu = ctx.scheduler.item(.cpu) as? CPUItem
        var r = OverviewReading()
        r.cpu = cpu?.model.total
        r.gpu = (ctx.scheduler.item(.gpu) as? GPUItem)?.model.utilization
        r.memory = (ctx.scheduler.item(.memory) as? MemoryItem)?.model.stats
        r.temps = (ctx.scheduler.item(.temps) as? TempsItem)?.summary ?? TempSummary()
        r.network = (ctx.scheduler.item(.network) as? NetworkItem)?.rate.map { NetworkRate(up: $0.up, down: $0.down) }
        r.disk = (ctx.scheduler.item(.disk) as? DiskItem)?.capacity
        r.battery = battery
        r.systemWatts = battery?.systemLoadW
        r.temperatureUnit = settings.temperatureUnit
        r.networkUnit = settings.networkUnit
        model.update(r)
        // The cores chart only shows in the List style's open CPU row.
        if panelOpen, let cores = cpu?.model.cores { model.cores = cores }
    }

    public func renderVariants() async -> [RenderVariant] {
        // `--render` has ticked every item already; this only copies their readings.
        collect(now: .now, freshBattery: true)
        if let cores = (ctx.scheduler.item(.cpu) as? CPUItem)?.model.cores { model.cores = cores }
        let sample = Self.sampleModel()
        let sampleLabel = AnyView(OverviewLabel(model: sample, metrics: OverviewMetric.defaultGlyph))
        var variants = [RenderVariant("live", label: label, panel: AnyView(OverviewLivePanel(model: model, settings: settings, host: nil)))]
        for style in OverviewStyle.allCases {
            variants.append(RenderVariant("sample-\(style.rawValue)", label: sampleLabel,
                                          panel: AnyView(OverviewPanel(model: sample, style: style).chartRender(.tenMinutes))))
        }
        // The Power tile's other layout, graph under the figure, to compare with the default beside it.
        variants.append(RenderVariant("sample-tiles-power-below", label: sampleLabel,
                                      panel: AnyView(OverviewPanel(model: sample, style: .tiles).chartRender(.tenMinutes)
                                          .environment(\.powerTileLayout, .below))))
        // A reordered panel: Bars with its groups split goes flat; Tiles keeps Network full width mid-grid.
        let barsOrder: [OverviewMetric] = [.network, .cpu, .cpuTemp, .gpu, .gpuTemp, .memory, .battery, .systemPower]
        variants.append(RenderVariant("sample-bars-reordered", label: sampleLabel,
                                      panel: AnyView(OverviewPanel(model: sample, style: .bars, metrics: barsOrder))))
        let tilesOrder: [OverviewMetric] = [.cpu, .gpu, .network, .memory, .hottest, .battery]
        variants.append(RenderVariant("sample-tiles-reordered", label: sampleLabel,
                                      panel: AnyView(OverviewPanel(model: sample, style: .tiles, metrics: tilesOrder))))
        // Clicked through: the highlight on the row under the pointer, then the item's own panel behind a back button.
        variants.append(RenderVariant("sample-bars-hover", label: sampleLabel,
                                      panel: AnyView(OverviewPanel(model: sample, style: .bars, highlighted: .metric(.cpu)))))
        variants.append(RenderVariant("sample-list-hover", label: sampleLabel,
                                      panel: AnyView(OverviewPanel(model: sample, style: .list, highlighted: .metric(.memory)))))
        variants.append(RenderVariant("sample-tiles-hover", label: sampleLabel,
                                      panel: AnyView(OverviewPanel(model: sample, style: .tiles, highlighted: .metric(.battery)))))
        variants.append(RenderVariant("sample-bars-heading-hover", label: sampleLabel,
                                      panel: AnyView(OverviewPanel(model: sample, style: .bars, highlighted: .heading(.temperatures)))))
        for (name, metric) in Self.renderDrills {
            if let panel = panel(for: metric.item) {
                variants.append(RenderVariant("drill-\(name)", label: label, panel: AnyView(OverviewDetail(id: metric.item, panel: panel))))
            }
        }
        return variants
    }

    /// One drill per style, plus a temperature row, which opens Temperatures.
    static let renderDrills: [(String, OverviewMetric)] = [("bars-cpu", .cpu), ("list-memory", .memory),
                                                           ("tiles-battery", .battery), ("bars-gputemp", .gpuTemp)]

    /// The README's sample figures, matching the condensed mockups.
    static func sampleModel() -> OverviewModel {
        var r = OverviewReading()
        r.cpu = 29
        r.gpu = 100
        let gib = UInt64(1 << 30)
        r.memory = MemoryStats(usedBytes: UInt64(7.8 * Double(gib)), totalBytes: 16 * gib, usedPercent: 49)
        r.temps = TempSummary(cpu: 58, gpu: 54, battery: 35, hottest: 72, cpuHottest: 66)
        var battery = BatterySnapshot()
        battery.percent = 34
        battery.onAC = true
        battery.isCharging = true
        battery.minutesToFull = 114
        battery.systemLoadW = 18.2
        battery.temperatureC = 35
        r.battery = battery
        r.systemWatts = battery.systemLoadW
        r.network = NetworkRate(up: 89_000, down: 95_000)
        r.disk = DiskCapacity(name: "Macintosh HD", available: 412_000_000_000, total: 981_000_000_000)
        let model = OverviewModel(reading: r)
        model.powerHistory = ChartSamples.history(.powerSystem)
        let loads: [Double] = [60, 52, 44, 38, 34, 26, 18, 12, 6, 0]
        model.cores = loads.enumerated().map {
            CoreLoad(id: $0.offset, percent: $0.element, kind: $0.offset < 4 ? .efficiency : .performance)
        }
        model.topProcesses = [
            ProcessRow(id: 1, name: "Safari", icon: NSWorkspace.shared.icon(forFile: "/Applications/Safari.app"), percent: 12),
            ProcessRow(id: 2, name: "WindowServer", icon: NSWorkspace.shared.icon(for: .applicationBundle), percent: 6),
        ]
        let sparks: [OverviewMetric: [Double]] = [
            .cpu: [24, 28, 36, 31, 26, 30, 33, 29], .gpu: [60, 80, 95, 100, 90, 100, 100, 100],
            .memory: [46, 47, 47, 48, 48, 49, 49, 49], .hottest: [64, 66, 69, 71, 70, 72, 71, 72],
            .battery: [24, 26, 27, 29, 30, 31, 33, 34], .network: [40, 90, 60, 120, 80, 95, 70, 95],
            .disk: [5, 5, 5, 5, 5, 5, 5, 5],
        ]
        for (row, values) in sparks { model.setSparks(row, values) }
        return model
    }
}

public extension OverviewItem {
    /// The Overview item in a menu bar strip at the sample figures for `--render`: beside the other items, alone,
    /// and at one, three and six bars.
    static func renderStrips() -> [(name: String, view: AnyView)] {
        let sample = sampleModel()
        let glyph = OverviewLabel(model: sample, metrics: OverviewMetric.defaultGlyph)
        let beside = HStack(spacing: 12) {
            glyph
            StackedLabel(caption: "CPU", value: "29%", widest: "100%")
            StackedLabel(caption: "GPU", value: "100%", widest: "100%")
            StackedLabel(caption: "RAM", value: "49%", widest: "100%")
            StackedLabel(caption: "TEMP", value: "72°C", widest: "100°C")
            StackedLabel(top: "↑ 89K", bottom: "↓ 95K", widest: "↓ 999M")
            StackedLabel(caption: "SSD", value: "412G", widest: "999G")
            StackedLabel(caption: "POWER", value: "18W", widest: "188W")
            let battery = BatteryIcon.label(percent: 34, glyph: .bolt, showPercentage: true)
            Image(nsImage: battery).renderingMode(.template).frame(width: battery.size.width, height: battery.size.height)
        }
        .fixedSize()
        // One, three and the most bars, at varied levels: 29, 100, 49, 58, 72 and 34.
        let counts: [(String, [OverviewMetric])] = [
            ("glyph-1", [.cpu]), ("glyph-3", OverviewMetric.defaultGlyph),
            ("glyph-6", [.cpu, .gpu, .memory, .disk, .hottest, .battery]),
        ]
        return [("beside", AnyView(beside)), ("alone", AnyView(glyph))]
            + counts.map { ($0.0, AnyView(OverviewLabel(model: sample, metrics: $0.1))) }
    }
}
