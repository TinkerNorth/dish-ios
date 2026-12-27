// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// What `release.yml` grants the reusable workflows it calls. GitHub checks a
/// called workflow's job permissions against the calling job's when the run
/// starts, every job's, including one an `if:` would skip: a caller that
/// grants less refuses the whole run before a single job, so the tag publishes
/// nothing. No pull request runs `release.yml`, so this is where it shows.
final class ReleaseWorkflowTests: XCTestCase {

    private static let path = ".github/workflows/release.yml"

    /// The lines of the top-level job `name`, up to the next job.
    private static func job(_ name: String, in workflow: String) -> [Substring]? {
        let lines = workflow.split(separator: "\n", omittingEmptySubsequences: false)
        guard let start = lines.firstIndex(of: Substring("  \(name):")) else { return nil }
        let rest = lines[(start + 1)...]
        let end = rest.firstIndex { $0.hasPrefix("  ") && !$0.hasPrefix("   ") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return Array(rest[..<(end ?? rest.endIndex)])
    }

    /// The `permissions:` mapping of a job, without the comments.
    private static func permissions(of job: [Substring]) -> [String: String] {
        guard let start = job.firstIndex(of: Substring("    permissions:")) else { return [:] }
        var granted: [String: String] = [:]
        for line in job[(start + 1)...] {
            guard line.hasPrefix("      "), !line.hasPrefix("       ") else { break }
            let entry = line.replacingOccurrences(of: #"\s+#.*$"#, with: "", options: .regularExpression)
            let parts = entry.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { break }
            granted[parts[0]] = parts[1]
        }
        return granted
    }

    private func granted(to name: String) throws -> [String: String] {
        let workflow = try RepoFiles.read(Self.path)
        let job = try XCTUnwrap(Self.job(name, in: workflow), "\(Self.path) has no job \(name)")
        return Self.permissions(of: job)
    }

    /// The SLSA generator's jobs ask for id-token: write and actions: read
    /// (detect-env, generator) and contents: write (upload-assets, which
    /// `upload-assets: false` skips but GitHub still checks). A caller that
    /// grants contents: read fails at startup with "The nested job
    /// 'upload-assets' is requesting 'contents: write', but is only allowed
    /// 'contents: read'". Every release in the fleet that ran grants these three.
    func testTheProvenanceJobGrantsWhatEveryGeneratorJobAsksFor() throws {
        let workflow = try RepoFiles.read(Self.path)
        let job = try XCTUnwrap(Self.job("provenance", in: workflow))
        XCTAssertTrue(
            job.contains { $0.contains("uses: slsa-framework/slsa-github-generator/.github/workflows/generator_generic_slsa3.yml@") },
            "the provenance job calls the SLSA generic generator"
        )
        XCTAssertEqual(try granted(to: "provenance"), ["contents": "write", "id-token": "write", "actions": "read"])
    }

    /// The shared hardening declares no permissions of its own and refuses a
    /// tag run without id-token; its SARIF upload needs security-events.
    func testTheHardenJobGrantsKeylessSigningAndTheSarifUpload() throws {
        XCTAssertEqual(try granted(to: "harden"), ["contents": "read", "id-token": "write", "security-events": "write"])
    }

    /// `_security.yml` refuses a caller that grants more or less than it declares.
    func testTheGatesJobGrantsExactlyWhatTheSharedGatesDeclare() throws {
        XCTAssertEqual(try granted(to: "gates"), ["contents": "read", "pull-requests": "read"])
    }

    /// Creating the draft and flipping it to published write the release.
    func testThePublishJobMayWriteTheRelease() throws {
        XCTAssertEqual(try granted(to: "publish"), ["contents": "write"])
    }

    // MARK: the signed archive

    /// A build setting on xcodebuild's command line applies to every target,
    /// the package's resource bundles too, and those refuse a provisioning
    /// profile: "Dish_Dish does not support provisioning profiles, but
    /// provisioning profile ... has been manually specified", for
    /// Dish_DishCore the same. The signed archive therefore names the profile
    /// in a setting only the app target reads.
    func testTheSignedArchiveNamesItsProfileForTheAppTargetAlone() throws {
        let release = try RepoFiles.read(Self.path)
        XCTAssertFalse(
            release.contains("PROVISIONING_PROFILE_SPECIFIER="),
            "release.yml must not set PROVISIONING_PROFILE_SPECIFIER for every target"
        )
        XCTAssertTrue(release.contains(#"DISH_PROVISIONING_PROFILE="${{ steps.sign.outputs.profile_name }}""#))
        let project = try RepoFiles.read("project.yml")
        let app = try XCTUnwrap(project.range(of: "  DishApp:\n    type: application"), "project.yml has the app target")
        let tests = try XCTUnwrap(project.range(of: "  DishUITests:"), "project.yml has the UI test target")
        let appTarget = project[app.upperBound ..< tests.lowerBound]
        XCTAssertTrue(
            appTarget.contains(#"PROVISIONING_PROFILE_SPECIFIER: "$(DISH_PROVISIONING_PROFILE)""#),
            "the iOS app target reads the profile release.yml names"
        )
        XCTAssertTrue(
            project.contains(#"PROVISIONING_PROFILE_SPECIFIER: "$(DISH_TV_PROVISIONING_PROFILE)""#),
            "the tvOS app target reads its own scoped profile setting"
        )
        XCTAssertTrue(
            project.contains(#"PROVISIONING_PROFILE_SPECIFIER: "$(DISH_TV_TOPSHELF_PROVISIONING_PROFILE)""#),
            "the tvOS Top Shelf extension reads its own scoped profile setting"
        )
        XCTAssertEqual(
            project.components(separatedBy: "PROVISIONING_PROFILE_SPECIFIER").count,
            4,
            "exactly three bundle targets (DishApp, DishTVApp, DishTVTopShelf) name scoped profiles"
        )
    }
}
