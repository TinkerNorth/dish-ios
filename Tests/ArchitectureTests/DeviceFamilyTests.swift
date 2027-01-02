// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Dish runs on an iPhone and an iPad, and what that takes is written in
/// four places: the project's device family, the Info.plist's orientations
/// for each device, and the iPad destination the UI tests run on in CI and
/// in the local gate. A change to one alone is caught here.
final class DeviceFamilyTests: XCTestCase {

    private static let allFour: Set = [
        "UIInterfaceOrientationPortrait",
        "UIInterfaceOrientationPortraitUpsideDown",
        "UIInterfaceOrientationLandscapeLeft",
        "UIInterfaceOrientationLandscapeRight"
    ]
    private static let uprightOrOnItsSide: Set = [
        "UIInterfaceOrientationPortrait",
        "UIInterfaceOrientationLandscapeLeft",
        "UIInterfaceOrientationLandscapeRight"
    ]

    private func infoPlist() throws -> [String: Any] {
        let data = try Data(contentsOf: RepoFiles.url("App/Info.plist"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func orientations(_ key: String) throws -> Set<String> {
        try Set(XCTUnwrap(infoPlist()[key] as? [String], "Info.plist lists no \(key)"))
    }

    func testTheAppTargetsTheIPhoneAndTheIPad() throws {
        let project = try RepoFiles.read("project.yml")
        XCTAssertTrue(project.contains(#"TARGETED_DEVICE_FAMILY: "1,2""#), "project.yml builds for the iPhone (1) and the iPad (2)")
        XCTAssertTrue(project.contains(#"TARGETED_DEVICE_FAMILY: "3""#), "project.yml builds DishTVApp for Apple TV (3)")
    }

    /// The iPad turns every way, as iPadOS asks of an app that shares the
    /// screen; the iPhone stands upright and lies on its side for play.
    func testAnIPadTurnsAllFourWaysAndAnIPhoneStandsUprightOrLiesOnItsSide() throws {
        XCTAssertEqual(try orientations("UISupportedInterfaceOrientations~ipad"), Self.allFour)
        XCTAssertEqual(try orientations("UISupportedInterfaceOrientations"), Self.uprightOrOnItsSide)
    }

    /// A fresh runner may list no simulator by name, and one it created and
    /// booted has gone missing by the time xcodebuild looked, so the iPad
    /// (the newest iPad Pro 11-inch, on the newest runtime that supports it)
    /// is made through `scripts/ci-simulator.sh`, and the UI tests run through
    /// it too, which reads the iPad back as booted first. CI and `ci-local.sh`
    /// both reach it through `scripts/test.sh ipad`.
    func testTheIPadSuiteMakesItsIPadAndRunsTheUIBundleAloneThroughTheScript() throws {
        let test = try RepoFiles.read("scripts/test.sh")
        XCTAssertTrue(test.contains(#"prefix="iPad Pro 11-inch""#), "test.sh makes its iPad an iPad Pro 11-inch")
        XCTAssertTrue(test.contains(#"scripts/ci-simulator.sh create "$name" "$prefix""#), "through the script")
        XCTAssertTrue(test.contains(#"scripts/ci-simulator.sh run "$udid" "$name" "$prefix""#), "and runs on it through the script")
        XCTAssertTrue(test.contains("-only-testing:DishUITests"), "the iPad pass runs the UI bundle alone")
    }

    /// CI splits the iPhone and iPad UI suites identically into three
    /// complementary jobs (a catch-all with `DISH_SKIP_TESTING` and two
    /// dedicated `DISH_ONLY_TESTING` jobs), so every job stays well below 60%
    /// of its time limit and any newly added UI test class runs automatically
    /// on both devices.
    func testCIRunsTheIPhoneAndIPadSuitesAsThreeComplementaryJobsEach() throws {
        let jobs = try Self.ciJobs()
        try assertComplementarySplit(device: "iphone", catchAllId: "test-iphone-unit-and-ui", prefix: "test-iphone-ui-", jobs: jobs)
        try assertComplementarySplit(device: "ipad", catchAllId: "test-ipad-ui", prefix: "test-ipad-ui-", jobs: jobs)

        let test = try RepoFiles.read("scripts/test.sh")
        XCTAssertTrue(
            test.contains(#"[ -n "${DISH_ONLY_TESTING:-}" ] || extra+=(-only-testing:DishUITests)"#),
            "test.sh passes the bundle-wide filter only when no narrower one is asked for"
        )
    }

    private func assertComplementarySplit(
        device: String,
        catchAllId: String,
        prefix: String,
        jobs: [String: String]
    ) throws {
        let connections = ["DishUITests/ConnectionsUITests"]
        let playAndPairing = ["DishUITests/PlayOverlayAndCloseAppUITests", "DishUITests/PairingFlowUITests"]
        let dedicatedClasses: [String: [String]] = [
            "connections": connections,
            "play-and-pairing": playAndPairing
        ]
        let expectedSkipped = connections + playAndPairing
        let matching = jobs.filter { $0.value.contains("run: scripts/test.sh \(device)") }
        let expectedIds = [catchAllId, "\(prefix)connections", "\(prefix)play-and-pairing"].sorted()
        XCTAssertEqual(matching.keys.sorted(), expectedIds, "ios-ci.yml runs the \(device) suite as three jobs")

        let catchAll = try XCTUnwrap(matching[catchAllId])
        XCTAssertEqual(
            Self.envLine(named: "DISH_SKIP_TESTING", in: catchAll),
            expectedSkipped.joined(separator: " "),
            "\(catchAllId) skips exactly the dedicated UI classes as a whole line"
        )
        XCTAssertNil(
            Self.envLine(named: "DISH_ONLY_TESTING", in: catchAll),
            "\(catchAllId) sets no DISH_ONLY_TESTING so new UI classes run automatically"
        )

        var dedicatedUnion: [String] = []
        for (suffix, classes) in dedicatedClasses {
            let jobId = "\(prefix)\(suffix)"
            let job = try XCTUnwrap(matching[jobId])
            XCTAssertEqual(
                Self.envLine(named: "DISH_ONLY_TESTING", in: job),
                classes.joined(separator: " "),
                "\(jobId) runs exactly its assigned classes as a whole line"
            )
            XCTAssertNil(Self.envLine(named: "DISH_SKIP_TESTING", in: job), "\(jobId) sets no DISH_SKIP_TESTING")
            dedicatedUnion.append(contentsOf: classes)
        }
        XCTAssertEqual(Set(dedicatedUnion), Set(expectedSkipped))
        XCTAssertEqual(dedicatedUnion.count, Set(dedicatedUnion).count, "no class is assigned to two jobs")
    }

    /// Branch protection requires the gate's check alone, so a build, test,
    /// archive or tvOS lock-statistics job the gate did not wait for (or an
    /// omitted `always()` / weakened result comparison) could fail or skip
    /// without holding a merge.
    func testTheMergeGateWaitsForEveryBuildTestArchiveAndTvosLockStatsJob() throws {
        let jobs = try Self.ciJobs()
        let gate = try XCTUnwrap(jobs["ci"], "ios-ci.yml has no gate job")
        let gateLines = gate.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertTrue(gateLines.contains("name: Build, test, lint, format"), "the gate reports under the name branch protection requires")
        XCTAssertTrue(gateLines.contains("if: ${{ always() }}"), "the gate runs even when an upstream job fails or cancels")
        XCTAssertTrue(
            gateLines.contains(#"if [ "$result" != "success" ]; then"#),
            "the gate fails unless every upstream result is strictly success"
        )
        let prefixes = ["build-", "test-", "archive-"]
        let gated = jobs.keys.filter { job in
            prefixes.contains { job.hasPrefix($0) } || job.hasSuffix("-archive") || job == "tvos-lock-stats"
        }
        XCTAssertTrue(gated.contains("tvos-lock-stats"), "tvOS lock statistics is part of the merge gate")
        XCTAssertGreaterThanOrEqual(gated.count, 12, "the scan must find every build, test, archive and tvos-lock-stats job")
        let loop = try XCTUnwrap(gate.split(separator: "\n").first { $0.contains("for check in ") }, "the gate reads the results in a loop")
        let checked = Set(loop.split(separator: " ").map { $0.replacingOccurrences(of: ";", with: "") })
        let unwaited = gated.sorted().filter { job in
            let result = job.uppercased().replacingOccurrences(of: "-", with: "_")
            let needed = gate.contains("      - \(job)\n") && gate.contains("\(result): ${{ needs.\(job).result }}")
            return !needed || !checked.contains(result)
        }
        XCTAssertEqual(unwaited, [], "the gate needs every build, test, archive and tvos-lock-stats job, and fails unless each succeeded")
    }

    /// Exact whole-line value of `key: <value>` inside a workflow job block.
    private static func envLine(named key: String, in job: String) -> String? {
        let prefix = "\(key):"
        for raw in job.split(separator: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(prefix) {
                return trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// The jobs of `ios-ci.yml` by id, each with the lines under it.
    private static func ciJobs() throws -> [String: String] {
        let workflow = try RepoFiles.read(".github/workflows/ios-ci.yml")
        let body = try XCTUnwrap(workflow.components(separatedBy: "\njobs:\n").last)
        var jobs: [String: String] = [:]
        var current: String?
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("  "), !line.hasPrefix("   "), line.hasSuffix(":"), !line.contains("#") {
                current = String(line.dropFirst(2).dropLast())
            } else if let current {
                jobs[current, default: ""] += "\(line)\n"
            }
        }
        return jobs
    }

    /// The script creates and boots the device, trusts `simctl list` over
    /// `bootstatus` for whether it is there, and runs xcodebuild once more
    /// only for the two errors the runner produced on its own: the device
    /// gone before xcodebuild looked, and the UI test runner never starting.
    func testTheSimulatorScriptCreatesReadsBackAndRetriesOnlyTheRunnersOwnErrors() throws {
        let script = try RepoFiles.read("scripts/ci-simulator.sh")
        XCTAssertTrue(script.contains("xcrun simctl create"), "the device is created, not assumed")
        XCTAssertTrue(script.contains("xcrun simctl bootstatus"), "and booted")
        XCTAssertTrue(script.contains("xcrun simctl list devices -j"), "and read back from the device list")
        XCTAssertTrue(script.contains(#""Booted available""#), "as booted and available")
        XCTAssertTrue(
            script.contains("Unable to find a device matching the provided destination specifier"),
            "xcodebuild runs again when the device was gone"
        )
        XCTAssertTrue(script.contains("The test runner failed to initialize for UI testing"), "and when the UI test runner never started")
    }

    func testTheLocalGateRunsTheSameIPad() throws {
        let gate = try RepoFiles.read("scripts/ci-local.sh")
        XCTAssertTrue(gate.contains("scripts/test.sh ipad"), "ci-local.sh runs the UI tests on the iPad CI runs them on")
    }

    /// One simulator is booted at a time: a runner starts none beside the one
    /// it creates, and `test.sh` deletes what it made when its suite ends, so
    /// the iPad's UI tests never share the machine with a leftover iPhone.
    func testOneSimulatorIsBootedAtATime() throws {
        let simulator = try RepoFiles.read("scripts/ci-simulator.sh")
        XCTAssertTrue(simulator.contains("xcrun simctl shutdown all"), "a runner shuts every other simulator down before it creates one")
        let test = try RepoFiles.read("scripts/test.sh")
        XCTAssertTrue(test.contains("trap 'xcrun simctl delete"), "test.sh deletes the simulator it created when the suite ends")
    }
}
