import Foundation

/// The Energy Modes this Mac offers, from `pmset -g cap`. pmset fills that list from `IOPMFeatureIsAvailable`, the
/// capability check powerd answers for System Settings too; that call isn't in the public SDK, so read pmset instead.
enum PmsetCapParser {
    /// The source pmset reports for (always the current one) and its modes in picker order. No Low Power or High
    /// Power means no choice to make, so no modes at all; either one adds Automatic, the mode with neither.
    static func support(_ out: String) -> (source: PowerSource?, modes: [EnergyMode]) {
        var source: PowerSource?
        var caps = Set<String>()
        for line in out.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("Capabilities for ") {
                switch text {
                case "Capabilities for Battery Power:": source = .battery
                case "Capabilities for AC Power:": source = .adapter
                default: source = nil
                }
            } else if !text.isEmpty {
                caps.insert(text)
            }
        }
        var modes = Set<EnergyMode>()
        if caps.contains("lowpowermode") { modes.insert(.low) }
        if caps.contains("highpowermode") { modes.insert(.high) }
        if !modes.isEmpty { modes.insert(.automatic) }
        return (source, EnergyMode.pickerOrder.filter(modes.contains))
    }
}
