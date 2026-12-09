import Foundation

/// Picks the System figure. The SMC's PSTR moves on every read, while SystemLoad holds one value for tens of seconds
/// (22559 for 12 straight 1 s reads on an M1 Max), so PSTR leads. Then SystemLoad, the battery's own draw on battery,
/// and the adapter's input on the adapter. Nil only when all are missing.
enum PowerFallback {
    static func apply(_ s: inout BatterySnapshot, smcTotal: () -> Double?) {
        if let w = smcTotal(), w.isFinite, w > 0 {
            set(&s, w, .smc)
        } else if s.systemLoadW != nil {
            return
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

/// PSTR is instantaneous and spiky (12.7 to 66.9 W within seconds), so the menu bar number and the chart get a
/// time-weighted EMA with a 3-beat window (alpha 0.5 per beat, whatever the Refresh setting). Weighting by elapsed time keeps an extra read
/// (panel open, wake) from counting as a full beat. It restarts after a gap or a change of source, so a wake or a
/// plug doesn't blend with a figure from another moment or meaning.
struct PowerSmoother {
    static func tau(beat: TimeInterval) -> TimeInterval { max(beat, 1) / log(2.0) }
    static func maxGap(beat: TimeInterval) -> TimeInterval { max(10, 3 * beat) }

    private var value: Double?
    private var source: SystemLoadSource?
    private var at: Date?

    mutating func apply(_ s: inout BatterySnapshot, now: Date, beat: TimeInterval = 1) {
        guard let raw = s.systemLoadW, let src = s.systemLoadSource else { value = nil; source = nil; at = nil; return }
        var out = raw
        if let prev = value, source == src, let t = at {
            let dt = now.timeIntervalSince(t)
            if dt >= 0, dt <= Self.maxGap(beat: beat) {
                let alpha = 1 - exp(-dt / Self.tau(beat: beat))
                out = prev + alpha * (raw - prev)
            }
        }
        value = out; source = src; at = now
        s.systemLoadW = out
    }
}
