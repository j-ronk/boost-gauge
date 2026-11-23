import Foundation
import os

/// Unified-log channels for bugs that only show on a long-running app, such as a menu bar value stuck after wake.
/// Per-beat lines are `.debug` (dropped unless streamed); changes and wakes are `.notice`, so `log show` keeps them.
public enum Log {
    public static let power = Logger(subsystem: subsystem, category: "power")
    public static let menuBar = Logger(subsystem: subsystem, category: "menubar")

    private static let subsystem = Bundle.main.bundleIdentifier ?? "BoostGauge"
}
