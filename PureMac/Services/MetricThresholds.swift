import Foundation

enum MetricLevel: Int, Comparable {
    case normal = 0
    case elevated = 1
    case critical = 2

    static func < (lhs: MetricLevel, rhs: MetricLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Fixed limits for the live indicators. Leaving a level needs the value to
/// fall a margin below its entry threshold, so readings near a limit don't flicker.
enum MetricThresholds {
    static let cpuElevated = 0.60
    static let cpuCritical = 0.85
    static let cpuMargin = 0.02

    static let temperatureElevated = 70.0
    static let temperatureCritical = 85.0
    static let temperatureMargin = 2.0

    static let memoryElevated = 0.85
    static let memoryCritical = 0.95
    static let memoryMargin = 0.02

    /// Values of `kern.memorystatus_vm_pressure_level`.
    static let pressureWarn = 2
    static let pressureCritical = 4

    /// Number of most recent CPU samples averaged before judging.
    static let cpuSmoothingSamples = 3

    static func cpu(history: [Double], current: Double, previous: MetricLevel) -> MetricLevel {
        let recent = history.suffix(cpuSmoothingSamples)
        let value = recent.isEmpty ? current : recent.reduce(0, +) / Double(recent.count)
        return level(value, previous: previous,
                     elevated: cpuElevated, critical: cpuCritical, margin: cpuMargin)
    }

    static func temperature(_ celsius: Double, previous: MetricLevel) -> MetricLevel {
        level(celsius, previous: previous,
              elevated: temperatureElevated, critical: temperatureCritical, margin: temperatureMargin)
    }

    static func memory(fraction: Double, pressure: Int, previous: MetricLevel) -> MetricLevel {
        let byUsage = level(fraction, previous: previous,
                            elevated: memoryElevated, critical: memoryCritical, margin: memoryMargin)
        let byPressure: MetricLevel
        if pressure >= pressureCritical {
            byPressure = .critical
        } else if pressure >= pressureWarn {
            byPressure = .elevated
        } else {
            byPressure = .normal
        }
        return max(byUsage, byPressure)
    }

    static func level(_ value: Double, previous: MetricLevel,
                      elevated: Double, critical: Double, margin: Double) -> MetricLevel {
        var result: MetricLevel = value >= critical ? .critical : (value >= elevated ? .elevated : .normal)
        if previous == .critical, value >= critical - margin { result = max(result, .critical) }
        if previous != .normal, value >= elevated - margin { result = max(result, .elevated) }
        return result
    }
}
