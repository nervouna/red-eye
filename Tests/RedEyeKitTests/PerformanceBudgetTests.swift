import Foundation
import RedEyeKit
import Testing

@Suite("Performance Budget Tests")
struct PerformanceBudgetTests {
    @Test("PerformanceBudgets constants match architecture specification")
    func budgetConstantsMatchArchitecture() {
        #expect(PerformanceBudgets.maxBundleBytes == 8 * 1024 * 1024)
        #expect(PerformanceBudgets.maxBundleBytes == 8_388_608)
        #expect(PerformanceBudgets.maxWarmLaunchP95Ms == 300.0)
        #expect(PerformanceBudgets.maxIdleFootprintMiB == 40.0)
        #expect(PerformanceBudgets.maxIdleCPUPercent == 0.5)
        #expect(PerformanceBudgets.maxStreamingEventToPaintP95Ms == 50.0)

        let standard = PerformanceBudgets.standard
        #expect(standard.maxBundleBytes == 8_388_608)
        #expect(standard.maxWarmLaunchP95Ms == 300.0)
        #expect(standard.maxIdleFootprintMiB == 40.0)
        #expect(standard.maxIdleCPUPercent == 0.5)
        #expect(standard.maxStreamingEventToPaintP95Ms == 50.0)
    }

    @Test("Percentile calculations handle empty, single, and multi-element inputs")
    func percentileCalculations() {
        #expect(PerformanceBudgets.p50([]) == nil)
        #expect(PerformanceBudgets.p95([]) == nil)

        #expect(PerformanceBudgets.p50([42.0]) == 42.0)
        #expect(PerformanceBudgets.p95([42.0]) == 42.0)

        #expect(PerformanceBudgets.p50([30.0, 10.0, 20.0]) == 20.0)
        #expect(PerformanceBudgets.p50([40.0, 10.0, 30.0, 20.0]) == 25.0)

        let samples = (1...21).map { Double($0) * 10.0 }.shuffled()
        #expect(PerformanceBudgets.p50(samples) == 110.0)
        #expect(PerformanceBudgets.p95(samples) == 200.0)
    }

    @Test("BaselineReport decodes JSON and passes when all metrics are within budget")
    func baselineReportDecodesAndPasses() throws {
        let json = """
        {
          "mode": "smoke",
          "app_path": "build/Red Eye.app",
          "bundle_bytes": 1200000,
          "bundle_mib": 1.14,
          "launch_runs": 3,
          "launch_samples_ms": [41.5, 39.2, 44.0],
          "launch_p50_ms": 41.5,
          "launch_p95_ms": 43.75,
          "idle_duration_seconds": 3,
          "idle_samples": 6,
          "idle_phys_footprint_bytes": 20971520,
          "idle_phys_footprint_mib": 20.0,
          "idle_avg_cpu_percent": 0.12,
          "child_count": 0,
          "budgets_passed": true
        }
        """

        let report = try JSONDecoder().decode(BaselineReport.self, from: Data(json.utf8))
        #expect(report.mode == "smoke")
        #expect(report.appPath == "build/Red Eye.app")
        #expect(report.bundleBytes == 1_200_000)
        #expect(report.launchRuns == 3)
        #expect(report.launchSamplesMs == [41.5, 39.2, 44.0])
        #expect(report.launchP50Ms == 41.5)
        #expect(report.launchP95Ms == 43.75)
        #expect(report.idleDurationSeconds == 3)
        #expect(report.idleSamples == 6)
        #expect(report.idlePhysFootprintBytes == 20_971_520)
        #expect(report.idlePhysFootprintMiB == 20.0)
        #expect(report.idleAvgCPUPercent == 0.12)
        #expect(report.childCount == 0)
        #expect(report.budgetsPassed)
        #expect(report.passesBudgets())
        #expect(report.budgetViolations().isEmpty)
    }

    @Test("BaselineReport detects each budget violation")
    func baselineReportDetectsViolations() {
        let base = BaselineReport(
            mode: "full",
            appPath: "build/Red Eye.app",
            bundleBytes: 1_000_000,
            bundleMiB: 0.95,
            launchRuns: 30,
            launchSamplesMs: [50.0],
            launchP50Ms: 50.0,
            launchP95Ms: 60.0,
            idleDurationSeconds: 60,
            idleSamples: 60,
            idlePhysFootprintBytes: 20_000_000,
            idlePhysFootprintMiB: 19.07,
            idleAvgCPUPercent: 0.1,
            childCount: 0,
            budgetsPassed: true
        )

        #expect(base.passesBudgets())

        let oversized = BaselineReport(
            mode: base.mode,
            appPath: base.appPath,
            bundleBytes: PerformanceBudgets.maxBundleBytes + 1,
            bundleMiB: 8.01,
            launchRuns: base.launchRuns,
            launchSamplesMs: base.launchSamplesMs,
            launchP50Ms: base.launchP50Ms,
            launchP95Ms: base.launchP95Ms,
            idleDurationSeconds: base.idleDurationSeconds,
            idleSamples: base.idleSamples,
            idlePhysFootprintBytes: base.idlePhysFootprintBytes,
            idlePhysFootprintMiB: base.idlePhysFootprintMiB,
            idleAvgCPUPercent: base.idleAvgCPUPercent,
            childCount: base.childCount,
            budgetsPassed: false
        )
        #expect(!oversized.passesBudgets())
        #expect(oversized.budgetViolations().count == 1)

        let slowLaunch = BaselineReport(
            mode: base.mode,
            appPath: base.appPath,
            bundleBytes: base.bundleBytes,
            bundleMiB: base.bundleMiB,
            launchRuns: base.launchRuns,
            launchSamplesMs: base.launchSamplesMs,
            launchP50Ms: base.launchP50Ms,
            launchP95Ms: 300.1,
            idleDurationSeconds: base.idleDurationSeconds,
            idleSamples: base.idleSamples,
            idlePhysFootprintBytes: base.idlePhysFootprintBytes,
            idlePhysFootprintMiB: base.idlePhysFootprintMiB,
            idleAvgCPUPercent: base.idleAvgCPUPercent,
            childCount: base.childCount,
            budgetsPassed: false
        )
        #expect(!slowLaunch.passesBudgets())
        #expect(slowLaunch.budgetViolations().count == 1)

        let highMemory = BaselineReport(
            mode: base.mode,
            appPath: base.appPath,
            bundleBytes: base.bundleBytes,
            bundleMiB: base.bundleMiB,
            launchRuns: base.launchRuns,
            launchSamplesMs: base.launchSamplesMs,
            launchP50Ms: base.launchP50Ms,
            launchP95Ms: base.launchP95Ms,
            idleDurationSeconds: base.idleDurationSeconds,
            idleSamples: base.idleSamples,
            idlePhysFootprintBytes: 42 * 1024 * 1024,
            idlePhysFootprintMiB: 42.0,
            idleAvgCPUPercent: base.idleAvgCPUPercent,
            childCount: base.childCount,
            budgetsPassed: false
        )
        #expect(!highMemory.passesBudgets())
        #expect(highMemory.budgetViolations().count == 1)

        let highCPU = BaselineReport(
            mode: base.mode,
            appPath: base.appPath,
            bundleBytes: base.bundleBytes,
            bundleMiB: base.bundleMiB,
            launchRuns: base.launchRuns,
            launchSamplesMs: base.launchSamplesMs,
            launchP50Ms: base.launchP50Ms,
            launchP95Ms: base.launchP95Ms,
            idleDurationSeconds: base.idleDurationSeconds,
            idleSamples: base.idleSamples,
            idlePhysFootprintBytes: base.idlePhysFootprintBytes,
            idlePhysFootprintMiB: base.idlePhysFootprintMiB,
            idleAvgCPUPercent: 0.6,
            childCount: base.childCount,
            budgetsPassed: false
        )
        #expect(!highCPU.passesBudgets())
        #expect(highCPU.budgetViolations().count == 1)

        let spawnedChildren = BaselineReport(
            mode: base.mode,
            appPath: base.appPath,
            bundleBytes: base.bundleBytes,
            bundleMiB: base.bundleMiB,
            launchRuns: base.launchRuns,
            launchSamplesMs: base.launchSamplesMs,
            launchP50Ms: base.launchP50Ms,
            launchP95Ms: base.launchP95Ms,
            idleDurationSeconds: base.idleDurationSeconds,
            idleSamples: base.idleSamples,
            idlePhysFootprintBytes: base.idlePhysFootprintBytes,
            idlePhysFootprintMiB: base.idlePhysFootprintMiB,
            idleAvgCPUPercent: base.idleAvgCPUPercent,
            childCount: 1,
            budgetsPassed: false
        )
        #expect(!spawnedChildren.passesBudgets())
        #expect(spawnedChildren.budgetViolations().count == 1)
    }

    @Test("measure-rusage.py exits non-zero when target process exits before duration")
    func measureRusageExitsNonZeroOnEarlyProcessExit() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scriptURL = repoRoot.appendingPathComponent("scripts/measure-rusage.py")
        #expect(FileManager.default.fileExists(atPath: scriptURL.path))

        let shortLived = Process()
        shortLived.executableURL = URL(fileURLWithPath: "/bin/sleep")
        shortLived.arguments = ["0.2"]
        try shortLived.run()
        defer {
            if shortLived.isRunning {
                shortLived.terminate()
            }
            shortLived.waitUntilExit()
        }

        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        sampler.arguments = [
            scriptURL.path,
            "--pid", String(shortLived.processIdentifier),
            "--duration", "2",
            "--interval", "0.1"
        ]
        sampler.standardOutput = FileHandle.nullDevice
        sampler.standardError = FileHandle.nullDevice
        try sampler.run()
        sampler.waitUntilExit()

        #expect(sampler.terminationStatus != 0)
    }
}
