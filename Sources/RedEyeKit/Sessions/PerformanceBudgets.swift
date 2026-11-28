import Foundation

public struct PerformanceBudgets: Sendable, Equatable {
    public static let maxBundleBytes: Int = 8 * 1024 * 1024
    public static let maxWarmLaunchP95Ms: Double = 300.0
    public static let maxIdleFootprintMiB: Double = 40.0
    public static let maxIdleCPUPercent: Double = 0.5
    public static let maxStreamingEventToPaintP95Ms: Double = 50.0

    public static let standard = PerformanceBudgets()

    public let maxBundleBytes: Int
    public let maxWarmLaunchP95Ms: Double
    public let maxIdleFootprintMiB: Double
    public let maxIdleCPUPercent: Double
    public let maxStreamingEventToPaintP95Ms: Double

    public init(
        maxBundleBytes: Int = PerformanceBudgets.maxBundleBytes,
        maxWarmLaunchP95Ms: Double = PerformanceBudgets.maxWarmLaunchP95Ms,
        maxIdleFootprintMiB: Double = PerformanceBudgets.maxIdleFootprintMiB,
        maxIdleCPUPercent: Double = PerformanceBudgets.maxIdleCPUPercent,
        maxStreamingEventToPaintP95Ms: Double = PerformanceBudgets.maxStreamingEventToPaintP95Ms
    ) {
        self.maxBundleBytes = maxBundleBytes
        self.maxWarmLaunchP95Ms = maxWarmLaunchP95Ms
        self.maxIdleFootprintMiB = maxIdleFootprintMiB
        self.maxIdleCPUPercent = maxIdleCPUPercent
        self.maxStreamingEventToPaintP95Ms = maxStreamingEventToPaintP95Ms
    }

    public static func percentile(_ values: [Double], p: Double) -> Double? {
        guard !values.isEmpty else {
            return nil
        }

        let clampedP = min(max(p, 0.0), 100.0)
        let sorted = values.sorted()
        if sorted.count == 1 {
            return sorted[0]
        }

        let rank = (clampedP / 100.0) * Double(sorted.count - 1)
        let lowerIndex = Int(floor(rank))
        let upperIndex = Int(ceil(rank))
        let weight = rank - Double(lowerIndex)
        return sorted[lowerIndex] + weight * (sorted[upperIndex] - sorted[lowerIndex])
    }

    public static func p50(_ values: [Double]) -> Double? {
        percentile(values, p: 50.0)
    }

    public static func p95(_ values: [Double]) -> Double? {
        percentile(values, p: 95.0)
    }
}

public struct BaselineReport: Codable, Equatable, Sendable {
    public let mode: String
    public let appPath: String
    public let bundleBytes: Int
    public let bundleMiB: Double
    public let launchRuns: Int
    public let launchSamplesMs: [Double]
    public let launchP50Ms: Double
    public let launchP95Ms: Double
    public let idleDurationSeconds: Int
    public let idleSamples: Int
    public let idlePhysFootprintBytes: Int64
    public let idlePhysFootprintMiB: Double
    public let idleAvgCPUPercent: Double
    public let childCount: Int
    public let budgetsPassed: Bool

    enum CodingKeys: String, CodingKey {
        case mode
        case appPath = "app_path"
        case bundleBytes = "bundle_bytes"
        case bundleMiB = "bundle_mib"
        case launchRuns = "launch_runs"
        case launchSamplesMs = "launch_samples_ms"
        case launchP50Ms = "launch_p50_ms"
        case launchP95Ms = "launch_p95_ms"
        case idleDurationSeconds = "idle_duration_seconds"
        case idleSamples = "idle_samples"
        case idlePhysFootprintBytes = "idle_phys_footprint_bytes"
        case idlePhysFootprintMiB = "idle_phys_footprint_mib"
        case idleAvgCPUPercent = "idle_avg_cpu_percent"
        case childCount = "child_count"
        case budgetsPassed = "budgets_passed"
    }

    public init(
        mode: String,
        appPath: String,
        bundleBytes: Int,
        bundleMiB: Double,
        launchRuns: Int,
        launchSamplesMs: [Double],
        launchP50Ms: Double,
        launchP95Ms: Double,
        idleDurationSeconds: Int,
        idleSamples: Int,
        idlePhysFootprintBytes: Int64,
        idlePhysFootprintMiB: Double,
        idleAvgCPUPercent: Double,
        childCount: Int,
        budgetsPassed: Bool
    ) {
        self.mode = mode
        self.appPath = appPath
        self.bundleBytes = bundleBytes
        self.bundleMiB = bundleMiB
        self.launchRuns = launchRuns
        self.launchSamplesMs = launchSamplesMs
        self.launchP50Ms = launchP50Ms
        self.launchP95Ms = launchP95Ms
        self.idleDurationSeconds = idleDurationSeconds
        self.idleSamples = idleSamples
        self.idlePhysFootprintBytes = idlePhysFootprintBytes
        self.idlePhysFootprintMiB = idlePhysFootprintMiB
        self.idleAvgCPUPercent = idleAvgCPUPercent
        self.childCount = childCount
        self.budgetsPassed = budgetsPassed
    }

    public func budgetViolations(_ budgets: PerformanceBudgets = .standard) -> [String] {
        var violations: [String] = []
        if bundleBytes > budgets.maxBundleBytes {
            violations.append("bundle_bytes \(bundleBytes) exceeds \(budgets.maxBundleBytes)")
        }
        if launchP95Ms > budgets.maxWarmLaunchP95Ms {
            violations.append("launch_p95_ms \(launchP95Ms) exceeds \(budgets.maxWarmLaunchP95Ms)")
        }
        if idlePhysFootprintMiB > budgets.maxIdleFootprintMiB {
            violations.append("idle_phys_footprint_mib \(idlePhysFootprintMiB) exceeds \(budgets.maxIdleFootprintMiB)")
        }
        if idleAvgCPUPercent > budgets.maxIdleCPUPercent {
            violations.append("idle_avg_cpu_percent \(idleAvgCPUPercent) exceeds \(budgets.maxIdleCPUPercent)")
        }
        if childCount != 0 {
            violations.append("child_count \(childCount) is non-zero")
        }
        return violations
    }

    public func passesBudgets(_ budgets: PerformanceBudgets = .standard) -> Bool {
        budgetViolations(budgets).isEmpty
    }
}
