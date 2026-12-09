import AppKit
import Observation
import Testing
@testable import BoostGaugeKit

@MainActor
struct WakeRefreshTests {
    private func context() -> AppContext {
        AppContext(settings: AppSettings(defaults: TestDefaults().defaults), powerSource: PowerSourceMonitor(initial: .battery))
    }

    @Test func wakeRetickesShownItemsAndRebuildsLabels() {
        let ctx = context()
        let cpu = FakeItem(.cpu), gpu = FakeItem(.gpu)
        ctx.scheduler.register(cpu)
        ctx.scheduler.register(gpu)
        let center = NotificationCenter()
        ctx.watchWake(center: center)
        ctx.scheduler.fire(now: .now.addingTimeInterval(-60))
        let epoch = ctx.labelEpoch

        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(cpu.ticks == 2)
        #expect(gpu.ticks == 0)
        #expect(ctx.labelEpoch == epoch + 1)
    }

    @Test func screensDidWakeAlsoRefreshes() {
        let ctx = context()
        let cpu = FakeItem(.cpu)
        ctx.scheduler.register(cpu)
        let center = NotificationCenter()
        ctx.watchWake(center: center)
        let epoch = ctx.labelEpoch

        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(cpu.ticks == 1)
        #expect(ctx.labelEpoch == epoch + 1)
    }

    /// System wake and display wake arrive moments apart; a second tick then would give delta readers a sliver.
    @Test func wakeRightAfterABeatOnlyRebuildsLabels() {
        let ctx = context()
        let cpu = FakeItem(.cpu)
        ctx.scheduler.register(cpu)
        let now = Date.now
        ctx.scheduler.fire(now: now)
        let epoch = ctx.labelEpoch

        ctx.refreshAfterWake(now: now.addingTimeInterval(0.1), reason: "test")
        #expect(cpu.ticks == 1)
        #expect(ctx.labelEpoch == epoch + 1)
    }

    /// After a long sleep the loop's overdue beat lands right after the wake refresh; it must not tick again.
    @Test func beatRightAfterWakeIsSkipped() {
        let ctx = context()
        let cpu = FakeItem(.cpu)
        ctx.scheduler.register(cpu)
        let wake = Date.now
        ctx.refreshAfterWake(now: wake, reason: "test")
        #expect(!ctx.scheduler.fireUnlessRecent(now: wake.addingTimeInterval(0.05), interval: 1))
        #expect(ctx.scheduler.fireUnlessRecent(now: wake.addingTimeInterval(1), interval: 1))
        #expect(cpu.ticks == 2)
    }

    /// After a long sleep the loop's overdue beat lands a moment before the wake notification, so the recency guard
    /// skips the wake tick. Power still re-reads, fresh, so a DarkWake's "—" doesn't outlive the wake.
    @Test func wakeRightAfterABeatStillRereadsPower() {
        let ctx = context()
        ctx.settings.setShown(.power, true)
        var reads: [Bool] = []
        var load: Double? = nil
        let power = PowerItem(ctx, readBattery: { fresh in
            reads.append(fresh)
            var s = BatterySnapshot()
            s.systemLoadW = load
            return s
        }, readFans: { [] })
        let cpu = FakeItem(.cpu)
        ctx.scheduler.register(power)
        ctx.scheduler.register(cpu)
        let now = Date.now
        ctx.scheduler.fire(now: now)
        #expect(power.menuBarValue == "—")

        load = 35
        ctx.refreshAfterWake(now: now.addingTimeInterval(0.1), reason: "test")
        #expect(reads == [false, true])
        #expect(power.menuBarValue == "35W")
        #expect(cpu.ticks == 1)
    }

    @Test func labelEpochChangeIsObserved() {
        let ctx = context()
        var changed = false
        withObservationTracking { _ = ctx.labelEpoch } onChange: { changed = true }
        ctx.refreshAfterWake(now: .now, reason: "test")
        #expect(changed)
    }
}

/// A DarkWake can read no SystemLoad, which shows "—". The next good reading must reach the label.
@MainActor
struct PowerWakeTests {
    private func snapshot(load: Double?) -> BatterySnapshot {
        var s = BatterySnapshot()
        s.percent = 55
        s.systemLoadW = load
        return s
    }

    @Test func missingLoadThenReadingUpdatesTheLabel() {
        var next: BatterySnapshot? = snapshot(load: nil)
        let ctx = AppContext(settings: AppSettings(defaults: TestDefaults().defaults), powerSource: PowerSourceMonitor(initial: .battery))
        let item = PowerItem(ctx, readBattery: { _ in next }, readFans: { [] })

        item.tick(now: .now)
        #expect(item.menuBarValue == "—")

        var redrawn = false
        withObservationTracking { _ = PowerRows.menuBarValue(item.model.snapshot) } onChange: { redrawn = true }
        next = snapshot(load: 27.8)
        item.tick(now: .now.addingTimeInterval(1))
        #expect(redrawn)
        #expect(item.menuBarValue == "28W")
    }

    @Test func noBatterySourceKeepsTheLastReading() {
        var next: BatterySnapshot? = snapshot(load: 12.4)
        let ctx = AppContext(settings: AppSettings(defaults: TestDefaults().defaults), powerSource: PowerSourceMonitor(initial: .battery))
        let item = PowerItem(ctx, readBattery: { _ in next }, readFans: { [] })
        item.tick(now: .now)
        next = nil
        item.tick(now: .now.addingTimeInterval(1))
        #expect(item.menuBarValue == "12W")
    }

    @Test func parserNotesTelemetry() {
        let with = BatteryParser.parse(iops: [:], smartBattery: ["PowerTelemetryData": ["SystemLoad": 0]], pack: nil)
        #expect(with.hasTelemetry)
        #expect(with.systemLoadW == nil)
        #expect(!BatteryParser.parse(iops: [:], smartBattery: [:], pack: nil).hasTelemetry)
    }

    @Test func sourceDescription() {
        var s = snapshot(load: nil)
        #expect(PowerItem.sourceDescription(s) == "every source missing; no PowerTelemetryData")
        s.hasTelemetry = true
        #expect(PowerItem.sourceDescription(s) == "every source missing; PSTR and SystemLoad not positive")
        s.systemLoadW = 22.3
        s.systemLoadSource = .smc
        #expect(PowerItem.sourceDescription(s) == "SMC PSTR")
    }
}
