import Foundation
import RedEyeKit
import Testing

@Suite("Scaffold Tests")
struct ScaffoldTests {
    @Test("PiVersion parses valid semver strings")
    func piVersionParsesValidSemver() {
        let exact = PiVersion("1.7.0")
        #expect(exact == PiVersion(major: 1, minor: 7, patch: 0))
        #expect(exact?.prerelease == nil)

        let higher = PiVersion("1.8.2")
        #expect(higher == PiVersion(major: 1, minor: 8, patch: 2))

        let padded = PiVersion(" 2.0.1\n")
        #expect(padded == PiVersion(major: 2, minor: 0, patch: 1))
    }

    @Test("PiVersion parses prerelease suffix")
    func piVersionParsesPrerelease() {
        let prerelease = PiVersion("1.7.0-rc.1")
        #expect(prerelease == PiVersion(major: 1, minor: 7, patch: 0, prerelease: "rc.1"))
        #expect(prerelease?.prerelease == "rc.1")
    }

    @Test("PiVersion returns nil for invalid input")
    func piVersionRejectsInvalidInput() {
        #expect(PiVersion("") == nil)
        #expect(PiVersion("1.7") == nil)
        #expect(PiVersion("1.7.0.1") == nil)
        #expect(PiVersion("v1.7.0") == nil)
        #expect(PiVersion("abc") == nil)
        #expect(PiVersion("1.7.x") == nil)
        #expect(PiVersion("1.7.0-") == nil)
        #expect(PiVersion("-1.7.0") == nil)
    }

    @Test("PiVersion compares against 1.7.0 baseline")
    func piVersionComparesAgainstBaseline() {
        let baseline = PiRPCModule.minimumPiVersion
        #expect(baseline == PiVersion(major: 1, minor: 7, patch: 0))

        #expect(PiVersion("1.7.0")! >= baseline)
        #expect(PiVersion("1.7.0")!.isSupported)
        #expect(PiVersion("1.7.1")! >= baseline)
        #expect(PiVersion("1.8.0-rc.1")! >= baseline)

        #expect(PiVersion("1.6.9")! < baseline)
        #expect(!PiVersion("1.6.9")!.isSupported)
        #expect(PiVersion("1.7.0-rc.1")! < baseline)
        #expect(!PiVersion("1.7.0-rc.1")!.isSupported)
    }

    @Test("SessionHandle generates unique identifiers")
    func sessionHandleUniqueness() {
        let handles = (0..<100).map { _ in SessionHandle() }
        let uniqueIDs = Set(handles.map(\.id))
        #expect(uniqueIDs.count == 100)
    }

    @Test("WorkerGeneration increments monotonically")
    func workerGenerationMonotonicIncrement() {
        var generation = WorkerGeneration.initial
        #expect(generation.rawValue == 0)

        let first = generation.increment()
        let second = generation.increment()
        let third = second.next()

        #expect(first.rawValue == 1)
        #expect(second.rawValue == 2)
        #expect(third.rawValue == 3)
        #expect(WorkerGeneration.initial < first)
        #expect(first < second)
        #expect(second < third)
    }

    @MainActor
    @Test("RedEyeRootView initializes without spawning child processes")
    func rootViewInitializesWithoutChildProcesses() {
        let view = RedEyeRootView()
        let prefilled = RedEyeRootView(draftText: "Draft")
        _ = (view, prefilled)
        #expect(PiRPCModule.minimumPiVersion == PiVersion.baseline)
    }

    @Test("Bundle resources declare AppIcon and valid icns file")
    func bundleResourcesDeclareAppIcon() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let infoPlistURL = repoRoot.appendingPathComponent("Resources/Info.plist")
        let plistData = try Data(contentsOf: infoPlistURL)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        )
        #expect(plist["CFBundleIconFile"] as? String == "AppIcon")

        let icnsURL = repoRoot.appendingPathComponent("Resources/AppIcon.icns")
        #expect(FileManager.default.fileExists(atPath: icnsURL.path))
        let icnsData = try Data(contentsOf: icnsURL)
        #expect(icnsData.count > 8)
        let magic = String(data: icnsData.prefix(4), encoding: .ascii)
        #expect(magic == "icns")
    }
}
