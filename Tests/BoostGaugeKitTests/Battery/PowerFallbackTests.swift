import Foundation
import Testing
@testable import BoostGaugeKit

/// SystemLoad reads 0 in a DarkWake and for up to a minute after a full wake; Power then falls back rather than "—".
struct PowerFallbackTests {
    private func parsed(load: Int, external: Bool, voltage: Int = 12_000, amperage: Int = 0, powerIn: Int = 0) -> BatterySnapshot {
        BatteryParser.parse(
            iops: ["Power Source State": external ? "AC Power" : "Battery Power"],
            smartBattery: ["ExternalConnected": external, "Voltage": voltage, "InstantAmperage": amperage,
                           "PowerTelemetryData": ["SystemLoad": load, "SystemPowerIn": powerIn]],
            pack: nil)
    }

    @Test func smcLeadsEvenWhileSystemLoadIsPositive() {
        var s = parsed(load: 14_837, external: false, amperage: -2_000)
        PowerFallback.apply(&s) { 22.3 }
        #expect(s.systemLoadW == 22.3)
        #expect(s.systemLoadSource == .smc)
    }

    @Test func systemLoadIsNextWhenSMCIsMissing() {
        var s = parsed(load: 14_837, external: false, amperage: -2_000)
        PowerFallback.apply(&s) { nil }
        #expect(s.systemLoadW == 14.837)
        #expect(s.systemLoadSource == .systemLoad)
    }

    @Test func systemLoadBeatsVoltageTimesAmperage() {
        var s = parsed(load: 9_000, external: false, voltage: 12_000, amperage: -3_000)
        PowerFallback.apply(&s) { 0 }
        #expect(s.systemLoadSource == .systemLoad)
    }

    @Test func zeroSystemLoadUsesSMC() {
        var s = parsed(load: 0, external: false, amperage: -2_000)
        PowerFallback.apply(&s) { 22.26 }
        #expect(s.systemLoadW == 22.26)
        #expect(s.systemLoadSource == .smc)
    }

    @Test func onBatteryWithoutSMCUsesVoltageTimesAmperage() {
        var s = parsed(load: 0, external: false, voltage: 12_076, amperage: -1_367)
        PowerFallback.apply(&s) { nil }
        #expect(abs((s.systemLoadW ?? 0) - 16.508) < 0.001)
        #expect(s.systemLoadSource == .battery)
    }

    @Test func onAdapterWithoutSMCUsesSystemPowerIn() {
        var s = parsed(load: 0, external: true, amperage: 500, powerIn: 31_500)
        PowerFallback.apply(&s) { 0 }
        #expect(s.systemLoadW == 31.5)
        #expect(s.systemLoadSource == .adapter)
    }

    /// Charging current flows into the battery, so on the adapter V×I isn't the load.
    @Test func everySourceMissingIsNil() {
        var s = parsed(load: 0, external: true, amperage: 2_000, powerIn: 0)
        PowerFallback.apply(&s) { -1 }
        #expect(s.systemLoadW == nil)
        #expect(s.systemLoadSource == nil)
        #expect(PowerRows.menuBarValue(s) == "—")
    }

    @Test func smcIsReadEveryTime() {
        var s = parsed(load: 9_000, external: true)
        var reads = 0
        PowerFallback.apply(&s) { reads += 1; return 1 }
        #expect(reads == 1)
    }
}

struct PowerSmootherTests {
    private func snap(_ w: Double?, _ source: SystemLoadSource? = .smc) -> BatterySnapshot {
        var s = BatterySnapshot(); s.systemLoadW = w; s.systemLoadSource = source; return s
    }
    private let t0 = Date(timeIntervalSinceReferenceDate: 1000)

    @Test func firstReadIsRaw() {
        var m = PowerSmoother(); var s = snap(20)
        m.apply(&s, now: t0)
        #expect(s.systemLoadW == 20)
    }

    @Test func oneSecondBeatMovesHalfWay() {
        var m = PowerSmoother(); var a = snap(20); var b = snap(60)
        m.apply(&a, now: t0); m.apply(&b, now: t0 + 1)
        #expect(abs((b.systemLoadW ?? 0) - 40) < 0.001)
    }

    @Test func spikeIsDamped() {
        var m = PowerSmoother(); var out = 0.0
        for (i, w) in [20.0, 20, 20, 67, 20].enumerated() {
            var s = snap(w); m.apply(&s, now: t0 + Double(i)); out = s.systemLoadW ?? 0
        }
        #expect(out < 40 && out > 20)
    }

    @Test func windowScalesWithTheRefreshSetting() {
        var m = PowerSmoother(); var a = snap(20); var b = snap(60)
        m.apply(&a, now: t0, beat: 10); m.apply(&b, now: t0 + 10.5, beat: 10)
        #expect(abs((b.systemLoadW ?? 0) - 40) < 2)
    }

    @Test func aQuickExtraReadBarelyMovesIt() {
        var m = PowerSmoother(); var a = snap(20); var b = snap(60)
        m.apply(&a, now: t0); m.apply(&b, now: t0 + 0.05)
        #expect((b.systemLoadW ?? 0) < 22.5)
    }

    @Test func restartsAfterAGapOrANewSource() {
        var m = PowerSmoother(); var a = snap(20); var b = snap(60); var c = snap(30, .systemLoad); var d = snap(50, .smc)
        m.apply(&a, now: t0); m.apply(&b, now: t0 + 30)
        #expect(b.systemLoadW == 60)
        m.apply(&c, now: t0 + 31); #expect(c.systemLoadW == 30)
        m.apply(&d, now: t0 + 32); #expect(d.systemLoadW == 50)
    }

    @Test func missingFigureStaysMissingAndResets() {
        var m = PowerSmoother(); var a = snap(20); var gone = snap(nil, nil); var b = snap(60)
        m.apply(&a, now: t0); m.apply(&gone, now: t0 + 1); m.apply(&b, now: t0 + 2)
        #expect(gone.systemLoadW == nil)
        #expect(b.systemLoadW == 60)
    }
}
