import SwiftUI

/// The panel charts' line at sparkline size: the last ten minutes, accent line on a soft fill, no axes or hover.
/// It reads the same recorded history, so it is full the moment it appears.
struct MiniChart: View {
    let history: SeriesHistory
    /// The scale's lowest top, so an idle Mac draws a low line rather than one filling the box.
    var floor: Double = 20
    var accessibilityLabel: String

    @Environment(\.chartNowOverride) private var nowOverride

    static let columns = 120
    static let range = ChartRange.tenMinutes

    /// What the line draws: the recorded ten minutes up to `now`, thinned to about one point per column.
    static func slice(_ history: SeriesHistory, now: Date) -> (points: [ChartPoint], spacing: TimeInterval) {
        history.slice(range, now: now, columns: columns)
    }

    var body: some View {
        // Read so a new reading redraws the line.
        _ = history.revision
        let now = nowOverride ?? .now
        let slice = Self.slice(history, now: now)
        let start = now.timeIntervalSinceReferenceDate - Self.range.span
        return Canvas { ctx, size in
            Self.draw(slice, from: start, span: Self.range.span, floor: floor, in: &ctx, size: size)
        }
        .accessibilityLabel(accessibilityLabel)
    }

    static func draw(_ slice: (points: [ChartPoint], spacing: TimeInterval), from start: TimeInterval, span: TimeInterval,
                     floor: Double, in ctx: inout GraphicsContext, size: CGSize) {
        let scale = ChartScale.upward(slice.points.map { Double($0.peak) }, floor: floor, label: { _ in "" })
        // A stroke's half width stays inside the box at the top and bottom.
        let inset: CGFloat = 1
        func x(_ t: TimeInterval) -> CGFloat { CGFloat((t - start) / span) * size.width }
        func y(_ v: Double) -> CGFloat {
            let f = (min(max(v, scale.lo), scale.hi) - scale.lo) / max(scale.hi - scale.lo, 1e-9)
            return inset + (size.height - 2 * inset) * CGFloat(1 - f)
        }
        let runs = ChartLine.runs(slice.points, gap: slice.spacing * ChartLayout.gapFactor)
        for run in runs where run.count > 1 {
            var area = Path()
            area.move(to: CGPoint(x: x(run[0].t), y: size.height))
            for p in run { area.addLine(to: CGPoint(x: x(p.t), y: y(Double(p.avg)))) }
            area.addLine(to: CGPoint(x: x(run[run.count - 1].t), y: size.height))
            area.closeSubpath()
            ctx.fill(area, with: .color(.accentColor.opacity(0.2)))
            var line = Path()
            for (i, p) in run.enumerated() {
                let pt = CGPoint(x: x(p.t), y: y(Double(p.avg)))
                if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
            }
            ctx.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}
