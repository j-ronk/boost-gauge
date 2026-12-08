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

    @Test func positiveSystemLoadWins() {
        var s = parsed(load: 14_837, external: false, amperage: -2_000)
        PowerFallback.apply(&s) { 22.3 }
        #expect(s.systemLoadW == 14.837)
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

    @Test func smcIsNotReadWhileSystemLoadIsPositive() {
        var s = parsed(load: 9_000, external: true)
        var reads = 0
        PowerFallback.apply(&s) { reads += 1; return 1 }
        #expect(reads == 0)
    }
}
