// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// The dependency arrows point one way: core and kernel depend on nothing,
/// the engine on both, the UI library on all three. Read from the manifest's
/// text, so a dependency added in the wrong direction fails here before
/// anyone reads the diff. The app has no third-party package.
final class PackageGraphTests: XCTestCase {

    /// One `.target(...)` / `.executableTarget(...)` / `.testTarget(...)`
    /// block of the manifest, by name.
    private struct TargetBlock {
        let name: String
        let body: String

        var dependencies: [String]? {
            guard let start = body.range(of: "dependencies: [") else { return nil }
            let list = String(body[start.upperBound...].prefix { $0 != "]" })
            return Self.entries(in: list)
        }

        private static func entries(in list: String) -> [String] {
            let regex = try? NSRegularExpression(pattern: #""([^"]+)""#)
            let whole = NSRange(list.startIndex..., in: list)
            return regex?.matches(in: list, range: whole).compactMap { match in
                Range(match.range(at: 1), in: list).map { String(list[$0]) }
            } ?? []
        }

        var path: String? {
            guard let start = body.range(of: "path: \"") else { return nil }
            return String(body[start.upperBound...].prefix { $0 != "\"" })
        }

        var treatsWarningsAsErrors: Bool {
            body.contains("swiftSettings: warningsAreErrors")
        }
    }

    private var blocks: [TargetBlock] = []
    private var manifest = ""
    private var project = ""

    override func setUpWithError() throws {
        manifest = try RepoFiles.read("Package.swift")
        project = try RepoFiles.read("project.yml")
        blocks = Self.targetBlocks(in: manifest)
    }

    /// Splits the manifest into target blocks by walking parentheses, so a
    /// nested `.process("Resources")` cannot end a block early.
    private static func targetBlocks(in manifest: String) -> [TargetBlock] {
        let openers = [".target(", ".executableTarget(", ".testTarget("]
        var blocks: [TargetBlock] = []
        var searchStart = manifest.startIndex
        while let opener = openers.compactMap({ manifest.range(of: $0, range: searchStart ..< manifest.endIndex) })
            .min(by: { $0.lowerBound < $1.lowerBound })
        {
            let body = balancedBody(of: manifest, from: opener.upperBound)
            if let name = targetName(in: body) {
                blocks.append(TargetBlock(name: name, body: body))
            }
            searchStart = opener.upperBound
        }
        return blocks
    }

    private static func balancedBody(of manifest: String, from start: String.Index) -> String {
        var depth = 1
        var index = start
        while index < manifest.endIndex, depth > 0 {
            if manifest[index] == "(" {
                depth += 1
            }
            if manifest[index] == ")" {
                depth -= 1
            }
            index = manifest.index(after: index)
        }
        return String(manifest[start ..< index])
    }

    private static func targetName(in body: String) -> String? {
        guard let start = body.range(of: "name: \"") else { return nil }
        return String(body[start.upperBound...].prefix { $0 != "\"" })
    }

    private func block(_ name: String) -> TargetBlock? {
        let found = blocks.first { $0.name == name }
        XCTAssertNotNil(found, "Package.swift declares no target named \(name)")
        return found
    }

    private func manifestLines() -> [String] {
        manifest.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// Every `.testTarget(` name of the manifest, in declaration order.
    private func testTargetNames() -> [String] {
        var names: [String] = []
        var searchStart = manifest.startIndex
        while let opener = manifest.range(of: ".testTarget(", range: searchStart ..< manifest.endIndex) {
            let body = Self.balancedBody(of: manifest, from: opener.upperBound)
            Self.targetName(in: body).map { names.append($0) }
            searchStart = opener.upperBound
        }
        return names
    }

    /// The unique test targets listed across `DishApp` and `DishTVApp` schemes.
    private func schemeTestTargets() -> Set<String> {
        let marker = "- package: DishPackage/"
        return Set(project.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix(marker) }
            .map { String($0.dropFirst(marker.count)) })
    }

    func testCoreKernelTokensAndSimdDependencies() {
        XCTAssertNil(block("CDishSimd")?.dependencies)
        XCTAssertEqual(block("DishCore")?.dependencies, ["CDishSimd"])
        XCTAssertNil(block("DishKernel")?.dependencies)
        XCTAssertNil(block("DishTokens")?.dependencies)
    }

    func testTheEngineDependsOnCoreKernelAndSimdOnly() {
        XCTAssertEqual(block("DishEngine")?.dependencies, ["DishCore", "DishKernel", "CDishSimd"])
    }

    func testSharedUILibraryDependsOnEngineCoreKernelTokensAndSimdOnly() {
        XCTAssertEqual(block("DishSharedUI")?.dependencies, ["DishEngine", "DishCore", "DishKernel", "DishTokens", "CDishSimd"])
    }

    func testTheUILibraryDependsOnSharedUIEngineCoreKernelAndTokensOnly() {
        XCTAssertEqual(block("Dish")?.dependencies, ["DishSharedUI", "DishEngine", "DishCore", "DishKernel", "DishTokens"])
        XCTAssertEqual(block("DishTV")?.dependencies, ["DishSharedUI", "DishEngine", "DishCore", "DishKernel", "DishTokens"])
    }

    func testThereAreNoThirdPartyPackages() {
        let packages = manifestLines().filter { $0.contains(".package(") }
        XCTAssertEqual(packages, [], "Dish has no third-party dependency")
    }

    func testEverySwiftTargetTreatsWarningsAsErrors() {
        XCTAssertGreaterThan(blocks.count, 5, "the sweep must see every target")
        for block in blocks where block.name != "CDishSimd" {
            XCTAssertTrue(block.treatsWarningsAsErrors, "\(block.name) must build with warnings as errors")
        }
    }

    func testNothingSuppressesWarningsOrPassesUnsafeFlags() {
        XCTAssertFalse(manifest.contains("-suppress-warnings"), "warnings are fixed, never silenced")
        XCTAssertFalse(manifest.contains("unsafeFlags"), "no target passes raw compiler flags")
    }

    func testTheLanguageModeIsSwiftSix() {
        XCTAssertTrue(manifest.contains("swiftLanguageModes: [.v6]"))
    }

    func testThePackageTargetsIOSAndTvOSTwentySix() {
        XCTAssertTrue(manifest.contains("platforms: [.iOS(.v26), .tvOS(.v26)]"))
    }

    func testTheManifestToolsVersionIsSixPointTwo() {
        XCTAssertEqual(manifestLines().first, "// swift-tools-version:6.2")
    }

    func testTheProjectDeploysToTheManifestsIOSAndTvOSVersions() {
        let ios = project.range(of: #"deploymentTarget:\s*\n\s*iOS: "26\.0""#, options: .regularExpression)
        XCTAssertNotNil(ios, "project.yml must deploy to iOS 26.0, the manifest's .v26")
        let tvos = project.range(of: #"tvOS: "26\.0""#, options: .regularExpression)
        XCTAssertNotNil(tvos, "project.yml must deploy to tvOS 26.0, the manifest's .v26")
    }

    /// Every test target in Package.swift is covered across the DishApp and DishTVApp schemes.
    func testTheSchemeRunsEveryTestTarget() {
        let testTargets = Set(testTargetNames())
        XCTAssertGreaterThan(testTargets.count, 3, "the sweep must see every test target")
        XCTAssertEqual(schemeTestTargets(), testTargets)
    }

    /// The UI tests live in the project, not the package: each app scheme runs
    /// its own UI bundle beside the package's suites.
    func testTheSchemeRunsTheUITestsBesideThePackagesSuites() throws {
        let project = try RepoFiles.read("project.yml")
        XCTAssertTrue(project.contains("  DishUITests:\n    type: bundle.ui-testing"), "project.yml declares the iOS UI test bundle")
        XCTAssertTrue(project.contains("        - DishUITests\n"), "the DishApp scheme lists DishUITests")
        XCTAssertTrue(project.contains("  DishTVApp:\n    type: application"), "project.yml declares the tvOS app target")
        XCTAssertTrue(project.contains("  DishTVTopShelf:\n    type: app-extension"), "project.yml declares the Top Shelf extension")
        XCTAssertTrue(project.contains("  DishTVUITests:\n    type: bundle.ui-testing"), "project.yml declares the tvOS UI test bundle")
        XCTAssertTrue(project.contains("        - DishTVUITests\n"), "the DishTVApp scheme lists DishTVUITests")
    }

    /// Every production module declared in `Package.swift` under `Sources/`
    /// appears in the module map of `docs/ARCHITECTURE.md` and the "Where code
    /// goes" table of `CONTRIBUTING.md`.
    func testTheDocumentsMapEveryProductionModuleOfThePackage() throws {
        let modules = Set(blocks.filter { $0.path?.hasPrefix("Sources/") == true }.map(\.name))
        XCTAssertGreaterThanOrEqual(modules.count, 8, "the sweep must see every production module in Package.swift")
        for (doc, heading) in [("docs/ARCHITECTURE.md", "## The module map"), ("CONTRIBUTING.md", "## Where code goes")] {
            let section = try Self.section(of: RepoFiles.read(doc), after: heading)
            let mapped = Self.modulesNamedInTable(of: section)
            let missing = modules.subtracting(mapped).sorted()
            XCTAssertEqual(missing, [], "\(doc) (\(heading)) must map every production module declared in Package.swift")
        }
        let sample = "| `DishCore` | core |\n| `DishEngine` | engine |\n"
        XCTAssertEqual(Self.modulesNamedInTable(of: sample), ["DishCore", "DishEngine"])
    }

    private static func section(of document: String, after heading: String) throws -> String {
        let start = try XCTUnwrap(document.range(of: heading), "\(heading) not found")
        let rest = document[start.upperBound...]
        let end = rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    private static func modulesNamedInTable(of section: String) -> Set<String> {
        let cell = try? NSRegularExpression(pattern: #"`([A-Z]\w+)`"#)
        var found: Set<String> = []
        for line in section.split(separator: "\n") where line.hasPrefix("|") {
            let columns = line.split(separator: "|", omittingEmptySubsequences: false)
            for col in columns.dropFirst().prefix(2) {
                let text = String(col)
                let matches = cell?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
                for match in matches {
                    if let range = Range(match.range(at: 1), in: text) {
                        found.insert(String(text[range]))
                    }
                }
            }
        }
        return found
    }
}
