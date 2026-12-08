import Foundation

/// Fills the System figure when SystemLoad isn't positive, in the order checked on an M1 Max: the SMC's system total,
/// then the battery's own draw on battery, then the adapter's input on the adapter. Nil only when all are missing.
enum PowerFallback {
    static func apply(_ s: inout BatterySnapshot, smcTotal: () -> Double?) {
        guard s.systemLoadW == nil else { return }
        if let w = smcTotal(), w.isFinite, w > 0 {
            set(&s, w, .smc)
        } else if !s.onAC, s.amperage_mA < 0, s.voltage_mV > 0 {
            // Only while draining: on the adapter the battery current is charge going in, not the load.
            set(&s, abs(Double(s.voltage_mV) * Double(s.amperage_mA)) / 1_000_000, .battery)
        } else if s.onAC, let w = s.adapterInW {
            set(&s, w, .adapter)
        }
    }

    private static func set(_ s: inout BatterySnapshot, _ watts: Double, _ source: SystemLoadSource) {
        s.systemLoadW = watts
        s.systemLoadSource = source
    }
}
